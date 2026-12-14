use media_server_api::{
    config::{worker_idle_exit_secs, AppConfig},
    db,
    services::{job_service::JobService, transcode_worker::TranscodeWorker},
};
use std::sync::{
    atomic::{AtomicBool, Ordering},
    Arc,
};
use std::time::{Duration, Instant};
use tracing_subscriber::{layer::SubscriberExt, util::SubscriberInitExt};

#[tokio::main]
async fn main() -> Result<(), Box<dyn std::error::Error>> {
    tracing_subscriber::registry()
        .with(
            tracing_subscriber::EnvFilter::try_from_default_env()
                .unwrap_or_else(|_| "media_server_api=info".into()),
        )
        .with(tracing_subscriber::fmt::layer())
        .init();

    let config = AppConfig::from_env();
    tracing::info!(
        "Starting media-server-transcode-worker v{}",
        env!("CARGO_PKG_VERSION")
    );

    let pool = db::create_pool(&config.database_url).await?;

    if let Err(err) = JobService::recover_expired_leases(&pool).await {
        tracing::warn!(
            "Failed to recover expired transcode leases on startup: {}",
            err
        );
    }

    let host_tag = std::env::var("HOSTNAME")
        .ok()
        .filter(|h| !h.trim().is_empty())
        .unwrap_or_else(|| format!("pid-{}", std::process::id()));
    let worker_id = format!("worker-{}", host_tag);
    let shutdown_flag = Arc::new(AtomicBool::new(false));

    TranscodeWorker::start_worker(
        pool.clone(),
        Arc::new(config.media_roots.clone()),
        Arc::new(config.cache_dir.clone()),
        worker_id.clone(),
        shutdown_flag.clone(),
    );

    let idle_exit_secs = worker_idle_exit_secs();
    tracing::info!(
        "Transcode worker [{}] ready (idle_exit_secs={})",
        worker_id,
        idle_exit_secs
    );

    let sig_flag = shutdown_flag.clone();
    tokio::spawn(async move {
        wait_for_signal().await;
        tracing::info!("Shutdown signal received for transcode worker");
        sig_flag.store(true, Ordering::Relaxed);
    });

    let mut last_busy = Instant::now();
    while !shutdown_flag.load(Ordering::Relaxed) {
        tokio::time::sleep(Duration::from_secs(15)).await;
        if shutdown_flag.load(Ordering::Relaxed) {
            break;
        }
        let _ = JobService::recover_expired_leases(&pool).await;
        if idle_exit_secs > 0 {
            match JobService::has_active_or_queued_jobs(&pool).await {
                Ok(true) => {
                    last_busy = Instant::now();
                }
                Ok(false) => {
                    if last_busy.elapsed() >= Duration::from_secs(idle_exit_secs) {
                        tracing::info!(
                            "No queued or running transcode jobs for {}s; exiting cleanly for burst scale-down",
                            idle_exit_secs
                        );
                        shutdown_flag.store(true, Ordering::Relaxed);
                        break;
                    }
                }
                Err(err) => {
                    tracing::warn!("Failed to poll transcode_jobs idle state: {}", err);
                }
            }
        }
    }

    tokio::time::sleep(Duration::from_secs(2)).await;
    Ok(())
}

#[cfg(unix)]
async fn wait_for_signal() {
    let ctrl_c = async {
        let _ = tokio::signal::ctrl_c().await;
    };
    let terminate = async {
        if let Ok(mut sig) =
            tokio::signal::unix::signal(tokio::signal::unix::SignalKind::terminate())
        {
            sig.recv().await;
        }
    };
    tokio::select! {
        _ = ctrl_c => {},
        _ = terminate => {},
    }
}

#[cfg(not(unix))]
async fn wait_for_signal() {
    let _ = tokio::signal::ctrl_c().await;
}
