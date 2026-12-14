use crate::config::S3Config;
use crate::error::AppError;
use base64::engine::general_purpose::STANDARD as BASE64_STD;
use base64::Engine;
use chrono::{DateTime, NaiveDateTime, Utc};
use hmac::{Hmac, Mac};
use quick_xml::events::Event;
use quick_xml::Reader;
use reqwest::header::{HeaderMap, HeaderName, HeaderValue};
use reqwest::{Client, Method};
use rsa::pkcs1::DecodeRsaPrivateKey;
use rsa::pkcs1v15::SigningKey;
use rsa::pkcs8::DecodePrivateKey;
use rsa::signature::{SignatureEncoding, Signer};
use rsa::RsaPrivateKey;
use sha1::Sha1;
use sha2::{Digest, Sha256};
use std::collections::BTreeMap;
use std::path::{Component, Path};
use std::sync::{Arc, OnceLock};
use std::time::{Duration, SystemTime, UNIX_EPOCH};
use tokio::io::AsyncReadExt;
use tokio::sync::RwLock;

type HmacSha256 = Hmac<Sha256>;

const MULTIPART_THRESHOLD_BYTES: u64 = 64 * 1024 * 1024;
const MULTIPART_PART_BYTES: usize = 16 * 1024 * 1024;
const IMDS_BASE_URL: &str = "http://169.254.169.254";

#[derive(Debug, Clone)]
pub struct S3MediaObject {
    pub rel_path: String,
    pub key: String,
    pub size: u64,
    pub etag: String,
    pub mtime_ns: u128,
}

#[derive(Debug, Clone)]
pub struct AwsCredentials {
    pub access_key_id: String,
    pub secret_access_key: String,
    pub session_token: Option<String>,
    pub expires_at: Option<DateTime<Utc>>,
}

pub struct S3MediaService {
    http: Client,
    config: S3Config,
    creds: RwLock<Option<AwsCredentials>>,
}

impl S3MediaService {
    /// Global lazily initialized S3 client when `MEDIA_SERVER_S3_BUCKET` is configured.
    pub async fn global() -> Option<Arc<Self>> {
        static CACHE: OnceLock<Option<Arc<S3MediaService>>> = OnceLock::new();
        if let Some(existing) = CACHE.get() {
            return existing.clone();
        }
        let cfg = S3Config::from_env()?;
        let built = Arc::new(Self::from_config(cfg));
        let _ = CACHE.set(Some(built.clone()));
        CACHE.get().cloned().flatten()
    }

    /// Construct an S3 media service from explicit configuration.
    pub fn from_config(config: S3Config) -> Self {
        let http = Client::builder()
            .connect_timeout(Duration::from_secs(10))
            .build()
            .unwrap_or_else(|_| Client::new());
        Self {
            http,
            config,
            creds: RwLock::new(None),
        }
    }

    pub fn config(&self) -> &S3Config {
        &self.config
    }

    /// Sanitize a client-supplied relative media path, rejecting traversal or absolute segments.
    pub fn sanitize_rel_key(filename: &str) -> Result<String, AppError> {
        if filename.contains('\0') {
            return Err(AppError::NotFound("Invalid filename".to_string()));
        }
        let clean = filename.replace('\\', "/");
        let trimmed = clean.trim_start_matches('/');
        if trimmed.is_empty() {
            return Err(AppError::BadRequest("Filename cannot be empty".to_string()));
        }
        for comp in Path::new(trimmed).components() {
            match comp {
                Component::ParentDir | Component::Prefix(_) | Component::RootDir => {
                    return Err(AppError::Forbidden(
                        "Directory traversal or absolute path denied".to_string(),
                    ));
                }
                _ => {}
            }
        }
        Ok(trimmed.to_string())
    }

    /// Build the full S3 object key from a sanitized relative path.
    pub fn object_key(&self, rel: &str) -> String {
        let clean = rel.trim_start_matches('/');
        if self.config.prefix.is_empty() {
            clean.to_string()
        } else {
            format!("{}{}", self.config.prefix, clean)
        }
    }

    /// Strip the configured prefix from a full S3 object key.
    pub fn rel_from_key(&self, key: &str) -> Option<String> {
        let stripped = if self.config.prefix.is_empty() {
            key
        } else {
            key.strip_prefix(&self.config.prefix)?
        };
        let clean = stripped.trim_start_matches('/');
        if clean.is_empty() {
            None
        } else {
            Some(clean.to_string())
        }
    }

    /// Build the S3 object key for a transcoded HLS artifact under `.hls/<hash>/<subpath>`.
    pub fn hls_object_key(&self, hash: &str, subpath: &str) -> String {
        let h = hash.trim_matches('/');
        let sub = subpath.trim_start_matches('/');
        self.object_key(&format!(".hls/{}/{}", h, sub))
    }

    /// Return true if the exact S3 object key exists (`HEAD` returns 2xx).
    pub async fn head_object_exists(&self, key: &str) -> bool {
        matches!(
            self.send_signed(Method::HEAD, Some(key), &[], &[], Vec::new()).await,
            Ok(resp) if resp.status().is_success()
        )
    }

    /// Fetch an S3 object as UTF-8 text, returning `None` on 404/non-2xx.
    pub async fn get_object_string_opt(&self, key: &str) -> Option<String> {
        let resp = self
            .send_signed(Method::GET, Some(key), &[], &[], Vec::new())
            .await
            .ok()?;
        if !resp.status().is_success() {
            return None;
        }
        resp.text().await.ok()
    }

