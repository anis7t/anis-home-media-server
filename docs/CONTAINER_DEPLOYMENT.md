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

- The Linux containers use CPU transcoding. Preserving the current AMD AMF /
  D3D11 GPU path requires a separate runtime and hardware support decision.
- DLNA discovery and cast playback depend on LAN networking that is not set up
  by this pilot.
- The image excludes Android APK update artifacts unless `MEDIA_SERVER_UPDATES_DIR`
  is explicitly mounted or `updates/<channel>/` is placed under `MEDIA_SERVER_BASE_DIR`.
- Storage sizes and storage classes in the Helm values are pilot defaults.
  Choose production-grade storage and backup procedures before moving data.
- API replicas still default to `1` (`Recreate` strategy) until Phase 5 moves
  the background scanner, transcode worker, sweeper, and cache maintenance loops
  out of `media-server-api` into separate worker containers; schema DDL is
  already separated into `media-server-api migrate` (Phase 3) with `MEDIA_SERVER_RUN_MIGRATIONS=false`.
