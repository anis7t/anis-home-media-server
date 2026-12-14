use std::env;
use std::path::PathBuf;
use std::sync::OnceLock;

/// Normalise a configured public origin: trim whitespace and any trailing
/// slash, and treat an empty value as unset.
fn normalise_public_base_url(raw: &str) -> Option<String> {
    let trimmed = raw.trim().trim_end_matches('/').to_string();
    if trimmed.is_empty() {
        None
    } else {
        Some(trimmed)
    }
}

/// The externally visible origin of this server, e.g. `https://media.anisparvez.in`.
///
/// Set `MEDIA_SERVER_PUBLIC_BASE_URL` to pin it. **This matters for security,
/// not just for cosmetics.** The QR sign-in flow builds the URL the phone is
/// told to open, and the Google OAuth callback builds the redirect URI - and
/// both used to derive those from the request's `Host` header, which any
/// client controls. A request with a forged `Host` could therefore point the
/// phone at an attacker-controlled host, or redirect an OAuth authorization
/// code to one.
///
/// When the variable is unset the request headers are still used, so the
/// server keeps working without configuration - but the value is then
/// attacker-influenced, and the deployment should pin it.
pub fn public_base_url() -> Option<String> {
    static CACHE: OnceLock<Option<String>> = OnceLock::new();
    CACHE
        .get_or_init(|| {
            std::env::var("MEDIA_SERVER_PUBLIC_BASE_URL")
                .ok()
                .and_then(|v| normalise_public_base_url(&v))
        })
        .clone()
}

pub fn admin_emails() -> Vec<String> {
    let raw = std::env::var("MEDIA_SERVER_ADMIN_EMAILS").unwrap_or_default();
    let mut out: Vec<String> = raw
        .split(',')
        .map(|s| s.trim().to_lowercase())
        .filter(|s| !s.is_empty())
        .collect();
    out.sort();
    out.dedup();
    out
}

/// Whether `media-server-api` should spawn the in-process `TranscodeWorker`.
/// Defaults to `true` for single-node installs; set to `false` when offloading
/// transcoding to the dedicated `media-server-transcode-worker` microservice.
pub fn run_transcode_worker_enabled() -> bool {
    parse_bool_flag(
        std::env::var("MEDIA_SERVER_RUN_TRANSCODE_WORKER")
            .ok()
            .as_deref(),
        true,
    )
}

/// Optional idle timeout (seconds) after which `media-server-transcode-worker`
/// exits cleanly when `transcode_jobs` has no queued or running work.
pub fn worker_idle_exit_secs() -> u64 {
    std::env::var("MEDIA_SERVER_IDLE_EXIT_SECS")
        .ok()
        .and_then(|v| v.trim().parse::<u64>().ok())
        .unwrap_or(0)
}

/// Optional EC2 instance ID of the burst transcode worker to wake automatically
/// via `ec2:StartInstances` when a job is queued.
pub fn burst_worker_instance_id() -> Option<String> {
    std::env::var("MEDIA_SERVER_BURST_WORKER_INSTANCE_ID")
        .ok()
        .map(|v| v.trim().to_string())
        .filter(|v| !v.is_empty())
}

/// Number of concurrent FFmpeg chunk workers to run on CPU-only multi-core hosts.
pub fn cpu_chunk_workers() -> usize {
    std::env::var("MEDIA_SERVER_CPU_CHUNK_WORKERS")
        .ok()
        .and_then(|v| v.trim().parse::<usize>().ok())
        .map(|n| n.clamp(1, 16))
        .unwrap_or(1)
}

/// Optional explicit FFmpeg/x265 thread count per CPU chunk worker (`MEDIA_SERVER_CPU_FFMPEG_THREADS`).
pub fn cpu_ffmpeg_threads() -> Option<usize> {
    std::env::var("MEDIA_SERVER_CPU_FFMPEG_THREADS")
        .ok()
        .and_then(|v| v.trim().parse::<usize>().ok())
        .map(|n| n.clamp(1, 64))
}