    fn base_origin_and_path(&self, key: Option<&str>) -> (String, String, String) {
        let key_encoded = key.map(encode_s3_key).unwrap_or_default();
        if let Some(ep) = &self.config.endpoint {
            let trimmed = ep.trim_end_matches('/');
            let host = trimmed
                .split_once("://")
                .map(|(_, r)| r)
                .unwrap_or(trimmed)
                .split('/')
                .next()
                .unwrap_or(trimmed)
                .to_string();
            let path = if key_encoded.is_empty() {
                format!("/{}", self.config.bucket)
            } else {
                format!("/{}/{}", self.config.bucket, key_encoded)
            };
            let origin = format!(
                "{}://{}",
                trimmed.split_once("://").map(|(s, _)| s).unwrap_or("https"),
                host
            );
            (origin, host, path)
        } else {
            let host = format!(
                "{}.s3.{}.amazonaws.com",
                self.config.bucket, self.config.region
            );
            let origin = format!("https://{}", host);
            let path = if key_encoded.is_empty() {
                "/".to_string()
            } else {
                format!("/{}", key_encoded)
            };
            (origin, host, path)
        }
    }

    /// Resolve credentials from env vars, `~/.aws/credentials`, or EC2 IMDSv2.
    pub(crate) async fn resolve_credentials(&self) -> Result<AwsCredentials, AppError> {
        if let (Ok(ak), Ok(sk)) = (
            std::env::var("AWS_ACCESS_KEY_ID"),
            std::env::var("AWS_SECRET_ACCESS_KEY"),
        ) {
            if !ak.trim().is_empty() && !sk.trim().is_empty() {
                return Ok(AwsCredentials {
                    access_key_id: ak.trim().to_string(),
                    secret_access_key: sk.trim().to_string(),
                    session_token: std::env::var("AWS_SESSION_TOKEN")
                        .ok()
                        .map(|t| t.trim().to_string())
                        .filter(|t| !t.is_empty()),
                    expires_at: None,
                });
            }
        }

        {
            let guard = self.creds.read().await;
            if let Some(c) = guard.as_ref() {
                let valid = c
                    .expires_at
                    .map(|exp| exp > Utc::now() + chrono::Duration::seconds(120))
                    .unwrap_or(true);
                if valid {
                    return Ok(c.clone());
                }
            }
        }

        if let Some(file_creds) = load_shared_credentials_file() {
            let mut guard = self.creds.write().await;
            *guard = Some(file_creds.clone());
            return Ok(file_creds);
        }

        let imds_creds = self.fetch_imds_v2_credentials().await?;
        let mut guard = self.creds.write().await;
        *guard = Some(imds_creds.clone());
        Ok(imds_creds)
    }

    async fn fetch_imds_v2_credentials(&self) -> Result<AwsCredentials, AppError> {
        let token_resp = self
            .http
            .put(format!("{}/latest/api/token", IMDS_BASE_URL))
            .header("X-aws-ec2-metadata-token-ttl-seconds", "21600")
            .timeout(Duration::from_secs(2))
            .send()
            .await
            .map_err(|e| {
                AppError::Internal(format!(
                    "AWS credentials not found (IMDSv2 unreachable: {})",
                    e
                ))
            })?;
        if !token_resp.status().is_success() {
            return Err(AppError::Internal(format!(
                "IMDSv2 token request failed with {}",
                token_resp.status()
            )));
        }
        let imds_token = token_resp
            .text()
            .await
            .map_err(|e| AppError::Internal(format!("IMDSv2 token read failed: {}", e)))?;

        let role_resp = self
            .http
            .get(format!(
                "{}/latest/meta-data/iam/security-credentials/",
                IMDS_BASE_URL
            ))
            .header("X-aws-ec2-metadata-token", &imds_token)
            .timeout(Duration::from_secs(2))
            .send()
            .await
            .map_err(|e| AppError::Internal(format!("IMDSv2 role lookup failed: {}", e)))?;
        let role_text = role_resp
            .text()
            .await
            .map_err(|e| AppError::Internal(format!("IMDSv2 role read failed: {}", e)))?;
        let role_name = role_text
            .lines()
            .map(str::trim)
            .find(|l| !l.is_empty())
            .ok_or_else(|| AppError::Internal("No IAM role attached to EC2 instance".into()))?;

        let creds_resp = self
            .http
            .get(format!(
                "{}/latest/meta-data/iam/security-credentials/{}",
                IMDS_BASE_URL, role_name
            ))
            .header("X-aws-ec2-metadata-token", &imds_token)
            .timeout(Duration::from_secs(2))
            .send()
            .await
            .map_err(|e| AppError::Internal(format!("IMDSv2 credentials fetch failed: {}", e)))?;
        let json: serde_json::Value = creds_resp
            .json()
            .await
            .map_err(|e| AppError::Internal(format!("IMDSv2 JSON parse failed: {}", e)))?;

        let ak = json["AccessKeyId"]
            .as_str()
            .ok_or_else(|| AppError::Internal("IMDSv2 missing AccessKeyId".into()))?
            .to_string();
        let sk = json["SecretAccessKey"]
            .as_str()
            .ok_or_else(|| AppError::Internal("IMDSv2 missing SecretAccessKey".into()))?
            .to_string();
        let st = json["Token"].as_str().map(str::to_string);
        let exp = json["Expiration"]
            .as_str()
            .and_then(|s| DateTime::parse_from_rfc3339(s).ok())
            .map(|dt| dt.with_timezone(&Utc));

        Ok(AwsCredentials {
            access_key_id: ak,
            secret_access_key: sk,
            session_token: st,
            expires_at: exp,
        })
    }

