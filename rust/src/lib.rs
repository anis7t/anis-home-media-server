pub mod config;
pub mod db;
pub mod error;
pub mod models;
pub mod routes;
pub mod services;
pub use crate::services::catalog::scanner;
pub mod test_support;

use axum::{routing::get, Router};
use sqlx::PgPool;
use std::path::PathBuf;
use std::sync::Arc;
use tower_http::trace::TraceLayer;

use crate::services::system_service::SystemService;

/// Paths a cast receiver fetches itself, and therefore the only paths that
/// may be readable from another origin.
const RECEIVER_CORS_PATHS: [&str; 2] = ["/media/", "/hls/"];

/// Receiver CORS, scoped exactly as Flask scopes it.
///
/// A cast receiver is a web runtime (CAF), not a dumb player: it fetches the
/// HLS manifest and every segment **cross-origin**. Without these headers the
/// TV downloads the playlist, requests *no segment*, and the session ends at
/// `stopped` with no error this server can see - the whole of "MP4 casts,
/// MKV does not". A loader that sends `Range` also preflights, because
/// `Range` is not a safelisted header, so OPTIONS is answered here too.
///
/// The scope is the security half. Flask applies these in an `after_request`
/// over `/media/` and `/hls/` and deliberately leaves `/api/*` unreadable
/// from another origin. A blanket `CorsLayer` over the whole app does the
/// opposite and is a live regression, not a style question:
///
/// * any page the user visits can read the library, the device fleet and
///   host telemetry, and
/// * the preflight stops failing, so browsers stop blocking cross-origin
///   writes to `/api/*`. The missing ACAO *was* the defence in depth for
///   `/api/scan`, `/api/storage/*` and `/api/admin*`.
///
/// Measured on both engines before this change: Flask sent no
/// `Access-Control-Allow-Origin` on `/api/movies`; Rust sent `*`.
async fn receiver_cors(
    req: axum::extract::Request,
    next: axum::middleware::Next,
) -> axum::response::Response {
    let path = req.uri().path();
    if !RECEIVER_CORS_PATHS.iter().any(|p| path.starts_with(p)) {
        return next.run(req).await;
    }

    // Answered here rather than in each handler so the preflight cannot drift
    // from the response headers.
    let mut res = if req.method() == axum::http::Method::OPTIONS {
        axum::response::Response::builder()
            .status(axum::http::StatusCode::OK)
            .body(axum::body::Body::empty())
            .expect("static response is valid")
    } else {
        next.run(req).await
    };

    let h = res.headers_mut();
    h.insert(
        axum::http::header::ACCESS_CONTROL_ALLOW_ORIGIN,
        axum::http::HeaderValue::from_static("*"),
    );
    h.insert(
        axum::http::header::ACCESS_CONTROL_ALLOW_METHODS,
        axum::http::HeaderValue::from_static("GET, HEAD, OPTIONS"),
    );
    h.insert(
        axum::http::header::ACCESS_CONTROL_ALLOW_HEADERS,
        axum::http::HeaderValue::from_static("Range, Origin, Accept, Content-Type"),
    );
    h.insert(
        axum::http::header::ACCESS_CONTROL_EXPOSE_HEADERS,
        axum::http::HeaderValue::from_static("Content-Length, Content-Range, Accept-Ranges"),
    );
    h.insert(
        axum::http::header::HeaderName::from_static("cross-origin-resource-policy"),
        axum::http::HeaderValue::from_static("cross-origin"),
    );
    res
}

pub fn create_app(
    pool: PgPool,
    system_service: SystemService,
    media_roots: Vec<PathBuf>,
    cache_dir: PathBuf,
) -> Router {
    create_app_full(pool, system_service, media_roots, cache_dir, None, None)
}

pub fn create_app_with_static(
    pool: PgPool,
    system_service: SystemService,
    media_roots: Vec<PathBuf>,
    cache_dir: PathBuf,
    static_dir: Option<PathBuf>,
) -> Router {
    create_app_full(
        pool,
        system_service,
        media_roots,
        cache_dir,
        static_dir,
        None,
    )
}

