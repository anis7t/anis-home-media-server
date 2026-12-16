---
name: mediaserver-architecture
description: Comprehensive architecture, codebase map, module responsibilities, operational how-tos, verification commands, and deployment workflows for Anis' Media Server (Rust/Axum + React 19 + PostgreSQL 18.4 + Flutter + AWS Pilot). Read this before making cross-cutting changes or onboarding an AI agent to e:\MediaServer.
---

# Anis' Media Server — Agent Architecture & Codebase Skill

## 1. System Architecture at a Glance

Anis' Media Server (`anis7t/media-server`) is a **100% native Rust/Axum** media server with a **React 19 SPA**, **PostgreSQL 18.4**, a **Flutter/Fire TV client**, and an **AWS Staging Pilot**. Legacy Flask/Waitress/SQLite code is permanently retired.

```text
Clients: Web Browser (React 19 SPA) / Android & Fire TV (Flutter)
   │
   ├── Local Windows Host (E:\MediaServer)
   │     ├── Caddy :443/:80 (MediaServerCaddy NSSM) -> http://127.0.0.1:8000
   │     ├── Rust Axum Server :8000 (MediaServerRust NSSM)
   │     │     ├── Serves web/dist/ SPA + /api/*, /media/*, /hls/*, /subtitles/*, /poster/*, /auth/*
   │     │     ├── Dual-GPU Chunked fMP4 Transcoder (RX 560X dx11:1 + Vega 8 dx11:0)
   │     │     └── PostgreSQL 18.4 (MediaServerPG :5432)
   │     └── Self-Hosted MCP Server :8787 (MediaServerMCP -> Cloudflare Tunnel mcp.anisparvez.in)
   │
   └── AWS Staging Pilot (ap-southeast-2, infra/aws-pilot/)
         ├── API EC2 (t3.small): Caddy HTTPS + Postgres 18.4 + migrate + media-server-api
         ├── Burst Worker EC2 (c7i.8xlarge Spot): auto-woken via burst_worker.rs, auto-stops on idle
         ├── Private S3 Bucket + CloudFront OAC (signed URLs)
         └── Amazon ECR (media-server-pilot, immutable sha-<short> tags via GitHub OIDC)
```

---

## 2. Codebase Responsibility Map ("What Lives Where")

### 2.1 Rust Backend (`rust/src/`)

| Path | Responsibility | Key Modules |
|---|---|---|
| `rust/src/main.rs`, `lib.rs`, `config.rs`, `db.rs`, `error.rs`, `phase0_oauth_mock.rs`, `test_support.rs` | Server bootstrap, env config, SQLx Postgres pool, error mapping, test harnesses | `AppState`, router composition |
| `rust/src/transcode_worker_main.rs` | Standalone burst transcode worker binary (used on AWS Spot worker) | Headless job consumer |
| `rust/migrations/` | SQLx PostgreSQL schema migrations | `0001_initial_schema.sql`, `0002_retire_legacy_tokens_and_pin.sql` |
| `rust/src/models/` | Domain structs & DB row mappings | `catalog/` (`movie`, `progress`), `identity/` (`auth`, `audit`), `media_pipeline/` (`preview`, `subtitle`, `transcode`), `ops/` (`job`, `storage`, `system`, `upload`) |
| `rust/src/routes/catalog/` | Movie catalog, artwork/assets, watch progress, library scan triggers | `movies.rs`, `assets.rs`, `progress.rs`, `scan.rs` |
| `rust/src/routes/media_pipeline/` | Playback & streaming endpoints | `media.rs` (RFC 7233 byte-range), `hls.rs`, `transcode.rs`, `subtitles.rs`, `preview.rs`, `media_info.rs` |
| `rust/src/routes/identity/` | Auth, Google OAuth, Admin PIN, devices, QR sign-in | `auth.rs`, `admin.rs`, `devices.rs`, `qr_auth.rs` |
| `rust/src/routes/casting/` | Cast device discovery & playback control | `cast.rs` |
| `rust/src/routes/ops/` | Health/readiness, jobs, uploads, storage, telemetry, SPA fallback | `health.rs`, `jobs.rs`, `upload.rs`, `storage.rs`, `system.rs`, `app_dist.rs`, `spa.rs` |
| `rust/src/services/catalog/` | Movie queries, artwork/asset serving, watch progress, S3 media access, path resolution, native scanner | `movie_service.rs`, `asset_service.rs`, `progress_service.rs`, `s3_media.rs`, `path_resolver.rs`, `scan_service.rs`, `tmdb_artwork.rs`, `scanner/` (`engine.rs`, `parser.rs`, `tmdb_client.rs`, `models.rs`) |
| `rust/src/services/media_pipeline/` | Transcoding, GPU telemetry, HLS assembly, seek previews, subtitles | `chunk_transcode.rs`, `transcode_worker.rs`, `transcode_sweeper.rs`, `hls_service.rs`, `gpu_service.rs`, `gpu_thermal.rs`, `probe_service.rs`, `range_service.rs`, `preview_service.rs`, `subtitle_service.rs` |
| `rust/src/services/identity/` | Session/token validation, audit trail, device tracking | `auth_service.rs`, `audit_service.rs`, `device_service.rs` |
| `rust/src/services/casting/` | Cast protocol, discovery, transport, DLNA | `cast_discovery.rs`, `cast_control.rs`, `cast_proto.rs`, `cast_registry.rs`, `cast_transport.rs`, `cast_origin.rs`, `dlna_service.rs` |
| `rust/src/services/ops/` | AWS burst worker wakeup, upload lifecycle, storage & system stats | `burst_worker.rs`, `job_service.rs`, `upload_service.rs`, `storage_service.rs`, `system_service.rs` |

