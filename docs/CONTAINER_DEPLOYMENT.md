# Container Deployment Pilot

The Docker Compose and Helm setups are for isolated local development and a
Kubernetes pilot. They do not replace the Windows production services, mount
the production library by default, or migrate production PostgreSQL data.

## Docker Compose

Requirements: Docker Desktop using Linux containers and Compose v2.

From the repository root, run:

~~~powershell
docker compose up --build
~~~

Open http://localhost:8000. The API is bound to loopback only. Compose starts a
fresh PostgreSQL database and builds the React SPA into the Rust API image.
The default media directory is .docker/local-data/media; the transcode cache
and PostgreSQL data use separate named Docker volumes.

The default database password and application secret in compose.yaml are
development-only values. They are not copied into the image. The database
port is not published, and the API port is bound to 127.0.0.1. If you change
the deployment boundary, set MEDIA_DOCKER_DB_PASSWORD and
MEDIA_DOCKER_APP_SECRET to private values before starting it.

To choose a different local development media folder, set the path explicitly
before starting Compose:

~~~powershell
$env:MEDIA_DOCKER_MEDIA_PATH = 'C:/media-server-dev/media'
docker compose up --build
~~~

The server can upload, archive, and manage files under the configured media
root. Do not point this setting at D:\Flicks for the pilot. In Phase 3+,
Compose runs a one-shot `migrate` service (`media-server-api migrate`) once after
PostgreSQL is healthy, and starts `api` with `MEDIA_SERVER_RUN_MIGRATIONS=false`
(zero startup DDL); still keep `MEDIA_SERVER_DATABASE_URL` pointing strictly at
the isolated Compose database and never at production `MediaServerPG`.

Use docker compose down to stop the stack while preserving its named database
and cache volumes. docker compose down --volumes removes those named volumes;
the bind-mounted development media directory remains on the host.

Compose runs Linux FFmpeg software encoders alongside `mkvtoolnix` (`mkvmerge` /
`mkvextract`, installed in the `runtime` Debian Bookworm image) for single-pass
Matroska embedded subtitle extraction with single-flight background deduplication,
`202 Accepted` + `Retry-After` non-blocking polling, and automatic FFmpeg `-vn -an -dn`
fallback for non-MKV containers or hosts without MKVToolNix. The Windows D3D11/AMF hardware
transcode path is not active in these containers. Public TLS, LAN DLNA
discovery, and casting are not configured in this local-only setup.

### Embedded Subtitle System Dependency (`MKVToolNix`)

For ongoing Docker, CI, and Kubernetes builds:
- `Dockerfile` (`runtime` stage) installs `mkvtoolnix` (`apt-get install --no-install-recommends ... mkvtoolnix`) so containerized deployments match the Windows production host without extra volume mounts.
- `.github/workflows/ci.yml` (`backend` job) and `scripts/phase0/phase0-regression.ps1` install `mkvtoolnix` alongside `ffmpeg` so Linux CI and containerized regression suites exercise both `mkvextract` and the FFmpeg fallback path.
- Ensure `/cache/subtitles/embedded` remains writable (covered by the existing `/cache` mount and `UID/GID 10001` permissions) for `.part` staging and cached `.vtt` tracks.

## Container Runtime Alignment (2026-12-08 — PR #28 / `412d72d`)

All Docker (`Dockerfile`), Compose (`compose.yaml`), and Kubernetes/Helm container deployments are aligned with `main` (`412d72d`):

- **Runtime Toolchain Parity:**
  - Debian Bookworm `runtime` stage installs `mkvtoolnix` (`v74.0.0`) alongside `ffmpeg` (`5.1.9`) so containerized deployments use the same single-pass `mkvextract` (`SRT` -> `WebVTT`) + FFmpeg `-vn -an -dn` fallback, `clean_vtt_header()` deduplication, single-flight batch registry (`EMBEDDED_BATCH_JOBS`), and `202 Accepted` (`Retry-After: 5`) polling as the Windows host (`MKVToolNix v103.0.0`).
