-- Phase 3 baseline migration: idempotent schema creation for all Rust-owned tables.
-- Uses IF NOT EXISTS / guarded constraint checks so both empty databases and existing
-- Windows/Phase-0 PostgreSQL databases adopt `_sqlx_migrations` cleanly without data loss.

CREATE TABLE IF NOT EXISTS transcode_jobs (
    id                BIGSERIAL PRIMARY KEY,
    filename          TEXT        NOT NULL,
    mode              TEXT        NOT NULL DEFAULT 'hls',
    status            TEXT        NOT NULL DEFAULT 'queued',
    progress          DOUBLE PRECISION,
    speed             DOUBLE PRECISION,
    fps               DOUBLE PRECISION,
    eta               DOUBLE PRECISION,
    resume_time       DOUBLE PRECISION,
    start_seg         INTEGER,
    attempts          INTEGER     NOT NULL DEFAULT 0,
    error             TEXT,
    lease_owner       TEXT,
    lease_expires_at  TIMESTAMPTZ,
    priority          INTEGER     NOT NULL DEFAULT 0,
    created_at        TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    updated_at        TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    CONSTRAINT transcode_jobs_filename_mode_key UNIQUE (filename, mode),
    CONSTRAINT transcode_jobs_status_check
        CHECK (status IN ('queued','running','completed','failed','canceled'))
);

ALTER TABLE transcode_jobs ADD COLUMN IF NOT EXISTS priority INTEGER NOT NULL DEFAULT 0;

DROP INDEX IF EXISTS transcode_jobs_claim_idx;
CREATE INDEX IF NOT EXISTS transcode_jobs_claim_idx
    ON transcode_jobs (status, priority DESC, lease_expires_at, created_at);

CREATE TABLE IF NOT EXISTS settings (
    key TEXT PRIMARY KEY,
    value TEXT
);

CREATE TABLE IF NOT EXISTS users (
    id BIGSERIAL PRIMARY KEY,
    google_sub TEXT NOT NULL UNIQUE,
    email TEXT NOT NULL,
    name TEXT,
    picture_url TEXT,
    role TEXT NOT NULL DEFAULT 'viewer',
    created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    last_login_at TIMESTAMPTZ
);

CREATE INDEX IF NOT EXISTS idx_users_email ON users(email);

CREATE TABLE IF NOT EXISTS oauth_attempts (
    state TEXT PRIMARY KEY,
    nonce TEXT,
    verifier TEXT,
    redirect_uri TEXT,
    next_path TEXT,
    started_at BIGINT,
    used SMALLINT DEFAULT 0
);