    async fn send_signed(
        &self,
        method: Method,
        key: Option<&str>,
        query: &[(&str, &str)],
        extra_headers: &[(&str, &str)],
        body: Vec<u8>,
    ) -> Result<reqwest::Response, AppError> {
        let creds = self.resolve_credentials().await?;
        let (origin, host, path) = self.base_origin_and_path(key);
        let now = Utc::now();
        let amz_date = now.format("%Y%m%dT%H%M%SZ").to_string();
        let date_stamp = now.format("%Y%m%d").to_string();
        let payload_hash = sha256_hex(&body);

        let mut headers_map: BTreeMap<String, String> = BTreeMap::new();
        headers_map.insert("host".to_string(), host.clone());
        headers_map.insert("x-amz-content-sha256".to_string(), payload_hash.clone());
        headers_map.insert("x-amz-date".to_string(), amz_date.clone());
        if let Some(token) = &creds.session_token {
            headers_map.insert("x-amz-security-token".to_string(), token.clone());
        }
        for (k, v) in extra_headers {
            headers_map.insert(k.to_ascii_lowercase(), v.trim().to_string());
        }

        let canonical_query = canonical_query_string(query);
        let canonical_headers: String = headers_map
            .iter()
            .map(|(k, v)| format!("{}:{}\n", k, v))
            .collect();
        let signed_headers: String = headers_map.keys().cloned().collect::<Vec<_>>().join(";");
        let canonical_request = format!(
            "{}\n{}\n{}\n{}\n{}\n{}",
            method.as_str(),
            path,
            canonical_query,
            canonical_headers,
            signed_headers,
            payload_hash
        );

        let scope = format!("{}/{}/s3/aws4_request", date_stamp, self.config.region);
        let string_to_sign = format!(
            "AWS4-HMAC-SHA256\n{}\n{}\n{}",
            amz_date,
            scope,
            sha256_hex(canonical_request.as_bytes())
        );
        let sig = sign_v4(
            &creds.secret_access_key,
            &date_stamp,
            &self.config.region,
            &string_to_sign,
        );
        let auth_header = format!(
            "AWS4-HMAC-SHA256 Credential={}/{}, SignedHeaders={}, Signature={}",
            creds.access_key_id, scope, signed_headers, sig
        );

        let mut req_headers = HeaderMap::new();
        for (k, v) in &headers_map {
            if k == "host" {
                continue;
            }
            if let (Ok(hn), Ok(hv)) = (
                HeaderName::from_bytes(k.as_bytes()),
                HeaderValue::from_str(v),
            ) {
                req_headers.insert(hn, hv);
            }
        }
        req_headers.insert(
            reqwest::header::AUTHORIZATION,
            HeaderValue::from_str(&auth_header)
                .map_err(|e| AppError::Internal(format!("Invalid auth header: {}", e)))?,
        );

        let url = if canonical_query.is_empty() {
            format!("{}{}", origin, path)
        } else {
            format!("{}{}?{}", origin, path, canonical_query)
        };

        let mut req = self.http.request(method, url).headers(req_headers);
        if !body.is_empty() {
            req = req.body(body);
        }
        req.send()
            .await
            .map_err(|e| AppError::Internal(format!("S3 HTTP request failed: {}", e)))
    }

    /// List all non-transient objects under the configured bucket/prefix.
    pub async fn list_objects(&self) -> Result<Vec<S3MediaObject>, AppError> {
        let raw = self.list_prefix_objects(&self.config.prefix).await?;
        Ok(raw
            .into_iter()
            .filter(|obj| {
                !obj.rel_path.ends_with('/')
                    && !obj.rel_path.starts_with(".uploads/")
                    && !obj.rel_path.starts_with(".deleted/")
                    && !obj.rel_path.starts_with(".backups/")
                    && !obj.rel_path.starts_with(".hls/")
            })
            .collect())
    }

    /// List all objects under an exact S3 key prefix (including `.hls/`).
    pub async fn list_prefix_objects(&self, prefix: &str) -> Result<Vec<S3MediaObject>, AppError> {
        let mut out = Vec::new();
        let mut continuation: Option<String> = None;

        loop {
            let mut query: Vec<(&str, &str)> = vec![("list-type", "2")];
            if !prefix.is_empty() {
                query.push(("prefix", prefix));
            }
            if let Some(ref token) = continuation {
                query.push(("continuation-token", token));
            }

            let resp = self
                .send_signed(Method::GET, None, &query, &[], Vec::new())
                .await?;
            let status = resp.status();
            let xml = resp
                .text()
                .await
                .map_err(|e| AppError::Internal(format!("Read S3 list XML failed: {}", e)))?;
            if !status.is_success() {
                return Err(AppError::Internal(format!(
                    "S3 list_objects_v2 failed ({}): {}",
                    status, xml
                )));
            }

            let parsed = parse_list_objects_v2_xml(&xml)?;
            for item in parsed.contents {
                let rel_path = self
                    .rel_from_key(&item.key)
                    .unwrap_or_else(|| item.key.clone());
                out.push(S3MediaObject {
                    rel_path,
                    key: item.key,
                    size: item.size,
                    etag: item.etag,
                    mtime_ns: item.mtime_ns,
                });
            }

            if parsed.is_truncated {
                continuation = parsed.next_continuation_token;
                if continuation.is_none() {
                    break;
                }
            } else {
                break;
            }
        }

        Ok(out)
    }

    /// Fetch object metadata by relative path, checking `.archive/<rel>` and basename fallback.
    pub async fn resolve_object(&self, filename: &str) -> Result<S3MediaObject, AppError> {
        let rel = Self::sanitize_rel_key(filename)?;
        let candidates = if rel.starts_with(".archive/") {
            vec![rel.clone()]
        } else {
            vec![rel.clone(), format!(".archive/{}", rel)]
        };

        for cand in candidates {
            let key = self.object_key(&cand);
            let resp = self
                .send_signed(Method::HEAD, Some(&key), &[], &[], Vec::new())
                .await?;
            if resp.status().is_success() {
                let size = resp
                    .headers()
                    .get("content-length")
                    .and_then(|v| v.to_str().ok())
                    .and_then(|s| s.parse::<u64>().ok())
                    .unwrap_or(0);
                let etag = resp
                    .headers()
                    .get("etag")
                    .and_then(|v| v.to_str().ok())
                    .unwrap_or("")
                    .trim_matches('"')
                    .to_string();
                let mtime_ns = resp
                    .headers()
                    .get("last-modified")
                    .and_then(|v| v.to_str().ok())
                    .and_then(|s| DateTime::parse_from_rfc2822(s).ok())
                    .and_then(|dt| u128::try_from(dt.timestamp_nanos_opt()?).ok())
                    .unwrap_or(0);
                return Ok(S3MediaObject {
                    rel_path: cand,
                    key,
                    size,
                    etag,
                    mtime_ns,
                });
            }
        }

        if let Some(target_name) = Path::new(&rel).file_name().and_then(|n| n.to_str()) {
            let objects = self.list_objects().await?;
            if let Some(found) = objects.into_iter().find(|o| {
                Path::new(&o.rel_path).file_name().and_then(|n| n.to_str()) == Some(target_name)
            }) {
                return Ok(found);
            }
        }

        Err(AppError::NotFound(format!(
            "S3 media object '{}' not found",
            filename
        )))
    }