- **HLS Fast-Path Seek Previews (`/cache/hls` -> `/cache/previews`):**
  - `PreviewService::ensure_thumbnail_target_with_hls()` inspects cached HLS quality directories (`/cache/hls/<hash>/<tier>/` ordered `720p -> 1080p -> 1440p -> 2160p`) before touching `/media` source containers, extracting frames with `-an -sn -dn`, `.kill_on_drop(true)`, and `TempFileGuard` cleanup.
  - Web SPA (`PlayerSeekbar.tsx`) pairs this with `80ms` hover debouncing (`PREVIEW_DEBOUNCE_MS = 80`) and `AbortController` `Blob` caching (`MAX_PREVIEW_BLOB_CACHE = 64`), matching the Flutter client's `80ms` debounce.
- **MSE Chunk Yield (`0.96`), `elst` & 2-Pass `tfdt` Repair (`repair-hls` CLI):**
  - `ChunkTranscodeService::chunk_output_ok()` enforces `MIN_FULL_CHUNK_DURATION = 30.0` and `MIN_FULL_CHUNK_YIELD_RATIO = 0.96` so partial/truncated chunks are rejected and re-encoded.
  - Fresh chunks strip duplicate chunk-offset `elst` empty edits (`repair_init_chunk_elst()`) and enforce a `(chunk_start_time - 0.5).max(0.0)` timestamp floor in `stamp_chunk_segments_tfdt()`.
  - When upgrading existing persistent `/cache` volumes from pre-`412d72d` builds, run the one-shot idempotent repair CLI while the API container is stopped (or before rollout):

~~~powershell
# Docker Compose persistent volume upgrade
docker compose run --rm api repair-hls

# Kubernetes / Helm pod upgrade (against mounted /cache PVC)
kubectl exec deploy/media-server -- /usr/local/bin/media-server-api repair-hls
~~~

  - `repair-hls` runs `repair_all_hls_caches()` (`repair_all_init_chunk_elsts()` + 2-pass monotonic `repair_cached_video_tfdt()` for both unstamped audio/video tracks and legacy `12288`-mis-stamped segments + playlist rebuild).
- **Literal `+` Preservation in Transcode URLs & Android APK Updates (`v1.4.15`):**
  - `routes::ops::jobs::percent_decode()` preserves literal `+` in URL path segments (e.g., `HDR10+`) for `/api/transcode/start/*` and `/api/transcode/jobs/*`.
  - Production APK `v1.4.15` (`versionCode: 161`) is published on the host at `updates/production/`; containerized deployments wishing to serve APK updates must mount that directory and set `MEDIA_SERVER_UPDATES_DIR` (images exclude binary `.apk` artifacts by default).