### 2.2 React 19 Frontend (`web/src/`)

Built with Vite + TypeScript into `web/dist/`, served directly by Axum (`routes/ops/spa.rs`).

| Path | Responsibility |
|---|---|
| `web/src/app/` | `AppRoutes.tsx`, `AppShell.tsx` (top-level layout & navigation shell) |
| `web/src/auth/` | `AuthProvider.tsx`, `authContext.ts`, `authEvents.ts` |
| `web/src/components/` | Shared UI (`MovieCard.tsx`, `MovieGrid.tsx`, `PosterImage.tsx`, `LoginScreen.tsx`, `QrSignInPanel.tsx`, `AdminPinSignInModal.tsx`, `brand/BrandIntroOverlay.tsx`) |
| `web/src/hooks/`, `web/src/lib/`, `web/src/test/` | Shared React hooks, API/capability/intro libraries (`lib/api/`, `lib/capabilities/`, `lib/intro/`), test helpers |
| `web/src/features/library/` | `LibraryPage.tsx`, `HeroSpotlight.tsx`, `ActiveTranscodes.tsx` |
| `web/src/features/media-details/` | `MovieDetailsPage.tsx`, `CastRail.tsx` |
| `web/src/features/playback/` | `PlayerPage.tsx`, `PlayerSeekbar.tsx`, `PlayerPreloader.tsx`, `PlayerSettingsMenu.tsx`, `NerdStatsHud.tsx`, `QualitySelectorModal.tsx`, `SubtitleSettingsModal.tsx`, `ShortcutsModal.tsx`, `SeekRipples.tsx`, `TranscodeCard.tsx`, `TranscodeGate.tsx`, `useSubtitles.ts`, `playbackLabels.ts`, `CastBar.tsx`, `CastModal.tsx`, `hlsCodecFilter.ts` |
| `web/src/features/manage/` | `ManagePage.tsx` + `components/` (`AdminAccessGate`, `AdminPinModal`, `DeleteConfirmationModal`, `InventoryList`, `OrphanedCacheAudit`, `StoragePoolHud`, `RetentionPolicyCard`) |
| `web/src/features/transcodes/`, `upload/`, `remote-login/` | `TranscodeDashboardPage.tsx`, `MediaUploadModal.tsx` (`uploadApi.ts`, `useMediaUpload.ts`), `RemoteLoginPage.tsx` |
| `web/src/features/devices/` | `DevicesPage.tsx` (Chromium Client Hints, active/offline heartbeats) |
| `web/src/features/account/`, `download/`, `manual/` | Account settings, offline download page, user manual |

### 2.3 Flutter Client (`flutter_client/lib/`)

Android & Fire TV Stick 4K client sharing `/api/*` contracts with the Rust backend.

- `flutter_client/lib/app/` — App bootstrap, routing, theme
- `flutter_client/lib/core/` — API client, storage, shared utilities
- `flutter_client/lib/features/` — `intro/` (canonical opening sequence + `intro-theme.wav`), `home/`, `library/`, `player/`, `cast/`, `devices/`, `auth/`, `admin/`, `settings/`, `shell/`, `connection/`, `updater/`

### 2.4 Infrastructure, CI/CD & Tooling