    /// Generate a presigned S3 GET URL (SigV4 query authentication).
    pub async fn presign_get(&self, key: &str, expires_secs: u64) -> Result<String, AppError> {
        let creds = self.resolve_credentials().await?;
        let now = Utc::now();
        Ok(self.presign_get_with_creds(key, expires_secs, &creds, now))
    }

    pub fn presign_get_with_creds(
        &self,
        key: &str,
        expires_secs: u64,
        creds: &AwsCredentials,
        now: DateTime<Utc>,
    ) -> String {
        self.presign_request_with_creds("GET", key, &[], expires_secs, creds, now)
    }

    /// Generate presigned S3 PUT URLs for a batch of multipart UploadPart numbers.
    pub async fn presign_upload_parts(
        &self,
        key: &str,
        upload_id: &str,
        part_numbers: &[u32],
        expires_secs: u64,
    ) -> Result<Vec<(u32, String)>, AppError> {
        let creds = self.resolve_credentials().await?;
        let now = Utc::now();
        Ok(part_numbers
            .iter()
            .map(|&pn| {
                (
                    pn,
                    self.presign_upload_part_with_creds(
                        key,
                        upload_id,
                        pn,
                        expires_secs,
                        &creds,
                        now,
                    ),
                )
            })
            .collect())
    }

    pub fn presign_upload_part_with_creds(
        &self,
        key: &str,
        upload_id: &str,
        part_number: u32,
        expires_secs: u64,
        creds: &AwsCredentials,
        now: DateTime<Utc>,
    ) -> String {
        let pn = part_number.to_string();
        self.presign_request_with_creds(
            "PUT",
            key,
            &[("partNumber", &pn), ("uploadId", upload_id)],
            expires_secs,
            creds,
            now,
        )
    }

    pub fn presign_request_with_creds(
        &self,
        method: &str,
        key: &str,
        extra_query: &[(&str, &str)],
        expires_secs: u64,
        creds: &AwsCredentials,
        now: DateTime<Utc>,
    ) -> String {
        let (origin, host, path) = self.base_origin_and_path(Some(key));
        let amz_date = now.format("%Y%m%dT%H%M%SZ").to_string();
        let date_stamp = now.format("%Y%m%d").to_string();
        let scope = format!("{}/{}/s3/aws4_request", date_stamp, self.config.region);
        let credential = format!("{}/{}", creds.access_key_id, scope);
        let expires_str = expires_secs.clamp(1, 604_800).to_string();

        let mut query: Vec<(&str, &str)> = Vec::with_capacity(6 + extra_query.len());
        query.extend_from_slice(&[
            ("X-Amz-Algorithm", "AWS4-HMAC-SHA256"),
            ("X-Amz-Credential", &credential),
            ("X-Amz-Date", &amz_date),
            ("X-Amz-Expires", &expires_str),
            ("X-Amz-SignedHeaders", "host"),
        ]);
        if let Some(token) = &creds.session_token {
            query.push(("X-Amz-Security-Token", token));
        }
        query.extend_from_slice(extra_query);
        let canonical_query = canonical_query_string(&query);
        let canonical_headers = format!("host:{}\n", host);
        let canonical_request = format!(
            "{}\n{}\n{}\n{}\nhost\nUNSIGNED-PAYLOAD",
            method, path, canonical_query, canonical_headers
        );
        let string_to_sign = format!(
            "AWS4-HMAC-SHA256\n{}\n{}\n{}",
            amz_date,
            scope,
            sha256_hex(canonical_request.as_bytes())
        );
        let sig = sign_v4(
            &creds.secret_access_key,
            &date_stamp,
            &self.config.region,
            &string_to_sign,
        );
        format!(
            "{}{}?{}&X-Amz-Signature={}",
            origin, path, canonical_query, sig
        )
    }

    /// Generate a CloudFront canned-policy signed URL when CloudFront signing is configured.
    pub fn cloudfront_signed_url(
        &self,
        key: &str,
        expires_secs: u64,
    ) -> Result<Option<String>, AppError> {
        let (Some(domain), Some(key_pair_id), Some(pem)) = (
            self.config.cloudfront_domain.as_deref(),
            self.config.cloudfront_key_pair_id.as_deref(),
            self.config.cloudfront_private_key_pem.as_deref(),
        ) else {
            return Ok(None);
        };

        let encoded_key = encode_s3_key(key);
        let resource_url = format!("https://{}/{}", domain, encoded_key);
        let expires = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap_or_default()
            .as_secs()
            + expires_secs;

        let policy = format!(
            r#"{{"Statement":[{{"Resource":"{}","Condition":{{"DateLessThan":{{"AWS:EpochTime":{}}}}}}}]}}"#,
            resource_url, expires
        );

        let private_key = RsaPrivateKey::from_pkcs8_pem(pem)
            .or_else(|_| RsaPrivateKey::from_pkcs1_pem(pem))
            .map_err(|e| {
                AppError::Internal(format!("Invalid CloudFront private key PEM: {}", e))
            })?;
        let signing_key = SigningKey::<Sha1>::new(private_key);
        let signature = signing_key.sign(policy.as_bytes());
        let cf_sig = cf_base64(signature.to_bytes().as_ref());

        Ok(Some(format!(
            "{}?Expires={}&Signature={}&Key-Pair-Id={}",
            resource_url, expires, cf_sig, key_pair_id
        )))
    }

    /// Return the external delivery URL (CloudFront signed URL if configured, else S3 presigned GET).
    pub async fn delivery_url(&self, key: &str, expires_secs: u64) -> Result<String, AppError> {
        if let Some(cf_url) = self.cloudfront_signed_url(key, expires_secs)? {
            return Ok(cf_url);
        }
        self.presign_get(key, expires_secs).await
    }