- **Verified Docker Alignment (`2026-12-08`):**
  - Built `docker build --target runtime -t media-server:ci-aligned .` (`mkvextract v74.0.0`, `ffmpeg 5.1.9`).
  - Executed isolated Compose smoke test (`-p media-server-smoke`, `MEDIA_DOCKER_HTTP_PORT=18000`, disposable `.docker/smoke-media` MKV with embedded SRT): `/readyz` returned `200`, `/api/subtitles/smoke_test.mkv` returned `200 OK` (`embedded_2.vtt`), and `/seek-preview/smoke_test.mkv/thumb_00000.jpg` returned `200` (`7,633` bytes), followed by full `down -v` cleanup.
  - GitHub Actions PR [#28](https://github.com/anis7t/anis-home-media-server/pull/28) passed `Container Image & Helm Contract` (`3m 58s`) alongside Rust, React, Flutter, and Gitleaks checks.

## AWS EC2 Staging Pilot & Burst Transcode Worker (`2026-12-14`, PRs #31–#39)

Live cloud staging infrastructure is provisioned in `ap-southeast-2` via [`infra/aws-pilot/`](../infra/aws-pilot/) (`staging.anisparvez.in`) while preserving local Windows services untouched:

- **EC2 API Host (`t3.small`, `40 GB` root EBS + `150 GB` `/opt/media-server/cache` `gp3` EBS):**
  - Runs Docker Compose (`postgres:18.4-bookworm`, one-shot `migrate`, `media-server-api` with `MEDIA_SERVER_RUN_MIGRATIONS=false` and `MEDIA_SERVER_RUN_TRANSCODE_WORKER=false`, and `caddy:2-alpine` HTTPS + edge `basic_auth`).
  - Backed by immutable `linux/amd64` images built in GitHub Actions ([`.github/workflows/ecr-release.yml`](../.github/workflows/ecr-release.yml)) via OIDC (no static AWS keys in GitHub Secrets).
- **S3 Library Storage, Parallel Uploads & Pre-Seeded HLS (`media-server-pilot-media-8ff2bf28`):**
  - Full `31`-film / `21`-subtitle library (`90.43 GiB`) synced to S3 alongside `20/20` pre-seeded Windows AMF HLS caches unpacked onto the `150 GB` `/cache` EBS volume (`105 GB` used / `35 GB` free).
  - Direct-to-S3 Presigned Multipart Upload (PR #35, `a43572d`) uploads `16 MiB` parts across `4` concurrent XHR `PUT` streams directly to S3 (`~20.1 MB/s` verified on a `2.13 GB` `.mkv`, vs `~1.5 MB/s` sequential single-stream through Caddy/Axum).
- **Extracted Burst Transcode Microservice (`media-server-transcode-worker`, PRs #36, #38–#39):**
  - `media-server-api` invokes `ec2:StartInstances` (`burst_worker.rs`) whenever a job enters `transcode_jobs`, waking the persistent stoppable Spot `c7i.8xlarge` worker (`32` Intel Xeon vCPUs, `64 GiB` RAM, `20 GB` gp3 EBS).
  - The worker pulls the pinned `/media-server-pilot/IMAGE_REF` tag, claims `transcode_jobs` over SG-restricted `:5432` Postgres, encodes `8` concurrent 10-bit HEVC (`libx265`, `main10`, `yuv420p10le`, `hvc1`) chunk pipelines capped at `4` FFmpeg/x265 threads each (`373%–390%` CPU per worker, ~30s per 60s chunk per slot), publishes `.hls/<hash>/...` to S3 (with S3-backed chunk resume and shutdown re-queueing), and stops itself after `600s` idle.
  - `/hls/*` on `media-server-api` serves pre-seeded EBS caches directly and falls back to S3 playlists + `302` presigned S3 segment redirects for burst-transcoded titles.
- **CloudFront OAC Distribution (`2026-12-15`):** Provisioned `EAIPNP7GJLR55` (`d1xmetl6g5cupf.cloudfront.net`) with OAC (`E2FN9HQ7OXUVT8`), key pair `K1VHNODUQD38YU`, S3 `AllowCloudFrontOACRead` bucket policy, and `/opt/media-server/secrets/cf-private.pem` staged on `i-07d48c296711f6d44` (`Deployed`, `/readyz` `200`, unsigned CloudFront `403`).

## Hyderabad Staging Pilot Migration (`2026-12-22`, `ap-south-2c`)

The active staging pilot migrated from Sydney (`ap-southeast-2`) to **Hyderabad (`ap-south-2c`)** under Terraform workspace `hyderabad` (`project_name = "media-server-pilot-hyd"`). Sydney remains stopped standby until Hyderabad is verified end to end and the owner explicitly signs off.

- **Topology:**
  - Host `media-server-pilot-hyd-host` (`i-0af28b65daffb479e`, `t3.small`, On-Demand, public IP `16.112.84.80`) with `150 GiB` `gp3` cache EBS `vol-0e85391e51c465eae`.
  - Worker `media-server-pilot-hyd-worker` (`i-0050fe27548f76357`, `c7i.8xlarge` Spot `$0.1522/hr` in `ap-south-2c`, `8` concurrent 10-bit `libx265` pipelines × `4` threads, `preset=veryfast`, `MEDIA_SERVER_IDLE_EXIT_SECS=600`, `MEDIA_SERVER_CLEAN_LOCAL_HLS_AFTER_S3=true`).
  - S3 `media-server-pilot-hyd-media-801801e0` (`34` videos / `95.77 GiB` + sidecars; `.hls/*` excluded from the cross-Region copy); ECR `025579956958.dkr.ecr.ap-south-2.amazonaws.com/media-server-pilot-hyd` (active digest `sha256:8a0dd2f87faa58a7fc29981015078ff9d0fdddc502511330b9edc1c8a8de1065`, contains PR #59 + #60); CloudFront `EUMYSK7MABTP6` / `d21qh1yci6epq3.cloudfront.net` (key pair `KZV0L4PO9LIIL`); SSM `/media-server-pilot-hyd/{IMAGE_REF, MEDIA_SERVER_SECRET, POSTGRES_PASSWORD}`; log groups `/media-server-pilot-hyd/{api,worker}`.
  - Postgres migrated (`34` movies, `1` user). Standard Spot vCPU quota in `ap-south-2` is `32.0` (exact fit for one `c7i.8xlarge`).
- **Recent fixes deployed in the active image:**
  - PR #59 (`00f7fb7`): exact source FPS preservation (`avg_frame_rate` preference, `-fps_mode passthrough`, post-encode `verify_output_frame_rate()` logging `FPS verified` / `FPS MISMATCH`).
  - PR #60 (`274d8f8`): `.gitattributes` LF enforcement for `*.sh` / `*.tftpl`; CPU chunk timeout raised from `180s` to `900s`.
  - PR #62 (`e3476f5`, open with all CI checks green): `--no-healthcheck` on the worker container and `Type=simple` for `media-server-worker.service`. Applied live to the Hyderabad worker; `systemctl daemon-reload` restarted the container, re-queued job `#115`, and job `#114` resumed from S3 chunks.
- **70-job 10-bit `libx265` HLS retranscode (snapshot `2026-12-22 ~16:53 IST`):** `45 completed / 1 running / 24 queued / 0 failed` (`64.3%`); running job `#114` *The Odyssey (2026)* `hls:2160p`, next queued `#115` `hls:1440p`. CloudWatch `/media-server-pilot-hyd/worker` showed `FPS verified` = `45`, `FPS MISMATCH` = `0`, `could not probe` = `0`, `timed out` = `0`; `68` historical `failed` lines across jobs `71`, `108`, `114`, `115` were all retried/requeued. Independent `ffprobe -count_frames` spot-checks: *28 Days Later* `1080p` `24000/1001` fps / `1439` frames; *Coyote vs. Acme* `1080p` `24/1` fps / `1440` frames; *The Odyssey* `2160p` `24000/1001` fps / `1439` frames; interrupted `1440p` attempt `24000/1001` fps / `1439` frames (final `1440p` re-check pending job completion).
- **Open items:** finish and audit all 70 jobs; verify worker auto-stop after `600s` idle; merge PR #62 (requires approval); cut `staging.anisparvez.in` A record from Sydney `15.134.23.57` to `16.112.84.80` and verify HTTPS/`/readyz`/login/catalog/direct play/HLS `720p`–`2160p`/CloudFront signed URLs; commit the uncommitted optional `availability_zone` change in `infra/aws-pilot/main.tf` + `variables.tf` in a separate infra PR; decommission Sydney only after explicit sign-off.
- **Safety:** never touch `moss-comfyui-host-2x` (`i-0cd860b5aa0e61cfd`) or `vol-0aebc09668b6c1f4b`. Local gitignored `infra/aws-pilot/hyderabad.tfvars` and `terraform.tfstate.d/hyderabad/` must not be lost. Full takeover context: [`Handoffs/2026-12-22_16-53_antigravity.md`](../Handoffs/2026-12-22_16-53_antigravity.md).

## Kubernetes with Helm

The chart is at deploy/helm/media-server. Setup steps, secret keys, image
loading notes, storage values, and local port forwarding are in the
[Helm pilot README](../deploy/helm/media-server/README.md).

The chart creates a new PostgreSQL 18 StatefulSet and PVCs for the pilot media
directory and cache. It does not include an Ingress or TLS configuration;
access is through kubectl port-forward until a cluster-specific ingress is
chosen. Keep the API at one replica because each process starts background
scanner, transcode, and maintenance workers.

## Phase 0 verification (2026-12-06 — Realigned with `main`)

**Status: all 15 Phase 0 automated gates passed on commit `c187e4d` (with a post-run summary-serialization fix in `scripts/phase0/phase0-regression.ps1`).**

Following the realignment of `codex/container-phase-0` with `main` (`4f7f7a3`), `.\scripts\phase0\phase0-regression.ps1` was executed on Docker Desktop (`linux 29.9.2`, Kubernetes `v1.36.1`, `docker-desktop` context) using an isolated clean source snapshot and `--no-cache` image builds (`node:24-bookworm-slim` + `rust:1.88-bookworm`, runtime `USER 10001:10001`, `MEDIA_SERVER_GPU_LOG_DIR=/tmp/gpu-logs`, and `MEDIA_SERVER_REQUIRE_HWINFO_FOR_4K=false`):

1. `[PASS]` Rust formatting (`cargo fmt --all --check`) and Helm lint/template (`helm lint`, `helm template`).
2. `[PASS]` Compose defaults, loopback publication (`127.0.0.1`), private PostgreSQL, isolated `.docker/local-data/media` bind, and secret overrides.
3. `[PASS]` Cache-independent `--no-cache` builds (`runtime`, `phase0-oauth-api`, `phase0-oauth-mock`) and image layer/config secret inspection.
4. `[PASS]` Default image OAuth disabled/enabled configuration and private PostgreSQL.
5. `[PASS]` Flutter Android API contract probe (`scripts/probe_android_api.py`) against disposable Compose service.
6. `[PASS]` Compose E2E: scan, byte-range direct play, `720p` CPU HLS transcode + outputs, subtitles, seek preview, authenticated upload/abort/archive, 5× active-FFmpeg graceful shutdown + orphan check, and PostgreSQL container recreation persistence.
7. `[PASS]` Gitleaks scan of clean source snapshot (`zricethezav/gitleaks:latest`).
8. `[PASS]` Linux Rust unit & integration tests (`rust:1.99-bookworm` + disposable `postgres:17-alpine`) and `cargo clippy --all-targets -- -D warnings`.
9. `[PASS]` React `typecheck`, `oxlint`, `vitest`, and `vite build`.
10. `[PASS]` Flutter `pub get`, `flutter analyze`, and unit/widget tests.
11. `[PASS]` Disposable Rust test database cleanup.
12. `[PASS]` Run-scoped images imported into isolated local Kubernetes `containerd` store.
13. `[PASS]` Isolated Helm/Kubernetes readiness, `UID/GID 10001`, API-only Service selection, `readOnlyRootFilesystem: true` (`/media`, `/cache`, `/tmp` writable, `/app` read-only), OAuth allowlist enforcement, active-FFmpeg pod termination + job reconciliation, media/cache/PostgreSQL PVC persistence, and log secret scan.
14. `[PASS]` Pre-existing local Compose (`mediaserver`) and Helm (`media-server`) baseline preserved unchanged.
15. `[PASS]` Run-scoped Compose, Kubernetes, image, database, network, and `E:\tmp\media-server-phase0-*` temp resources removed.

*Note:* During the `c187e4d` run, `powershell.exe` stalled on the final `ConvertTo-Json -Depth 12` call after all 15 `[PASS]` gates and cleanup completed because PowerShell 5.1 `Get-Content` attaches `PSDrive`/`PSProvider` NoteProperties to strings. Those 5 summary lines in `scripts/phase0/phase0-regression.ps1` were subsequently cast to plain `[string]`s and verified with `ConvertTo-Json -Depth 12`.

### Phase 0 exit-criteria tracking

| Criterion | Current evidence | State |
|---|---|---|
| Clean, cache-independent image build from a clean checkout | Automated `--no-cache` build of clean snapshot passed in `phase0-regression.ps1` (`c187e4d`) with zero secrets/host paths in layers. | Verified (`2026-12-06`) |
| Isolated Compose startup, health, database recreation, and persistence | Verified by `phase0-regression.ps1` Compose E2E gate (`2026-12-06`) with private PostgreSQL recreation persistence. | Verified (`2026-12-06`) |
| Scan, direct-play byte range, CPU HLS transcode and outputs, subtitle, and seek preview | Verified by `phase0-regression.ps1` Compose E2E gate (`720p` quality floor, `2026-12-06`) + Android API contract probe. | Verified (`2026-12-06`) |
| Helm lint/render, local rollout, API-only Service selection, readiness, and PostgreSQL persistence after API restart | Verified by `phase0-regression.ps1` Kubernetes gate (`docker-desktop`, `readOnlyRootFilesystem: true`, PVC persistence across API and Postgres pod replacement, `2026-12-06`). | Verified (`2026-12-06`) |
| Active FFmpeg shutdown and child cleanup | Verified across 5× Compose shutdown repetitions and Kubernetes API pod deletion during active FFmpeg transcode (`2026-12-06`). | Verified (`2026-12-06`) |
| Authenticated upload/archive and positive authentication path | Verified via feature-gated `phase0-oauth-mock` in both Compose and Helm (`phase0-admin` allowed, `phase0-viewer` and anonymous denied `403`, `2026-12-06`). | Verified (`2026-12-06`) |
| Repeatable automated container regression suite | Executed `scripts/phase0/phase0-regression.ps1`: 15/15 gates passed (`c187e4d`); post-run PowerShell 5.1 `[string]` cast fix applied for `ConvertTo-Json` summary output. | Verified (`2026-12-06`) |
| Secret, production-path, and authorization negative regressions | Verified by Gitleaks container scan, image/Compose/Helm credential scans, anonymous/viewer `403` assertions, and baseline preservation checks (`2026-12-06`). | Verified (`2026-12-06`) |

## Phase 0 verification (2026-11-04 — Initial Manual Pilot)

The earlier manual pilot was run on Docker Desktop 4.98.0 / Engine 29.9.2. Docker's WSL
disk image is at `E:\DockerData\DockerDesktopWSL`; the previous C: copy was
removed by Docker Desktop after the move. The Compose API used loopback port
18001 because host port 8000 was unavailable. The default media bind resolved
to `.docker/local-data/media` and did not include the production library.

- The Linux image built successfully. Its final image size was 795,363,433
  bytes (about 759 MiB). The server listened within 0.5 seconds of process
  start, and Compose reported it healthy within 20 seconds. PostgreSQL schema
  setup and pool verification completed during startup.
- Both Compose services reached healthy status. A dedicated marker row and two
  scanned movie rows remained after forcibly recreating the Compose PostgreSQL
  container; the named volume was preserved.
- Two disposable clips were scanned with no scanner errors. The MP4 direct-play
  request returned HTTP 206 for `bytes 0-1023/86838`. Its media-info response
  reported H.264 direct play. A local SRT sidecar was listed and streamed as
  WebVTT; seek-preview metadata and a JPEG thumbnail were returned successfully.
- A six-second Matroska clip completed an HLS CPU transcode. The worker reported
  complete coverage, the progress file ended, and the master playlist, 360p
  playlist, initialization segment, and media segment each returned HTTP 200.
  FFmpeg reported `speed=1.00x`. The worker's claim-to-completion interval was
  about 1.84 seconds for this small sample.
- The API process ran as UID/GID 10001. The Compose `/media`, `/cache`, and
  `/tmp` paths were writable. Compose enables an init process and a four-minute
  stop grace period; the Helm API pod uses UID 10001, read-only root filesystem,
  mounted writable paths, and the same 240-second grace period.
- Graceful shutdown was exercised with a five-minute transcode actively running
  (FFmpeg was confirmed in the container process list). Compose delivered the
  stop signal; the API logged graceful shutdown and the container stopped in
  about 4.2 seconds, well inside its grace period. After restarting the API,
  its health check passed and no FFmpeg child process remained. The interrupted
  long-running sample job was a disposable local test and is not evidence of
  resumable transcode-job recovery.
- The Docker Desktop Kind cluster (`docker-desktop`, one node, Kubernetes
  1.36.1) reached Ready. Helm lint and rendering passed. The first rollout
  exposed an API Service selector that also matched the Postgres pod; the chart
  now labels API pods with `app.kubernetes.io/component: api` and selects that
  component. The upgraded release reached Ready, all PVCs bound, port-forwarded
  health returned healthy, and a marker row in the Helm PostgreSQL PVC remained
  after deleting and recreating the API pod.

When running on a host where port 8000 is occupied, set
`MEDIA_DOCKER_HTTP_PORT` and set `MEDIA_DOCKER_PUBLIC_BASE_URL` to the same
loopback origin before enabling OAuth.

## Current limitations

- The Linux containers use software CPU encoders (`libx264` 8-bit by default; opt-in 10-bit `libx265` via `MEDIA_SERVER_CPU_HEVC_10BIT=true`). Cloud `G`/`VT` GPU instances (`L-DB2E81BA = 0` in `ap-southeast-2`) await an AWS Support quota increase; high-throughput cloud transcoding currently uses the persistent stoppable Spot `c7i.8xlarge` CPU burst worker (`8` chunk workers × `4` threads).
- DLNA discovery and cast playback depend on LAN networking (`hostNetwork` / home server) rather than cloud EC2 hosts.
- The image excludes Android APK update artifacts unless `MEDIA_SERVER_UPDATES_DIR`
  is explicitly mounted or `updates/<channel>/` is placed under `MEDIA_SERVER_BASE_DIR`.
- Storage sizes and storage classes in the Helm values are pilot defaults.
  Choose production-grade storage and backup procedures before moving data.
- API replicas still default to `1` (`Recreate` strategy) while `ScanService`,
  `TranscodeSweeperService`, and `StorageService` stay in `media-server-api`; transcode execution (`TranscodeWorker`) is extracted into `media-server-transcode-worker` when `MEDIA_SERVER_RUN_TRANSCODE_WORKER=false`.