/// Resolve the per-worker CPU FFmpeg thread budget from an explicit override or
/// by evenly dividing `host_vcpus` across `chunk_workers` when multi-worker CPU
/// chunking is active.
pub fn resolve_cpu_ffmpeg_threads_with(
    explicit: Option<usize>,
    host_vcpus: usize,
    chunk_workers: usize,
) -> Option<usize> {
    if let Some(n) = explicit {
        return Some(n.clamp(1, 64));
    }
    if chunk_workers > 1 && host_vcpus > 0 {
        return Some((host_vcpus / chunk_workers).max(1));
    }
    None
}

/// Resolve the per-worker CPU FFmpeg thread budget for this host.
pub fn resolve_cpu_ffmpeg_threads() -> Option<usize> {
    let host_vcpus = std::thread::available_parallelism()
        .map(|n| n.get())
        .unwrap_or(0);
    resolve_cpu_ffmpeg_threads_with(cpu_ffmpeg_threads(), host_vcpus, cpu_chunk_workers())
}

/// Whether `GpuBackend::Cpu` should encode HLS video as 10-bit HEVC (`libx265`, `main10`, `yuv420p10le`).
pub fn cpu_hevc_10bit_enabled() -> bool {
    parse_bool_flag(
        std::env::var("MEDIA_SERVER_CPU_HEVC_10BIT").ok().as_deref(),
        false,
    )
}

fn parse_bool_flag(raw: Option<&str>, default: bool) -> bool {
    let Some(val) = raw else {
        return default;
    };
    match val.trim().to_ascii_lowercase().as_str() {
        "" => default,
        "1" | "true" | "yes" | "on" => true,
        "0" | "false" | "no" | "off" => false,
        _ => default,
    }
}

#[cfg(test)]
mod tests {
    use super::{normalise_public_base_url, parse_bool_flag};

    #[test]
    fn test_public_base_url_normalisation() {
        assert_eq!(
            normalise_public_base_url("https://media.anisparvez.in"),
            Some("https://media.anisparvez.in".to_string())
        );
        // A trailing slash would produce a double slash in every built URL.
        assert_eq!(
            normalise_public_base_url("https://media.anisparvez.in/"),
            Some("https://media.anisparvez.in".to_string())
        );
        assert_eq!(
            normalise_public_base_url("  https://media.anisparvez.in  "),
            Some("https://media.anisparvez.in".to_string())
        );
        // An empty or whitespace-only value is "unset", not an empty origin.
        assert_eq!(normalise_public_base_url(""), None);
        assert_eq!(normalise_public_base_url("   "), None);
        assert_eq!(normalise_public_base_url("/"), None);
    }

    #[test]
    fn test_bool_flag_parsing() {
        assert!(parse_bool_flag(None, true));
        assert!(!parse_bool_flag(None, false));
        assert!(!parse_bool_flag(Some("false"), true));
        assert!(!parse_bool_flag(Some("0"), true));
        assert!(parse_bool_flag(Some("1"), false));
        assert!(parse_bool_flag(Some("true"), false));
    }
}

#[derive(Debug, Clone)]
pub struct S3Config {
    pub bucket: String,
    pub region: String,
    pub prefix: String,
    pub endpoint: Option<String>,
    pub cloudfront_domain: Option<String>,
    pub cloudfront_key_pair_id: Option<String>,
    pub cloudfront_private_key_pem: Option<String>,
}