    pub async fn get_object_bytes(&self, key: &str) -> Result<Vec<u8>, AppError> {
        let mut last_err: Option<AppError> = None;
        for attempt in 0..3u32 {
            if attempt > 0 {
                tokio::time::sleep(Duration::from_millis(500 * u64::from(attempt))).await;
            }
            match self
                .send_signed(Method::GET, Some(key), &[], &[], Vec::new())
                .await
            {
                Ok(resp) => {
                    let status = resp.status();
                    if status.is_success() {
                        let bytes = resp.bytes().await.map_err(|e| {
                            AppError::Internal(format!("S3 read body failed: {}", e))
                        })?;
                        return Ok(bytes.to_vec());
                    }
                    if !status.is_server_error() && status.as_u16() != 429 {
                        return Err(AppError::NotFound(format!(
                            "S3 get_object '{}' failed ({})",
                            key, status
                        )));
                    }
                    last_err = Some(AppError::Internal(format!(
                        "S3 get_object '{}' failed ({})",
                        key, status
                    )));
                }
                Err(err) => last_err = Some(err),
            }
        }
        Err(last_err.unwrap_or_else(|| AppError::Internal("S3 get_object failed".into())))
    }

    /// Download an S3 object to `dest` via a temporary sibling file and atomic rename.
    pub async fn download_object_to_file(&self, key: &str, dest: &Path) -> Result<u64, AppError> {
        let bytes = self.get_object_bytes(key).await?;
        let len = bytes.len() as u64;
        if let Some(parent) = dest.parent() {
            tokio::fs::create_dir_all(parent).await.map_err(|e| {
                AppError::Internal(format!("Create parent dir for S3 download failed: {}", e))
            })?;
        }
        let file_name = dest
            .file_name()
            .and_then(|n| n.to_str())
            .unwrap_or("s3-object");
        let tmp_path = dest.with_file_name(format!(".{}.{}.tmp", file_name, std::process::id()));
        tokio::fs::write(&tmp_path, &bytes).await.map_err(|e| {
            AppError::Internal(format!("Write temporary S3 download failed: {}", e))
        })?;
        tokio::fs::rename(&tmp_path, dest)
            .await
            .map_err(|e| AppError::Internal(format!("Finalize S3 download failed: {}", e)))?;
        Ok(len)
    }

    pub async fn put_object_bytes(
        &self,
        key: &str,
        bytes: Vec<u8>,
        content_type: &str,
    ) -> Result<(), AppError> {
        let mut last_err: Option<AppError> = None;
        for attempt in 0..3u32 {
            if attempt > 0 {
                tokio::time::sleep(Duration::from_millis(500 * u64::from(attempt))).await;
            }
            match self
                .send_signed(
                    Method::PUT,
                    Some(key),
                    &[],
                    &[("content-type", content_type)],
                    bytes.clone(),
                )
                .await
            {
                Ok(resp) => {
                    let status = resp.status();
                    if status.is_success() {
                        return Ok(());
                    }
                    let text = resp.text().await.unwrap_or_default();
                    let err = AppError::Internal(format!(
                        "S3 put_object '{}' failed ({}): {}",
                        key, status, text
                    ));
                    if !status.is_server_error() && status.as_u16() != 429 {
                        return Err(err);
                    }
                    last_err = Some(err);
                }
                Err(err) => last_err = Some(err),
            }
        }
        Err(last_err.unwrap_or_else(|| AppError::Internal("S3 put_object failed".into())))
    }

    /// Initiate an S3 multipart upload and return its `UploadId`.
    pub async fn create_multipart_upload(
        &self,
        key: &str,
        content_type: &str,
    ) -> Result<String, AppError> {
        let create_resp = self
            .send_signed(
                Method::POST,
                Some(key),
                &[("uploads", "")],
                &[("content-type", content_type)],
                Vec::new(),
            )
            .await?;
        let create_status = create_resp.status();
        let create_xml = create_resp.text().await.unwrap_or_default();
        if !create_status.is_success() {
            return Err(AppError::Internal(format!(
                "S3 CreateMultipartUpload failed ({}): {}",
                create_status, create_xml
            )));
        }
        extract_xml_tag(&create_xml, "UploadId")
            .ok_or_else(|| AppError::Internal("Missing UploadId in S3 multipart response".into()))
    }

    /// Complete an S3 multipart upload given `(part_number, etag)` pairs.
    pub async fn complete_multipart_upload(
        &self,
        key: &str,
        upload_id: &str,
        parts: &[(u32, String)],
    ) -> Result<(), AppError> {
        let xml_body = build_complete_multipart_xml(parts);
        let comp_resp = self
            .send_signed(
                Method::POST,
                Some(key),
                &[("uploadId", upload_id)],
                &[("content-type", "application/xml")],
                xml_body.into_bytes(),
            )
            .await?;
        if !comp_resp.status().is_success() {
            let st = comp_resp.status();
            let text = comp_resp.text().await.unwrap_or_default();
            return Err(AppError::Internal(format!(
                "S3 CompleteMultipartUpload failed ({}): {}",
                st, text
            )));
        }
        Ok(())
    }

    /// Best-effort abort of an S3 multipart upload.
    pub async fn abort_multipart_upload(&self, key: &str, upload_id: &str) -> Result<(), AppError> {
        let resp = self
            .send_signed(
                Method::DELETE,
                Some(key),
                &[("uploadId", upload_id)],
                &[],
                Vec::new(),
            )
            .await?;
        if !resp.status().is_success() {
            let st = resp.status();
            let text = resp.text().await.unwrap_or_default();
            return Err(AppError::Internal(format!(
                "S3 AbortMultipartUpload failed ({}): {}",
                st, text
            )));
        }
        Ok(())
    }

