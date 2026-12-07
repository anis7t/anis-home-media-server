use sqlx::postgres::{PgPool, PgPoolOptions};
use std::sync::OnceLock;
use std::time::Duration;

static MIGRATOR: sqlx::migrate::Migrator = sqlx::migrate!("./migrations");

/// Determine whether API startup should automatically apply SQLx migrations.
///
/// Container and Kubernetes deployments should set `MEDIA_SERVER_RUN_MIGRATIONS=false`
/// and run `media-server-api migrate` in a single pre-start step (`compose` `migrate`
/// service or Helm `initContainer`), preventing concurrent API replicas from running DDL.
/// When unset, defaults to `true` so single-instance Windows and standalone local runs
/// remain self-contained.
pub fn parse_run_migrations_flag(raw: Option<&str>) -> bool {
    match raw.map(|s| s.trim().to_ascii_lowercase()).as_deref() {
        Some("0" | "false" | "no" | "off") => false,
        Some("1" | "true" | "yes" | "on") => true,
        Some("") | None => true,
        Some(_) => true,
    }
}

pub fn should_run_migrations_on_boot() -> bool {
    static CACHE: OnceLock<bool> = OnceLock::new();
    *CACHE.get_or_init(|| {
        let raw = std::env::var("MEDIA_SERVER_RUN_MIGRATIONS").ok();
        parse_run_migrations_flag(raw.as_deref())
    })
}

/// Apply all embedded versioned SQLx migrations (`rust/migrations/`).
///
/// Uses SQLx's built-in PostgreSQL advisory lock so concurrent invocations serialize cleanly
/// and already-applied versions are skipped without running duplicate DDL or legacy cleanup.
pub async fn run_migrations(pool: &PgPool) -> Result<(), sqlx::Error> {
    MIGRATOR.run(pool).await?;
    tracing::info!(
        "SQLx migrations applied/verified ({} version(s))",
        MIGRATOR.iter().count()
    );
    Ok(())
}

/// Verify that the database contains required schema objects when auto-migration on boot is disabled.
pub async fn verify_schema_ready(pool: &PgPool) -> Result<(), sqlx::Error> {
    let applied_count: Option<i64> = sqlx::query_scalar(
        "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema = 'public' AND table_name IN ('movies', 'transcode_jobs', 'users', 'sessions')",
    )
    .fetch_optional(pool)
    .await?;

    if applied_count.unwrap_or(0) < 4 {
        return Err(sqlx::Error::Configuration(
            "Database schema is incomplete and MEDIA_SERVER_RUN_MIGRATIONS=false; run `media-server-api migrate` before starting the API server."
                .into(),
        ));
    }
    Ok(())
}

/// Apply idempotent schema migrations (backwards-compatible wrapper for callers of `ensure_schema`).
pub async fn ensure_schema(pool: &PgPool) -> Result<(), sqlx::Error> {
    run_migrations(pool).await
}

/// Small connection pool tailored for the standalone `media-server-api migrate` job.
pub async fn create_migration_pool(database_url: &str) -> Result<PgPool, sqlx::Error> {
    let pool = PgPoolOptions::new()
        .max_connections(2)
        .min_connections(1)
        .acquire_timeout(Duration::from_secs(30))
        .connect(database_url)
        .await?;
    sqlx::query("SELECT 1").execute(&pool).await?;
    Ok(pool)
}

/// Pool for integration tests.
///
/// Uses a modest connection count and generous acquire timeout so concurrent test
/// suites do not hit transient pool-local starvation.
pub async fn create_test_pool(database_url: &str) -> Result<PgPool, sqlx::Error> {
    let pool = PgPoolOptions::new()
        .max_connections(4)
        .min_connections(1)
        .acquire_timeout(Duration::from_secs(30))
        .idle_timeout(Duration::from_secs(60))
        .connect(database_url)
        .await?;

    sqlx::query("SELECT 1").execute(&pool).await?;
    run_migrations(&pool).await?;
    Ok(pool)
}

/// Production API connection pool.
///
/// Verifies database connectivity and runs either ordered migrations (when
/// `MEDIA_SERVER_RUN_MIGRATIONS` is enabled/unset) or read-only schema verification
/// (when `MEDIA_SERVER_RUN_MIGRATIONS=false`).
pub async fn create_pool(database_url: &str) -> Result<PgPool, sqlx::Error> {
    let pool = PgPoolOptions::new()
        .max_connections(50)
        .min_connections(8)
        .acquire_timeout(Duration::from_secs(30))
        .idle_timeout(Duration::from_secs(300))
        .connect(database_url)
        .await?;

    sqlx::query("SELECT 1").execute(&pool).await?;

    let raw = std::env::var("MEDIA_SERVER_RUN_MIGRATIONS").ok();
    if parse_run_migrations_flag(raw.as_deref()) {
        run_migrations(&pool).await?;
    } else {
        verify_schema_ready(&pool).await?;
        tracing::info!(
            "Database schema verified cleanly (MEDIA_SERVER_RUN_MIGRATIONS=false; zero startup DDL executed)"
        );
    }

    tracing::info!("PostgreSQL connection pool initialized and verified successfully");
    Ok(pool)
}

#[cfg(test)]
mod tests {
    use super::parse_run_migrations_flag;

    #[test]
    fn migration_flag_parses_explicit_booleans_and_defaults_true() {
        assert!(!parse_run_migrations_flag(Some("false")));
        assert!(!parse_run_migrations_flag(Some("FALSE")));
        assert!(!parse_run_migrations_flag(Some("0")));
        assert!(!parse_run_migrations_flag(Some("off")));
        assert!(parse_run_migrations_flag(Some("true")));
        assert!(parse_run_migrations_flag(Some("1")));
        assert!(parse_run_migrations_flag(Some("")));
        assert!(parse_run_migrations_flag(None));
    }
}
