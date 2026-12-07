use axum::{extract::State, http::StatusCode, response::IntoResponse, Json};
use serde_json::json;
use sqlx::PgPool;
use std::sync::{
    atomic::{AtomicBool, Ordering},
    Arc,
};
use std::time::Duration;

#[derive(Clone)]
pub struct HealthState {
    pub pool: PgPool,
    pub shutting_down: Arc<AtomicBool>,
}

/// Process liveness endpoint (`GET /health`, `GET /api/health`, `GET /livez`).
///
/// Always returns `200 OK` while the HTTP server loop is alive so transient database
/// interruptions fail `/readyz` without triggering container crash-restart loops.
pub async fn health_handler() -> impl IntoResponse {
    Json(json!({
        "status": "healthy",
        "engine": "rust",
        "service": "media-server-api",
        "version": env!("CARGO_PKG_VERSION")
    }))
}

/// Container readiness endpoint (`GET /readyz`, `GET /ready`).
///
/// Returns `503 Service Unavailable` immediately once graceful shutdown begins or when
/// PostgreSQL cannot answer a lightweight `SELECT 1` probe within 2 seconds.
pub async fn readiness_handler(State(state): State<HealthState>) -> impl IntoResponse {
    if state.shutting_down.load(Ordering::Relaxed) {
        return (
            StatusCode::SERVICE_UNAVAILABLE,
            Json(json!({
                "status": "draining",
                "ready": false,
                "engine": "rust",
                "service": "media-server-api",
                "version": env!("CARGO_PKG_VERSION")
            })),
        );
    }

    let db_ok = tokio::time::timeout(
        Duration::from_secs(2),
        sqlx::query_scalar::<_, i32>("SELECT 1").fetch_one(&state.pool),
    )
    .await
    .map(|res| res.is_ok())
    .unwrap_or(false);

    if db_ok {
        (
            StatusCode::OK,
            Json(json!({
                "status": "ready",
                "ready": true,
                "database": "ok",
                "engine": "rust",
                "service": "media-server-api",
                "version": env!("CARGO_PKG_VERSION")
            })),
        )
    } else {
        (
            StatusCode::SERVICE_UNAVAILABLE,
            Json(json!({
                "status": "not_ready",
                "ready": false,
                "database": "unavailable",
                "engine": "rust",
                "service": "media-server-api",
                "version": env!("CARGO_PKG_VERSION")
            })),
        )
    }
}