    /// Upload a local staged file to S3, using multipart upload for files > 64 MiB.
    pub async fn put_object_file(
        &self,
        key: &str,
        local_path: &Path,
        content_type: &str,
    ) -> Result<(), AppError> {
        let meta = tokio::fs::metadata(local_path)
            .await
            .map_err(|e| AppError::Internal(format!("Stat staged file failed: {}", e)))?;
        if meta.len() <= MULTIPART_THRESHOLD_BYTES {
            let bytes = tokio::fs::read(local_path)
                .await
                .map_err(|e| AppError::Internal(format!("Read staged file failed: {}", e)))?;
            return self.put_object_bytes(key, bytes, content_type).await;
        }

        let upload_id = self.create_multipart_upload(key, content_type).await?;

        let mut file = tokio::fs::File::open(local_path)
            .await
            .map_err(|e| AppError::Internal(format!("Open staged file failed: {}", e)))?;
        let mut completed_parts: Vec<(u32, String)> = Vec::new();
        let mut part_number: u32 = 1;

        let upload_res: Result<(), AppError> = async {
            loop {
                let mut buf = vec![0u8; MULTIPART_PART_BYTES];
                let mut filled = 0usize;
                while filled < buf.len() {
                    let n = file.read(&mut buf[filled..]).await.map_err(|e| {
                        AppError::Internal(format!("Read staged file failed: {}", e))
                    })?;
                    if n == 0 {
                        break;
                    }
                    filled += n;
                }
                if filled == 0 {
                    break;
                }
                buf.truncate(filled);
                let part_str = part_number.to_string();
                let resp = self
                    .send_signed(
                        Method::PUT,
                        Some(key),
                        &[("partNumber", &part_str), ("uploadId", &upload_id)],
                        &[],
                        buf,
                    )
                    .await?;
                if !resp.status().is_success() {
                    let st = resp.status();
                    let body = resp.text().await.unwrap_or_default();
                    return Err(AppError::Internal(format!(
                        "S3 UploadPart #{} failed ({}): {}",
                        part_number, st, body
                    )));
                }
                let etag = resp
                    .headers()
                    .get("etag")
                    .and_then(|v| v.to_str().ok())
                    .unwrap_or("")
                    .to_string();
                completed_parts.push((part_number, etag));
                part_number += 1;
            }
            Ok(())
        }
        .await;

        if let Err(err) = upload_res {
            let _ = self.abort_multipart_upload(key, &upload_id).await;
            return Err(err);
        }

        self.complete_multipart_upload(key, &upload_id, &completed_parts)
            .await
    }

    pub async fn copy_and_delete(&self, src_key: &str, dst_key: &str) -> Result<(), AppError> {
        let copy_source = format!("/{}/{}", self.config.bucket, encode_s3_key(src_key));
        let resp = self
            .send_signed(
                Method::PUT,
                Some(dst_key),
                &[],
                &[("x-amz-copy-source", &copy_source)],
                Vec::new(),
            )
            .await?;
        if !resp.status().is_success() {
            let st = resp.status();
            let text = resp.text().await.unwrap_or_default();
            return Err(AppError::Internal(format!(
                "S3 copy_object failed ({}): {}",
                st, text
            )));
        }
        self.delete_object(src_key).await
    }

    pub async fn delete_object(&self, key: &str) -> Result<(), AppError> {
        let resp = self
            .send_signed(Method::DELETE, Some(key), &[], &[], Vec::new())
            .await?;
        if !resp.status().is_success() {
            let st = resp.status();
            let text = resp.text().await.unwrap_or_default();
            return Err(AppError::Internal(format!(
                "S3 delete_object failed ({}): {}",
                st, text
            )));
        }
        Ok(())
    }
}

fn build_complete_multipart_xml(parts: &[(u32, String)]) -> String {
    let mut sorted = parts.to_vec();
    sorted.sort_by_key(|(pn, _)| *pn);
    let mut xml = String::from("<CompleteMultipartUpload>");
    for (pn, etag) in sorted {
        let clean = etag.trim().trim_matches('"');
        xml.push_str(&format!(
            "<Part><PartNumber>{}</PartNumber><ETag>\"{}\"</ETag></Part>",
            pn, clean
        ));
    }
    xml.push_str("</CompleteMultipartUpload>");
    xml
}

fn encode_s3_key(key: &str) -> String {
    key.split('/')
        .map(aws_uri_encode)
        .collect::<Vec<_>>()
        .join("/")
}

fn aws_uri_encode(input: &str) -> String {
    let mut out = String::with_capacity(input.len());
    for b in input.as_bytes() {
        let ch = *b as char;
        if ch.is_ascii_alphanumeric() || matches!(ch, '-' | '_' | '.' | '~') {
            out.push(ch);
        } else {
            out.push_str(&format!("%{:02X}", b));
        }
    }
    out
}

fn canonical_query_string(params: &[(&str, &str)]) -> String {
    let mut pairs: Vec<(String, String)> = params
        .iter()
        .map(|(k, v)| (aws_uri_encode(k), aws_uri_encode(v)))
        .collect();
    pairs.sort();
    pairs
        .into_iter()
        .map(|(k, v)| format!("{}={}", k, v))
        .collect::<Vec<_>>()
        .join("&")
}

pub(crate) fn sha256_hex(bytes: &[u8]) -> String {
    let mut h = Sha256::new();
    h.update(bytes);
    hex::encode(h.finalize())
}

fn hmac_sha256(key: &[u8], msg: &[u8]) -> Vec<u8> {
    let mut mac = HmacSha256::new_from_slice(key).expect("HMAC key accepts any size");
    mac.update(msg);
    mac.finalize().into_bytes().to_vec()
}

pub(crate) fn sign_v4_for_service(
    secret: &str,
    date_stamp: &str,
    region: &str,
    service: &str,
    string_to_sign: &str,
) -> String {
    let k_date = hmac_sha256(format!("AWS4{}", secret).as_bytes(), date_stamp.as_bytes());
    let k_region = hmac_sha256(&k_date, region.as_bytes());
    let k_service = hmac_sha256(&k_region, service.as_bytes());
    let k_signing = hmac_sha256(&k_service, b"aws4_request");
    hex::encode(hmac_sha256(&k_signing, string_to_sign.as_bytes()))
}