CREATE TABLE IF NOT EXISTS sessions (
    id TEXT PRIMARY KEY,
    user_id BIGINT REFERENCES users(id) ON DELETE CASCADE,
    email TEXT NOT NULL,
    role TEXT NOT NULL DEFAULT 'viewer',
    created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    expires_at TIMESTAMPTZ NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_sessions_expires ON sessions(expires_at);

CREATE TABLE IF NOT EXISTS admin_access_otps (
    id              BIGSERIAL PRIMARY KEY,
    admin_user_id   BIGINT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    otp_hash        TEXT NOT NULL,
    salt            TEXT NOT NULL,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    expires_at      TIMESTAMPTZ NOT NULL,
    consumed_at     TIMESTAMPTZ,
    failed_attempts INTEGER NOT NULL DEFAULT 0,
    lockout_until   TIMESTAMPTZ
);

CREATE INDEX IF NOT EXISTS idx_admin_access_otps_active
    ON admin_access_otps (admin_user_id, expires_at)
    WHERE consumed_at IS NULL;

CREATE TABLE IF NOT EXISTS device_pair_sessions (
    id           TEXT PRIMARY KEY,
    code_hash    TEXT NOT NULL,
    secret_hash  TEXT,
    sig          TEXT NOT NULL,
    user_id      BIGINT REFERENCES users(id) ON DELETE CASCADE,
    session_id   TEXT,
    device_name  TEXT,
    confirmed    BOOLEAN NOT NULL DEFAULT FALSE,
    finalized    BOOLEAN NOT NULL DEFAULT FALSE,
    finalized_at TIMESTAMPTZ,
    created_at   TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    expires_at   TIMESTAMPTZ NOT NULL DEFAULT (CURRENT_TIMESTAMP + INTERVAL '2 minutes')
);

ALTER TABLE device_pair_sessions ADD COLUMN IF NOT EXISTS secret_hash TEXT;
ALTER TABLE device_pair_sessions DROP COLUMN IF EXISTS code;
DROP INDEX IF EXISTS idx_device_pair_code;
CREATE INDEX IF NOT EXISTS idx_device_pair_expires ON device_pair_sessions(expires_at);
ALTER TABLE device_pair_sessions ADD COLUMN IF NOT EXISTS finalized BOOLEAN NOT NULL DEFAULT FALSE;
ALTER TABLE device_pair_sessions ADD COLUMN IF NOT EXISTS finalized_at TIMESTAMPTZ;
CREATE INDEX IF NOT EXISTS idx_device_pair_sessions_lookup
    ON device_pair_sessions (id, expires_at, confirmed, finalized);
CREATE INDEX IF NOT EXISTS idx_device_pair_code_hash ON device_pair_sessions(code_hash);

CREATE TABLE IF NOT EXISTS movies (
    filename              TEXT PRIMARY KEY,
    title                 TEXT,
    year                  INTEGER,
    tmdb_id               INTEGER,
    overview              TEXT,
    poster_path           TEXT,
    backdrop_path         TEXT,
    runtime               INTEGER,
    genres                TEXT,
    vote_average          REAL,
    updated_at            BIGINT,
    release_date          TEXT,
    added_at              BIGINT,
    details_json          TEXT,
    last_metadata_refresh BIGINT
);

CREATE INDEX IF NOT EXISTS idx_movies_tmdb
    ON movies (tmdb_id) WHERE tmdb_id IS NOT NULL;

CREATE TABLE IF NOT EXISTS progress (
    id         BIGSERIAL PRIMARY KEY,
    user_id    BIGINT REFERENCES users(id) ON DELETE CASCADE,
    filename   TEXT        NOT NULL,
    "position" REAL        NOT NULL DEFAULT 0,
    duration   REAL        NOT NULL DEFAULT 0,
    updated_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    CONSTRAINT uq_progress_user_filename UNIQUE NULLS NOT DISTINCT (user_id, filename)
);

ALTER TABLE progress
    ADD COLUMN IF NOT EXISTS id BIGSERIAL,
    ADD COLUMN IF NOT EXISTS user_id BIGINT REFERENCES users(id) ON DELETE CASCADE;

DO $$
BEGIN
    IF EXISTS (
        SELECT 1
        FROM information_schema.table_constraints tc
        JOIN information_schema.key_column_usage kcu
          ON tc.constraint_name = kcu.constraint_name
         AND tc.table_schema = kcu.table_schema
        WHERE tc.table_name = 'progress'
          AND tc.constraint_type = 'PRIMARY KEY'
          AND kcu.column_name = 'filename'
    ) THEN
        ALTER TABLE progress DROP CONSTRAINT progress_pkey;
        ALTER TABLE progress ADD CONSTRAINT progress_pkey PRIMARY KEY (id);
    END IF;
END $$;

CREATE UNIQUE INDEX IF NOT EXISTS uq_progress_user_filename
    ON progress (user_id, filename) NULLS NOT DISTINCT;
CREATE INDEX IF NOT EXISTS idx_progress_updated
    ON progress (updated_at DESC);
CREATE INDEX IF NOT EXISTS idx_progress_user_updated
    ON progress (user_id, updated_at DESC);

CREATE TABLE IF NOT EXISTS devices (
    device_id       TEXT PRIMARY KEY,
    custom_name     TEXT,
    device_name     TEXT,
    device_type     TEXT,
    device_os       TEXT,
    browser         TEXT,
    user_agent      TEXT,
    connection_type TEXT,
    client_ip       TEXT,
    public_ip       TEXT,
    mac_address     TEXT,
    isp             TEXT,
    city            TEXT,
    country         TEXT,
    first_seen      TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    last_seen       TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    device_model    TEXT,
    user_id         BIGINT REFERENCES users(id) ON DELETE SET NULL
);

CREATE INDEX IF NOT EXISTS idx_devices_last_seen
    ON devices (last_seen DESC);
ALTER TABLE devices
    ADD COLUMN IF NOT EXISTS user_id BIGINT REFERENCES users(id) ON DELETE SET NULL;
CREATE INDEX IF NOT EXISTS idx_devices_user
    ON devices (user_id);

CREATE TABLE IF NOT EXISTS device_watch_history (
    id           BIGSERIAL PRIMARY KEY,
    device_id    TEXT        NOT NULL REFERENCES devices(device_id) ON DELETE CASCADE,
    filename     TEXT        NOT NULL,
    "position"   REAL        NOT NULL DEFAULT 0,
    duration     REAL        NOT NULL DEFAULT 0,
    completed    SMALLINT    NOT NULL DEFAULT 0,
    last_watched TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    CONSTRAINT uq_device_watch_history UNIQUE (device_id, filename)
);

CREATE INDEX IF NOT EXISTS idx_dwh_device
    ON device_watch_history (device_id, last_watched DESC);

CREATE TABLE IF NOT EXISTS ip_cache (
    ip         TEXT PRIMARY KEY,
    isp        TEXT,
    org        TEXT,
    city       TEXT,
    country    TEXT,
    updated_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP
);

CREATE TABLE IF NOT EXISTS audit_logs (
    id          BIGSERIAL PRIMARY KEY,
    actor_type  TEXT        NOT NULL,
    actor_id    TEXT        NOT NULL,
    action      TEXT        NOT NULL,
    target_type TEXT,
    target_id   TEXT,
    details     JSONB,
    ip_address  TEXT,
    created_at  TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP
);

CREATE INDEX IF NOT EXISTS idx_audit_logs_created_at
    ON audit_logs (created_at DESC);
CREATE INDEX IF NOT EXISTS idx_audit_logs_action
    ON audit_logs (action);
CREATE INDEX IF NOT EXISTS idx_audit_logs_actor
    ON audit_logs (actor_type, actor_id);