impl S3Config {
    /// Load S3 configuration from environment variables when `MEDIA_SERVER_S3_BUCKET` is set.
    pub fn from_env() -> Option<Self> {
        let bucket = env::var("MEDIA_SERVER_S3_BUCKET")
            .ok()
            .map(|v| v.trim().to_string())
            .filter(|v| !v.is_empty())?;
        let region = env::var("MEDIA_SERVER_S3_REGION")
            .ok()
            .map(|v| v.trim().to_string())
            .filter(|v| !v.is_empty())
            .unwrap_or_else(|| "ap-south-1".to_string());
        let raw_prefix = env::var("MEDIA_SERVER_S3_PREFIX").unwrap_or_default();
        let trimmed = raw_prefix.trim().trim_matches('/');
        let prefix = if trimmed.is_empty() {
            String::new()
        } else {
            format!("{}/", trimmed)
        };
        let endpoint = env::var("MEDIA_SERVER_S3_ENDPOINT")
            .ok()
            .map(|v| v.trim().trim_end_matches('/').to_string())
            .filter(|v| !v.is_empty());
        let cloudfront_domain = env::var("MEDIA_SERVER_CLOUDFRONT_DOMAIN")
            .ok()
            .map(|v| {
                v.trim()
                    .trim_start_matches("https://")
                    .trim_start_matches("http://")
                    .trim_end_matches('/')
                    .to_string()
            })
            .filter(|v| !v.is_empty());
        let cloudfront_key_pair_id = env::var("MEDIA_SERVER_CLOUDFRONT_KEY_PAIR_ID")
            .ok()
            .map(|v| v.trim().to_string())
            .filter(|v| !v.is_empty());
        let cloudfront_private_key_pem = env::var("MEDIA_SERVER_CLOUDFRONT_PRIVATE_KEY_PEM")
            .ok()
            .map(|v| v.replace("\\n", "\n").trim().to_string())
            .filter(|v| !v.is_empty())
            .or_else(|| {
                env::var("MEDIA_SERVER_CLOUDFRONT_PRIVATE_KEY_PATH")
                    .ok()
                    .and_then(|p| std::fs::read_to_string(p.trim()).ok())
                    .map(|v| v.trim().to_string())
                    .filter(|v| !v.is_empty())
            });

        Some(Self {
            bucket,
            region,
            prefix,
            endpoint,
            cloudfront_domain,
            cloudfront_key_pair_id,
            cloudfront_private_key_pem,
        })
    }
}

#[derive(Debug, Clone)]
pub struct AppConfig {
    pub database_url: String,
    pub host: String,
    pub port: u16,
    pub media_root: PathBuf,
    pub media_roots: Vec<PathBuf>,
    pub cache_dir: PathBuf,
    pub static_dir: PathBuf,
    pub flask_origin: String,
    pub base_dir: PathBuf,
    pub tmdb_api_token: Option<String>,
    /// Staging directory for resumable uploads. Defaults to `<media_root>/.uploads`.
    pub upload_tmp: PathBuf,
    /// Final directory for completed media uploads. Defaults to `<media_root>`.
    pub upload_target_dir: PathBuf,
    /// The pinned public origin, when `MEDIA_SERVER_PUBLIC_BASE_URL` is set.
    pub public_base_url: Option<String>,
    /// Optional Amazon S3 + CloudFront media backend configuration.
    pub s3: Option<S3Config>,
}