fn sign_v4(secret: &str, date_stamp: &str, region: &str, string_to_sign: &str) -> String {
    sign_v4_for_service(secret, date_stamp, region, "s3", string_to_sign)
}

fn load_shared_credentials_file() -> Option<AwsCredentials> {
    let path = std::env::var("AWS_SHARED_CREDENTIALS_FILE")
        .map(std::path::PathBuf::from)
        .ok()
        .or_else(|| {
            std::env::var("USERPROFILE")
                .or_else(|_| std::env::var("HOME"))
                .ok()
                .map(|h| std::path::PathBuf::from(h).join(".aws").join("credentials"))
        })?;
    let content = std::fs::read_to_string(path).ok()?;
    let target_profile = std::env::var("AWS_PROFILE")
        .ok()
        .map(|p| p.trim().to_string())
        .filter(|p| !p.is_empty())
        .unwrap_or_else(|| "default".to_string());

    let mut in_section = false;
    let mut ak = None;
    let mut sk = None;
    let mut st = None;
    for raw in content.lines() {
        let line = raw.trim();
        if line.is_empty() || line.starts_with('#') || line.starts_with(';') {
            continue;
        }
        if line.starts_with('[') && line.ends_with(']') {
            let name = line[1..line.len() - 1].trim();
            in_section = name == target_profile;
            continue;
        }
        if !in_section {
            continue;
        }
        if let Some((k, v)) = line.split_once('=') {
            let key = k.trim().to_ascii_lowercase();
            let val = v.trim().to_string();
            match key.as_str() {
                "aws_access_key_id" => ak = Some(val),
                "aws_secret_access_key" => sk = Some(val),
                "aws_session_token" => st = Some(val),
                _ => {}
            }
        }
    }
    Some(AwsCredentials {
        access_key_id: ak?,
        secret_access_key: sk?,
        session_token: st.filter(|s| !s.is_empty()),
        expires_at: None,
    })
}

struct ListedObject {
    key: String,
    size: u64,
    etag: String,
    mtime_ns: u128,
}

struct ListObjectsPage {
    contents: Vec<ListedObject>,
    is_truncated: bool,
    next_continuation_token: Option<String>,
}

fn parse_list_objects_v2_xml(xml: &str) -> Result<ListObjectsPage, AppError> {
    let mut reader = Reader::from_str(xml);
    reader.config_mut().trim_text(true);
    let mut buf = Vec::new();

    let mut contents = Vec::new();
    let mut is_truncated = false;
    let mut next_token = None;

    let mut in_contents = false;
    let mut current_tag = String::new();
    let mut cur_key = String::new();
    let mut cur_size: u64 = 0;
    let mut cur_etag = String::new();
    let mut cur_mtime_ns: u128 = 0;

    loop {
        match reader.read_event_into(&mut buf) {
            Ok(Event::Start(e)) => {
                let name = String::from_utf8_lossy(e.name().as_ref()).to_string();
                if name == "Contents" {
                    in_contents = true;
                    cur_key.clear();
                    cur_size = 0;
                    cur_etag.clear();
                    cur_mtime_ns = 0;
                } else {
                    current_tag = name;
                }
            }
            Ok(Event::End(e)) => {
                let name = String::from_utf8_lossy(e.name().as_ref()).to_string();
                if name == "Contents" {
                    if !cur_key.is_empty() {
                        contents.push(ListedObject {
                            key: std::mem::take(&mut cur_key),
                            size: cur_size,
                            etag: std::mem::take(&mut cur_etag),
                            mtime_ns: cur_mtime_ns,
                        });
                    }
                    in_contents = false;
                }
                current_tag.clear();
            }
            Ok(Event::Text(t)) => {
                let text = t
                    .unescape()
                    .map(|c| c.to_string())
                    .unwrap_or_else(|_| String::from_utf8_lossy(t.as_ref()).to_string());
                if in_contents {
                    match current_tag.as_str() {
                        "Key" => cur_key.push_str(&text),
                        "Size" => cur_size = text.trim().parse::<u64>().unwrap_or(0),
                        "ETag" => cur_etag = text.trim().trim_matches('"').to_string(),
                        "LastModified" => cur_mtime_ns = parse_iso8601_ns(text.trim()),
                        _ => {}
                    }
                } else {
                    match current_tag.as_str() {
                        "IsTruncated" => is_truncated = text.trim().eq_ignore_ascii_case("true"),
                        "NextContinuationToken" => {
                            let trimmed = text.trim();
                            if !trimmed.is_empty() {
                                next_token = Some(trimmed.to_string());
                            }
                        }
                        _ => {}
                    }
                }
            }
            Ok(Event::Eof) => break,
            Err(e) => {
                return Err(AppError::Internal(format!(
                    "Failed parsing S3 list XML: {}",
                    e
                )));
            }
            _ => {}
        }
        buf.clear();
    }

    Ok(ListObjectsPage {
        contents,
        is_truncated,
        next_continuation_token: next_token,
    })
}

fn parse_iso8601_ns(raw: &str) -> u128 {
    if let Ok(dt) = DateTime::parse_from_rfc3339(raw) {
        return dt.timestamp_nanos_opt().unwrap_or(0).max(0) as u128;
    }
    if let Ok(ndt) =
        NaiveDateTime::parse_from_str(raw.trim_end_matches('Z'), "%Y-%m-%dT%H:%M:%S%.f")
    {
        return ndt.and_utc().timestamp_nanos_opt().unwrap_or(0).max(0) as u128;
    }
    0
}

