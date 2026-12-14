//! Lightweight AWS EC2 burst-worker wake trigger using SigV4 + IMDSv2.

use crate::config::burst_worker_instance_id;
use crate::services::catalog::s3_media::{sha256_hex, sign_v4_for_service, S3MediaService};
use chrono::Utc;
use std::sync::{Mutex, OnceLock};
use std::time::{Duration, Instant};
use tracing::{info, warn};

static LAST_WAKE: OnceLock<Mutex<Option<Instant>>> = OnceLock::new();
const WAKE_COOLDOWN: Duration = Duration::from_secs(45);

/// Idempotently wakes the stopped burst transcode worker EC2 instance when
/// `MEDIA_SERVER_BURST_WORKER_INSTANCE_ID` is configured. Never blocks callers.
pub fn wake_if_configured() {
    let Some(instance_id) = burst_worker_instance_id() else {
        return;
    };

    let gate = LAST_WAKE.get_or_init(|| Mutex::new(None));
    if let Ok(mut guard) = gate.lock() {
        if let Some(prev) = *guard {
            if prev.elapsed() < WAKE_COOLDOWN {
                return;
            }
        }
        *guard = Some(Instant::now());
    }

    tokio::spawn(async move {
        if let Err(err) = start_ec2_instance(&instance_id).await {
            warn!("Failed to wake burst worker {}: {}", instance_id, err);
        }
    });
}

async fn start_ec2_instance(instance_id: &str) -> Result<(), String> {
    let Some(s3) = S3MediaService::global().await else {
        return Err("S3MediaService / AWS credentials provider unavailable".into());
    };
    let creds = s3
        .resolve_credentials()
        .await
        .map_err(|e| format!("Failed resolving AWS credentials: {}", e))?;

    let region = std::env::var("AWS_REGION")
        .or_else(|_| std::env::var("MEDIA_SERVER_S3_REGION"))
        .unwrap_or_else(|_| s3.config().region.clone());

    let host = format!("ec2.{}.amazonaws.com", region);
    let url = format!("https://{}/", host);
    let body = format!(
        "Action=StartInstances&InstanceId.1={}&Version=2016-11-15",
        urlencoding::encode(instance_id)
    );

    let now = Utc::now();
    let amz_date = now.format("%Y%m%dT%H%M%SZ").to_string();
    let date_stamp = now.format("%Y%m%d").to_string();
    let payload_hash = sha256_hex(body.as_bytes());
    let content_type = "application/x-www-form-urlencoded; charset=utf-8";

    let mut header_pairs: Vec<(&str, &str)> = vec![
        ("content-type", content_type),
        ("host", host.as_str()),
        ("x-amz-content-sha256", payload_hash.as_str()),
        ("x-amz-date", amz_date.as_str()),
    ];
    if let Some(tok) = creds.session_token.as_deref() {
        header_pairs.push(("x-amz-security-token", tok));
    }
    header_pairs.sort_by_key(|(k, _)| *k);

    let mut canonical_headers = String::new();
    let mut signed_header_names = Vec::with_capacity(header_pairs.len());
    for (k, v) in &header_pairs {
        canonical_headers.push_str(k);
        canonical_headers.push(':');
        canonical_headers.push_str(v.trim());
        canonical_headers.push('\n');
        signed_header_names.push(*k);
    }
    let signed_headers = signed_header_names.join(";");
    let canonical_request = format!(
        "POST\n/\n\n{}\n{}\n{}",
        canonical_headers, signed_headers, payload_hash
    );

    let scope = format!("{}/{}/ec2/aws4_request", date_stamp, region);
    let string_to_sign = format!(
        "AWS4-HMAC-SHA256\n{}\n{}\n{}",
        amz_date,
        scope,
        sha256_hex(canonical_request.as_bytes())
    );
    let sig = sign_v4_for_service(
        &creds.secret_access_key,
        &date_stamp,
        &region,
        "ec2",
        &string_to_sign,
    );
    let auth_header = format!(
        "AWS4-HMAC-SHA256 Credential={}/{}, SignedHeaders={}, Signature={}",
        creds.access_key_id, scope, signed_headers, sig
    );

    let client = reqwest::Client::builder()
        .timeout(Duration::from_secs(10))
        .build()
        .map_err(|e| e.to_string())?;

    let mut req = client
        .post(&url)
        .header("content-type", content_type)
        .header("host", &host)
        .header("x-amz-date", &amz_date)
        .header("x-amz-content-sha256", &payload_hash)
        .header("authorization", auth_header);
    if let Some(tok) = creds.session_token.as_deref() {
        req = req.header("x-amz-security-token", tok);
    }

    let resp = req.body(body).send().await.map_err(|e| e.to_string())?;
    let status = resp.status();
    let text = resp.text().await.unwrap_or_default();
    if !status.is_success() {
        return Err(format!("EC2 StartInstances returned {}: {}", status, text));
    }

    info!("Woke burst transcode worker EC2 instance {}", instance_id);
    Ok(())
}
