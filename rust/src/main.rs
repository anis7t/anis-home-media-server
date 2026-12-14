use media_server_api::{
    config::AppConfig, create_app_with_readiness, db, services::system_service::SystemService,
};
use std::net::SocketAddr;
use tracing_subscriber::{layer::SubscriberExt, util::SubscriberInitExt};

#[tokio::main]
async fn main() -> Result<(), Box<dyn std::error::Error>> {
    // Initialize structured logging
    tracing_subscriber::registry()
        .with(
            tracing_subscriber::EnvFilter::try_from_default_env()
                .unwrap_or_else(|_| "media_server_api=info,tower_http=info".into()),
        )
        .with(tracing_subscriber::fmt::layer())
        .init();

    // Load configuration
    let config = AppConfig::from_env();
    let command = std::env::args().nth(1);
    if command.as_deref() == Some("migrate") {
        tracing::info!(
            "Running ordered PostgreSQL migrations (media-server-api v{})",
            env!("CARGO_PKG_VERSION")
        );
        let pool = db::create_migration_pool(&config.database_url).await?;
        db::run_migrations(&pool).await?;
        return Ok(());
    }
    if command.as_deref() == Some("repair-hls") {
        tracing::info!(
            "Repairing cached HLS fMP4 tfdt timestamps and per-chunk init maps in {}",
            config.cache_dir.display()
        );
        let (dirs, segs, playlists) =
            media_server_api::services::chunk_transcode::ChunkTranscodeService::repair_all_hls_caches(
                &config.cache_dir,
            )?;
        tracing::info!(
            "HLS repair completed: dirs_checked={}, segments_repaired={}, playlists_updated={}",
            dirs,
            segs,
            playlists
        );
        return Ok(());
    }

    tracing::info!(
        "Starting Anis' Home Media Server Rust API Foundation v{}",
        env!("CARGO_PKG_VERSION")
    );

    // Initialize database pool
    let pool = db::create_pool(&config.database_url).await?;

    let run_worker = media_server_api::config::run_transcode_worker_enabled();

    // Phase 6A: Recover stale/interrupted jobs from previous runs (single-node) or expired leases (distributed)
    if run_worker {
        if let Err(e) =
            media_server_api::services::job_service::JobService::recover_stale_jobs(&pool).await
        {
            tracing::warn!("Failed to recover stale jobs on startup: {}", e);
        }
    } else if let Err(e) =
        media_server_api::services::job_service::JobService::recover_expired_leases(&pool).await
    {
        tracing::warn!("Failed to recover expired job leases on startup: {}", e);
    }

    // Phase 6A: Proactive library auto-transcoder daemon (5-minute interval)
    let sweeper_roots = std::sync::Arc::new(config.media_roots.clone());
    let sweeper_cache = std::sync::Arc::new(config.cache_dir.clone());
    media_server_api::services::transcode_sweeper::TranscodeSweeperService::start_daemon(
        pool.clone(),
        sweeper_roots.clone(),
        sweeper_cache.clone(),
        std::time::Duration::from_secs(300),
    );

    // Phase 6B: Native Multi-GPU Transcode Worker daemon (or offloaded microservice)
    let shutdown_flag = std::sync::Arc::new(std::sync::atomic::AtomicBool::new(false));
    if run_worker {
        let worker_id = format!("rust-worker-{}", std::process::id());
        media_server_api::services::transcode_worker::TranscodeWorker::start_worker(
            pool.clone(),
            sweeper_roots.clone(),
            sweeper_cache.clone(),
            worker_id,
            shutdown_flag.clone(),
        );
    } else {
        tracing::info!(
            "Built-in TranscodeWorker disabled (MEDIA_SERVER_RUN_TRANSCODE_WORKER=false); expecting external worker microservice"
        );
    }

    // Phase 10: Autonomous Native Library Scanner daemon (1-hour interval, 30s initial delay)
    media_server_api::services::scan_service::ScanService::start_daemon(
        pool.clone(),
        sweeper_roots.clone(),
        sweeper_cache.clone(),
        config.tmdb_api_token.clone(),
        std::time::Duration::from_secs(3600),
        std::time::Duration::from_secs(30),
        shutdown_flag.clone(),
    );

    // Phase 7A: Autonomous Cache Maintenance daemon (2-hour interval, 120s initial delay)
    media_server_api::services::storage_service::StorageService::start_daemon(
        pool.clone(),
        sweeper_roots,
        sweeper_cache,
        std::time::Duration::from_secs(7200),
        std::time::Duration::from_secs(120),
        shutdown_flag.clone(),
    );

    // Initialize services
    let system_service = SystemService::new();

    // Build application router
    let app = create_app_with_readiness(
        pool,
        system_service,
        config.media_roots,
        config.cache_dir,
        Some(config.static_dir),
        Some(config.flask_origin),
        shutdown_flag.clone(),
    );

    let addr: SocketAddr = format!("{}:{}", config.host, config.port).parse()?;
    tracing::info!("Listening on http://{}", addr);

    let listener = tokio::net::TcpListener::bind(addr).await?;
    // Connect info is required so device classification can tell a LAN
    // client from localhost, exactly as Flask's remote_addr does. Without it
    // every client would look like 127.0.0.1 and the dashboard's
    // connection_type would be wrong for every real device.
    let shutdown_for_signal = shutdown_flag.clone();
    axum::serve(
        listener,
        app.into_make_service_with_connect_info::<SocketAddr>(),
    )
    .with_graceful_shutdown(shutdown_signal(shutdown_for_signal))
    .await?;

    Ok(())
}

#[cfg(unix)]
async fn shutdown_signal(shutdown_flag: std::sync::Arc<std::sync::atomic::AtomicBool>) {
    let ctrl_c = async {
        tokio::signal::ctrl_c()
            .await
            .expect("Failed to install Ctrl+C handler");
    };
    let terminate = async {
        tokio::signal::unix::signal(tokio::signal::unix::SignalKind::terminate())
            .expect("Failed to install SIGTERM handler")
            .recv()
            .await;
    };

    tokio::select! {
        _ = ctrl_c => {},
        _ = terminate => {},
    }
    tracing::info!("Shutting down Rust API gracefully...");
    shutdown_flag.store(true, std::sync::atomic::Ordering::Relaxed);
}

#[cfg(not(unix))]
async fn shutdown_signal(shutdown_flag: std::sync::Arc<std::sync::atomic::AtomicBool>) {
    tokio::signal::ctrl_c()
        .await
        .expect("Failed to install Ctrl+C signal handler");
    tracing::info!("Shutting down Rust API gracefully...");
    shutdown_flag.store(true, std::sync::atomic::Ordering::Relaxed);
}