impl AppConfig {
    pub fn from_env() -> Self {
        dotenvy::dotenv().ok();
        if let Ok(base) = env::var("MEDIA_SERVER_BASE_DIR") {
            let p = PathBuf::from(base).join(".env");
            if p.exists() {
                let _ = dotenvy::from_path(&p);
            }
        }

        // Keep the historical production-host fallback on Windows. Linux
        // containers receive configuration through their environment and
        // must not probe host-specific E:\ paths.
        #[cfg(windows)]
        {
            let default_env = PathBuf::from(r"E:\MediaServer\.env");
            if default_env.exists() {
                let _ = dotenvy::from_path(&default_env);
            }

            // Defensive manual fallback in case dotenvy encounters escape
            // syntax in the Windows host's environment file.
            if let Ok(content) = std::fs::read_to_string(&default_env) {
                for line in content.lines() {
                    let trimmed = line.trim();
                    if trimmed.starts_with('#') || !trimmed.contains('=') {
                        continue;
                    }
                    if let Some((k, v)) = trimmed.split_once('=') {
                        let k = k.trim();
                        let v = v.trim().trim_matches(|c| c == '\'' || c == '"');
                        if !k.is_empty() && env::var(k).is_err() {
                            env::set_var(k, v);
                        }
                    }
                }
            }
        }

        let base_dir = env::var("MEDIA_SERVER_BASE_DIR")
            .map(PathBuf::from)
            .unwrap_or_else(|_| {
                env::current_dir().unwrap_or_else(|_| {
                    if cfg!(windows) {
                        PathBuf::from(r"E:\MediaServer")
                    } else {
                        PathBuf::from("/app")
                    }
                })
            });

        let database_url = env::var("MEDIA_SERVER_DATABASE_URL").unwrap_or_else(|_| {
            "postgresql://postgres:postgres@127.0.0.1:5432/media_server".to_string()
        });

        // 0.0.0.0, not 127.0.0.1.
        //
        // A loopback bind makes this service invisible to the LAN, which
        // breaks two things that are both load-bearing: a cast receiver has
        // to fetch media from this host (it answers `SetAVTransportURI` with an
        // empty HTTP 500 when it cannot), and the Cloudflare tunnel cannot
        // reach it once this service takes ownership of :8000.
        //
        // This default was wrong and the symptom was invisible from the
        // development host, because every test goes through 127.0.0.1.
        let host = env::var("RUST_HOST")
            .or_else(|_| env::var("HOST"))
            .unwrap_or_else(|_| "0.0.0.0".to_string());

        let port = env::var("RUST_PORT")
            .or_else(|_| env::var("PORT"))
            .ok()
            .and_then(|p| p.parse::<u16>().ok())
            .unwrap_or(8000);

        let media_root = env::var("MEDIA_SERVER_MEDIA_ROOT")
            .map(PathBuf::from)
            .unwrap_or_else(|_| {
                if cfg!(windows) {
                    PathBuf::from(r"D:\Flicks")
                } else {
                    base_dir.join("media")
                }
            });

        let mut media_roots = Vec::new();
        if let Ok(roots_env) = env::var("MEDIA_SERVER_MEDIA_ROOTS") {
            for r in roots_env.split(',') {
                let trimmed = r.trim();
                if !trimmed.is_empty() {
                    media_roots.push(PathBuf::from(trimmed));
                }
            }
        }
        if media_roots.is_empty() {
            media_roots.push(media_root.clone());
            let archive_dir = media_root.join(".archive");
            if archive_dir.exists() {
                media_roots.push(archive_dir);
            }
        }

        let upload_tmp = env::var("MEDIA_SERVER_UPLOAD_TMP")
            .map(PathBuf::from)
            .unwrap_or_else(|_| media_root.join(".uploads"));
        let upload_target_dir = env::var("MEDIA_SERVER_UPLOAD_TARGET_DIR")
            .map(PathBuf::from)
            .unwrap_or_else(|_| media_root.clone());

        let cache_dir = env::var("MEDIA_SERVER_CACHE_DIR")
            .map(PathBuf::from)
            .unwrap_or_else(|_| {
                if cfg!(windows) {
                    PathBuf::from(r"E:\MediaServer\cache")
                } else {
                    base_dir.join("cache")
                }
            });

        let static_dir = env::var("MEDIA_SERVER_STATIC_DIR")
            .map(PathBuf::from)
            .unwrap_or_else(|_| {
                let rel_dist = PathBuf::from("web/dist");
                if rel_dist.exists() {
                    rel_dist
                } else if cfg!(windows) {
                    PathBuf::from(r"E:\MediaServer\web\dist")
                } else {
                    base_dir.join("web").join("dist")
                }
            });

        let flask_origin = env::var("FLASK_ORIGIN")
            .or_else(|_| env::var("MEDIA_SERVER_FLASK_ORIGIN"))
            .unwrap_or_else(|_| "http://127.0.0.1:8000".to_string());

        let tmdb_api_token = env::var("TMDB_API_TOKEN")
            .ok()
            .map(|t| t.trim().trim_matches(|c| c == '"' || c == '\'').to_string())
            .filter(|t| !t.is_empty());

        Self {
            database_url,
            host,
            port,
            media_root,
            media_roots,
            cache_dir,
            static_dir,
            flask_origin,
            base_dir,
            tmdb_api_token,
            upload_tmp,
            upload_target_dir,
            public_base_url: public_base_url(),
            s3: S3Config::from_env(),
        }
    }
}