| Path | Responsibility |
|---|---|
| `Dockerfile` | Multi-stage `linux/amd64` runtime image (non-root user `10001:10001`, embeds `media-server-api` + `media-server-transcode-worker` + `web/dist/`) |
| `.github/workflows/ci.yml` | 5-job PR/main CI: `Rust Backend (Axum)`, `React 19 Frontend (SPA)`, `Flutter Client (Android / TV)`, `Secrets & Security Scan` (Gitleaks), `Container Image & Helm Contract` |
| `.github/workflows/ecr-release.yml` | Manual `workflow_dispatch` build & keyless OIDC push (`sha-<short>`) to Amazon ECR |
| `.github/workflows/codeql.yml` | Automated CodeQL security scanning |
| `infra/aws-pilot/` | Terraform for AWS staging (`main.tf`, `variables.tf` — defaults `aws_region = "ap-south-1"`, active pilot uses `ap-southeast-2`; `burst_worker_instance_id` populated post-apply; `outputs.tf`, `user_data.sh.tftpl`, `worker_user_data.sh.tftpl`, `README.md`) |
| `tools/mcp-repo-server/` | Self-hosted Streamable HTTP MCP server (`server.py`, `security.py`, `runner.py`, `install_service.ps1`, `start/stop/restart_services.ps1`) |

---

## 3. Core Subsystem How-Tos

### 3.1 How Playback & Transcoding Work
1. **Direct Play:** Browser/TV requests `/media/...` -> `routes/media_pipeline/media.rs` + `range_service.rs` serve RFC 7233 byte ranges (or CloudFront/S3 signed URLs in AWS mode via `s3_media.rs`).
2. **Chunked HLS Transcoding:** When transcoding is needed (e.g., HEVC MKV), `transcode_worker.rs` + `chunk_transcode.rs` split the timeline into chunks:
   - Locally: dispatches across RX 560X (`dx11:1`) and Vega 8 (`dx11:0`).
   - In AWS Pilot: `MEDIA_SERVER_RUN_TRANSCODE_WORKER=false` on the `t3.small` API host; `burst_worker.rs` wakes the `c7i.8xlarge` Spot worker via `ec2:StartInstances`, which runs `8` concurrent 10-bit `libx265` pipelines (`4` threads each) and uploads `.hls/<hash>/` to S3.
   - `hls_service.rs` enforces `#EXT-X-START:TIME-OFFSET=0` and `#EXT-X-PLAYLIST-TYPE:EVENT` while active so clients don't jump to the live edge.

### 3.2 How Library Scanning Works
- `routes/catalog/scan.rs` triggers `services/catalog/scan_service.rs`, which drives `services/catalog/scanner/engine.rs` (`parser.rs` + `tmdb_client.rs`) to index media files, fetch TMDb metadata/artwork, and upsert into PostgreSQL.

### 3.3 How to Verify Changes Locally

**Tier 1 — Fast-Path (Default before committing):**
```powershell
cargo test --manifest-path rust/Cargo.toml -- --test-threads=1
npm --prefix web run test
npm --prefix web run typecheck
cd flutter_client; flutter analyze; cd ..
```

**Tier 2 — Full CI Parity (Before major PRs or debugging CI):**
```powershell
cargo fmt --manifest-path rust/Cargo.toml --check
cargo clippy --manifest-path rust/Cargo.toml --all-targets -- -D warnings
cargo test --manifest-path rust/Cargo.toml -- --test-threads=1
cd web; npm run typecheck; npm run lint; npm run test; npm run build; cd ..
cd flutter_client; flutter analyze; cd ..
.\scripts\run_flutter_tests.ps1
gitleaks git --pre-commit
```

### 3.4 How to Build & Deploy to AWS ECR
- **Recommended (GitHub Actions OIDC):** Trigger `.github/workflows/ecr-release.yml` (`gh workflow run ecr-release.yml --ref main`), then update SSM `/media-server-pilot/IMAGE_REF` and run `docker compose -f compose.yaml up -d postgres migrate api` on the API EC2 host.
- **Direct Local Push (via MCP `build_and_push_ecr` or CLI):** Build `docker build --platform linux/amd64 --target runtime -t media-server-api:sha-<short> .`, verify `User == 10001:10001` and no baked secrets, `aws ecr get-login-password`, and `docker push`.

---

## 4. Non-Negotiable Invariants for AI Agents

1. **No Python/Flask Web Code:** Everything backend lives in `rust/src/`.
2. **Preserve `/api/*` Contracts:** Do not break Flutter/Fire TV JSON shapes.
3. **Protect `main`:** Develop on feature branches and open PRs; never force-push or hard-reset `main`.
4. **Secret Hygiene:** Never read, print, or commit `.env`, `secrets/`, `*.pem`, `*.key`, or `infra/aws-pilot/terraform.tfvars`.
5. **UI & Player Safety:** Portal all `position: fixed` modals to `document.body`; keep `#shell` isolated from page-transition transforms; honor `prefers-reduced-motion: reduce`; destructive modals (e.g. purge/delete) must never dismiss on backdrop click.
6. **Windows Process & Git Safety:**
   - **Never** call `os.kill(pid, 0)` in Python on Windows (`CTRL_C_EVENT == 0` kills the IDE/agent console group); use Win32 `OpenProcess` + `GetExitCodeProcess` or `tasklist`.
   - **Never** run `git reset --hard` or `git clean` if `.git/index` is truncated (`index file smaller than expected`); recover non-destructively with `rm -f .git/index && git reset`.
   - **Never** run commands that stall waiting for interactive credential prompts.

