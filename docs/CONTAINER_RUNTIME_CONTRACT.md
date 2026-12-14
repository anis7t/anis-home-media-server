# Container Runtime Contract (Phase 1 / AWS Staging Pilot)

This document defines the runtime, security, configuration, and release contract for `media-server` container images built from [`Dockerfile`](../Dockerfile).

## 1. Image & Process Identity

- **Target architectures:** `linux/amd64` (baseline for Phase 1 and AWS `t3.*` / `c7i.*` EC2 pilot; `linux/arm64` deferred until Graviton FFmpeg/native checks are validated).
- **Base runtime:** `debian:bookworm-slim` with `ca-certificates`, `curl`, `ffmpeg`, `libssl3`, `mkvtoolnix`, `procps`.
- **Packaged binaries:**
  - `/usr/local/bin/media-server-api` (default `ENTRYPOINT`): HTTP API, React SPA static serving, `migrate`, `repair-hls`, scanner, storage maintenance, and optional in-process transcode worker.
  - `/usr/local/bin/media-server-transcode-worker`: Dedicated transcode microservice (`rust/src/transcode_worker_main.rs`) claiming PostgreSQL `transcode_jobs` leases (`SKIP LOCKED`), publishing HLS outputs locally or to S3 (`.hls/<hash>/`), and supporting clean idle shutdown (`MEDIA_SERVER_IDLE_EXIT_SECS`).
- **Non-root UID/GID:** `10001:10001` (`media-server:media-server`).
- **Root filesystem:** Supports `readOnlyRootFilesystem: true` when `/media`, `/cache`, and `/tmp` are mounted writable. `/app`, `/usr/local/bin/media-server-api`, and `/usr/local/bin/media-server-transcode-worker` are read-only at runtime. Optional signing keys (e.g. CloudFront RSA private key) can be mounted read-only at `/run/secrets/*`.
- **Listening port (API):** `8000/tcp` (`RUST_HOST=0.0.0.0`, `RUST_PORT=8000`). The standalone `media-server-transcode-worker` exposes no HTTP port and connects only to PostgreSQL (`5432`) and S3 (`443`).
- **Health & Readiness endpoints:**
  - `GET /health` / `GET /api/health` / `GET /livez`: process liveness (`200 OK` while HTTP loop is responsive).
  - `GET /readyz` / `GET /ready`: dependency & drain readiness (`200 OK` when PostgreSQL responds; `503 Service Unavailable` immediately during `SIGTERM` shutdown drain or database outage).
- **Ordered Migrations CLI:** `media-server-api migrate` applies embedded SQLx migrations (`rust/migrations/`) once under an advisory lock (`compose.yaml` `migrate` service & Helm `migrate` `initContainer`) before API pods start.
- **HLS Cache Repair CLI:** `media-server-api repair-hls` normalizes duplicate chunk-offset `elst` empty edits on `init_chunk_*.mp4`, performs 2-pass monotonic `tfdt` repair on cached `.m4s` segments (`MEDIA_SERVER_CACHE_DIR`), and rebuilds `playlist.m3u8` / `master.m3u8` files idempotently.
- **Shutdown:** `STOPSIGNAL SIGTERM` flips `/readyz` to `503` immediately and drains up to **240 seconds** so active FFmpeg chunk workers are cleanly terminated via `terminate_ffmpeg_process()` + `kill_on_drop(true)`. In distributed deployments, `recover_expired_leases()` safely re-queues expired leases without canceling live remote workers.
- **Replica invariant:** **`replicaCount = 1` (`Recreate` strategy)** for `media-server-api` while `ScanService` / `TranscodeSweeperService` / `StorageService` remain hosted in the API process (`MEDIA_SERVER_RUN_TRANSCODE_WORKER=false` decouples transcode execution into separate `media-server-transcode-worker` containers).

## 2. Filesystem Mounts