fn extract_xml_tag(xml: &str, tag: &str) -> Option<String> {
    let mut reader = Reader::from_str(xml);
    reader.config_mut().trim_text(true);
    let mut buf = Vec::new();
    let mut inside = false;
    loop {
        match reader.read_event_into(&mut buf) {
            Ok(Event::Start(e)) => {
                inside = String::from_utf8_lossy(e.name().as_ref()) == tag;
            }
            Ok(Event::Text(t)) if inside => {
                return t.unescape().ok().map(|v| v.trim().to_string());
            }
            Ok(Event::End(e)) if String::from_utf8_lossy(e.name().as_ref()) == tag => {
                inside = false;
            }
            Ok(Event::Eof) | Err(_) => break,
            _ => {}
        }
        buf.clear();
    }
    None
}

/// CloudFront URL-safe base64 encoding (`+` -> `-`, `=` -> `_`, `/` -> `~`).
pub fn cf_base64(bytes: &[u8]) -> String {
    BASE64_STD
        .encode(bytes)
        .replace('+', "-")
        .replace('=', "_")
        .replace('/', "~")
}

#[cfg(test)]
mod tests {
    use super::*;
    use chrono::TimeZone;

    #[test]
    fn sanitize_rel_key_rejects_traversal_and_null() {
        assert!(S3MediaService::sanitize_rel_key("../secret.mp4").is_err());
        assert!(S3MediaService::sanitize_rel_key("movies\\../secret.mp4").is_err());
        assert!(S3MediaService::sanitize_rel_key("foo\0bar.mp4").is_err());
        assert!(S3MediaService::sanitize_rel_key("/").is_err());
        assert_eq!(
            S3MediaService::sanitize_rel_key("/movies\\Action/clip.mp4").unwrap(),
            "movies/Action/clip.mp4"
        );
    }

    #[test]
    fn cf_base64_replaces_cloudfront_reserved_chars() {
        // [0xfb, 0xff] encodes to "+/8=" in standard base64 -> "-~8_" in CloudFront URL-safe base64.
        assert_eq!(cf_base64(&[0xfb, 0xff]), "-~8_");
    }

    #[test]
    fn presign_get_with_creds_builds_valid_sigv4_query() {
        let cfg = S3Config {
            bucket: "my-media-bucket".to_string(),
            region: "ap-south-1".to_string(),
            prefix: "library/".to_string(),
            endpoint: None,
            cloudfront_domain: None,
            cloudfront_key_pair_id: None,
            cloudfront_private_key_pem: None,
        };
        let svc = S3MediaService::from_config(cfg);
        let creds = AwsCredentials {
            access_key_id: "AKIAIOSFODNN7EXAMPLE".to_string(),
            secret_access_key: "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY".to_string(),
            session_token: None,
            expires_at: None,
        };
        let ts = Utc.with_ymd_and_hms(2026, 12, 6, 10, 0, 0).unwrap();
        let url = svc.presign_get_with_creds("library/My Movie (2024).mp4", 3600, &creds, ts);
        assert!(url.starts_with(
            "https://my-media-bucket.s3.ap-south-1.amazonaws.com/library/My%20Movie%20%282024%29.mp4?"
        ));
        assert!(url.contains("X-Amz-Algorithm=AWS4-HMAC-SHA256"));
        assert!(url.contains(
            "X-Amz-Credential=AKIAIOSFODNN7EXAMPLE%2F20261206%2Fap-south-1%2Fs3%2Faws4_request"
        ));
        assert!(url.contains("X-Amz-Expires=3600"));
        assert!(url.contains("X-Amz-Signature="));
    }

    #[test]
    fn parse_list_objects_v2_xml_extracts_items_and_pagination() {
        let xml = r#"
        <ListBucketResult xmlns="http://s3.amazonaws.com/doc/2006-03-01/">
          <IsTruncated>true</IsTruncated>
          <NextContinuationToken>tok-123</NextContinuationToken>
          <Contents>
            <Key>library/Action/Hero.mp4</Key>
            <LastModified>2026-12-06T10:15:30.000Z</LastModified>
            <ETag>"abc123"</ETag>
            <Size>1048576</Size>
          </Contents>
        </ListBucketResult>"#;
        let page = parse_list_objects_v2_xml(xml).unwrap();
        assert!(page.is_truncated);
        assert_eq!(page.next_continuation_token.as_deref(), Some("tok-123"));
        assert_eq!(page.contents.len(), 1);
        assert_eq!(page.contents[0].key, "library/Action/Hero.mp4");
        assert_eq!(page.contents[0].size, 1048576);
        assert_eq!(page.contents[0].etag, "abc123");
        assert!(page.contents[0].mtime_ns > 0);
    }

    #[test]
    fn presign_upload_part_with_creds_builds_put_sigv4_query() {
        let cfg = S3Config {
            bucket: "my-media-bucket".to_string(),
            region: "ap-southeast-2".to_string(),
            prefix: String::new(),
            endpoint: None,
            cloudfront_domain: None,
            cloudfront_key_pair_id: None,
            cloudfront_private_key_pem: None,
        };
        let svc = S3MediaService::from_config(cfg);
        let creds = AwsCredentials {
            access_key_id: "AKIAIOSFODNN7EXAMPLE".to_string(),
            secret_access_key: "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY".to_string(),
            session_token: None,
            expires_at: None,
        };
        let ts = Utc.with_ymd_and_hms(2026, 12, 14, 12, 0, 0).unwrap();
        let url = svc.presign_upload_part_with_creds("Movie.mkv", "up-123", 3, 3600, &creds, ts);
        assert!(
            url.starts_with("https://my-media-bucket.s3.ap-southeast-2.amazonaws.com/Movie.mkv?")
        );
        assert!(url.contains("partNumber=3"));
        assert!(url.contains("uploadId=up-123"));
        assert!(url.contains("X-Amz-Signature="));
    }

    #[test]
    fn complete_multipart_xml_sorts_parts_and_quotes_etags() {
        let xml =
            build_complete_multipart_xml(&[(2, "\"def\"".to_string()), (1, "abc".to_string())]);
        assert_eq!(
            xml,
            "<CompleteMultipartUpload><Part><PartNumber>1</PartNumber><ETag>\"abc\"</ETag></Part><Part><PartNumber>2</PartNumber><ETag>\"def\"</ETag></Part></CompleteMultipartUpload>"
        );
    }
}