---

## 5. Common Issues & Fixes

| Symptom | Root Cause | Fix |
|---|---|---|
| **HLS stream skips to live edge or stalls mid-transcode** | Missing `#EXT-X-START:TIME-OFFSET=0` / `#EXT-X-PLAYLIST-TYPE:EVENT` or missing `-output_ts_offset` | Ensure `hls_service.rs` emits `EVENT` + `TIME-OFFSET=0` while active and `chunk_transcode.rs` passes monotonic `-output_ts_offset` + parses actual `#EXTINF` durations. |
| **Seek bar snaps back during scrubbing** | `timeupdate` overwrites `seek.value` while `v.seeking === true` | Guard `timeupdate` with `!isScrubbing && !v.seeking` and commit `v.currentTime` on pointer/change end. |
| **Range slider steals keyboard shortcuts (`Space`, `k`, `j`, `l`)** | `keydown` handler ignores all `input` elements | Guard only `input:not([type="range"])` and call `seek.blur()` on commit. |
| **`position: fixed` modal clipped inside page container** | Ancestor `transform`, `filter`, or `fadeIn` ending in `translateY(0)` | Portal modal to `document.body` (`createPortal`) and end entrance keyframes with `transform: none`. |
| **Mobile horizontal page pan / overflow** | `html` missing `overflow-x: hidden` or flex/grid children missing `min-width: 0` | Apply `overflow-x: hidden` on both `html` and `body`, and `min-width: 0; max-width: 100%` on grid/flex tracks. |
| **Public MCP URL returns `502` or `401`** | `MediaServerMCP` or `MediaServerCloudflared` stopped, or token mismatch | Run `.\tools\mcp-repo-server\restart_services.ps1` (Admin) and verify `MCP_BEARER_TOKEN` in `tools/mcp-repo-server/.env`. |
| **Terraform fails with `aws login` credentials** | `hashicorp/aws` doesn't read `~/.aws/config` `login_session` natively | Export short-term STS env vars via `aws configure export-credentials --profile ahms-aws-project --format env-no-export`. |

---

## 6. Debugging Practices

- **Backend & Service Logs:**
  - Rust API: Check NSSM logs configured for `MediaServerRust` or run `cargo run --manifest-path rust/Cargo.toml` locally with `RUST_LOG=debug`.
  - Health probes: `GET http://127.0.0.1:8000/healthz` / `/readyz`; MCP server: `GET http://127.0.0.1:8787/healthz`.
  - MCP tool audit trail: Inspect `tools/mcp-repo-server/logs/audit.jsonl` and `service-stderr.log`.
- **Database Inspection:** Connect to `MediaServerPG` on `127.0.0.1:5432` (never commit `.pgpass` or connection strings).
- **Android / Fire TV API Contract Guard:** After changing `/api/*` routes or response shapes, verify with `scripts/probe_android_api.py` and `flutter analyze`.
- **AWS Pilot:** Use AWS Systems Manager (SSM) Session Manager on the `t3.small` API host (`docker compose -f /opt/media-server/compose.yaml logs -f api`) rather than SSH.

---

## 7. Authoritative Docs to Refer To

| Document | When to Read |
|---|---|
| `docs/PROJECT_STATUS.md` | **Read first** before substantial work — current bugs, queue, and platform status |
| `docs/MIGRATION_STATUS.md` | Migration history & completion state (P0–P9, Slice 7E) |
| `docs/WINDOWS_SETUP.md` | Local Windows services (NSSM), AMD AMF dual-GPU, and PostgreSQL 18.4 setup |
| `docs/CONTAINER_DEPLOYMENT.md` | Docker runtime contract, CloudFront OAC, and AWS container deployment |
| `docs/MULTI_GPU_CHUNKED_TRANSCODING_PROPOSAL.md` | Dual-GPU chunked fMP4 transcoding architecture |
| `docs/OPENING_SEQUENCE.md` | Canonical spec (Part I) & divergence ledger for the brand intro overlay |
| `docs/REMOTE_ACCESS_CLOUDFLARE_TUNNEL.md` | Named Cloudflare Tunnel (`dccb29d4-1a41-4452-819e-34df85d6338d`) & `anisparvez.in` DNS |
| `infra/aws-pilot/README.md` | AWS staging pilot variables, Spot worker, and ECR deployment commands |
| `tools/mcp-repo-server/README.md` | Self-hosted MCP server configuration and `gemini.google.com` setup |
| `Handoffs/` | Chronological session handoffs (`YYYY-MM-DD_HH-MM_<agent>.md` in IST) |