| Container Path | Purpose | Mode | Notes |
|---|---|---|---|
| `/app` | Server working dir + React SPA (`web/dist`) | Read-only | Baked into image; never store `.env` or secrets here |
| `/cache` | Disposable HLS segments (`/cache/hls`), seek-preview thumbnails (`/cache/previews`), & embedded VTT tracks (`/cache/subtitles/embedded`) | Read-write | Local scratch / EBS volume; safe to purge/rebuild or upgrade in-place via `repair-hls` |
| `/tmp` | GPU/worker logs (`MEDIA_SERVER_GPU_LOG_DIR=/tmp/gpu-logs`) & temp files | Read-write | Must be writable under `readOnlyRootFilesystem: true` |
| `/media` | Local media root (`LocalFs` mode) or unused when S3 mode is active | Read-write (`LocalFs`) | Never mount `D:\Flicks` into local pilots |

## 3. Environment Variables & Secret Separation

Build-time `Dockerfile` layers **must never** contain `.env` files, database credentials, OAuth secrets, `MEDIA_SERVER_SECRET`, AWS credentials, or Windows paths (`E:\`, `D:\`). All runtime values are injected via environment variables or secret stores (Docker Compose `.env`, Kubernetes Secrets, AWS Secrets Manager + IAM role).

### Required Runtime Secrets
| Variable | Purpose |
|---|---|
| `MEDIA_SERVER_DATABASE_URL` | PostgreSQL 18 connection URI (`postgresql://...`) |
| `MEDIA_SERVER_SECRET` | HMAC/session signing key |

### Optional Auth & Metadata Secrets
| Variable | Purpose |
|---|---|
| `GOOGLE_CLIENT_ID` / `GOOGLE_CLIENT_SECRET` | Google OAuth sign-in |
| `MEDIA_SERVER_GOOGLE_REDIRECT_URI` | Explicit OAuth callback override |
| `MEDIA_SERVER_ADMIN_EMAILS` | Comma-separated admin Google emails |
| `MEDIA_SERVER_AUTH_ALLOWLIST` | Comma-separated allowed emails |
| `TMDB_API_TOKEN` | TMDb metadata & artwork enrichment |
| `MEDIA_SERVER_ANDROID_CERT_SHA256` | Android App Links assetlinks SHA-256 fingerprint |

### Non-Secret Runtime Configuration
| Variable | Container Default | Purpose |
|---|---|---|
| `RUST_HOST` / `RUST_PORT` | `0.0.0.0` / `8000` | HTTP bind address and port |
| `MEDIA_SERVER_BASE_DIR` | `/app` | Base directory for static/relative lookups |
| `MEDIA_SERVER_STATIC_DIR` | `/app/web/dist` | Built React 19 SPA directory |
| `MEDIA_SERVER_MEDIA_ROOT` | `/media` | Primary media root (`LocalFs`) |
| `MEDIA_SERVER_MEDIA_ROOTS` | `/media,/media/.archive` | Comma-separated media roots (`LocalFs`) |
| `MEDIA_SERVER_ARCHIVE_DIR` | `/media/.archive` | Archived media destination (`LocalFs`) |
| `MEDIA_SERVER_UPLOAD_TMP` | `/media/.uploads` | Resumable upload chunk staging (`LocalFs` / EBS staging) |
| `MEDIA_SERVER_UPLOAD_TARGET_DIR` | `/media` | Completed upload destination (`LocalFs`) |
| `MEDIA_SERVER_CACHE_DIR` | `/cache` | HLS transcode & preview cache directory |
| `MEDIA_SERVER_GPU_LOG_DIR` | `/tmp/gpu-logs` | Worker log directory |
| `MEDIA_SERVER_REQUIRE_HWINFO_FOR_4K` | `false` | Windows HWiNFO guard disabled on Linux CPU containers |
| `MEDIA_SERVER_STORAGE_PATHS` | `/media,/cache` | Mount paths reported by system storage telemetry |
| `MEDIA_SERVER_RUN_MIGRATIONS` | `false` *(in Compose/Helm)* | When `false`, verifies schema readiness without running startup DDL |
| `MEDIA_SERVER_UPDATES_DIR` | `/app/updates` | Optional directory holding Android APK `updates/<channel>/` artifacts |
| `MEDIA_SERVER_TRANSCODE_PRESET` | `superfast` | CPU x264 preset |
| `MEDIA_SERVER_PUBLIC_BASE_URL` | *(set in staging/prod)* | Pinned public origin (e.g., `https://staging.example.com`) for OAuth & QR auth |

### S3, CloudFront & Worker Microservice Contract (Stages 2–5)
When `MEDIA_SERVER_S3_BUCKET` is configured, media originals reside in Amazon S3 instead of local `/media`, browser uploads use `4×` parallel `16 MiB` presigned S3 multipart `PUT`s (`POST /api/upload/chunk/init` → `mode: "s3_multipart"` + `POST /api/upload/s3/{id}/complete`), and remote transcode workers publish HLS chunks/playlists to `.hls/<hash>/...`:
| Variable | Purpose |
|---|---|
| `MEDIA_SERVER_S3_BUCKET` | Target S3 bucket name for media library, `.hls/` outputs, & `.archive/` |
| `MEDIA_SERVER_S3_REGION` | AWS region (e.g., `ap-southeast-2`, `ap-south-1`) |
| `MEDIA_SERVER_S3_PREFIX` | Optional key prefix (default empty, e.g., `library/`) |
| `MEDIA_SERVER_S3_ENDPOINT` | Optional S3-compatible endpoint URL for local/RustFS tests |
| `MEDIA_SERVER_CLOUDFRONT_DOMAIN` | Optional CloudFront distribution domain for signed media delivery |
| `MEDIA_SERVER_CLOUDFRONT_KEY_PAIR_ID` | CloudFront Public Key ID paired with the RSA private key |
| `MEDIA_SERVER_CLOUDFRONT_PRIVATE_KEY_PEM` / `MEDIA_SERVER_CLOUDFRONT_PRIVATE_KEY_PATH` | RSA private key PEM inline (`\n`) or mounted read-only path (e.g. `/run/secrets/cf-private.pem`) |
| `MEDIA_SERVER_STREAM_SIGNING_SECRET` | Optional dedicated HMAC secret for TV/cast signed stream URLs (falls back to `MEDIA_SERVER_SECRET`) |
| `MEDIA_SERVER_RUN_TRANSCODE_WORKER` | `true` (default) runs in-process worker; `false` delegates transcode jobs to external `media-server-transcode-worker` containers |
| `MEDIA_SERVER_BURST_WORKER_INSTANCE_ID` | Optional EC2 instance ID woken via idempotent SigV4 `ec2:StartInstances` whenever jobs are enqueued |
| `MEDIA_SERVER_IDLE_EXIT_SECS` | Idle timeout (seconds, `0` = stay running) before standalone `media-server-transcode-worker` exits cleanly |
| `MEDIA_SERVER_CPU_CHUNK_WORKERS` | Concurrent FFmpeg chunk worker slots on CPU-only multi-core hosts (`1..=16`, e.g., `8` on `c7i.8xlarge`) |
| `MEDIA_SERVER_CPU_FFMPEG_THREADS` | Optional FFmpeg/x265 thread cap per CPU chunk worker (`1..=64`; auto-divides host vCPUs across `MEDIA_SERVER_CPU_CHUNK_WORKERS` when unset, e.g., `4` on `c7i.8xlarge`) |
| `MEDIA_SERVER_CPU_HEVC_10BIT` | `true` enables opt-in 10-bit HEVC (`libx265`, `main10`, `yuv420p10le`, `hvc1`) encoding across all CPU tiers |
| `MEDIA_SERVER_CLEAN_LOCAL_HLS_AFTER_S3` | `true` removes worker-local temporary HLS chunks once final S3 `.hls/<hash>/` playlists are synced |

## 4. Image Tagging, Digest Pinning & Rollback Policy

- **CI Build:** Every PR and `main` push builds `Dockerfile` (`runtime` stage, `linux/amd64`), verifies `User=10001:10001`, inspects image env for secret/host-path leaks, and lints/renders [`deploy/helm/media-server/`](../deploy/helm/media-server/).
- **Immutable Release Policy:** Never deploy `:latest` in staging or production. Tag releases by `sha-<short>` and semver (`vX.Y.Z`), record the published `sha256:...` digest, and reference `@sha256:...` in deployment manifests (`values-staging.yaml` / EC2 Compose env).
- **Rollback:** Re-deploy the previous known-good immutable `@sha256:...` image digest (no forward-incompatible schema changes are permitted in Phase 1/2 pilots).
