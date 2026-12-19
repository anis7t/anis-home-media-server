use media_server_api::{
    db, services::scan_service::ScanService, services::storage_service::StorageService,
};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::Duration;

#[tokio::test]
async fn test_scan_service_daemon_first_scan_runs_after_initial_delay() {
    let config = media_server_api::test_support::test_config().await;
    let pool = db::create_pool(&config.database_url)
        .await
        .expect("Failed to connect to test database");
    let empty_dir =
        std::env::temp_dir().join(format!("ms_test_scan_initial_{}", std::process::id()));
    std::fs::create_dir_all(&empty_dir).expect("Failed to create temp media root");
    let media_roots = Arc::new(vec![empty_dir.clone()]);
    let cache_dir = Arc::new(config.cache_dir);
    let shutdown_flag = Arc::new(AtomicBool::new(false));

    let _ = ScanService::wait_until_idle(Duration::from_secs(5)).await;
    ScanService::set_busy_for_test(false);
    ScanService::clear_last_report_for_test();

    // Long interval ensures the first scan only runs within 5s if the initial
    // Tokio interval tick is NOT discarded.
    let handle = ScanService::start_daemon(
        pool,
        media_roots,
        cache_dir,
        None,
        Duration::from_secs(60),
        Duration::from_millis(20),
        shutdown_flag.clone(),
    );

    let deadline = tokio::time::Instant::now() + Duration::from_secs(5);
    let mut ran_first_scan = false;
    while tokio::time::Instant::now() < deadline {
        if ScanService::get_last_report().is_some() {
            ran_first_scan = true;
            break;
        }
        tokio::time::sleep(Duration::from_millis(20)).await;
    }

    shutdown_flag.store(true, Ordering::Relaxed);
    handle.abort();
    let _ = handle.await;
    let _ = ScanService::wait_until_idle(Duration::from_secs(5)).await;
    ScanService::set_busy_for_test(false);
    let _ = std::fs::remove_dir_all(&empty_dir);

    assert!(
        ran_first_scan,
        "ScanService daemon did not run its first scan right after initial_delay"
    );
}

#[tokio::test]
async fn test_scan_service_daemon_lifecycle_and_shutdown() {
    let config = media_server_api::test_support::test_config().await;
    let pool = db::create_pool(&config.database_url)
        .await
        .expect("Failed to connect to test database");
    let media_roots = Arc::new(config.media_roots);
    let cache_dir = Arc::new(config.cache_dir);
    let tmdb_token = config.tmdb_api_token;
    let shutdown_flag = Arc::new(AtomicBool::new(false));

    // Start daemon with short interval and zero initial delay for testing
    let handle = ScanService::start_daemon(
        pool,
        media_roots,
        cache_dir,
        tmdb_token,
        Duration::from_millis(50),
        Duration::ZERO,
        shutdown_flag.clone(),
    );

    // Let it spin for a few ticks
    tokio::time::sleep(Duration::from_millis(120)).await;

    // Trigger shutdown
    shutdown_flag.store(true, Ordering::Relaxed);

    // Assert that the daemon loop terminates cleanly within 200ms
    let wait_res = tokio::time::timeout(Duration::from_millis(500), handle).await;
    assert!(
        wait_res.is_ok(),
        "ScanService daemon failed to terminate on shutdown signal"
    );
    assert!(
        wait_res.unwrap().is_ok(),
        "ScanService daemon task panicked"
    );

    // Allow in-flight scan to settle so subsequent tests don't see a busy scanner
    let _ = ScanService::wait_until_idle(Duration::from_millis(100)).await;
    ScanService::set_busy_for_test(false);
}

#[tokio::test]
async fn test_storage_service_daemon_lifecycle_and_shutdown() {
    let config = media_server_api::test_support::test_config().await;
    let pool = db::create_pool(&config.database_url)
        .await
        .expect("Failed to connect to test database");

    let media_roots = Arc::new(config.media_roots);
    let cache_dir = Arc::new(config.cache_dir);
    let shutdown_flag = Arc::new(AtomicBool::new(false));

    // Start storage daemon with short interval and zero initial delay
    let handle = StorageService::start_daemon(
        pool,
        media_roots,
        cache_dir,
        Duration::from_millis(50),
        Duration::ZERO,
        shutdown_flag.clone(),
    );

    // Let it spin
    tokio::time::sleep(Duration::from_millis(120)).await;

    // Trigger shutdown
    shutdown_flag.store(true, Ordering::Relaxed);

    // Assert that the daemon terminates cleanly
    let wait_res = tokio::time::timeout(Duration::from_millis(500), handle).await;
    assert!(
        wait_res.is_ok(),
        "StorageService daemon failed to terminate on shutdown signal"
    );
    assert!(
        wait_res.unwrap().is_ok(),
        "StorageService daemon task panicked"
    );
}