pub fn create_app_full(
    pool: PgPool,
    system_service: SystemService,
    media_roots: Vec<PathBuf>,
    cache_dir: PathBuf,
    static_dir: Option<PathBuf>,
    _flask_origin: Option<String>,
) -> Router {
    create_app_with_readiness(
        pool,
        system_service,
        media_roots,
        cache_dir,
        static_dir,
        _flask_origin,
        Arc::new(std::sync::atomic::AtomicBool::new(false)),
    )
}

pub fn create_app_with_readiness(
    pool: PgPool,
    system_service: SystemService,
    media_roots: Vec<PathBuf>,
    cache_dir: PathBuf,
    static_dir: Option<PathBuf>,
    _flask_origin: Option<String>,
    shutting_down: Arc<std::sync::atomic::AtomicBool>,
) -> Router {
    let system_routes = Router::new()
        .route(
            "/api/system-status",
            get(routes::system::system_status_handler),
        )
        .with_state(system_service.clone());

    let movie_routes = Router::new()
        .route("/api/movies", get(routes::movies::list_movies_handler))
        .route(
            "/api/movie/{*filename}",
            get(routes::movies::get_movie_details_handler),
        )
        .with_state(pool.clone());

    let progress_routes = Router::new()
        .route(
            "/api/progress",
            get(routes::progress::get_progress_handler)
                .post(routes::progress::post_progress_handler),
        )
        .with_state(pool.clone());

    let roots_arc = Arc::new(media_roots);
    let media_routes = Router::new()
        .route(
            "/media/{*filename}",
            get(routes::media::media_handler)
                .head(routes::media::media_handler)
                .options(routes::media::media_handler),
        )
        .with_state(roots_arc.clone());

    let cache_dir_arc = Arc::new(cache_dir);

    let subtitle_state = routes::subtitles::SubtitleState {
        roots: roots_arc.clone(),
        cache_dir: cache_dir_arc.clone(),
        pool: pool.clone(),
    };

    let subtitle_routes = Router::new()
        .route(
            "/subtitles/{*path}",
            get(routes::subtitles::subtitle_stream_handler)
                .head(routes::subtitles::subtitle_stream_handler)
                .options(routes::subtitles::subtitle_stream_handler),
        )
        .route(
            "/api/subtitles/{*filename}",
            get(routes::subtitles::list_subtitles_handler),
        )
        .route(
            "/api/upload-subtitle/{*filename}",
            axum::routing::post(routes::subtitles::upload_subtitle_handler)
                .layer(axum::extract::DefaultBodyLimit::max(16 * 1024 * 1024)),
        )
        .with_state(subtitle_state);

    let preview_state = Arc::new(routes::preview::PreviewState {
        pool: pool.clone(),
        media_roots: roots_arc.clone(),
        cache_dir: (*cache_dir_arc).clone(),
    });

    let preview_routes = Router::new()
        .route(
            "/api/seek-preview-meta/{*filename}",
            get(routes::preview::get_preview_meta_handler),
        )
        .route(
            "/seek-preview/{*path}",
            get(routes::preview::get_preview_thumb_handler)
                .head(routes::preview::get_preview_thumb_handler)
                .options(routes::preview::get_preview_thumb_handler),
        )
        .route(
            "/preview-vtt/{*filename}",
            get(routes::preview::get_preview_vtt_handler)
                .head(routes::preview::get_preview_vtt_handler)
                .options(routes::preview::get_preview_vtt_handler),
        )
        .with_state(preview_state);

    let hls_state = routes::hls::HlsState {
        roots: roots_arc.clone(),
        cache_dir: cache_dir_arc.clone(),
    };

    let hls_routes = Router::new()
        .route(
            "/hls/{*path}",
            get(routes::hls::hls_handler)
                .head(routes::hls::hls_handler)
                .options(routes::hls::hls_handler),
        )
        .with_state(hls_state);

    let transcode_state = routes::transcode::TranscodeState {
        roots: roots_arc.clone(),
        cache_dir: cache_dir_arc.clone(),
        pool: Some(pool.clone()),
    };

    let transcode_routes = Router::new()
        .route(
            "/transcode/{*filename}",
            get(routes::transcode::transcode_handler)
                .head(routes::transcode::transcode_handler)
                .options(routes::transcode::transcode_handler),
        )
        .route(
            "/api/transcode-status/{*filename}",
            get(routes::transcode::transcode_status_handler),
        )
        .route(
            "/api/transcode/start/{*path}",
            axum::routing::post(routes::transcode::transcode_start_handler),
        )
        .route(
            "/api/transcode/sweep",
            axum::routing::post(routes::transcode::transcode_sweep_handler),
        )
        .with_state(transcode_state);

    // Phase 6A: durable transcode job queue. Admission, listing and cancel
    // are exposed now; nothing spawns FFmpeg yet (that is 6C).
    //
    // ONE wildcard route, dispatched internally by suffix. Axum's radix
    // router forbids `/jobs/{*filename}` and `/jobs/{*filename}/cancel`
    // together (AGENTS.md s9): the wildcard swallows the whole tail, so the
    // two patterns conflict and the router panics at startup - which is what
    // broke every other suite until it was found.
    let job_routes = Router::new()
        .route(
            "/api/transcodes",
            get(routes::jobs::active_transcodes_handler),
        )
        .route("/api/transcode/jobs", get(routes::jobs::list_jobs_handler))
        .route(
            "/api/transcode/dashboard",
            get(routes::jobs::transcode_dashboard_handler),
        )
        .route(
            "/api/transcode/jobs/{*path}",
            axum::routing::post(routes::jobs::jobs_dispatch_handler),
        )
        .with_state(routes::jobs::JobState {
            pool: Arc::new(pool.clone()),
            roots: roots_arc.clone(),
            cache_dir: cache_dir_arc.clone(),
        });

    // Phase C1a: locally stored poster art, native. Registered BEFORE the proxy
    // router so it cannot be shadowed; the `/poster/{*path}` proxy entry is
    // removed below now that this owns the prefix.
    let asset_state = routes::assets::AssetState {
        roots: roots_arc.clone(),
        cache_dir: cache_dir_arc.clone(),
        pool: Some(pool.clone()),
    };

    let asset_routes = Router::new()
        .route(
            "/poster/{*filename}",
            get(routes::assets::poster_handler)
                .head(routes::assets::poster_handler)
                .options(routes::assets::poster_handler),
        )
        .route(
            "/tmdb-poster/{id}",
            get(routes::assets::tmdb_poster_handler)
                .head(routes::assets::tmdb_poster_handler)
                .options(routes::assets::tmdb_poster_handler),
        )
        .route(
            "/tmdb-backdrop/{id}",
            get(routes::assets::tmdb_backdrop_handler)
                .head(routes::assets::tmdb_backdrop_handler)
                .options(routes::assets::tmdb_backdrop_handler),
        )
        .with_state(asset_state);

    // Phase C2: technical media details, native.
    let media_info_routes = Router::new()
        .route(
            "/api/media-info/{*filename}",
            get(routes::media_info::media_info_handler)
                .head(routes::media_info::media_info_handler)
                .options(routes::media_info::media_info_handler),
        )
        .with_state(routes::media_info::MediaInfoState {
            roots: roots_arc.clone(),
            cache_dir: cache_dir_arc.clone(),
            pool: Some(pool.clone()),
        });

    // Phase C4a: DLNA casting, native. Google Cast devices are not discovered
    // yet (Phase C4b), so a scan here returns renderers only.
    // The port other devices reach this server on. Defaults to 8000, which is
    // where this service lands once it takes ownership of :8000 from Flask.
    let config_port: u16 = std::env::var("RUST_PORT")
        .ok()
        .and_then(|p| p.parse().ok())
        .unwrap_or(8000);

    let cast_state = routes::cast::CastState {
        registry: services::cast_registry::CastRegistry::new(
            roots_arc.clone(),
            cache_dir_arc.clone(),
            config_port,
        ),
        pool: pool.clone(),
        roots: roots_arc.clone(),
        cache_dir: cache_dir_arc.clone(),
    };

    let cast_routes = Router::new()
        .route("/api/cast/devices", get(routes::cast::devices))
        .route("/api/cast/play", axum::routing::post(routes::cast::play))
        .route(
            "/api/cast/control",
            axum::routing::post(routes::cast::control),
        )
        .route("/api/cast/status", get(routes::cast::status))
        .route(
            "/api/cast/stream-urls/{*filename}",
            get(routes::cast::stream_urls),
        )
        .with_state(cast_state);

    // Phase C3a & C3b: device registration, keepalive, and fleet management, 100% native.
    let device_routes = Router::new()
        .route(
            "/api/devices",
            get(routes::devices::list_devices_handler)
                .options(routes::devices::list_devices_handler),
        )
        .route(
            "/api/devices/rename",
            axum::routing::post(routes::devices::rename_device_handler)
                .options(routes::devices::rename_device_handler),
        )
        .route(
            "/api/devices/delete",
            axum::routing::post(routes::devices::delete_device_handler)
                .options(routes::devices::delete_device_handler),
        )
        .route(
            "/api/devices/heartbeat",
            axum::routing::post(routes::devices::heartbeat_handler)
                .get(routes::devices::heartbeat_handler)
                .options(routes::devices::heartbeat_handler),
        )
        .route(
            "/api/devices/client-hints",
            axum::routing::post(routes::devices::client_hints_handler)
                .options(routes::devices::client_hints_handler),
        )
        .with_state(routes::devices::DeviceState {
            pool: Arc::new(pool.clone()),
            media_roots: roots_arc.clone(),
            cache_dir: cache_dir_arc.clone(),
        });

    // Phase 10: native scan trigger and status.
    let base_dir = std::env::var("MEDIA_SERVER_BASE_DIR")
        .map(PathBuf::from)
        .unwrap_or_else(|_| {
            std::env::current_dir().unwrap_or_else(|_| {
                if cfg!(windows) {
                    PathBuf::from(r"E:\MediaServer")
                } else {
                    PathBuf::from("/app")
                }
            })
        });
    let base_dir_arc = Arc::new(base_dir);

    let tmdb_token = std::env::var("TMDB_API_TOKEN")
        .ok()
        .map(|t| t.trim().trim_matches(|c| c == '"' || c == '\'').to_string())
        .filter(|t| !t.is_empty());

    let scan_state = routes::scan::ScanState {
        pool: Arc::new(pool.clone()),
        media_roots: roots_arc.clone(),
        cache_dir: cache_dir_arc.clone(),
        tmdb_token: tmdb_token.clone(),
    };

    let scan_routes = Router::new()
        .route(
            "/api/scan",
            get(routes::scan::get_scan_handler).post(routes::scan::post_scan_handler),
        )
        .with_state(scan_state);

    // Media upload: admin-gated, per-route body limits, chunk staging on disk.
    // The single-file compatibility route and the 8 MiB resumable chunk route
    // carry their own `DefaultBodyLimit`; every other route keeps Axum's 2 MB
    // default so an upload feature does not turn the JSON surface into an
    // unbounded body sink.
    let media_root = roots_arc.first().cloned().unwrap_or_else(|| {
        if cfg!(windows) {
            PathBuf::from(r"D:\Flicks")
        } else {
            PathBuf::from("/media")
        }
    });
    let upload_tmp = std::env::var("MEDIA_SERVER_UPLOAD_TMP")
        .map(PathBuf::from)
        .unwrap_or_else(|_| media_root.join(".uploads"));
    let upload_target_dir = std::env::var("MEDIA_SERVER_UPLOAD_TARGET_DIR")
        .map(PathBuf::from)
        .unwrap_or_else(|_| media_root.clone());

    let scan_pool = Arc::new(pool.clone());
    let scan_roots = roots_arc.clone();
    let scan_cache = cache_dir_arc.clone();
    let scan_tmdb = tmdb_token.clone();
    let upload_scan_trigger: Arc<dyn Fn() -> bool + Send + Sync> = Arc::new(move || {
        crate::services::scan_service::ScanService::trigger_scan(
            scan_pool.clone(),
            scan_roots.clone(),
            scan_cache.clone(),
            scan_tmdb.clone(),
        )
    });

    let upload_routes = routes::upload::build_upload_routes(routes::upload::UploadState {
        pool: Arc::new(pool.clone()),
        media_root,
        upload_tmp,
        upload_target_dir,
        scan_trigger: upload_scan_trigger,
    });

    // Phase C5 Slice 3: storage audit, purge-orphans, settings, and archive, 100% native.
    let storage_state = routes::storage::StorageState {
        pool: Arc::new(pool.clone()),
        media_roots: roots_arc.clone(),
        cache_dir: cache_dir_arc.clone(),
        system_service: system_service.clone(),
    };

    let storage_routes = Router::new()
        .route(
            "/api/storage/audit",
            get(routes::storage::storage_audit_handler),
        )
        .route(
            "/api/storage/purge-orphans",
            axum::routing::post(routes::storage::storage_purge_orphans_handler),
        )
        .route(
            "/api/storage/settings",
            get(routes::storage::storage_get_settings_handler)
                .post(routes::storage::storage_post_settings_handler),
        )
        .route(
            "/api/storage/archive/{*filename}",
            axum::routing::post(routes::storage::storage_archive_media_handler),
        )
        .route(
            "/api/media/{*filename}",
            axum::routing::delete(routes::storage::storage_delete_media_handler),
        )
        .route(
            "/api/media/delete/{*filename}",
            axum::routing::post(routes::storage::storage_delete_media_handler),
        )
        .with_state(storage_state);

    // Phase C5 Slice 4: Admin status, PIN verification and rotation, 100% native.
    let admin_state = routes::admin::AdminState {
        pool: Arc::new(pool.clone()),
    };

    let admin_routes = Router::new()
        .route(
            "/api/admin/status",
            get(routes::admin::admin_status_handler),
        )
        .route("/api/admin/users", get(routes::admin::admin_users_handler))
        .route(
            "/api/admin/devices/assign",
            axum::routing::post(routes::admin::admin_assign_device_handler),
        )
        .route(
            "/api/admin/devices/history/delete",
            axum::routing::post(routes::admin::admin_delete_device_history_handler),
        )
        .route(
            "/api/admin/verify",
            axum::routing::post(routes::admin::admin_verify_handler),
        )
        .route(
            "/api/admin/verify-pin",
            axum::routing::post(routes::admin::admin_otp_verify_handler),
        )
        .route(
            "/api/admin/otp/generate",
            axum::routing::post(routes::admin::admin_otp_generate_handler),
        )
        .route(
            "/api/admin/otp/verify",
            axum::routing::post(routes::admin::admin_otp_verify_handler),
        )
        .route(
            "/api/admin/otp/revoke",
            axum::routing::post(routes::admin::admin_otp_revoke_handler),
        )
        .route(
            "/api/admin/pin",
            axum::routing::post(routes::admin::admin_pin_handler),
        )
        .route(
            "/api/admin/audit-logs",
            get(routes::admin::admin_audit_logs_handler),
        )
        .with_state(admin_state);

    // Phase C5 Slice 4: Authentication, Google OAuth, Tokens, Allowlist, 100% native.
    let auth_state = routes::auth::AuthState {
        pool: Arc::new(pool.clone()),
    };

    let auth_routes = Router::new()
        .route("/api/auth/me", get(routes::auth::auth_me_handler))
        .route(
            "/api/auth/allowlist",
            get(routes::auth::get_allowlist_handler).post(routes::auth::post_allowlist_handler),
        )
        .route("/auth/google", get(routes::auth::google_start_handler))
        .route(
            "/auth/google/callback",
            get(routes::auth::google_callback_handler),
        )
        .route(
            "/auth/callback/mobile",
            get(routes::auth::mobile_oauth_callback_handler),
        )
        .route(
            "/auth/app-callback",
            get(routes::auth::mobile_app_link_fallback_handler),
        )
        .route(
            "/.well-known/assetlinks.json",
            get(routes::auth::assetlinks_handler),
        )
        .route(
            "/auth/logout",
            get(routes::auth::logout_handler).post(routes::auth::logout_handler),
        )
        .route(
            "/api/auth/login-pin",
            axum::routing::post(routes::auth::login_pin_handler),
        )
        .with_state(auth_state);

    // QR Device Sign-In (TV & browser remote login flow)
    let qr_auth_state = routes::qr_auth::QrAuthState::new(Arc::new(pool.clone()));

    let qr_auth_routes = Router::new()
        .route(
            "/api/auth/qr",
            axum::routing::post(routes::qr_auth::create_pair_session_handler),
        )
        .route(
            "/api/auth/qr/lookup",
            axum::routing::post(routes::qr_auth::qr_lookup_handler),
        )
        .route(
            "/api/auth/qr/{id}/wait",
            get(routes::qr_auth::qr_wait_handler),
        )
        .route(
            "/api/auth/qr/{id}/status",
            get(routes::qr_auth::qr_status_handler),
        )
        .route(
            "/api/auth/qr/{id}/confirm",
            axum::routing::post(routes::qr_auth::qr_confirm_handler),
        )
        .route(
            "/api/auth/qr/{id}/finalize",
            get(routes::qr_auth::qr_finalize_handler),
        )
        .with_state(qr_auth_state);

    let app_dist_state = routes::app_dist::AppDistState {
        base_dir: base_dir_arc.clone(),
    };

    let app_dist_routes = Router::new()
        .route("/api/app/update", get(routes::app_dist::app_update_handler))
        .route(
            "/api/app/download",
            get(routes::app_dist::app_download_handler)
                .head(routes::app_dist::app_download_handler),
        )
        .with_state(app_dist_state);

    let health_state = routes::health::HealthState {
        pool: pool.clone(),
        shutting_down,
    };

    let readiness_routes = Router::new()
        .route("/readyz", get(routes::health::readiness_handler))
        .route("/ready", get(routes::health::readiness_handler))
        .with_state(health_state);

    let app = Router::new()
        .route("/health", get(routes::health::health_handler))
        .route("/livez", get(routes::health::health_handler))
        .route("/api/health", get(routes::health::health_handler))
        .merge(readiness_routes)
        .merge(system_routes)
        .merge(movie_routes)
        .merge(progress_routes)
        .merge(media_routes)
        .merge(subtitle_routes)
        .merge(upload_routes)
        .merge(preview_routes)
        .merge(hls_routes)
        .merge(transcode_routes)
        .merge(job_routes)
        .merge(asset_routes)
        .merge(media_info_routes)
        .merge(device_routes)
        .merge(cast_routes)
        .merge(scan_routes)
        .merge(storage_routes)
        .merge(admin_routes)
        .merge(auth_routes)
        .merge(qr_auth_routes)
        .merge(app_dist_routes);

    let dist_path = static_dir.unwrap_or_else(|| {
        let rel_dist = PathBuf::from("web/dist");
        if rel_dist.exists() {
            rel_dist
        } else if cfg!(windows) {
            let abs_dist = PathBuf::from("E:\\MediaServer\\web\\dist");
            if abs_dist.exists() {
                abs_dist
            } else {
                rel_dist
            }
        } else {
            std::env::var("MEDIA_SERVER_BASE_DIR")
                .map(PathBuf::from)
                .unwrap_or_else(|_| std::env::current_dir().unwrap_or_default())
                .join("web")
                .join("dist")
        }
    });

    let app = if dist_path.join("index.html").exists() {
        let spa_service = routes::spa::SpaFallbackService::new(&dist_path);
        app.fallback(move |uri: axum::http::Uri, req: axum::extract::Request| {
            let spa = spa_service.clone();
            async move { spa.handle(uri, req).await }
        })
    } else {
        app.fallback(|uri: axum::http::Uri| async move {
            let path = uri.path().to_string();
            (
                axum::http::StatusCode::NOT_FOUND,
                axum::Json(serde_json::json!({
                    "error": "Not Found",
                    "path": path,
                })),
            )
        })
    };

    // Path-scoped, deliberately NOT a blanket CorsLayer - see `receiver_cors`.
    app.layer(axum::middleware::from_fn(receiver_cors))
        .layer(TraceLayer::new_for_http())
}
