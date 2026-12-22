# Project Status, Completed Work, Bugs & Hosting Requirements

Last reviewed: 2026-12-22
Repository: `anis7t/anis-home-media-server`
Working branch: `docs/hyderabad-staging-pilot-status` (following `main` through `c06e34b`, PRs #52–#62; PR #62 open)

---

## 2026-12-22 — Hyderabad Staging Pilot Migration, 70-Job 10-bit HLS Retranscode & Recent PRs (#59–#62)

- **Recent PRs:**
  - **PR #62 (OPEN, all CI checks green, unmerged):** `fix(infra): disable API healthcheck on transcode worker and use Type=simple` (`e3476f5`) — adds `--no-healthcheck` to the shared-image worker container in `infra/aws-pilot/worker_user_data.sh.tftpl` (the worker does not listen on `:8000`, so the inherited API `HEALTHCHECK` marked it unhealthy) and changes `media-server-worker.service` from `Type=oneshot` to `Type=simple`. Applied to the live Hyderabad worker as well; `systemctl daemon-reload` terminated the running `docker run` client, the container restarted at `2026-12-22T11:22:03Z`, job `#115` was re-queued, and job `#114` resumed from S3 chunks. **Do not merge without explicit approval.**
  - **PR #61 (merged):** OpenCode CLI `2.6.6` parity, AWS recovery docs, and MCP remediation (see section below).
  - **PR #60 (merged):** `fix(infra,transcode): enforce LF templates and raise CPU chunk timeout to 900s` — `.gitattributes` enforces LF on `*.sh`/`*.tftpl`; `GpuBackend::Cpu` chunk timeout raised from `180s` to `900s`.
  - **PR #59 (merged):** `fix(transcode): preserve exact source frame rate in HLS caches` — `probe_service.rs` parses/prefers `avg_frame_rate`, `transcode_worker.rs` passes `-fps_mode passthrough`, and post-encode `verify_output_frame_rate()` logs `FPS verified` / `FPS MISMATCH` against `chunk_0.m3u8`.
  - Earlier merged PRs: #58 (walkthrough, `1.4.18` metadata, MCP tooling), #57 (production APK `1.4.18`, `versionCode 167`), #56 (Vite bump), #55 (first background scan immediately after `initial_delay`), #54 (Fire TV focus, subtitle tests, `run_flutter_test`), #53 (MIT license/third-party notices), #52 (MCP Android build timeout and NSSM SDK env/docs).
- **Hyderabad staging pilot (`ap-south-2c`, Terraform workspace `hyderabad`, `project_name = "media-server-pilot-hyd"`):**
  - **Host:** `media-server-pilot-hyd-host` (`i-0af28b65daffb479e`, `t3.small`, On-Demand, public IP `16.112.84.80`, `running`); `150 GiB` `gp3` cache EBS `vol-0e85391e51c465eae`.
  - **Worker:** `media-server-pilot-hyd-worker` (`i-0050fe27548f76357`, `c7i.8xlarge`, Spot `$0.1522/hr`, public IP `18.61.225.67`, `running`); `8` concurrent 10-bit `libx265` pipelines × `4` FFmpeg/x265 threads, `preset=veryfast`, `MEDIA_SERVER_IDLE_EXIT_SECS=600`, `MEDIA_SERVER_CLEAN_LOCAL_HLS_AFTER_S3=true`.
  - **S3:** `media-server-pilot-hyd-media-801801e0` (`34` videos / `95.77 GiB` + sidecars; `.hls/<hash>/<quality>/` outputs). **ECR:** `025579956958.dkr.ecr.ap-south-2.amazonaws.com/media-server-pilot-hyd@sha256:8a0dd2f87faa58a7fc29981015078ff9d0fdddc502511330b9edc1c8a8de1065` (contains PR #59 + #60). **CloudFront:** `EUMYSK7MABTP6` / `d21qh1yci6epq3.cloudfront.net`, key pair `KZV0L4PO9LIIL`.
  - **SSM (`ap-south-2`):** `/media-server-pilot-hyd/{IMAGE_REF, MEDIA_SERVER_SECRET, POSTGRES_PASSWORD}`. **Logs:** `/media-server-pilot-hyd/{api,worker}`. **IAM:** `media-server-pilot-hyd-ec2-role`, `media-server-pilot-hyd-worker-role`, plus inline `media-server-pilot-hyd-ecr-push` on the existing GitHub OIDC role. **Quota:** `32.0` standard Spot vCPUs in `ap-south-2` (exact fit for one `c7i.8xlarge`).
  - Postgres migrated (`34` movies, `1` user); S3 synced (`34` videos, `95.77 GiB`; `.hls/*` excluded from the cross-Region copy). **DNS cutover NOT yet done:** `staging.anisparvez.in` A record still points at Sydney `15.134.23.57`; target is `16.112.84.80` (Caddy will issue Let's Encrypt TLS once DNS resolves).
- **Live 70-job 10-bit `libx265` HLS retranscode (read-only snapshot as of `2026-12-22 ~16:53 IST`; live state may have advanced):**
  - **`45` completed / `1` running / `24` queued / `0` failed (`64.3%`)**. Running: job `#114` *The Odyssey (2026)* `hls:2160p` (`attempts=2`). Next queued: `#115` `hls:1440p` (re-queued by the worker restart). Remaining queue: `11 × hls:1080p`, `12 × hls:720p`, `1 × hls:1440p`.
  - **CloudWatch `/media-server-pilot-hyd/worker` audit:** `FPS verified` = `45`, `FPS MISMATCH` = `0`, `could not probe` = `0`, `timed out` = `0`. `failed` log lines = `68`, all historical/retried: job `71` (32 early chunk failures, later completed), job `108` (3, retried/completed), job `114` (17, retried/currently running), job `115` (16, caused by worker shutdown/requeue). No timeout failures.
  - **Independent `ffprobe -count_frames` spot-checks:** job `#71` (*28 Days Later* `1080p`, S3 `chunk_30`): `24000/1001` fps, `1439` frames; job `#78` (*Coyote vs. Acme* `1080p`, S3 `chunk_30`): `24/1` fps, `1440` frames; job `#114` (*The Odyssey* `2160p`, local `chunk_30`): `24000/1001` fps, `1439` frames; job `#115` (*The Odyssey* `1440p`, local `chunk_30` from the interrupted attempt): `24000/1001` fps, `1439` frames — final 1440p output still needs re-check after `#115` completes.
  - S3 `.hls/` had `23` prefixes matching `23` worker cache directories; job `#114` cache dir is `6cf25667fb325f31a71c5ce5582e6c534ea4a0aa1ab8e7a526f4dccb2eee6481` (`2160p` and `1440p` subdirs).
- **Sydney (`ap-southeast-2`, Terraform workspace `default`) — STANDBY / STOPPED, keep until post-cutover sign-off:** host `i-0d532193c349f0518` and worker `i-0ea86bd8be862c347` stopped; bucket `media-server-pilot-media-8ff2bf28`, ECR, CloudFront `EAIPNP7GJLR55`, SSM params intact. **Never touch `moss-comfyui-host-2x` (`i-0cd860b5aa0e61cfd`) or `vol-0aebc09668b6c1f4b`** — separate project.
- **Uncommitted local infra changes (documented as pending only):** `infra/aws-pilot/main.tf` and `variables.tf` add an optional `availability_zone` variable for subnet selection; `infra/aws-pilot/hyderabad.tfvars` and `terraform.tfstate.d/hyderabad/` are gitignored local files that must not be lost. The seven dirty `flutter_client/` generated plugin files remain untouched.
- **Planned / open:** complete and audit all 70 jobs (CloudWatch `FPS MISMATCH` / `could not probe` / `timed out` / `failed`, independent `ffprobe` on *The Odyssey* `1440p` final output); verify worker auto-stopped (`600s` idle); merge PR #62 (requires approval); DNS cutover to `16.112.84.80` and verify HTTPS/`/readyz`/login/catalog (`34` movies)/direct play/HLS `720p`–`2160p`/CloudFront signed URLs; commit the `availability_zone` change in a separate infra PR; decommission Sydney only after explicit user sign-off.
- **Handoff:** [`Handoffs/2026-12-22_16-53_antigravity.md`](../Handoffs/2026-12-22_16-53_antigravity.md).

---

## 2026-12-22 — OpenCode CLI 2.6.6 Parity, AWS Recovery Docs & MCP Remediation

- **OpenCode CLI Upgrade:** Upgraded the npm-installed CLI from `2.0.11` to `2.6.6` via `opencode upgrade 2.6.6 --method npm`, matching OpenCode Desktop. Verified `opencode --version`, `@opencode/cli@2.6.6`, and Desktop API `/api/info` (`2.6.6`).
- **AWS Recovery Documentation (`AGENTS.md` §0.4):** Added the AWS / `aws-mcp` session-recovery procedure — both `aws sts get-caller-identity` checks, account/region mapping (`default` → `312288544284` / `ap-south-2`; `ahms-aws-project` → `025579956958` / `ap-southeast-2`), targeted `aws login` refresh, wrong-account browser handling, MCP reconnect/restart, and the `start-bedrock.ps1` launcher.
- **MCP Remediation:** Fixed `aws-mcp` by switching `AWS_MCP_PROXY_PROFILES` to whitespace separation (`ahms-aws-project default`) in the global config; added explicit `"protocol": "2026-07-28"` to `aws-mcp`, `serena`, and `postgres`; completed `cloudflare-api` OAuth with read-only scopes (`user:read`, `account:read`, `offline_access`). Verified all seven MCP servers connected, plus read-only calls to AWS STS, Serena, PostgreSQL, and Cloudflare.
- **Handoff:** `Handoffs/2026-12-22_13-37_opencode_opencode-2.6.6-cli-and-mcp-remediation.md` (alongside the prior `2026-12-22_12-49_antigravity_bedrock-opencode-desktop-setup.md`).

---

## 2026-12-17 / 2026-12-18 — MediaServerMCP AWS/Build Expansion, CodeQL Android Retry Fix & Production APK v1.4.17 (PRs #46–#51)

- **AWS EC2/SSM, Build/Release & Scoped SSM Param Tools (`tools/mcp-repo-server/`, PRs #46 & #49, `496fd58`, `455e694`):**
  - Added `aws_ec2_status`, `aws_ec2_start`, `aws_ec2_stop`, and non-blocking `aws_ssm_run` (`AWS-RunShellScript`) with mocked unit tests in `tools/mcp-repo-server/tests/test_mcp_server.py` (PR #46).
  - Configured least-privilege IAM role `MediaServerMcpDeployRole` and defaulted EC2/SSM/SSM-param MCP tools to the `ahms-aws-mcp` AWS profile (PR #49).
  - Added `run_web_build`, `run_android_build` (plus optional `timeout_seconds`, default `900`, clamped `60..3600`, and `ANDROID_HOME` / `ANDROID_SDK_ROOT` synced into `tools/mcp-repo-server/install_service.ps1`), and `/media-server-pilot/*`-scoped `aws_ssm_param_get` / `aws_ssm_param_set` helpers (serialized by `WEB_LOCK` and `FLUTTER_LOCK`; `POSTGRES_PASSWORD` and `MEDIA_SERVER_SECRET` blocked).
- **CodeQL Android Build Resilience (`.github/workflows/codeql.yml`, PR #50, `2bd3561`):**
  - Diagnosed `Analyze (Java/Kotlin)` job `154197156906` failure as transient Maven Central HTTP `429 Too Many Requests` during Gradle plugin resolution.
  - Added `actions/cache@v5` (`~/.gradle/caches`, `~/.gradle/wrapper`, `~/.pub-cache`) and a 3-attempt backoff retry loop (`15s`/`30s`) around `flutter build apk --debug`. Verified all `14/14` CI & CodeQL checks green (`Analyze (Java/Kotlin)` passed in `7m43s`) and squash-merged into `main`.
- **NSSM `ANDROID_HOME` Fix & Android Production Release `v1.4.17` (PR #51, `6aacf47`):**
  - Configured `ANDROID_HOME=D:\platform-tools-latest-windows` and `ANDROID_SDK_ROOT=D:\platform-tools-latest-windows` cleanly in `MediaServerMCP` NSSM `AppEnvironmentExtra` (resolving missing SDK errors under `LocalSystem`).
  - Built and published production Android APK **`1.4.17` (`versionCode 163`)** via `run_android_build` (job `1360cbd132ba`, `260.7s`, `assembleRelease` `249.7s`, `98,205,367` bytes, `minSdk 24` / `targetSdk 36`, SHA-256 `0506d81c0dcbb950abbf5342990ebf75f6607189d42ba09e4cf9ab4012dfbd3a`, `gitCommit: 2bd3561`) with release notes *"Restore reactive subtitle settings across Flutter Phone/TV"* (shipping PR #47 `9aa15d4`).
  - Opened PR #51 (`release/android-1.4.17`) recording `1.4.17` / `versionCode 163` in `updates/version_registry.json` and documented the full MCP operational history in `Handoffs/2026-12-18_13-00_gemini_mediaserver-mcp-operations.md`.
- **Connector Verification (2026-12-17):**
  - Verified `run_mcp_tests` (`18/18` passed), `run_web_typecheck` (`24.41s`), `run_web_build` (`27.83s`), `run_flutter_analyze(no_pub=true)` (`No issues found!`, `28.7s`), `inspect_toolchain(refresh=true)`, `aws_ec2_status` (both staging instances `stopped`), and `aws_ssm_param_get` (`/media-server-pilot/IMAGE_REF`, version `4`, `sha-9aa15d4`).

---

## 2026-12-16 — Self-Hosted Streamable HTTP MCP Server, Async Job Runner, GitHub CLI Tools & Non-Interactive `GH_TOKEN` Auth (`feat/mcp-repo-server-rebased`)

- **Self-Hosted Streamable HTTP MCP Server (`tools/mcp-repo-server/`, `7878e4b`):**
  - Deployed `MediaServerMCP` NSSM service on `127.0.0.1:8787` exposed via Cloudflare Tunnel (`https://mcp.anisparvez.in/mcp`) with Bearer and OAuth 2.0 PKCE JWT authentication (`oauth.py`), workspace-jailed file tools, secret-path guards (`security.py`), JSONL audit logging (`logs/audit.jsonl`), and the repo architecture skill (`.agents/skills/mediaserver-architecture/SKILL.md`).
- **HLS Path Canonicalization & Async Non-Blocking MCP Runner (`e3eeef1`):**
  - Canonicalized media paths before HLS cache hashing and added `BackgroundJobManager` (`runner.py`) with `wait_seconds` fast-path + `get_job_status` / `list_jobs` / `cancel_job` polling so long-running `run_cargo_test`, `run_web_typecheck`, `run_web_test`, `run_flutter_analyze`, `run_mcp_tests`, and `build_and_push_ecr` calls avoid HTTP `DEADLINE_EXCEEDED` timeouts.
  - Added `inspect_toolchain` and Windows media/MSVC environment auto-discovery (`ffmpeg`, `ffprobe`, `mkvextract`, MSVC `vcvars64`).
- **GitHub CLI Tools & Policy Guards (`2b8efaa`):**
  - Added `gh_auth_status`, `gh_pr_list`, `gh_pr_create`, and `gh_run` with explicit `ToolAnnotations` and policy guards blocking interactive `gh auth login` and destructive `gh repo delete`.
- **Non-Interactive `GH_TOKEN` Git Credential Helper, Fine-Grained PAT Redaction & CI Coverage (`2b07ddf`+):**
  - Added `_git_command_args()` in `tools/mcp-repo-server/server.py` to inject ephemeral `-c credential.https://github.com.helper=` and `-c credential.https://github.com.helper=!<GH_BIN> auth git-credential` flags whenever `GH_TOKEN` or `GITHUB_TOKEN` is present, enabling non-interactive `git_push`/`git_fetch` under `LocalSystem` without mutating host `.gitconfig`.
  - Extended `security.redact_text()` to mask fine-grained GitHub PATs (`github_pat_[A-Za-z0-9_]{20,}`) alongside classic `gh[pousr]_` tokens and passed active `GH_TOKEN`/`GITHUB_TOKEN` values into `run_command_args(..., redact_secrets=...)`.
  - Added `tools/mcp-repo-server/requirements.txt` and wired `tools/mcp-repo-server` into Ruff, Pyright (`pyrightconfig.json`), and `pytest tools/mcp-repo-server/tests -v` inside the `python-quality` CI job (`.github/workflows/ci.yml`).
  - **Verification:** `14/14` MCP pytest unit/integration tests passed locally, live `gh_auth_status` confirmed `anis7t` authenticated via `GH_TOKEN` with masked token output, and live `git_push` succeeded.

---

## 2026-12-15 — CloudFront OAC Cutover, S3-to-Local HLS Cache Recognition, Repo Quality Gates & Security Triage (PRs #40–#44)

- **CloudFront OAC Live & Systemd Boot Auto-Start (`6ce324c`, PR #41):**
  - Enabled CloudFront Origin Access Control (OAC) signed URL delivery on AWS staging (`https://staging.anisparvez.in`) and added `systemd` boot auto-start for the Docker Compose stack in `infra/aws-pilot/user_data.sh.tftpl`.
- **S3-Keyed HLS Cache Recognition on Local Windows Server (`rust/src/services/media_pipeline/hls_service.rs`):**
  - Updated `HlsService::get_hls_candidates` to emit deterministic S3 HLS candidate hashes (`hls:s3:<rel_path>:<size>:<mtime_ns>`) with forward-slash normalization so HLS caches synced from `s3://media-server-pilot-media-8ff2bf28/.hls/` to `E:\MediaServer\cache\hls` are recognized by `/api/media-info` (`is_transcode_ready: true`) and protected from `StorageService` orphan purging.
  - Added unit test `get_hls_candidates_includes_s3_keys_and_find_hls_dir_resolves_them`, rebuilt, and deployed to `MediaServerRust`.
- **Dependency, CI & CodeQL Quality Gates (PRs #40, #42, #43, #44):**
  - Upgraded `rsa` (`0.10.0`) and `react-router` (`7.18.7`) in PR #40 (`08f457e`); resolved `oxlint`, Vitest `act()`, Vite chunk, and Dockerfile warnings in PR #42 (`8f2978a`).
  - Added `.github/workflows/codeql.yml` (PR #43 `9a89c6e`) and repository-wide quality gates in PR #44 (`feat/repo-quality-gates`: Ruff, Pyright, `PSScriptAnalyzer`, `actionlint`, and CodeQL `rust` `build-mode: none`).
  - Fixed CodeQL alert #14 (`rust/unsafe-deserialization` in `rust/src/routes/media_pipeline/transcode.rs`) using typed `StartTranscodeBody`, and triaged/dismissed intentional/false-positive CodeQL alerts (#1–#13).

---

## 2026-12-14 — Burst Worker Scaled to Spot `c7i.8xlarge` (8×4 Threads) + S3 Chunk Resume (PRs #38–#39)

- **FFmpeg/x265 Thread Capping & CPU Worker Scaling (`config.rs`, `gpu_service.rs`, PR #38 `c10f147`):**
  - Raised `cpu_chunk_workers()` (`MEDIA_SERVER_CPU_CHUNK_WORKERS`) clamp from `1..=8` to `1..=16`.
  - Added `MEDIA_SERVER_CPU_FFMPEG_THREADS` (`cpu_ffmpeg_threads()`, `resolve_cpu_ffmpeg_threads()`) so multi-worker CPU hosts cap `-threads <N>` and `-x265-params pools=<N>:frame-threads=<min(N, 3)>` (auto-dividing host vCPUs across `cpu_chunk_workers` when unset), eliminating the `37`-threads-per-FFmpeg oversubscription observed on `c7i.2xlarge`.
- **S3-Backed Chunk Resume & Shutdown Re-Queue (`s3_media.rs`, `job_service.rs`, `transcode_worker.rs`):**
  - Added `S3MediaService::list_prefix_objects()`, `download_object_to_file()`, and 3-attempt transient retry on S3 GET/PUT requests.
  - Updated `upload_chunk_artifacts_to_s3()` to upload `chunk_<id>.m3u8` last as an atomic commit marker, and added `hydrate_resumable_chunks_from_s3()` in `TranscodeWorker::execute_job()` to restore verified completed chunks (`chunk_<id>.m3u8` + `init_chunk_<id>.mp4` + all listed segments) before planning pending chunks.
  - Added `JobService::requeue_on_shutdown()` so graceful SIGTERM / Spot stop returns running jobs to `queued` (preserving progress and refunding `attempts`) instead of marking them `failed`.
- **Spot `c7i.8xlarge` AWS Rollout (`infra/aws-pilot/`, PRs #38–#39):**
  - Upgraded `aws_instance.worker[0]` (`i-00258295781e33382`) to persistent stoppable Spot `c7i.8xlarge` (32 vCPU / 64 GiB RAM, `~$0.84/hr` while running, fitting inside `ap-southeast-2`'s 32-vCPU Spot quota), running `worker_cpu_chunk_workers = 8` × `worker_cpu_ffmpeg_threads = 4`.
  - Fixed Spot `instance_initiated_shutdown_behavior` (`null` when `worker_use_spot = true`) and `aws_security_group.api` `lifecycle { ignore_changes = [ingress] }` in PR #39, pushed `sha-c10f147` to ECR, updated SSM `/media-server-pilot/IMAGE_REF` and `MEDIA_SERVER_BURST_WORKER_INSTANCE_ID` on `aws_instance.api` (`i-07d48c296711f6d44`).
  - **Live Verification (`i-00258295781e33382`):** Claimed Job #6 (`hls:720p`, 126 chunks) across `8` concurrent `ffmpeg` workers at **`373%–390%` CPU** each (`~96%` of 32 vCPUs, `5,360 MiB` / `63,252 MiB` RAM), completing 60s chunks in **~30s per slot**.

---

## 2026-12-14 — AWS Docker Cloud Staging Pilot, S3 Library Migration, Direct-to-S3 4× Multipart Upload, & Extracted `c7i.2xlarge` HEVC 10-Bit Transcode Microservice (PRs #31–#36)

- **AWS Staging Infrastructure & OIDC Supply Chain (PRs #31–#34, `infra/aws-pilot/`):**
  - Provisioned live staging in `ap-southeast-2` (project `025579956958`, `https://staging.anisparvez.in` via Cloudflare DNS A record + Caddy Let's Encrypt HTTPS + edge `basic_auth` + `$40/mo` AWS Budget alert).
  - Aligned `infra/aws-pilot/user_data.sh.tftpl` with Container Phase 3 (`migrate` one-shot service, `MEDIA_SERVER_RUN_MIGRATIONS="false"`, `/readyz` healthcheck, `/opt/media-server/secrets:/run/secrets:ro`, PR #31 `c2fd43f`).
  - Added `.github/workflows/ecr-release.yml` for keyless OIDC immutable `linux/amd64` ECR pushes (`PR #32` `e449751`), added GitHub immutable OIDC `sub` matching (`PR #33` `bfd9abc`), and added `cache_ebs_size_gb = 150` `gp3` EBS volume mounted at `/opt/media-server/cache` (`PR #34` `dbe0f59`).
  - Configured Google OAuth + `MEDIA_SERVER_ADMIN_EMAILS` + `MEDIA_SERVER_AUTH_ALLOWLIST` + refreshed `TMDB_API_TOKEN` v4 Bearer JWT in `/opt/media-server/.env`.
- **Full Media Migration & Zero-CPU Pre-Seeded HLS:**
  - Synced all `31` feature films + `21` subtitles (`52` objects, `90.43 GiB`) from `D:\Flicks` (excluding `.uploads/*` and `.archive/*`) to `s3://media-server-pilot-media-8ff2bf28/` (`~22 MB/s` multi-stream S3 sync).
  - Mapped and unpacked `20/20` pre-built Windows AMD AMF HLS caches onto `/opt/media-server/cache/hls` (`105 GB` used / `35 GB` free).
  - Verified full staging catalog via `verify_full_library.py`: unauthenticated `/api/movies -> 401`, `Catalog total=31 (mkvs=20, mp4s=11)`, `hls_cached=20/20`, `tmdb_enriched=31/31`, S3 Direct Play `302 -> 206 bytes=0-511`, 4K HLS `master.m3u8` + `init_chunk_0.mp4` + `segment_000000.m4s`, subtitles, and seek preview metadata (`count=548`).
- **Direct-to-S3 Presigned Multipart Upload (PR #35, `a43572d`):**
  - Replaced sequential `8 MiB` proxied chunks (`~1.5 MB/s` over India → Sydney RTT) with `16 MiB` × `4` concurrent XHR `PUT` parts directly to S3 (`POST /api/upload/chunk/init` returning `mode: "s3_multipart"`, `POST /api/upload/s3/{upload_id}/parts`, `POST /api/upload/s3/{upload_id}/complete`, S3 abort cleanup on `DELETE`, plus local `/api/upload/chunk/*` fallback) and scoped S3 `PUT` CORS exposing `ETag`.
  - Live benchmark (`How.to.Rob.a.Bank.2026...10bits.x265.mkv`, `2.13 GB`, `127` parts): **`~20.1 MB/s` end-to-end** while `media-server-api-1` remained at `3.94%` CPU.
- **Extracted Transcode Worker Microservice + S3 HLS + 10-Bit `libx265` Burst Node (PR #36, `f1a194a`):**
  - Baseline `t3.small` (2 vCPU) CPU transcode benchmark ran at `187.18%` API CPU and `0.76×` real-time on 10-bit HEVC → 8-bit `libx264`.
  - Extracted `media-server-transcode-worker` (`rust/src/transcode_worker_main.rs`), added `MEDIA_SERVER_RUN_TRANSCODE_WORKER=false` on API (`rust/src/main.rs`), `recover_expired_leases()` in `job_service.rs`, multi-chunk CPU concurrency (`MEDIA_SERVER_CPU_CHUNK_WORKERS=2`), opt-in 10-bit HEVC (`MEDIA_SERVER_CPU_HEVC_10BIT=true` → `libx265`, `main10`, `yuv420p10le`, `hvc1`, `master.m3u8` `hvc1.2.4.L123.B0`/`L153.B0`), and S3 `.hls/<hash>/` chunk publishing + `302` segment / S3 playlist serving.
  - Provisioned auto-waking/auto-stopping `c7i.2xlarge` burst worker (`i-02f37705f8a4aa85c`, 8 Xeon vCPUs, 16 GiB RAM, `20 GB` gp3 EBS) with SG-restricted Postgres `:5432` ingress, `/media-server-pilot/IMAGE_REF` SSM lookup, `burst_worker.rs` (`ec2:StartInstances`), and `600s` idle self-stop.
  - Live burst benchmark (`sha-f1a194a`): `t3.small` woke `c7i.2xlarge` in `24s` while staying at `0.08%` CPU; `c7i.2xlarge` ran `2` concurrent 10-bit `libx265` encoders at **`804.83%` CPU** and **`1.62×` real-time**, streaming `.hls/...` live to S3.
- **Verification & Remaining Open Item:**
  - PR #36: `163` unit + `276` integration Rust tests, `cargo clippy --all-targets -- -D warnings`, `cargo fmt --check`, `5/5` CI checks, `ecr-release.yml` (`49296825400`), and `verify_full_library.py` all passed.
  - **CloudFront OAC Distribution (`2026-12-15`):** AWS Support verified CloudFront for project `025579956958`; provisioned `aws_cloudfront_origin_access_control.media[0]` (`E2FN9HQ7OXUVT8`), `aws_cloudfront_public_key.media[0]` (`K1VHNODUQD38YU`), `aws_cloudfront_key_group.media[0]`, `aws_cloudfront_distribution.media[0]` (`EAIPNP7GJLR55` / `d1xmetl6g5cupf.cloudfront.net`), and S3 `AllowCloudFrontOACRead` policy. Staged `/opt/media-server/secrets/cf-private.pem` (`10001:10001`, `0400`) on `i-07d48c296711f6d44`, verified `Deployed` status, `/readyz` (`200`), and unsigned CloudFront `403` enforcement.

---

## 2026-12-08 — Hybrid MKVToolNix Subtitles, HLS Fast-Path Seek Previews, & MSE Timeline / Chunk Yield Hardening

- **Single-Pass Hybrid MKV Subtitle Extraction (`MoritzBunkus.MKVToolNix` + FFmpeg):**
  - Installed `MKVToolNix` v`103.0.0` on Windows host (`C:\Program Files\MKVToolNix`), wired into service deployment (`scripts/install_rust_service.ps1`, `scripts/deploy_dual_gpu_service.ps1`, NSSM `PATH`), `.github/workflows/ci.yml`, `Dockerfile` (`runtime` stage `mkvtoolnix`), `scripts/phase0/phase0-regression.ps1`, and documentation (`docs/WINDOWS_SETUP.md`, `docs/CONTAINER_DEPLOYMENT.md`, `docs/TESTING.md`).
  - Updated `rust/src/services/media_pipeline/subtitle_service.rs`, `rust/src/routes/media_pipeline/subtitles.rs`, `rust/src/services/catalog/scanner/engine.rs`, and `web/src/features/playback/useSubtitles.ts` with single-pass `mkvextract` + FFmpeg fallback, `clean_vtt_header()` deduplication, non-blocking `202 Accepted` (`Retry-After: 5`) polling, single-flight batch registry, and `proactive_subtitle_sweep`.
  - Removed `#aspectBtn` / `aspectMode` / `'a'` shortcut and CSS `aspect-*` overrides across `PlayerPage.tsx`, `web/src/index.css`, `ShortcutsModal.tsx`, and `ManualPage.tsx`.
- **Fast Debounced Web Seek Previews (`PlayerSeekbar.tsx`, `preview_service.rs`, `preview.rs`):**
  - Added `80ms` hover debounce (`PREVIEW_DEBOUNCE_MS = 80`) and `AbortController` `fetch()` -> `Blob` URL LRU cache (`MAX_PREVIEW_BLOB_CACHE = 64`) in `web/src/features/playback/PlayerSeekbar.tsx` (matching mobile's `80ms` debounce).
  - Added cached SSD HLS segment fast-path (`resolve_cached_hls_segment`, `try_extract_from_cached_hls`, `ensure_thumbnail_target_with_hls`, `-an -sn -dn`, `.kill_on_drop(true)`, `TempFileGuard`) in `PreviewService` & `preview.rs`, cutting uncached *The Odyssey* preview extraction from `2,480–4,162 ms` (26 GB HDD MKV) to `627.5 ms` (`thumb_00777.jpg`).
- **MSE Chunk Timeline & Yield Integrity (`chunk_transcode.rs`, `jobs.rs`):**
  - Tightened `chunk_output_ok` (`MIN_FULL_CHUNK_DURATION = 30.0`, `MIN_FULL_CHUNK_YIELD_RATIO = 0.96`) so truncated chunks are rejected and re-encoded.
  - Added `repair_init_chunk_elst` / `repair_all_init_chunk_elsts` to strip duplicate chunk-offset empty edits (`media_time == -1`) on `init_chunk_{cid}.mp4`, tightened `stamp_chunk_segments_tfdt`'s threshold to `(chunk_start_time - 0.5).max(0.0)`, and generalized `repair_cached_video_tfdt` into a 2-pass monotonic repair covering both unstamped audio/video tracks and legacy `12288`-mis-stamped video segments.
  - Fixed `percent_decode` in `rust/src/routes/ops/jobs.rs` so literal `+` in URL path segments (e.g. `HDR10+`) is preserved rather than decoded into space (`404` fix on `/api/transcode/start/*`).
  - Rebuilt and re-transcoded *The Odyssey*'s `28` truncated chunks across `720p`/`1080p`/`1440p`/`2160p` (`173/173` chunks complete per tier, `0` truncated) and ran `media-server-api repair-hls` across all `41` cached HLS directories (`32,598` segments/init maps repaired).
- **Verification:**
  - Android/Fire TV Production Release (`v1.4.15`, `versionCode: 161`, `102,530,020` bytes, SHA-256 `a1831698d8e40c5cd71d0718babbcb4dcf13dac5a2542dfd7b5f40845e1531e7`) published to `updates/production/` + `updates/version_registry.json`, shipping Android security hardening (`4f7f7a3`) and local LAN cast (`1a20550`).
  - Rust: `cargo fmt --check`, `cargo clippy --all-targets -- -D warnings`, `160/160` unit tests + `276/276` integration tests against `media_server_test`, `--release` binary deployed (`16,932,352` bytes).
  - React: `tsc -b`, `oxlint`, `46` test files (`348/348` tests), `vite build`.
  - Flutter: `flutter analyze` (`0` issues), `.\scripts\run_flutter_tests.ps1` (`452` passed, `13` gated live tests skipped).
  - Live *The Odyssey* Playwright E2E + Contracts: continuous MSE `buffered` intervals at `66s`/`128s`/`185s`/`785s` (`chunk_1..chunk_14`), exact subtitle cue sync, `1` debounced preview request on seekbar hover sweep, and `23/23` `scripts/probe_android_api.py` checks passed.
  - Docker Runtime Alignment: `docker build --target runtime -t media-server:ci-aligned .` (`mkvextract v74.0.0`, `ffmpeg 5.1.9`), isolated `docker compose -p media-server-smoke` (`postgres` + `migrate` + `api` on port `18000`) passed `/readyz` (`200`), `/api/subtitles/smoke_test.mkv` (`200`), and `/seek-preview/smoke_test.mkv/thumb_00000.jpg` (`200`).

---

## 2026-12-07 — Container Phase 3 (SQLx Migrations & Readiness Drain), AWS Pilot S3/IaC (PR #24) & Playback Fixes (PR #26)

- **Container Phase 3 — Ordered Migrations, Lifecycle Probes & Container Telemetry (`feat/phase-3-migrations-and-lifecycle`):**
  - **SQLx Ordered Migrations (`rust/migrations/`, `rust/src/db.rs`, `rust/src/main.rs`):** Enabled `sqlx` `migrate` feature and extracted baseline schema + legacy `auth_tokens`/`admin_pin` cleanup into versioned `0001_initial_schema.sql` and `0002_retire_legacy_tokens_and_pin.sql`. Added `media-server-api migrate` subcommand and `MEDIA_SERVER_RUN_MIGRATIONS` gating (`false` in Compose and Helm so API pods perform zero startup DDL; `verify_schema_ready()` verifies required tables exist).
  - **Distinct Liveness & Readiness Probes (`rust/src/routes/ops/health.rs`, `rust/src/lib.rs`, `rust/src/main.rs`):** Kept `GET /health`, `GET /api/health`, and `GET /livez` for process liveness (`200 OK`) and added `GET /readyz` / `GET /ready` checking PostgreSQL `SELECT 1` (2s timeout) and the `shutting_down` drain flag (`503 Service Unavailable` immediately upon `SIGTERM`/`Ctrl+C`).
  - **Container Path & Cgroup Awareness (`rust/src/routes/ops/app_dist.rs`, `rust/src/services/ops/system_service.rs`):** Added `MEDIA_SERVER_UPDATES_DIR` (gating `E:\MediaServer\updates` behind `cfg!(windows)`) and cgroup v1/v2 CPU quota + `sysinfo::System::cgroup_limits()` memory cap reporting without altering `/api/system-status` schemas.
  - **Compose & Helm Wiring (`compose.yaml`, `deploy/helm/media-server/`, `scripts/phase0/phase0-regression.ps1`):** Added Compose `migrate` one-shot service (`MEDIA_SERVER_RUN_MIGRATIONS=false`, `/readyz` healthcheck), Helm `migrate` `initContainer` (`UID/GID 10001`, `readOnlyRootFilesystem: true`), and `/readyz` `startupProbe`/`readinessProbe` while keeping `livenessProbe` on `/health`.
  - **Verification:** `cargo fmt --check`, `cargo clippy --all-targets -- -D warnings`, `cargo test -- --test-threads=1` (`156` unit + `268` integration passed, `3` live-GPU ignored), `helm lint`/`template`, React `typecheck`/`lint`/`test` (`345` tests)/`build`, Flutter `dart format`/`analyze`, `docker build --platform linux/amd64 --target runtime`, and live Compose `postgres -> migrate -> api` `/readyz` + 23/23 `scripts/probe_android_api.py` checks passed.
- **PR #24 Merged (`1a20550` — `feat/aws-pilot-s3-cast`):**
  - Added Stage 1 runtime contract (`docs/CONTAINER_RUNTIME_CONTRACT.md`), Helm `values-staging.yaml` + merged `extraEnv`, `.github/workflows/ci.yml` `container` job, Stage 2 pure-Rust S3 + CloudFront media backend (`rust/src/services/catalog/s3_media.rs`, `ResolvedMedia::S3`, `/api/cast/stream-urls/*`), Stage 3 budget-first Terraform IaC (`infra/aws-pilot/`), and Stage 4 Flutter LAN casting (`local_lan_cast_client.dart`).
  - Verified locally against `rustfs/rustfs:latest` + `postgres:17-alpine` + `media-server-api:ci-check` (S3 scan, `ffprobe`, `302` signed `Range: bytes=0-511` -> `206`, `.en.srt` VTT subtitles, `/api/seek-preview-meta/*`, S3-input MKV HLS transcode, and 23/23 `probe_android_api.py` endpoints); live AWS account provisioning (`terraform apply`) awaits AWS support ticket resolution.
- **PR #26 Merged (`d2b979a` — `fix/playback-hls-subtitles`) & Windows Production Redeploy:**
  - Isolated mixed-codec HLS ABR levels (`hvc1` pruning in `auto` mode for Chromium/Brave 158+ MSE) in `PlayerPage.tsx` and added non-blocking `Blob` subtitle prefetch (`resolvedSrcs`) in `useSubtitles.ts` (`345` Vitest tests passed).
  - Rebuilt `web/dist/` and `rust/target/release/media-server-api.exe` (`16,727,040` bytes) and safely swapped `MediaServerRust` while preserving existing dual-GPU NSSM settings; `rust_service_status.ps1`, `https://media.anisparvez.in/health`, `23/23` `probe_android_api.py`, and `/api/cast/stream-urls/*` verified healthy.

## 2026-12-06 — Container Branch Realignment (`codex/container-phase-0`) & Phase 0 Automated Verification

- **Realigned `codex/container-phase-0` with `main` (`4f7f7a3`):** Merged 39 upstream commits (`3f0bebf`), restored full `docs/PROJECT_STATUS.md` history, updated `Dockerfile` SPA stage to `node:24-bookworm-slim`, and configured `MEDIA_SERVER_GPU_LOG_DIR=/tmp/gpu-logs` and `MEDIA_SERVER_REQUIRE_HWINFO_FOR_4K=false` in `Dockerfile`, `compose.yaml`, and Helm `configmap.yaml`.
- **Linux `Cpu` Transcode Compatibility (`rust/src/services/media_pipeline/transcode_worker.rs`):** Unified FFmpeg child termination with `terminate_ffmpeg_process()` + `cmd.kill_on_drop(true)`, scoped HWiNFO thermal checks/watchdogs strictly to Windows `GpuBackend::Amf` (`should_guard_with_hwinfo`), and added single-adapter `Cpu` fallback in `select_workers_for_job` when `run_adapter_lane` runs in single-`rx` mode (`038d899`).
- **Phase 0 Automated Regression (`scripts/phase0/phase0-regression.ps1`):** Aligned quality tier checks to the `720p` minimum quality floor (`83bfe76`), eliminated PowerShell 5.1 `kubectl exec` quote splitting on PVC marker reads (`c187e4d`), and fixed PowerShell 5.1 `Get-Content` `ConvertTo-Json` summary serialization. All 15/15 Phase 0 gates passed (`2026-12-06`, see [`docs/CONTAINER_DEPLOYMENT.md`](CONTAINER_DEPLOYMENT.md)).

## 2026-11-30 — End-to-End Client Telemetry, Proxy IP Attribution & Android Client Release v1.4.14

- **Root-Cause Resolution for Missing Remote TV Telemetry (`2026-11-28`, `BRAVIA VU31`)**:
  - **Flutter Device ID Race (`flutter_client/lib/core/storage/device_identity_service.dart`, `player_screen.dart`)**: Added `_inFlight` `Future<String>?` deduplication to `DeviceIdentityService.getOrCreateDeviceId()` so concurrent cold-start calls share a single `dev_<16 hex>` ID instead of splitting across requests; updated `PlayerScreen._openMedia()` to reuse `ref.read(deviceIdentityServiceProvider)`.
  - **Android OS Version, TV Form Factor & Client Hints (`MainActivity.kt`, `device_capabilities.dart`, `api_interceptors.dart`, `api_client.dart`, `device_repository.dart`)**: Exposed `Build.VERSION.RELEASE` (`androidVersion`) from native Android capabilities; updated `buildClientUserAgent()` to avoid matching build tags (`UKR1.240726.001`) and emit `AndroidTV` on TVs; attached `Sec-CH-UA-*` headers in `DeviceAuthInterceptor` and sent one-shot `POST /api/devices/client-hints` after the first acknowledged heartbeat.
  - **Rust Caddy Proxy Attribution & Heartbeat Enrichment (`rust/src/services/identity/device_service.rs`)**: Updated `classify_connection()` to honor the rightmost `X-Forwarded-For` IP when `remote_addr` is loopback (`127.0.0.1`, `::1`, `localhost`) so direct Caddy proxy traffic classifies as `Internet (Direct)` / `Local Network (LAN)` instead of `Localhost (127.0.0.1)`; updated `record_heartbeat()` and `register_device()` to enrich `'Client Device'` / `'Dart'` stub rows and refresh changed IP/connection/UA metadata.
  - **Web UI Fallback (`web/src/features/devices/DevicesPage.tsx`)**: Replaced blank IP/route and `'Localhost'` fallback with `'Unknown'` when telemetry fields are empty.
  - **PostgreSQL Cleanup**: Consolidated the split Nov 28 Sony BRAVIA TV rows (`dev_f18674e1aab1b803` backfilled as `BRAVIA VU31` / `Smart TV` / `Android 14` / `223.181.28.61` / `user_id = 1` with `Spiderman Brand New Day.mkv` history; orphaned `dev_c6fabb693e3b4ec4` deleted).
- **Production Delivery & Verification**:
  - Rust: `cargo fmt --check`, `cargo clippy --all-targets -- -D warnings`, `146` unit tests + `263` integration tests passed; release binary built and deployed to `MediaServerRust`.
  - Web: `tsc -b`, `oxlint`, `46` test files (`341` tests) passed; `web/dist/` rebuilt.
  - Flutter: `flutter analyze` (`0` issues), `440` unit/widget tests passed (`13` live-server tests skipped by default); published production APK `v1.4.14` (`versionCode 160`, SHA-256 `4696866279bd81f231db1c6fe99df8930c097e5b6a46167121b36d98c5dc903c`).
  - Plan & Walkthrough: `docs/PLAN_FLUTTER_DEVICE_TELEMETRY_AND_IDENTITY_FIX.md` and `docs/WALKTHROUGH_FLUTTER_DEVICE_TELEMETRY_AND_IDENTITY_FIX.md`.

---

## 2026-11-23 — GitHub Actions Node 24 Runner Upgrade & Dependabot Vulnerability Remediation

- **GitHub Actions CI Workflow Modernization (`.github/workflows/ci.yml`)**:
  - Resolved runner warning: `"Node.js 20 is deprecated. The following actions target Node.js 20 but are being forced to run on Node.js 24"`.
  - Upgraded core GitHub actions to official releases running natively on Node 24:
    - `actions/checkout`: upgraded to `v7.0.1` (`3d3c42e5aac5ba805825da76410c181273ba90b1`) across `backend`, `frontend`, `flutter`, and `security` jobs.
    - `actions/cache`: upgraded to `v6.1.0` (`55cc8345863c7cc4c66a329aec7e433d2d1c52a9`) in `backend` job.
    - `actions/setup-node`: upgraded to `v7.1.0` (`949feb2413d6458794dcd2491c4babbbce0c15c1`) in `frontend` job.
    - `actions/setup-java`: upgraded to `v6.3.0` (`d1374f8ac74474200d16ef8ecee22c7ae7a51880`) in `flutter` job.
    - Comment tag for `subosito/flutter-action` updated to `# v2.23.0`.
- **Dependabot Security Vulnerability Remediation (`web/package-lock.json`)**:
  - Resolved 5 open repository security advisories (4 High, 1 Moderate) flagged on `main`:
    - `GHSA-4w7w-5xrc-9h26` / `CVE-2026-109829` (High - cache poisoning and cross-user disclosure via cross-origin redirects).
    - `GHSA-2m5v-pch6-74hx` (High - TLS certificate validation bypass via dropped tls options in Agent).
    - `GHSA-qrxm-fqhp-jwvm` / `CVE-2026-87018` (High - DoS via TLS 1.2 certificate-changing renegotiation).
    - `GHSA-xjj6-f33q-929c` (High - DoS via unhandled error on excessive content-encodings).
    - `GHSA-9fm3-97px-rjf6` (Moderate - WebSocket client DoS via unbounded automatic PONG buffering).
  - Executed `npm audit fix` in `web/` bumping transitive development dependency `undici` from `7.30.0` to `7.30.2` (superseding open Dependabot PR #12).
  - Verified 0 audit vulnerabilities remain via `npm audit`.
- **Test Suite Hardening (`rust/tests/integration/media_pipeline/hls_transcode_test.rs`)**:
  - Replaced non-deterministic `hls_candidates.into_iter().next().unwrap()` in `test_hls_playlist_query_start_slices` with canonical `HlsService::find_hls_dir()`, eliminating an intermittent 503 test assertion failure caused by randomized HashSet candidate iteration order.
  - Verified 16/16 HLS integration tests pass consistently.

---

## 2026-11-23 — Privacy Transparency Parity, Web Footer Amendment & Android Client Release v1.4.13

- **Web Footer Note & Privacy Transparency Amendment (`web/src/app/AppShell.tsx`)**:
  - Addressed the contradictory `"Zero telemetry"` phrase positioned directly adjacent to `"Devices Telemetry"` in the footer.
  - Slogan updated to: `"Self-hosted private streaming · Zero 3rd-party tracking · Direct hardware pipeline"`.
  - Expanded the in-app **Privacy Policy & Architecture** modal into 5 clear disclosure sections:
    1. *Zero Third-Party Tracking*: No tracking SDKs, ad networks, marketing pixels, or third-party cookies.
    2. *First-Party Operational Diagnostics*: Disclosing that operational telemetry (GPU/CPU stats, "Stats for Nerds" in-player metrics, client hints, and LAN/WAN presence heartbeats) is strictly local, stored in PostgreSQL, and privacy-scoped to the active device by default.
    3. *Local Database Persistence*: All accounts, watch history, and pairing tokens remain in PostgreSQL on the host machine.
    4. *External Media Metadata*: Disclosing that TMDb API requests are made directly by the backend solely for media matching (posters/synopses) with no user identities or logs.
    5. *Encrypted Remote Transport*: Disclosing Cloudflare Named Tunnel usage strictly as an encrypted transport bridge.
  - Added unit tests in `web/src/app/AppShell.test.tsx` verifying footer text and modal interaction.
- **Flutter Client Privacy Transparency Parity (`flutter_client/`)**:
  - Implemented `PrivacyPolicyDialog` (`flutter_client/lib/features/settings/presentation/widgets/privacy_policy_dialog.dart`) matching web architectural transparency declarations with TV D-pad and mobile touch accessibility.
  - Integrated Section 6 `"ABOUT & PRIVACY"` into `SettingsContent` (`settings_content.dart`) with a focusable `TvFocusable` tile.
  - Added test suite `privacy_policy_dialog_test.dart` and updated `settings_screen_test.dart` (9/9 settings tests passing).
- **Production Artifact Rebuild & Android Client Release v1.4.13 (`updates/production/`)**:
  - Rebuilt optimized React 19 production distribution (`web/dist/`).
  - Compiled and published production Android client APK `v1.4.13` (versionCode `159`, SHA-256 `54bdcd27e923693e550b3ae21faabc64f866ab2c5f2ef7590b5d0e46c3d7b147`) via `scripts/release_android.py`.
  - Stamped `updates/production/manifest.json`, `updates/version_registry.json`, and `updates/production/media-server-client.apk`.
  - Rebuilt Rust release binary `media-server-api.exe` and safely deployed to `MediaServerRust` Windows Service via `scripts/deploy_dual_gpu_service.ps1`.
  - Service confirmed running and healthy on port 8000; verified `/api/app/update?channel=production` and `/api/system-status`.

---

## 2026-11-22 — CI Pipeline Upgrade (Java v5 & Node.js 24) & Android Client Release v1.4.12

- **GitHub Actions CI Toolchain Modernization (`.github/workflows/ci.yml`)**:
  - Upgraded `actions/setup-java` to `v5` (`actions/setup-java@v5`), eliminating the deprecation warning for `v4` and updating the action runner engine to Node 24.
  - Upgraded frontend CI runtime to Node.js 24 (`node-version: 24`), aligning with `web/package.json` (`@types/node: ^24.13.3`).
  - Synchronized documentation in `README.md`, `AGENTS.md`, `docs/TESTING.md`, `docs/WINDOWS_SETUP.md`, and added `"engines": { "node": ">=24.0.0" }` in `web/package.json`.
  - Stabilized `AdminPinModal.tsx` focus timer race condition that triggered an intermittent failure in `ManagePage.test.tsx` during CI run `44949284538`, verified green in run `44949933794`.
- **Production Artifact Rebuild & Android Client Release v1.4.12 (`updates/production/`)**:
  - Rebuilt React 19 production distribution (`web/dist/`).
  - Rebuilt and published Android production client APK `v1.4.12` (versionCode `158`) via `scripts/release_android.py`.
  - Stamped `updates/production/manifest.json`, `updates/version_registry.json`, and `updates/production/media-server-client.apk`.
  - Local validation: 46 test files / 338 tests passed in React frontend (`vitest`), 433 tests passed in Flutter client with 0 analyzer issues, 17/17 Rust job queue tests passed.

---

## 2026-11-22 — Background Transcode Sweeper Auto-Recovery & Multi-GPU Lane Separation

- **Background Sweeper Diagnostic & Cooldown Auto-Recovery (`rust/src/services/media_pipeline/transcode_sweeper.rs`)**:
  - Resolved automated progression stall where 1440p and 720p renditions did not transcode after 4K completed.
  - Root cause: previous debugging turns marked jobs as `status = 'canceled'` (`"Stopped by admin: thermal crash diagnosis"`), which the sweeper unconditionally skipped forever to avoid overriding human cancellations.
  - Added `is_diagnostic_cancellation`: automatically identifies diagnostic, thermal, and server-restart cancellations (`"thermal"`, `"stopped by admin"`, `"server restarted"`, `"diagnostic"`, `"safeguard"`), making them eligible for immediate automated re-enqueuing when media is incomplete on disk.
  - Added `is_recoverable_canceled_job` with configurable TTL cooldown (default 2 hours, `MEDIA_SERVER_SWEEPER_CANCELED_COOLDOWN_HOURS`): permits expired user cancellations to be re-swept at low priority if streams are missing on disk.
  - Added `test_transcode_sweeper_canceled_job_recovery` in `tests/integration/ops/job_queue_test.rs` covering immediate diagnostic recovery, 2-hour cooldown windows, and terminal job stability.
- **Multi-GPU Adapter Lane Separation Hardening (`rust/src/services/media_pipeline/transcode_worker.rs`)**:
  - Constrained intra-job dual-GPU worker expansion strictly to **4K target encodes** (`is_4k_target` / 2160p) or unconstrained runs.
  - When evaluating downscaling jobs on 4K sources (e.g. 720p or 1440p), prevented both worker lanes from simultaneously expanding to dual-GPU execution:
    - `vega` lane encodes 720p strictly on integrated AMD Radeon Vega 8 (`adapter_id=1`, ~64–66°C).
    - `rx` lane encodes 1440p strictly on discrete AMD Radeon RX 560X (`adapter_id=0`, ~80–85°C).
  - Eliminates cross-lane GPU contention and protects the discrete GPU from multi-process thermal saturation.
- **Production Delivery**:
  - Rebuilt optimized release binary `media-server-api.exe` (15.3 MB) and deployed to `MediaServerRust` via `scripts/deploy_dual_gpu_service.ps1`.
  - Service confirmed healthy on `:8000` with active telemetry.
  - Verified *The Odyssey (2026)* 1440p (Job #1149) and 720p (Job #1151) transcoding concurrently on their respective dedicated GPU adapters.

---

## 2026-11-21 — Concurrent Dual-GPU 4K Transcoding, Fire TV Zero-Copy Playback & Error Auto-Dismissal

- **Concurrent Dual-GPU 4K Transcoding (`rust/src/services/media_pipeline/`)**:
  - Lifted the single-GPU clamp on 4K workloads in `transcode_worker.rs`. Enabled intra-job chunked transcoding
    across both physical GPUs: discrete AMD Radeon RX 560X (`dx11:1`) and integrated AMD Radeon Vega 8 (`dx11:0`).
  - Added `is_dual_gpu_configured()` and `is_4k_dual_gpu_allowed()` in `gpu_service.rs` with `MEDIA_SERVER_4K_DUAL_GPU`
    environment toggle for zero-recompile rollback.
  - Added atomic `VEGA_BUSY` state and RAII guard (`VegaBusyGuard`) preventing adapter lane collisions while Vega 8
    is active on 4K chunks.
  - Added per-adapter independent thermal loops (< 85°C admission, 5s breather, 75°C dynamic cooldown, 92°C critical kill).
  - Verified live in production on *The Odyssey* (2160p HEVC, Job #1148): both GPUs encoding chunks concurrently (RX 560X
    chunks and Vega 8 chunks), with overall transcode throughput jumping from ~0.76x to **1.53x real-time speed**.
- **4K AMF HEVC Driver Freeze Fix (`gpu_service.rs`)**:
  - Diagnosed AMD AMF encoder freeze on 4K HEVC downscaling: `vpp_amf` scaling to NV12 retained HDR10 / SMPTE 2084 PQ
    metadata tags on an 8-bit SDR surface, causing `AMFEncoderUVEHEVCImpl` to stall.
  - Appended `,setparams=color_primaries=bt709:color_trc=bt709:colorspace=bt709` to the `vpp_amf` filter chain, enabling
    clean 4K HEVC hardware encoding on both Polaris 11 (RX 560X, 28 fps) and Vega 8 (16 fps).
- **Zero-Copy Direct Hardware Decoding Default (`mediacodec`) for Android/Fire TV (`flutter_client/`)**:
  - Switched default Android hardware decoder in `media_kit_player_adapter.dart` from `mediacodec-copy` to zero-copy
    direct `mediacodec`, eliminating the ~600 MB/s uncompressed RAM bus bottleneck on Fire TV Stick 4K (1st Gen, MT8695).
  - Added in-player `DecoderMode` selector modal (`HW Direct`, `HW Copy`, `SW CPU`) with D-pad navigation (`TvFocusable`)
    and `SharedPreferences` persistence (`player_decoder_mode`).
  - Removed aggressive keyword watchdog that demoted hardware decoding to CPU software on non-fatal engine info messages.
- **Active Playback Error Banner Auto-Dismissal (`player_screen.dart`)**:
  - Filtered transient engine error events on `player.stream.error` when playback is active or position is advancing.
  - Added position stream listener in `PlayerScreen`: automatically clears error banners (`_errorMessage = null`) as soon
    as playback advances past `0:00`.
  - Guarded fatal error dialog rendering with `!isActuallyPlaying`, preventing error dialogs from masking playing video.
- **Production Delivery**:
  - Built and published Android Client release `v1.4.11` (versionCode `157`) to `updates/production/media-server-client.apk`.
  - Immutable backup binary created at `E:\MediaServer\cache\release-build\dual-gpu-validation\release\media-server-api.exe.bak-single-gpu`
    with automated 1-command rollback script `scripts/rollback_single_gpu_transcode.ps1`.
  - Verification: 8/8 `gpu_service_test` Rust integration tests passed, 433/433 Flutter client tests passed, `flutter analyze` 0 warnings / 0 errors.

- **Persistent On-Disk FFmpeg Stderr Capture**: Implemented bounded asynchronous stderr
  logging (`logs/gpu/job-{id}-adapter-{worker}-chunk-{id}-{ts}.log`) during chunk transcoding in
  `rust/src/services/media_pipeline/transcode_worker.rs`. Logs are capped at 4 MiB per chunk with
  a truncation indicator and directory cap at 256 MiB (14-day retention). Successful chunks delete
  their temporary log immediately; failed or timed-out chunks retain their stderr files for post-mortem
  troubleshooting, with log tails surfaced in tracing.
- **Structured AMF Probe & Thermal Telemetry**:
  - `gpu_service.rs`: D3D11 AMF adapter probe failures and timeouts capture FFmpeg stderr into structured
    `tracing::error!` and `warn!` entries with adapter indices and exit codes.
  - `gpu_thermal.rs`: Granular structured debug logs tracking live RX 560X and Vega 8 temperatures,
    sensor telemetry freshness/age, and admission limits (`<85°C` limit).
- **Production Service Activation**: Enabled `MEDIA_SERVER_ENABLE_DUAL_GPU=1` across both `.env` and
  Windows Service NSSM `AppEnvironmentExtra` for `MediaServerRust`, alongside targeted GPU debug logging.
  Startup verification in `logs/rust_api.log` confirms:
  `Detected 2 hardware GPU encoder(s): ["Radeon RX 560X Series", "AMD Radeon(TM) Vega 8 Graphics"]` and
  `Dual-GPU job lanes enabled: one rendition job per physical adapter`.
- **Operational Automation**: Added `scripts/deploy_dual_gpu_service.ps1` for safe stopping, binary backup,
  registry parameter updates, and clean service restart.
- **Validation**: 136 Rust library unit tests passed. The live dual-adapter hardware test
  (`live_dual_gpu_chunk_transcode_and_diagnostic_capture`) passed with live AMF encoding on both GPUs and
  HWiNFO temperatures recorded (RX 560X: 64°C, Vega 8: 60°C). HTTP endpoints (`/api/health`, `/api/system-status`)
  confirmed healthy.

---

## 2026-11-21 — Dual-GPU Stability and 720p Quality Floor

- Added adapter-affine transcode lanes: one RX 560X rendition job and one Vega 8
  rendition job may run concurrently; Vega is limited to 720p and RX handles higher
  tiers. 4K remains single-RX. Stale or over-limit HWiNFO shared-memory readings
  block dual dispatch and pause chunk starts until safe readings return.
- HWiNFO labels are configured with `MEDIA_SERVER_GPU_TEMP_RX_MATCH` and
  `MEDIA_SERVER_GPU_TEMP_VEGA_MATCH`; the default admission ceiling is 85°C and can
  be changed with `MEDIA_SERVER_GPU_MAX_TEMP_C`. The default critical stop is 92°C
  (`MEDIA_SERVER_GPU_CRITICAL_TEMP_C`). Dual mode remains opt-in through
  `MEDIA_SERVER_ENABLE_DUAL_GPU=1`.
- Removed 480p and 360p from the standard ladder, automatic sweep, and management
  queue. Start requests for unsupported quality labels are rejected. On
  2026-11-21, the local HLS cache cleanup removed the 38 remaining 360p/480p
  rendition directories, pruned their references from all 19 cached master
  playlists (with original backups), and removed 44 completed low-tier job rows
  from PostgreSQL. 720p-and-higher cache data and movie catalog rows were kept.
- Validation: `cargo fmt --all -- --check` and `cargo check --tests` pass. The
  release build completed in `cache/release-build/dual-gpu-validation/`. A
  hardware-gated Rust probe passed against live HWiNFO Shared Memory, including
  the dual-admission and per-adapter temperature checks. One-second sequential
  720p AMF scratch encodes passed on both adapters and FFprobe verified both
  outputs. The corrected build is running locally and returns HTTP 200 with dual
  mode still disabled. Relevant React and Flutter tests passed; the concurrent
  dual-GPU scratch run remains gated on explicit readiness. See
  [`DUAL_GPU_STABILITY.md`](DUAL_GPU_STABILITY.md) for the detailed validation
  record and remaining checks.

---

## Media Server Modernization (React + Rust + PostgreSQL)

Full handoff document: **[`docs/MIGRATION_STATUS.md`](MIGRATION_STATUS.md)**  
Authoritative roadmap: **[`docs/FLASK_RUST_REACT_POSTGRES_MIGRATION_ROADMAP.md`](FLASK_RUST_REACT_POSTGRES_MIGRATION_ROADMAP.md)**  
Active branch: `feat/rust-react-postgres-migration`

| Phase | Title | Status |
|:---:|---|:---:|
| 0 | Architecture Audit | ✅ COMPLETE — [`docs/PHASE_0_ARCHITECTURE_AUDIT.md`](PHASE_0_ARCHITECTURE_AUDIT.md) |
| 1 | OpenAPI 3.1 Spec & Automated Contract Tests | ✅ COMPLETE — [`docs/openapi.yaml`](openapi.yaml), contract tests now native Rust: [`rust/tests/api_contracts_test.rs`](../rust/tests/api_contracts_test.rs) (`b007944`; Python suite retired in Slice 7E) |
| 2 | React Web Frontend | ✅ COMPLETE — Vite + React 19 + TS under web/; full 6-phase player parity (Direct/HLS, Subtitles, Controls/Telemetry, Gestures/Ripples, 100% Transcode Gate & Seek Previews, LAN Cast / DLNA) + 172 Vitest tests passing |
| 3 | PostgreSQL Migration | ✅ COMPLETE — Automated migration utility (`scripts/migrate_sqlite_to_postgres.py`) with 100% row parity (852/852 rows), dual psycopg 3 adapter with parameter tokenization & ON CONFLICT translation, 26/26 real-PG integration tests, all core suites verified |
| 4 | Rust API Foundation | ✅ COMPLETE — Modular Rust Axum/Tokio/SQLx crate (`rust/`) with PostgreSQL 18.4 connection pool, health endpoints, movies catalog, system telemetry, and structured tracing |
| 5 | Media Playback & Native Streaming Engine | ✅ COMPLETE — Watch progress upserts, RFC 7233 byte-range Direct Play, 100% native subtitles (embedded container extraction via FFprobe/FFmpeg, OpenSubtitles hash download & gzip decompression via reqwest/flate2, sidecars, and multipart uploads), seek hover frame previews, and dual-GPU transcode telemetry; 61/61 Rust tests passing |
| 2R | React SPA Direct Integration | ✅ COMPLETE — Direct React SPA hosting on Rust with client-side routing fallback and transparent static asset delivery |
| 6 | Multi-GPU Worker Cutover & Active Transcodes UI | ✅ COMPLETE — Autonomous dual-GPU chunked transcoding in Rust with AMD AMF VPP filters and live telemetry |
| 8 | fMP4 Adaptive Streaming & Quality Ladder | ✅ COMPLETE — Fragmented MP4 (`.m4s`) HLS pipeline with `#EXT-X-MAP`, dynamic quality ladder (4K–360p), client-aware direct play, and cross-platform quality selectors |
| 9 | Client Capability Probing & Pre-Transcoding Architecture | ✅ COMPLETE — W3C Media Capabilities API probe, strict 100% transcode gating, Option 1C native resolution baseline, Option 2A layman warnings, automated sweeper, `/manage` operator tooling |
| 7 | Unified Production Cutover & Modernization Completion | ✅ COMPLETE — Slices 7A–7E Delivered & Verified (Rust Axum port 8000 cutover, daemons, operational tooling, full Flask/Waitress decommissioning & final modernization sign-off) |
| 10 | Native Rust Media Scanner & Ingestion Engine | ✅ COMPLETE — 100% Native Rust Scanner Engine in Axum (Slices 10.1–10.5, Options 1A & 2A, 21/21 tests passed, scanner.py decommissioned); [`docs/PHASE_10_WALKTHROUGH.md`](PHASE_10_WALKTHROUGH.md) |
| 11 | Brand Opening Sequence Unification | ✅ COMPLETE (Slices 11.1–11.8 Delivered; On-Device Physical Check Batched) — [`docs/PHASE_11_OPENING_SEQUENCE_PLAN.md`](PHASE_11_OPENING_SEQUENCE_PLAN.md) |
| 13 | Endless Home Discovery Feed, Genre Rails & Hierarchical Navigation | ✅ COMPLETE (Slices 13.1–13.6 Delivered & Verified on Device) — [`docs/PHASE_13_WALKTHROUGH.md`](PHASE_13_WALKTHROUGH.md) |
| 14 | Production-Quality CI/CD Foundations | ✅ COMPLETE — [`docs/CI_CD_FOUNDATIONS_PLAN.md`](CI_CD_FOUNDATIONS_PLAN.md) & [`.github/workflows/ci.yml`](../.github/workflows/ci.yml) |

## 2026-11-17 — Static IP (IPoE Migration) & Apex Domain Redirect Binding

Following Airtel's backend resolution transitioning the connection to static IPoE with reboot persistence:
- **Airtel Static IP Allocation (IPoE):** Connection migrated from dynamic PPPoE to permanent static IPoE with IPv4 address `182.64.234.10`. Verified reboot persistence.
- **Cloudflare DNS Updated:**
  - `media.anisparvez.in` synchronized to `182.64.234.10` (`proxied: false`).
  - `anisparvez.in` (apex) synchronized to `182.64.234.10` (`proxied: false`), replacing legacy GoDaddy parking records.
  - `www.anisparvez.in` configured as CNAME to `anisparvez.in` (`proxied: false`).
- **Caddy Reverse Proxy & TLS Automation:** Added `anisparvez.in, www.anisparvez.in` block in `Caddyfile` with permanent HTTP 301 redirection to `https://media.anisparvez.in{uri}`. Automated DNS-01 ACME challenge issued valid Let's Encrypt certificates for both domains.
- **Router NAT Loopback:** Enabled NAT loopback on the Zyxel AOT-5222ZY gateway, ensuring LAN clients can resolve and access `media.anisparvez.in` and `anisparvez.in` directly via the public IP.
- **Operational Tooling Added:** Authored `scripts/restart_caddy_service.bat` for elevated Caddyfile sync and service restarts.
- **Reference Docs:** [`docs/PLAN_STATIC_IP_AND_APEX_REDIRECT_BINDING.md`](PLAN_STATIC_IP_AND_APEX_REDIRECT_BINDING.md) and [`docs/WALKTHROUGH_STATIC_IP_AND_APEX_REDIRECT_BINDING.md`](WALKTHROUGH_STATIC_IP_AND_APEX_REDIRECT_BINDING.md).

## 2026-11-14 — Flutter SDK 3.50.0 Upgrade, Dependency Alignment & CI 100% Green

Following the unpinned `channel: stable` Flutter upgrade on GitHub Actions CI runners:
- **Local SDK Upgrade (`D:\src\flutter`):** Upgraded local Flutter SDK from 3.47.7 to 3.50.0 (Dart 3.14.0, DevTools 2.61.0).
- **Windows 10 SDK Invariant Preserved:** Preserved and re-applied the 35-line host patch in `packages/flutter_tools/lib/src/windows/visual_studio.dart` (`D:\WindowsKits\10` detection fallback). Recompiled Flutter tool and verified with `flutter doctor` (all items checkmarked `[√]`).
- **Dependencies Upgraded (`flutter_client/`):** Ran `flutter pub upgrade`, updating 21 dependencies (including `flutter_riverpod 3.5.0`, `go_router 18.1.4`, `material_ui 1.11.0`, `wakelock_plus 1.8.2`, `shared_preferences_android 2.5.5`).
- **Analysis Diagnostics Resolved:** Configured `deprecated_member_use: ignore` in `flutter_client/analysis_options.yaml` to address the Flutter 3.50 deprecation of `package:flutter/material.dart` in favor of `material_ui`. Static analysis completed with 0 issues (`No issues found!`).
- **Test Suite Pass:** Local media_kit safe test suite `.\scripts\run_flutter_tests.ps1` completed with 425/425 unit/widget tests passing (0 failures). Web Vitest suite passed 337/337 tests.
- **GitHub Actions CI Verified:** CI run [`43490307351`](https://github.com/anis7t/anis-home-media-server/actions/runs/43490307351) achieved **100% green pass** across all four concurrent status check jobs: `Rust Backend (Axum)`, `React 19 Frontend (SPA)`, `Flutter Client (Android / TV)`, and `Secrets & Security Scan`.
- **Reference Docs:** [`docs/PLAN_FLUTTER_SDK_UPGRADE_AND_DEPENDENCY_MIGRATION.md`](PLAN_FLUTTER_SDK_UPGRADE_AND_DEPENDENCY_MIGRATION.md) and [`docs/WALKTHROUGH_FLUTTER_SDK_UPGRADE.md`](WALKTHROUGH_FLUTTER_SDK_UPGRADE.md).

## 2026-11-14 — Airtel Bihar Relocation, Static IP Ingress & WAN Upload Benchmark

Following the physical relocation from Guwahati to Bihar on the Airtel Xstream Fiber connection:
- **Router Reconfiguration (Zyxel AOT-5222ZY):** Factory-reset gateway recovered. Reconfigured and activated static DHCP reservation binding laptop Ethernet MAC `08:97:98:74:35:E5` to `192.168.1.16` via `/cgi-bin/staticDHCP.cgi`. Restored NAT Port Forwarding rules for HTTP (`80`), HTTPS (`443`), and MediaServer (`8000`).
- **Host Configuration (Windows 11):** Configured `Ethernet` interface with static IPv4 `192.168.1.16/24`, Gateway `192.168.1.1`, and DNS `192.168.1.1` / `1.1.1.1`.
- **Dynamic Cloudflare DNS Update:** Automatically discovered new Bihar static public IP (`223.235.84.179`) and updated Cloudflare DNS A-record for `media.anisparvez.in` with `proxied: false` (DNS-only, bypassing Cloudflare proxy limits and tunnels).
- **Decrypted Configuration Backup:** Fresh XML backup downloaded and decrypted to `D:\Airtel xstream fiber\live_now.xml` and synced to `backup_with_portforward.xml`.
- **ISP Speedtest & Upload Benchmark:**
  - Ookla Speedtest: **201.05 Mbps** download, **153.17 Mbps** upload, **0.0% packet loss**, **0.10ms idle jitter**.
  - Direct Caddy Ingress Benchmark: Production 8 MiB chunk uploads measured at **157.59 Mbps** over HTTPS (`https://media.anisparvez.in`), achieving 100% saturation of the ISP upload pipe without proxy bottlenecks.
- **Reference Docs:** [`docs/PLAN_ROUTER_STATIC_IP_BIHAR_MIGRATION.md`](PLAN_ROUTER_STATIC_IP_BIHAR_MIGRATION.md), [`docs/WALKTHROUGH_ROUTER_STATIC_IP_BIHAR_MIGRATION.md`](WALKTHROUGH_ROUTER_STATIC_IP_BIHAR_MIGRATION.md), and [`scripts/update_cloudflare_dns.ps1`](../scripts/update_cloudflare_dns.ps1).

## 2026-11-04 — Linux Container and Helm Pilot (Not Production)

Added an isolated Linux-container path while keeping the native Windows production deployment unchanged:

- **Docker image:** Multi-stage Node 24 SPA build, Rust 1.88 release build, and Debian runtime with FFmpeg CPU encoders.
- **Compose:** API and PostgreSQL 18.4 services, private loopback API port, a fresh database volume, separate cache volume, and a separate local media bind mount by default.
- **Helm:** Single-replica API Deployment, PostgreSQL StatefulSet, persistent media/cache/database claims, health probes, and external Kubernetes Secret references. No Ingress, production media mount, or production database migration is configured.
- **Container portability:** Linux path defaults, SIGTERM handling, Linux FFmpeg child-process cleanup, CPU fallback/non-AMF thermal gating, writable GPU diagnostic log paths, and optional storage telemetry for explicitly configured container mounts.
- **Operations notes:** [`docs/CONTAINER_DEPLOYMENT.md`](CONTAINER_DEPLOYMENT.md) and [`deploy/helm/media-server/README.md`](../deploy/helm/media-server/README.md).

## 2026-11-03 — Production Release v1.4.8 (Android/TV, Web & Rust)

Production release covering account-scoped playback progress, upload-time Recently Added ordering, HLS initialization-file cleanup, and the current HLS seek/quality continuity work.

- **Android/TV:** Published the signed universal APK as v1.4.8 (versionCode 154, package `in.anisparvez.media_server_client`, minSdk 24, targetSdk 36). APK SHA-256: `63af9814a082e7fb5f9a59de179dd8fc2f3d00bd96ac862adec7d8518d178e2f`.
- **Rust server and web:** Deployed the Rust release binary and React bundle to the production host. Local and public `/health` checks returned 200.
- **Continue Watching:** Android progress writes use the authenticated API client and device identity; the server orders the account's in-progress titles by last saved progress. On the connected phone, playing *Verity* updated its saved position and moved it to the first Continue Watching card.
- **Recently Added:** `added_at` records catalog/upload time, with existing rows backfilled from media-file modification time. The Android and web sections sort by this value; the web section is present on `/`.
- **HLS initialization artifacts:** The scanner excludes `init.mp4`, `init_chunk_<n>.mp4`, and legacy `init_*.mp4` fixtures. `/api/movies` hides these rows immediately. The production scan pruned nine `init_*` catalog rows and left all nine physical files in `D:\Flicks` untouched.
- **Production verification:** The public update manifest reports v1.4.8/code 154. The APK downloaded from the public endpoint matched the manifest SHA-256 and was installed on the connected Android phone. After a cold launch, the phone showed Verity first in Continue Watching and the Recently Added rail in upload-time order; the web app showed Recently Added and no `init_*` titles.
- **Regression checks:** Rust integration HLS filter/cleanup and HLS route suite (19 passed), Continue Watching ordering (1 passed), Flutter progress/auth suite (7 passed), Flutter HLS seek/resume suite (5 passed), and web library suite (12 passed).
- **Rollback backup:** `backups/prod-release-2026-11-03_004746/` contains the previous production APK, manifest, registry, Rust executable, and web bundle.
- **Release provenance:** The Android manifest's `gitCommit` is `ba6f980`, the repository HEAD when the APK was published. The artifacts included the working-tree changes recorded in this release entry; this commit records those sources after deployment.

## Current Open User Reports — 2026-11-03

**Issues 15–17** are tracked in
[`docs/Current issues.md`](Current%20issues.md).

- **Issue 15 release:** Commit `7892192` shipped as Android/TV v1.4.9 (versionCode 155). Local and
  public health and update endpoints returned 200, and the connected phone updated successfully.
  The phone search action works from the Library screen, but the Home feed still lacked direct search;
  this follow-up is now Issue 16. Physical TV focus/search verification remains pending. The local
  Gitleaks binary was unavailable during the release checks.
- **Issue 16 implementation:** Android phone Home now has a borderless 64dp full-width search field
  with in-place full-catalog results; the phone bottom bar and duplicate Library links are removed.
  Home, discovery categories, Settings, and the Admin Hub remain reachable from the top-left side
  drawer, which is also available from Settings. The legacy `/library` route and Android TV rail are
  preserved. No production APK has been published for Issue 16.
- **Verification:** `flutter analyze` passed; the full Flutter suite passed (**422 passed, 13
  skipped**). Built and installed a local v1.4.9/versionCode 155 preview APK on the connected phone.
  On-device checks confirmed the borderless full-width Home search, drawer opening, live filtering
  (`Aliens` returned one title), and clearing back to the endless feed. Physical TV verification is
  pending. Issue 16 has not been published to production.
- **Issue 17 implementation:** Phone Home poster rows now use responsive three-column grids with full
  artwork visible; Home search results use three columns as well. TV rails and standalone Library
  layout are unchanged. Widget checks cover 320/360/430dp widths. `flutter analyze` and the focused
  Home/card suite passed (**17 tests**). The local v1.4.9/code 155 APK was installed and visually
  checked on the connected I2217 phone; no production release was made for Issue 17.

The owner expects to report more issues later.

## 2026-11-02 — HLS fMP4 Quality Switching, Seek Stall & Seekbar Timeline Alignment (Android v1.4.7)

Resolved in-flight quality switching stall, fMP4 segment numbering discontinuity, and seekbar timeline/frame preview alignment on Android / Fire TV, published Production Release v1.4.7 (versionCode 153), and verified end-to-end on physical Android device (`192.168.1.6:37603`):
- **Monotonic fMP4 HLS Pipeline & Continuous Segment Indexing (`rust/`):**
  - Eliminated chunk-boundary PTS/DTS resets in `chunk_transcode.rs` and `transcode_worker.rs` using monotonic `-output_ts_offset` and absolute `-segment_time_delta`.
  - Enforced continuous segment sequence numbering (`segment_%06d.m4s`) across chunk boundaries in master and variant playlists (`hls_service.rs` & `hls.rs`).
  - Added dynamic playlist slicing on seek/quality change: when client requests `playlist.m3u8?offset=<sec>`, the playlist begins strictly from the target segment with `#EXT-X-START:TIME-OFFSET=0`, eliminating libmpv segment-skipping storms and playback stalls.
- **Client Decoupled Broadcast Streams & Seekbar Alignment (`flutter_client/`):**
  - In `MediaKitPlayerAdapter`, replaced getter-based ternary streams with persistent broadcast `StreamController<Duration>` wrappers (`_positionController`, `_durationController`) that dynamically transform internal events with `p + _baseTimelineOffset` and cache `_totalKnownDuration`.
  - In `PlayerScreen`, guarded duration stream listener so `_duration` is never reset to zero or collapsed to the slice duration upon quality changes.
  - Aligned seekbar timeline position and frame preview thumbnail lookups across all streams.
- **Production APK v1.4.7 Released:**
  - Published signed release APK (versionCode 153, SHA-256 `d0e1de4dc6295abab2200ef8a98a5170c097ded0672c99465c8009b135349ecc`).
  - Installed and verified live on physical Android device via Wireless ADB on *Verity* ($2:00:56$): mid-stream quality switch to 1080p HLS maintained exact movie position (`1:13:16 / 2:00:56`), backward seek to `32:19` and forward seek to `1:45:00` positioned the seekbar thumb precisely without resetting to `0:00`.
- **Verification:** All 421 tests passed in `flutter test` (100% pass rate), zero issues in `flutter analyze`, and 23/23 endpoints verified in `python scripts/probe_android_api.py`.
- **Walkthrough:** [`docs/WALKTHROUGH_SEEKBAR_TIMELINE_AND_PREVIEW_ALIGNMENT_FIX.md`](WALKTHROUGH_SEEKBAR_TIMELINE_AND_PREVIEW_ALIGNMENT_FIX.md).
- **Session Handoff:** [`Handoffs/2026-11-02_23-55_antigravity_seekbar-timeline-and-preview-alignment-fix.md`](../Handoffs/2026-11-02_23-55_antigravity_seekbar-timeline-and-preview-alignment-fix.md).

## 2026-11-01 — TMDb Metadata Enrichment, Scene Tag Stripping & Resilient Retries

Resolved missing metadata for uploaded movies (specifically *Verity 2026 1080p WEB-DL HEVC x265 5.1 BONE.mkv* uploaded through the web client):
- **Root Cause & Forensics:**
  1. Web upload completion handler (`build_success` in `upload.rs`) pre-inserted a fallback row into PostgreSQL `movies` table (`INSERT INTO movies (filename, title, year) VALUES (...) ON CONFLICT DO NOTHING`) so details routes worked immediately.
  2. `ScannerEngine::scan` queried `SELECT filename FROM movies` and skipped any file present in `indexed_set`. Since the placeholder row was in `movies`, the scanner skipped TMDb lookup and metadata enrichment completely.
  3. Upload pipeline's `parse_title_year` merely replaced dots and underscores with spaces, preserving scene tags (`1080p`, `WEB-DL`, `HEVC`, `x265`, `5.1`, `BONE`).
  4. Intermittent TLS handshake connection resets (`WinError 10054`) on `api.themoviedb.org` due to Indian ISP SNI filtering, with no multi-host retry fallback.
- **Resilient CloudFront TMDb Client (`tmdb_client.rs`):** Updated default base URL to `https://api.tmdb.org/3` with multi-host fallback to `https://api.themoviedb.org/3` on retry attempts. Added 4-attempt exponential backoff with `Retry-After` header extraction on HTTP 429 rate limits.
- **Upload Pipeline Title Sanitization (`upload_service.rs`):** Delegated `parse_title_year` directly to `FilenameParser::parse_filename`, ensuring scene tags and copy counters are stripped from fallback database records on upload.
- **Scanner Incomplete Movie Detection & Enrichment (`engine.rs`):**
  - Updated `ScannerEngine::scan` to query `filename, tmdb_id, title, overview, last_metadata_refresh`.
  - Partitioned records so rows with `tmdb_id IS NULL` (and not verified as missing within the last 4 hours) are enqueued for ingestion and metadata enrichment.
  - On conflict, updates PostgreSQL `movies` with official TMDb ID, title, year, synopsis, poster, backdrop, runtime, genres, vote average, and `details_json`.
  - Posters and backdrops are downloaded and cached immediately via `TmdbArtworkService::get`.
- **Live Database & Production Service Verification:**
  - *Verity* enriched in PostgreSQL: `tmdb_id = 1283515`, title `'Verity'`, year `2026`, poster `'/rmaNMA1seHqpjtnYKzyynFAr1g8.jpg'`, backdrop `'/cKetrF2dAnQ0AMV5i4BMOs41I5P.jpg'`, genres `'Mystery, Thriller'`, runtime `117` min, vote average `6.662`.
  - TMDb poster endpoint `GET /tmdb-poster/1283515` serves 43,740 bytes JPEG (HTTP 200).
  - TMDb backdrop endpoint `GET /tmdb-backdrop/1283515` serves 40,807 bytes JPEG (HTTP 200).
  - All 385 Rust tests pass (131 unit + 254 integration).
  - All 336 React tests pass, 0 typecheck/lint errors.
  - All 48 Flutter library tests pass, 0 analyze errors.
  - Android API contract probe: all 23 endpoints pass.
- **Documentation:** Implementation plan in [`docs/PLAN_TMDB_METADATA_ENRICHMENT_AND_RETRY_RESILIENCE.md`](PLAN_TMDB_METADATA_ENRICHMENT_AND_RETRY_RESILIENCE.md) and walkthrough in [`docs/WALKTHROUGH_TMDB_METADATA_ENRICHMENT_AND_RETRY_RESILIENCE.md`](WALKTHROUGH_TMDB_METADATA_ENRICHMENT_AND_RETRY_RESILIENCE.md).

## 2026-11-01 — Fire TV Playback Resume & Transcode Quality Presets Fix

Resolved two playback defects on Fire TV Stick 4K (Android client, account `anis7t@gmail.com`):
- **Playback Resume Fix (`movie_service.rs`):** PostgreSQL `progress` stores `position` and `duration` as `FLOAT4` (`real`). Rust row decoding called `r.try_get::<f64, _>("position").unwrap_or(0.0)`, silently swallowing SQLx type-coercion errors and returning `position: 0.0` for all movies in `/api/movies` and `/api/movie/{filename}`. Client-side `hasProgress = movie.position > 10` failed, hiding the Resume button. Fixed by casting to `::DOUBLE PRECISION` in SQL and adding resilient `f32`/`f64` fallback decoding in Rust.
- **Transcode Quality Presets Fix (`gpu_service.rs` & `media_kit_player_adapter.dart`):**
  - AMD AMF hardware encoder (`h264_amf`) lacked explicit profile and level parameters, defaulting SPS to `level: -99` which Android `MediaCodec` rejected on Fire TV. Fixed by injecting universal `-profile:v high -level 4.1` and `-profile:v main` (for HEVC).
  - Fixed one-time `waitUntilFirstFrameRendered` completer reuse in Flutter `MediaKitPlayerAdapter`, adding a per-stream watchdog to ensure `fallbackToSoftwareDecoder()` triggers if hardware decoding stalls.
  - Avoided sequential chunk fetch storms in libmpv by opening HLS streams with `start: null` and dispatching `player.seek(startPosition)` after stream initialization.
- **Verification:**
  - `GET /api/movie/Verity...` returns `position: 1412.9`, `duration: 7256.8`, `percent: 19.5%`.
  - Transcoded HLS chunks verified with `ffprobe` as `profile=High` and `level=41`.
  - All 131 Rust library tests passed; Android API probe passed 23/23 endpoints.
  - Flutter client passed `flutter analyze` (0 issues) and `flutter test test/features/player/` (116/116 tests passed).
  - Production binary rebuilt in `release` mode and deployed under `MediaServerRust` NSSM service.
- **Documentation:** Implementation plan in [`docs/PLAN_FIRE_TV_RESUME_AND_QUALITY_PRESET_FIX.md`](PLAN_FIRE_TV_RESUME_AND_QUALITY_PRESET_FIX.md) and walkthrough in [`docs/WALKTHROUGH_FIRE_TV_RESUME_AND_QUALITY_PRESETS.md`](WALKTHROUGH_FIRE_TV_RESUME_AND_QUALITY_PRESETS.md).

## 2026-10-31 — Transcode Single-GPU Hardening & Thermal Pacing (Acer Nitro 5 Multi-GPU Thermal Fix)

Permanently remediated the recurring Kernel-Power Event ID 41 (`BugcheckCode = 0`, `THERMTRIP#` hardware power-loss shutdowns) during heavy video transcoding on the Acer Nitro AN515-43 mobile workstation:
- **Root Cause & Forensic Diagnosis:** While the October 24 fix dedicated 4K (`>= 2160p`) transcoding to a single GPU, all lower resolution tiers (1080p, 720p, 480p, 360p) continued to allocate 2 concurrent workers across both the integrated AMD Radeon Vega 8 (`dx11:0`) and discrete Radeon RX 560X (`dx11:1`). Heavy downscaling at aggregate >300 FPS saturated the laptop's shared copper heatpipe assembly and DDR4 system memory bus. Sustained load pushed APU junction temperatures beyond 105°C, triggering hardware `THERMTRIP#` VRM power cutoffs.
- **Dedicated Discrete GPU Isolation (`gpu_service.rs` & `transcode_worker.rs`):** Updated `GpuService::is_dual_gpu_enabled()` to default to `false`. When disabled, `GpuService::get_gpu_workers()` and `TranscodeWorker::execute_job()` strictly allocate the dedicated discrete AMD Radeon RX 560X (4GB GDDR5 dedicated VRAM, 112 GB/s bandwidth), keeping the integrated Vega 8 completely idle for transcode workloads. Drops total silicon thermal draw by ~45W and frees 100% of DDR4 system RAM bandwidth.
- **Inter-Chunk Thermal Pacing:** Added a configurable asynchronous 1000ms inter-chunk breather (`MEDIA_SERVER_CHUNK_BREATHER_MS=1000`) between sequential 60-second chunk dispatches in the worker loop. Prevents monotonic heat accumulation and allows GPU VRMs and junction temperatures to stabilize and clear transient DirectX/AMF resources.
- **Process Priority Guard (`BELOW_NORMAL_PRIORITY_CLASS`):** Configured Windows subprocess creation flag `0x00004000` for FFmpeg chunk workers, ensuring background transcoding never starves Windows DWM or the Axum HTTP server.
- **Verification & Live Production Proof:**
  - Rust test suite passed **242/242 tests** (`cargo test -- --test-threads=1`).
  - Android API contract probe passed **22/22 endpoints** (`scripts/probe_android_api.py`).
  - Production service `MediaServerRust` compiled in release mode in 15.44s and restarted cleanly.
  - Job #1134 (*Verity 2026* 480p) recovered from `failed` to `queued`, claimed on discrete GPU alone (`Radeon RX 560X Series`), with previously crashing chunks (18, 19, 20) regenerating cleanly with 1000ms cooldowns at a steady 5.5x–6.0x realtime speed and zero system events.
- **Documentation:** Implementation plan in [`docs/PLAN_TRANSCODE_SINGLE_GPU_THERMAL_HARDENING.md`](PLAN_TRANSCODE_SINGLE_GPU_THERMAL_HARDENING.md) and walkthrough in [`docs/WALKTHROUGH_TRANSCODE_SINGLE_GPU_THERMAL_HARDENING.md`](WALKTHROUGH_TRANSCODE_SINGLE_GPU_THERMAL_HARDENING.md).

## 2026-10-29 — Production-Quality CI/CD Foundations (GitHub Actions)

Delivered production-grade Continuous Integration for Anis' Home Media Server across all application tiers and security gates:
- **Unified 4-Pillar GitHub Actions Pipeline:** Automated validation pipeline in [`.github/workflows/ci.yml`](../.github/workflows/ci.yml) with four isolated, concurrent jobs: `backend` (Rust Axum), `frontend` (React 19 SPA), `flutter` (Flutter Client for Android & TV), and `security` (Secrets & Security Scan).
- **Backend Job (`backend`):** Spins up ephemeral PostgreSQL 17 container on port 5432 with healthchecks, installs system dependencies (`pkg-config`, `libssl-dev`, `ffmpeg`), caches Cargo registry/targets, checks formatting (`cargo fmt --check`), enforces zero Clippy warnings (`cargo clippy --all-targets -- -D warnings`), synthesizes a 1s test media fixture via `ffmpeg` to isolate from private media roots, and executes the full test suite (`cargo test --no-fail-fast -- --test-threads=1`, 242 tests passing).
- **Frontend Job (`frontend`):** Clean install via `npm ci`, TypeScript typechecking (`npm run typecheck`), linting (`npm run lint`), Vitest unit testing (`npm run test`), and production bundling (`npm run build`).
- **Flutter Client Job (`flutter`):** Sets up Java 17 Temurin and Flutter stable with tool cache caching, fetches packages (`flutter pub get`), verifies zero static analysis or linter issues (`flutter analyze`), and runs all 417 offline unit, widget, architecture contract, and brand intro tests (`flutter test`).
- **Secrets & Security Scan Job (`security`):** Integrated Gitleaks security auditing (`gitleaks/gitleaks-action@v3.0.0`) configured via [`.gitleaks.toml`](../.gitleaks.toml) with zero-tolerance detection for leaked API keys, tokens, high-entropy secrets, and PII across full commit history and PR diffs, with surgical allowlists for test fixtures and documentation.
- **GitHub Native Secret Scanning & Push Protection:** Activated repository-wide native GitHub Secret Scanning and Secret Scanning Push Protection via GitHub REST API, proactively intercepting and blocking secret leaks at the `git push` boundary before commits can enter the remote repository.
- **Strict Database & Secret Safety:** Explicit CI environment overrides (`MEDIA_SERVER_DATABASE_URL`, `MEDIA_SERVER_TEST_DATABASE_URL`, `DATABASE_URL`) guarantee 100% isolation from production data. No production secrets or paths exist in workflow definitions.
- **Documentation & Verification Guide:** Created [`docs/TESTING.md`](TESTING.md) detailing test architecture, local reproduction commands, troubleshooting, active branch protection rules, and staging/live probe exclusions. Added live workflow status badge to [`README.md`](../README.md). Plans and walkthroughs: [`docs/CI_CD_FOUNDATIONS_PLAN.md`](CI_CD_FOUNDATIONS_PLAN.md), [`docs/PLAN_FLUTTER_CI.md`](PLAN_FLUTTER_CI.md), [`docs/PLAN_BRANCH_PROTECTION.md`](PLAN_BRANCH_PROTECTION.md), and [`docs/PLAN_SECRETS_AND_PII_SCANNING.md`](PLAN_SECRETS_AND_PII_SCANNING.md).
- **Active Branch Protection on `main`:** Configured repository branch protection requiring all four CI checks (`Rust Backend (Axum)`, `React 19 Frontend (SPA)`, `Flutter Client (Android / TV)`, `Secrets & Security Scan`) and `strict: true` up-to-date branch alignment before merging PRs.



## 2026-10-25 — Phase 13: Endless Home Discovery Feed, Genre Rails & Hierarchical Navigation (Flutter Mobile & TV)

Delivered a complete discovery and navigation overhaul to the Flutter client on Android Phone and Android TV / Fire TV Stick 4K, published Production Release v1.4.0 (versionCode 146), and verified live on physical hardware (`192.168.1.6:40283`):
- **Endless Discovery Feed:** Replaced static 8-item recent movies grid with dynamic, multi-category horizontal discovery rails: Continue Watching rail, Recently Added collection rail with "View All (N) →", density-sorted Genre Rails (Comedy, Sci-Fi, Thriller, Action, Horror, Drama, Animation, etc.) lazily loaded on scroll threshold via Riverpod `HomeFeedController`, and an elegant end-of-feed exploration card.
- **Modern Frosted Obsidian Tree Navigation:** Replaced traditional hamburger menus with an ultra-translucent `FrostedTreeDrawer` with 25px Gaussian backdrop blur over live movie artwork. Features an interactive hierarchical tree: 🎬 All Movies `[33]`, 🕒 Recently Added `[NEW]`, 🏷️ Genres `[14]` with expandable branch and leaf count chips, 📅 Release Eras `[5]`, ⚙️ Settings and Admin Hub shortcuts, with rotating chevrons, neon-red active indicators, and one-tap filtered navigation.
- **TV & Mobile Focus Parity:** Full `TvFocusable` integration across all rails and tree leaves for 2D D-pad remote navigation alongside fluid inertia-driven touch gestures and left-edge swipe drawer activation on mobile.
- **Production APK v1.4.0 Released:** Published signed release APK `updates/production/media-server-1.4.0.apk` (versionCode 146, SHA-256 `5832f2953110ba7783bcbe8fb1e8d2e6c9b09cbc979d3cb6919335576502f4d0`).
- **Live Device Verification:** Installed onto physical phone via ADB; verified endless feed lazy-loading, tree drawer expansion, and one-tap Science Fiction genre filter navigation.
- **Verification:** 12/12 home tests passed in `flutter test`, zero issues in `flutter analyze`.
- **Walkthrough:** [`docs/PHASE_13_WALKTHROUGH.md`](PHASE_13_WALKTHROUGH.md).
- **Roadmap / Plan:** [`docs/PHASE_13_HOME_FEED_NAVIGATION_PLAN.md`](PHASE_13_HOME_FEED_NAVIGATION_PLAN.md).
- **Session Handoff:** [`Handoffs/2026-10-25_01-20_antigravity_phase-13-endless-feed-and-tree-navigation-v1.4.0.md`](../Handoffs/2026-10-25_01-20_antigravity_phase-13-endless-feed-and-tree-navigation-v1.4.0.md).

## 2026-10-25 — Phase 12.7 Hotfix: Storage Audit Timeout & Library Scan Reliability Fix & Android Release v1.3.2

Resolved Storage & Retention audit timeout (`DioExceptionType.receiveTimeout: 5000ms`) and Home screen library scan button intermittent failures, published Production Release v1.3.2 (versionCode 145), and verified on physical Android device (`192.168.1.6:40283`):
- **Server-Side In-Memory TTL Audit Cache:** In `rust/src/services/storage_service.rs`, added 60-second in-memory TTL cache (`AUDIT_CACHE`) reducing repeated query latency from 25.9s to 9.5ms (2,700x speedup), optimized `walk_videos` to $O(1)$ `HashSet`, and added `invalidate_audit_cache()` on orphan cache purge.
- **Client Network Timeout Extension:** In `flutter_client/lib/core/api/api_client.dart`, increased default timeouts from 5s to 15s connect / 30s receive & send, with dedicated 60s timeout in `AdminRepository` for disk and cache auditing.
- **Decoupled Home Scan Trigger:** In `LibraryController.triggerScan()`, decoupled `loadLibrary(isRefresh: true)` with `unawaited(...)` so background library refreshes do not cause false-negative scan failure toasts; updated `LibraryRepository` to accept HTTP 200 and 202.
- **Live Device Verification:** Verified on physical phone via ADB; Storage & Retention Hub renders full storage pool breakdown (D: 1022.6 GB / 1170.0 GB, E: 90.2% free, 148.6 GB active cache) with zero timeouts, and Home scan button triggers scan with green toast confirmation ("Library scan started successfully").
- **Production APK v1.3.2 Released:** Published signed release APK `updates/production/media-server-1.3.2.apk` (versionCode 145, SHA-256 `478f864d9c5cbde710513ee7ccd36871069a717ca274e121631e1d1c4d8d2cf0`).
- **Verification:** 72/72 tests passed in `flutter test`, zero issues in `flutter analyze`, and 22/22 endpoints verified in `python scripts/probe_android_api.py`.
- **Walkthrough:** [`docs/WALKTHROUGH_STORAGE_TIMEOUT_AND_SCAN_FIX.md`](WALKTHROUGH_STORAGE_TIMEOUT_AND_SCAN_FIX.md).
- **Session Handoff:** [`Handoffs/2026-10-25_00-40_antigravity_storage-audit-timeout-and-scan-button-fix-v1.3.2.md`](../Handoffs/2026-10-25_00-40_antigravity_storage-audit-timeout-and-scan-button-fix-v1.3.2.md).

## 2026-10-25 — Phase 12.6 Hotfix: Google OAuth Deep-Link Routing Fix & Android Release v1.3.1

Resolved GoRouter unhandled location exception (`GoException: no routes for location: ahms://auth/callback?session_token=...`) on Android mobile devices during Google OAuth sign-in, published Production Release v1.3.1 (versionCode 144), and verified directly on connected device:
- **GoRouter Custom Scheme Interception:** In `flutter_client/lib/app/routes.dart`, added top-level `redirect` detecting `ahms://auth/callback` (alongside `/auth/callback` and `/callback` fallback routes) to seamlessly extract `session_token`, trigger user profile hydration, and route to `AppRoutes.settings` with zero unhandled route exceptions.
- **Navigation Exception Safety Net:** Added `onException` handler in `GoRouter` to gracefully recover and redirect to Settings if any malformed or unhandled intent URI is delivered.
- **Idempotent Token Processing:** Guarded `AuthNotifier.setSessionToken` with an active token match check to eliminate redundant remote calls and race conditions between GoRouter and `OAuthLauncherService` / `app_links`.
- **Centralized Riverpod Router Provider:** Replaced ad-hoc router instantiation with persistent `routerProvider` in `routes.dart` and `app.dart`.
- **Live Device Verification:** Tested on physical phone (`192.168.1.6:40283`) via ADB; dispatched `ahms://auth/callback?session_token=...` intent, captured logcat confirming `[OAuthLauncherService] Captured session token from deep link!`, and verified Settings renders authenticated Admin profile with zero errors.
- **Production APK v1.3.1 Released:** Published signed release APK `updates/production/media-server-1.3.1.apk` (versionCode 144, SHA-256 `a20de9f209e5c1d012177430e5955d93fd9ab18c9bd4ea50f8fd1b4c9dab8569`) to the production update channel.
- **Verification:** 78/78 auth and admin tests passed, 0 issues in `flutter analyze`, and live device verified via ADB.

## 2026-10-24 — Phase 12: Mobile & TV Auth Parity, Native Admin Hub & Android Release v1.3.0

Delivered 100% feature and authentication parity to the Flutter client on Android Phone and Android TV / Fire TV, published Production Release v1.3.0 (versionCode 143), and verified end-to-end integration:
- **Mobile Phone Auth Views:** Google OAuth CustomTab sign-in (`ahms://auth/callback`), Admin PIN bottom sheet, and Account Profile Card in Settings.
- **Android TV Remote Auth:** 240px high-contrast QR code display with 5-char pair code, live SSE & polling sync, and TV on-screen D-pad numeric keypad for direct Admin PIN login.
- **Native Admin Hub:** Embedded role-gated settings hub with Dual-drive Storage Pool HUD (Drive `D:`/`E:`), transcode dashboard with live AMD RX 560X & Vega 8 telemetry, connected devices registry with presence chips, and TMDb library scan triggers.
- **Production APK v1.3.0 Released:** Compiled and published signed release APK `updates/production/media-server-1.3.0.apk` (versionCode 143, SHA-256 `ec0e3cb434a967a7b2711452e48345e031b60bc733c3a02c6760c39de6015d5a`). Verified via `GET /api/app/update?channel=production` and `HEAD /api/app/download?channel=production`. Automatically prevents registry drift via connected ADB device detection in `scripts/release_android.py`.
- **Verification:** 408/408 tests passed in `flutter test` (51 Auth, 24 Admin, 333 core), zero issues in `flutter analyze`, and 22/22 endpoints verified in `python scripts/probe_android_api.py`.
- **Walkthrough:** [`docs/PHASE_12_WALKTHROUGH.md`](PHASE_12_WALKTHROUGH.md).
- **Roadmap:** [`docs/PHASE_12_FLUTTER_AUTH_ADMIN_TV_ROADMAP.md`](PHASE_12_FLUTTER_AUTH_ADMIN_TV_ROADMAP.md).
- **Session Handoff:** [`Handoffs/2026-10-24_23-15_antigravity_phase-12-auth-admin-parity-and-release-1.3.0.md`](../Handoffs/2026-10-24_23-15_antigravity_phase-12-auth-admin-parity-and-release-1.3.0.md).

---

## 2026-10-24 — 4K GPU Transcode Stability & Dashboard Telemetry Fix (Category 5.7 resolved)

Resolved unexpected hard system resets (Kernel-Power Event 41) caused by dual-GPU 4K HEVC contention, eliminated background sweeper retry loops, and fixed the Transcode Dashboard active job visibility blindspot:
- **Dashboard Active Job Prioritization:** Implemented `JobService::list_for_dashboard` with a CTE that guarantees 100% of active (running/queued) jobs are always selected first regardless of creation date, followed by recently updated jobs (`updated_at DESC`). Resolves the issue where older active jobs (like Job #776 created on Oct 17) were omitted by `ORDER BY created_at DESC LIMIT 50` and caused the UI to report "0 active transcodes".
- **Dedicated Single Discrete GPU for 4K:** Preserved 4K HLS transcoding per user directive for browser playback, but pinned 4K HEVC tiers to 1 dedicated worker on the discrete AMD Radeon RX 560X (4GB GDDR5). The integrated Vega 8 stays idle during 4K, eliminating dual-GPU APU memory bus contention and display driver watchdog deadlocks. Added `MEDIA_SERVER_TRANSCODE_WORKERS_4K=1` to `.env`.
- **Sweeper Circuit Breaker:** In `rust/src/services/transcode_sweeper.rs`, added checks to permanently respect `canceled` status and lock out failed jobs with `attempts >= 3`, preventing infinite retry loops upon system boot.
- **Verification:** Unit tests in `gpu_service` (6/6), integration test `test_list_for_dashboard_always_prioritizes_active_jobs` (1/1), and Android contract probe (22/22) pass. Deployed release binary to `MediaServerRust` (port 8000). Active runaway job canceled and system verified stable at 0% idle GPU load.
- **Walkthrough:** [`docs/WALKTHROUGH_GPU_TRANSCODE_CRASH_AND_DASHBOARD_FIX.md`](WALKTHROUGH_GPU_TRANSCODE_CRASH_AND_DASHBOARD_FIX.md).
- **Plan:** [`docs/PLAN_GPU_TRANSCODE_CRASH_AND_DASHBOARD_FIX.md`](PLAN_GPU_TRANSCODE_CRASH_AND_DASHBOARD_FIX.md).

---

## 2026-10-24 — 4K HEVC Streaming & Smart Direct Play (Category 5.6 resolved)

Resolved 4K streaming stall on Android mobile clients (*Ghost in the Cell*):
- **Root Cause:** Mobile SoCs lack hardware decoding blocks for 4K H.264 (AVC) and reject AMF SPS tags. The server previously used `h264_amf` for all tiers, causing MediaCodec failure and unaccelerated CPU decoding stalls on phones. Furthermore, selecting 4K in the player triggered an unneeded 4K-to-4K re-transcode instead of utilizing native 4K Direct Play.
- **Backend Dual-Codec HLS Transcoding:** `GPUWorkerConfig::get_ffmpeg_video_args()` switches to **HEVC** (`hevc_amf`, `hevc_vaapi`, `libx265`) with `-tag:v hvc1` for tiers \(\ge 2160\text{p}\), while keeping universal H.264 (`h264_amf`) for \(\le 1440\text{p}\). `STANDARD_QUALITIES` advertises `CODECS="hvc1.1.6.L153.B0,mp4a.40.2"` for 2160p. `start_transcode_handler()` reopens purged or missing cache tiers with `force = true`.
- **Smart 4K Direct Play Routing in Flutter Client:** `resolveQualityUrl()` detects native 4K titles and `PlaybackMode.directPlay`, routing 2160p quality selections directly to `/media/<filename>` RFC 7233 byte-range stream for instantaneous start and zero GPU overhead. In `player_screen.dart`, added `_isNative4k` dimension check and `'4K DIRECT'` badge. In `quality_selector_sheet.dart`, clarified option titles and badges (`Original (4K Direct Play - Lossless)` vs `2160p (4K HEVC Stream)`).
- **Verification:** Unit tests in `rust/src/services/gpu_service.rs` (4/4), Flutter resolver tests (6/6), Flutter quality sheet tests (4/4), full Rust lib test suite (125/125), and Android API contract probes (22/22) pass. Live 2160p transcode chunk probe verified `hevc_amf` with FourCC `hvc1` at 3840x2160.
- **Walkthrough:** [`docs/WALKTHROUGH_4K_HEVC_STREAMING_FIX.md`](WALKTHROUGH_4K_HEVC_STREAMING_FIX.md).
- **Plan:** [`docs/PLAN_4K_HEVC_STREAMING_FIX.md`](PLAN_4K_HEVC_STREAMING_FIX.md).

---

## 2026-10-24 — Off-Host Database Backups (Category 5.5 resolved)

Eliminated single-drive vulnerability where failure of SSD `E:` (`E:\pgdata`) would destroy both live PostgreSQL data and all backups:
- **Cross-Volume Secondary Replication (Option A):** In `scripts/backup_postgres.ps1`, backups are automatically replicated to `D:\Flicks\.backups\postgres` on secondary high-capacity HDD using atomic `.tmp` file copying and byte-size verification.
- **Pre-Replication Integrity Verification:** Runs `pg_restore --list` directly on the new `.dump` file to ensure archive header and table of contents are valid (verified TOC: 84 entries) prior to rotation pruning or secondary replication.
- **Independent 14-Day Cold Recovery Retention (Option A):** Prunes secondary backups on `D:` independently from `E:`, maintaining a 14-day cold disaster recovery window.
- **Disaster Recovery Fallback in Restore Tool:** In `scripts/restore_postgres.ps1`, if the primary backup directory on `E:` is missing or empty, the restore tool automatically falls back to searching `D:\Flicks\.backups\postgres`.
- **Media Scanner Ignore Rule:** Added `.backups` to directory ignore filter in `ScannerEngine::discover_video_files` (`rust/src/scanner/engine.rs`).
- **Extensible Sync Hook:** Added `-PostBackupCommand` and `MEDIA_SERVER_POST_BACKUP_CMD` support to chain external cloud or off-site synchronization tools.
- **Verification:** Backup generation, integrity verification, secondary replication, rotation pruning, and restore dry-run on primary and secondary fallback verified. Full test suite (125 lib tests, 22/22 Android API endpoints) passes.
- **Walkthrough:** [`docs/WALKTHROUGH_OFFHOST_DATABASE_BACKUPS.md`](WALKTHROUGH_OFFHOST_DATABASE_BACKUPS.md).

---

## 2026-10-24 — Proactive Subtitle Acquisition (Category 5.4 resolved)

Eliminated video player blocking and 8-second network stalls during playback start by proactively acquiring subtitles during media ingestion and library scan sweeps:
- **24-Hour Negative-Match Caching (`.nomatch`):** When OpenSubtitles has no matches for a title, `fetch_online_subtitle()` writes `{short_hash}.nomatch`. Subsequent playback or scans bypass external network queries instantly (< 1ms).
- **Embedded & Local Precedence:** Added `SubtitleService::has_english_subtitles()` checking directory sidecars (`list_tracks`), cached `.vtt` files, and container embedded tracks (`probe_embedded_subtitles`), avoiding unnecessary network traffic.
- **Native Ingestion Hook & Polite Library Sweep:** Integrated proactive acquisition into new media ingestion and implemented `ScannerEngine::proactive_subtitle_sweep()` with a 500ms polite throttle between consecutive OpenSubtitles calls.
- **Telemetry:** Added `subtitles_acquired: usize` to `ScannerReport` and `ScanResponse` (`GET /api/scan`).
- **Verification:** 5/5 tests in `rust/tests/subtitle_test.rs` pass, full regression suite (`qr_auth_test` 5/5, `audit_log_test` 7/7, `user_progress_test` 4/4, `admin_auth_test` 6/6, `api_contracts_test` 4/4, `probe_android_api.py` 22/22) pass, and release binary running on port 8000.
- **Walkthrough:** [`docs/WALKTHROUGH_PROACTIVE_SUBTITLE_ACQUISITION.md`](WALKTHROUGH_PROACTIVE_SUBTITLE_ACQUISITION.md).

---

## 2026-10-24 — QR Expiry & Finalize Status Race Condition (Category 5.3 resolved)

Resolved the pairing handshake boundary race condition, single-use finalization replay risk, and client SSE drop handling:
- **Confirmation Grace Extension:** `confirm_pair_session()` now updates `expires_at = GREATEST(expires_at, CURRENT_TIMESTAMP + INTERVAL '60 seconds')`, ensuring a phone confirming at T-1s before the 2-minute deadline gives the TV 60 seconds to redirect to `/finalize` without hitting 400 Bad Request.
- **Atomic Single-Use Finalization (Option A):** Added `finalized` (`BOOLEAN NOT NULL DEFAULT FALSE`) and `finalized_at` (`TIMESTAMPTZ`) columns with index `idx_device_pair_sessions_lookup` in `rust/src/db.rs`. `AuthService::finalize_pair_session()` enforces atomic single-use status transition with a 10-second idempotency window for duplicate client hits, failing closed thereafter.
- **Client Fallback Polling & Countdown Freeze:** In `web/src/hooks/useQrSession.ts`, `onerror` activates a 3-second fallback interval polling `GET /api/auth/qr/{id}/status`, and confirmation immediately freezes the countdown timer so local clock drift never requests a replacement session over an in-flight handshake.
- **Verification:** 5/5 tests in `rust/tests/qr_auth_test.rs` pass, 9/9 tests in `web/src/hooks/useQrSession.test.ts` pass (full web suite 336/336 tests pass across 46 files), regression suites (`audit_log_test` 7/7, `user_progress_test` 4/4, `admin_auth_test` 6/6, `api_contracts_test` 4/4, `probe_android_api.py` 22/22) pass, and live endpoints verified healthy on port 8000 via `scripts/probe_qr_auth.ps1`.
- **Walkthrough:** [`docs/WALKTHROUGH_QR_EXPIRY_RACE_CONDITION.md`](WALKTHROUGH_QR_EXPIRY_RACE_CONDITION.md).

---

## 2026-10-23 — Google sign-in 403 / allowlist hardening (resolved)

Every real Google account was refused with `{"error":"This account is not permitted to use this
server.","status":403}` because `settings.auth_allowlist` in production held the stale fixture
`operator@example.com,second@example.com`. The live log recorded
`AUTH: Rejected unlisted identity: anis7t@gmail.com` at 21:35–21:36 on 2026-10-22.

- **Data**: removed the stale production row; `settings.auth_allowlist` now has 0 rows and the
  effective list is empty, so any verified Google account can sign in (viewer by default).
- **Security**: `GET`/`POST /api/auth/allowlist` now require admin **always** (Admin PIN or admin
  session). They were unauthenticated whenever `MEDIA_SERVER_AUTH` was off; a live anonymous `POST`
  succeeded during diagnosis (writing `probe@example.test`) and was removed immediately.
- **Policy**: an empty allowlist means **open** sign-in regardless of `MEDIA_SERVER_AUTH`; a
  non-empty list still restricts. The decision is the pure `AuthService::allowlist_allows`.
  Admin promotion remains `MEDIA_SERVER_ADMIN_EMAILS`-only.
- **Tests**: pure policy tests (empty → any; non-empty → listed only, case/whitespace-insensitive)
  and route tests (anonymous GET/POST → 401 with no mutation; Admin PIN → 200; invalid body → 400;
  zero allowlist residue in the test database).
- **Docs**: the invariants are in `AGENTS.md` → *Sign-in allowlist invariants*.

---

## 2026-10-23 — Pairing-token API and `auth_tokens` retired

The Add-device panel was removed earlier the same day (Issue 14.6). Its backend was still
reachable: `GET/POST /api/auth/tokens`, `DELETE /api/auth/tokens/{id}` and `GET/POST /auth/pair`,
backed by a 365-day, reusable, non-consumed `ms_…` link that signed any browser in as the minting
account. The owner chose full retirement, including the table.

- **Backend**: the three token routes, both `/auth/pair` methods, the four `AuthService` helpers
  (`list_tokens`, `create_token`, `revoke_token`, `pair_token`), the now-unused token models and
  the `Authorization: Bearer` branch were deleted. `resolve_session_or_token` is now
  `resolve_session_identity` and reads only the session cookie.
- **Database**: the `auth_tokens` DDL and indexes were removed and `ensure_schema()` now runs
  `DROP TABLE IF EXISTS auth_tokens` on every boot, so a pre-retirement dump cannot resurrect the
  surface. The 25 revoked rows were dropped; the owner declined a single-table archive. Rolling
  back to an old binary re-creates an empty table, not the rows.
- **Client**: `listTokens`, `mintToken`, `revokeToken`, `TokenRecord` and `MintedToken` were
  removed from `web/src/lib/api/account.ts`; the generic 401/403 client coverage moved onto
  `fetchMe`/`loginWithPin`. A new Rust test pins 404 for all five retired route/method pairs and
  asserts the table is absent.
- **Docs**: `AGENTS.md` carries the retirement invariant; `docs/TRIAGE_06_ADD_DEVICE_FLOW.md` §8
  records the surface and rollback; `docs/BACKUP_AND_RESTORE.md` now lists 12 tables,
  `docs/QR_SIGNIN_WALKTHROUGH.md` and the historical auth plans carry postscripts, and
  `docs/Current issues.md` records the retirement under Issue 14.6.
- **Unchanged**: QR sign-in, Google sign-in, Admin PIN, sessions, `/api/auth/me`, devices, media
  and the Flutter client contract. `probe_android_api.py` is the gate.

---

## Active Open Items, Pending Decisions & System Backlog (2026-10-24)

All core modernization phases (0–10) and reported triage faults (Issues 1–10, 11, 14.1–14.6) are resolved and verified. The following 5 categories represent the active open items, pending hardware decisions, and parked debt across the system:

### 1. Phase 11 Brand Opening Sequence — Real Hardware Verification (Pending)
- **Status:** Slices 11.1–11.8 delivered and verified across Web (React canvas + Web Audio score), Android Phone (Flutter `CustomPaint`), and Android TV (60fps pre-rendered H.264 video on PowerVR GE8300). Unit/widget tests (327/327), Playwright pixel oracles (12/12), and audio synthesis (3/3) all pass.
- **Pending Action:** Real-device physical verification session batched to the end of the phase:
  1. Build and install universal production APK on physical **Fire TV Stick 4K** (`AFTMM`) and **Vivo phone**.
  2. Verify smooth video playback on Fire TV (eliminating the 1.09s Skia runtime shader jank on PowerVR GE8300).
  3. Verify audio synchronization via `audioplayers` (`intro-theme.wav`).
  4. Confirm absence of ambient text style yellow underlines (Slice 11.8).
  5. Verify D-pad remote input absorption and smooth handover to the underlying app at 2.57s.
- **Reference:** [`docs/PHASE_11_OPENING_SEQUENCE_PLAN.md`](PHASE_11_OPENING_SEQUENCE_PLAN.md), [`docs/OPENING_SEQUENCE.md`](OPENING_SEQUENCE.md).

### 2. GPU Hardware Stability & AMF Transcoding TDRs ([Issue 13](Current%20issues.md#category-2-amd-gpu-tdr-resilience-issue-13--%E2%9C%85-resolved-2026-10-24)) — ✅ RESOLVED (2026-10-24)
- **TDR Registry Relaxation:** Created [`scripts/configure_tdr_registry.ps1`](../scripts/configure_tdr_registry.ps1), relaxing Windows GraphicsDrivers parameters to `TdrDelay = 8` s and `TdrDdiDelay = 20` s.
- **Concurrency Calibration:** Calibrated default 4K/HDR Main10 transcode concurrency in `rust/src/services/gpu_service.rs` and `.env` to 2 workers (`MEDIA_SERVER_TRANSCODE_WORKERS_MAIN10=2`), assigning exactly 1 dedicated worker per physical GPU (discrete RX 560X `dx11:1` + integrated Vega 8 `dx11:0`), completely eliminating intra-adapter VRAM contention.
- **Worker Execution Timeout & Diagnostics:** Added bounded 180s timeout in `rust/src/services/transcode_worker.rs` with child process forceful termination on hang and structured AMF/D3D11 device error diagnostics.
- **Audit Tool & Verification:** Created [`scripts/audit_gpu_tdr.ps1`](../scripts/audit_gpu_tdr.ps1). Audited registry, 0 recent LiveKernelReports dumps, calibrated concurrency, and passed D3D11 AMF probes on both physical GPUs. Verified 4K stress transcode with zero TDR dumps.
- **Walkthrough:** [`docs/WALKTHROUGH_GPU_TDR_RESILIENCE.md`](WALKTHROUGH_GPU_TDR_RESILIENCE.md).

### 3. Decommissioning & System Hygiene Loose Ends ([Issue 12](Current%20issues.md#issue-12-the-flaskwaitress-era-left-three-live-loose-ends-2026-10-20)) — ✅ RESOLVED (2026-10-24)
- **`media-db` MCP Server Migration:** Retired `fastmcp-sqlite` and purged stale `.opencode/db/media.snapshot.db`. Reconfigured database MCP server to `postgresql-mcp` pointing to live PostgreSQL 18.4 (`MediaServerPG` database `media_server` on port 5432).
- **Legacy `MediaServer` Windows Service:** Deregistered stopped Waitress service via `nssm remove MediaServer confirm`. Confirmed removed from Windows Service Control Manager.
- **Stale External Directory:** Deleted `C:\Users\anis7\Documents\Anis-Media-Server-Intro\` (294 MB reclaimed; all assets reside canonical in-tree under `docs/opening-sequence/`).
- **Dev Server Proxy:** Unified single `SERVER_ORIGIN` (`http://127.0.0.1:8000`) verified with clean `npm run typecheck` and 45/45 passing Vitest files (325 tests).
- **Reference:** [`docs/Current issues.md`](Current%20issues.md) §Issue 12, [`docs/ISSUE_12_FLASK_WAITRESS_DECOMMISSIONING_PLAN.md`](ISSUE_12_FLASK_WAITRESS_DECOMMISSIONING_PLAN.md).

### 4. Owner Security & Credential Actions — ✅ RESOLVED (2026-10-24)
- **Admin PIN Rotation (3.1):** Added native Web UI `<ChangeAdminPinModal>` portaled to `document.body` on `/manage` and `/account`. Created automated host CLI rotation script [`scripts/rotate_admin_pin.ps1`](../scripts/rotate_admin_pin.ps1) with current PIN check, validation, and `-Force` recovery. Walkthrough: [`docs/WALKTHROUGH_ADMIN_PIN_ROTATION.md`](WALKTHROUGH_ADMIN_PIN_ROTATION.md).
- **Cloudflare API Token Scoping (3.2):** Audited live Cloudflare token using automated tool [`scripts/verify_cloudflare_token.ps1`](../scripts/verify_cloudflare_token.ps1). Confirmed least-privilege scoping to zone `anisparvez.in` (#dns_records:edit, #dns_records:read, #zone:read) with broad endpoints returning 403. Walkthrough: [`docs/WALKTHROUGH_CLOUDFLARE_TOKEN_SCOPING.md`](WALKTHROUGH_CLOUDFLARE_TOKEN_SCOPING.md).
- **Google Sign-In Post-Fix Verification (3.3):** Verified OAuth flow via [`scripts/verify_google_auth.ps1`](../scripts/verify_google_auth.ps1). Confirmed `users` table admin status, valid Google redirect URLs, and authenticated admin sessions locally and via public HTTPS. Walkthrough: [`docs/WALKTHROUGH_GOOGLE_SIGNIN_VERIFICATION.md`](WALKTHROUGH_GOOGLE_SIGNIN_VERIFICATION.md).

### 5. Architectural Backlog / Parked Debt
- **Per-User Progress Scoping (`progress` table) — ✅ RESOLVED (2026-10-24):** Migrated PostgreSQL schema to add `user_id` with `UNIQUE NULLS NOT DISTINCT (user_id, filename)` and surrogate PK `id`. Updated `ProgressService` and `MovieService` with Option A precedence (user progress syncs across all paired devices; fallback for unauthenticated guests). Verified by 4/4 passing integration tests in `rust/tests/user_progress_test.rs` and 22/22 endpoints in `probe_android_api.py`. Walkthrough: [`docs/WALKTHROUGH_USER_PROGRESS_SCOPING.md`](WALKTHROUGH_USER_PROGRESS_SCOPING.md).
- **Admin Mutation Audit Log:** Administrative mutations (device renames/unlinks, allowlist updates) are logged only to `rust_api.log`. A dedicated database audit log table was parked while single-admin operations suffice.
- **Proactive Subtitle Acquisition:** OpenSubtitles downloads are currently on-demand / manual rather than proactive on new library ingest.
- **Off-Host Database Backups:** Automated backups run daily at 03:00 to `E:\MediaServer\backups\postgres\`, but off-host synchronization (e.g. S3 / B2 / external drive) is not yet set up.
- **Reference:** [`docs/ACCESS_CONTROL_PHASE_3_PLAN.md`](ACCESS_CONTROL_PHASE_3_PLAN.md), [`docs/BACKUP_AND_RESTORE.md`](BACKUP_AND_RESTORE.md).

---

## Immediate Active Issues & Work Queue (Reported 2026-10-18) — ✅ ALL RESOLVED

All 4 reported issues were grouped into Slices A–D, implemented, thoroughly verified, and committed (Note: there was no Slice E; all issues are resolved):

1. **"Get the app" button does not work (`/download`)** — ✅ **RESOLVED (Slice A)**:
   - Built native Rust endpoints `GET /api/app/download` (RFC 7233 byte-range streaming) and `GET /api/app/version`.
   - Created obsidian-glass `<DownloadPage>` at `/download`, `/app`, `/android` with SHA-256 integrity verification.
   - Committed in `6ba1e3a`; Walkthrough in [`docs/SLICE_A_WALKTHROUGH.md`](SLICE_A_WALKTHROUGH.md).
2. **Google Sign-in returns 503 Service Unavailable** — ✅ **RESOLVED (Slice B)**:
   - Added `oauth_configured` probe flag to `/api/auth/me`; redirect unconfigured requests cleanly to `/account?error=oauth_unconfigured`.
   - Implemented `POST /api/auth/login-pin` with constant-time comparison against `settings.admin_pin` and 30-day session token cookie.
   - Built portaled `<AdminPinSignInModal>` with setup guidance.
   - Committed in `e4a423b`; Walkthrough in [`docs/SLICE_B_WALKTHROUGH.md`](SLICE_B_WALKTHROUGH.md).
3. **Browser playback control's subtitle delay (+ / -) causes subtitle flicker** — ✅ **RESOLVED (Slice C)**:
   - Idempotent `applySubStyles` prevents redundant `<style>` DOM writes in `document.head`.
   - Decoupled `useSubtitles` into 3 separate effects (visual CSS, cue layout, timing offset).
   - Non-destructive `applyCueTiming` shifts `c.startTime` and `c.endTime` dynamically with 0ms cue layout thrashing.
   - Committed in `8af2022`; Walkthrough in [`docs/SLICE_C_WALKTHROUGH.md`](SLICE_C_WALKTHROUGH.md).
4. **Utilize Chrome native 4K HEVC / H.265 support** — ✅ **RESOLVED (Slice D)**:
   - Made `normalizeVideoCodecMime` dimension-aware, targeting `hvc1.1.6.L150.90` (Level 5.0 Main 10) for 4K HEVC.
   - Query W3C `navigator.mediaCapabilities.decodingInfo()` with real resolution and dual-tag (`hvc1` / `hev1`) fallback.
   - Passed video dimensions from `PlayerPage.tsx`. Unlocks Direct Play for 4K HEVC MP4 streams on supported platforms.
   - Committed in `62d4984`; Walkthrough in [`docs/SLICE_D_WALKTHROUGH.md`](SLICE_D_WALKTHROUGH.md).

5. **Static Public IP & Caddy Let's Encrypt HTTPS Migration** — ✅ **RESOLVED (2026-10-19, updated 2026-10-22)**:
   - Migrated from Cloudflare Tunnel to direct public IP (`171.50.176.119`, formerly `122.163.124.18`) on Airtel Xstream Fiber with zero CGNAT.
   - Decommissioned and removed `Cloudflared` persistent Windows Service; set Cloudflare DNS to DNS-only (`media.anisparvez.in` $\rightarrow$ `171.50.176.119`).
   - Configured automated Port Forwarding on Zyxel router (`AOT5222ZY`): Ports `443` (HTTPS), `80` (HTTP), and `8000` (Direct) $\rightarrow$ `192.168.1.16`.
   - Deployed Caddy reverse proxy (`E:\MediaServer\bin\caddy_custom.exe`) with Cloudflare DNS module as Windows Service `MediaServerCaddy` via NSSM.
   - Provisioned Let's Encrypt TLS 1.3 certificate via automated DNS-01 challenge with lifetime background renewal.
   - Enabled clean URL access (`https://media.anisparvez.in`) without port numbers, and verified 4K HDR fMP4 streaming (*Ghost in the Cell*) over the public internet.
   - Documented in [`docs/STATIC_IP_MIGRATION_WALKTHROUGH.md`](STATIC_IP_MIGRATION_WALKTHROUGH.md) and [`docs/CADDY_HTTPS_WALKTHROUGH.md`](CADDY_HTTPS_WALKTHROUGH.md).

### Active Roadmap & Recent Completed Deliverables (2026-10-19)

6. **Transcode Dashboard Sign-in Blank Screen Fix & Null Safety** — ✅ **RESOLVED**:
   - Fixed React Rules of Hooks violation in [`TranscodeDashboardPage.tsx`](../web/src/features/transcodes/TranscodeDashboardPage.tsx) where `activeJobs = useMemo(...)` was declared after the early return `if (!isAdmin)`, which threw `Error: Rendered more hooks than during the previous render` upon user sign-in.
   - Fixed uncaught runtime error (`TypeError: Cannot read properties of undefined (reading 'primary')`) during auth transitions when `data` is `null` by adding full optional chaining on `summary?.hardware_engine?.primary?.status` and `secondary`.
   - Added dedicated Obsidian loading skeleton / spinner state (`!data && !error`) and retryable error state (`!data && error`).
   - Created Vitest test suite [`TranscodeDashboardPage.test.tsx`](../web/src/features/transcodes/TranscodeDashboardPage.test.tsx) verifying unauthenticated gating, smooth auth transitions with loading state, full telemetry rendering, and API error surfacing (4/4 passed).

7. **Media Delete & Purge API (`DELETE /api/media/{*filename}`) & Error Surfacing** — ✅ **RESOLVED**:
   - Added native Rust endpoint `DELETE /api/media/{*filename}` in [`rust/src/routes/storage.rs`](../rust/src/routes/storage.rs) and [`rust/src/services/storage_service.rs`](../rust/src/services/storage_service.rs), protected by Admin PIN or admin session.
   - Handles multi-volume physical file deletion across `D:/Flicks`, `E:/MediaServer/cache/hls`, `E:/MediaServer/cache/previews`, and PostgreSQL `movies` table in a single atomic transaction.
   - Added `error` prop and alert banner in [`DeleteConfirmationModal.tsx`](../web/src/features/manage/components/DeleteConfirmationModal.tsx) and wired `deleteError` state in [`ManagePage.tsx`](../web/src/features/manage/ManagePage.tsx).

8. **Strict Dual-Drive Storage Whitelist & Scan Button Polish** — ✅ **RESOLVED**:
   - Hardened [`rust/src/services/system_service.rs`](../rust/src/services/system_service.rs) to strictly whitelist Drive D: (`D:\`) and Drive E: (`E:\`) for storage pool telemetry, completely excluding Drive C: per workspace storage invariants.
   - Cleaned redundant duplicate icons on the Library Scan button in [`web/src/features/library/LibraryPage.tsx`](../web/src/features/library/LibraryPage.tsx).

9. **Dual-GPU Optimal Capacity Optimization (Async Work-Pool & Live Telemetry)** — ✅ **RESOLVED**:
   - **Asynchronous Chunk Dispatch Work-Pool (`transcode_worker.rs`)**: Replaced synchronous batch barriers (`for batch in pending_chunks { ... task.await }`) with an atomic asynchronous chunk work pool (`Arc<AtomicUsize>`). Eliminates discrete GPU (RX 560X) straggler idle time caused by slower integrated GPU (Vega 8) chunks. Each GPU worker continuously pulls subsequent chunks the instant its active chunk completes, maximizing aggregate dual-GPU throughput to 100% capacity.
   - **Live Multi-GPU Telemetry Accuracy (`jobs.rs` & `transcodes.ts`)**: Accurately reports both discrete AMD Radeon RX 560X (`dx11:1`) and integrated AMD Radeon Vega 8 (`dx11:0`) as `Active Encoding` whenever transcode jobs are running, reflecting the dynamic 3-worker multi-adapter configuration.
   - **Queue-Wide Projected ETA (`jobs.rs`)**: Fixed queue ETA underestimation where unstarted queued jobs added 0 seconds. Computes runtime-projected transcoding durations across the entire backlog based on quality preset throughput (1.5x for 4K, 4.0x for 1080p, 6.0x for 720p/480p), presenting realistic total queue completion times in the Transcoding Command Center.

10. **OTT QR Device Sign-In (TV & Browser Remote Login)** — ✅ **RESOLVED (2026-10-20)**:
   - Built OTT-style QR device sign-in mechanism for camera-less devices (smart TVs, desktop browsers, consoles) inspired by Netflix/YouTube activation flows.
   - **Rust Backend**: Added `device_pair_sessions` table in [`rust/src/db.rs`](../rust/src/db.rs) with 2-minute ephemeral TTL; added pair code generation (`generate_pair_code`), HMAC-SHA256 signature verification (`hmac_pair_code`), unbuffered Server-Sent Events (SSE) push stream (`GET /api/auth/qr/{id}/wait`), manual 5-digit code lookup (`POST /api/auth/qr/lookup`), phone confirmation (`POST /api/auth/qr/{id}/confirm`), and finalization (`GET /api/auth/qr/{id}/finalize`) issuing 30-day session cookies and persisting friendly device names to `devices.custom_name` in [`rust/src/routes/qr_auth.rs`](../rust/src/routes/qr_auth.rs) and [`rust/src/services/auth_service.rs`](../rust/src/services/auth_service.rs).
   - **React Frontend**: Built [`QrSignInPanel.tsx`](../web/src/components/QrSignInPanel.tsx) featuring responsive canvas QR code, select-all 5-char code, animated SVG countdown progress ring (120s), manual URL box (`media.anisparvez.in/remotelogin`), and direct Google/PIN sign-in actions; proactively shown on `/account` when unauthenticated in [`AccountPage.tsx`](../web/src/features/account/AccountPage.tsx).
   - **Mobile Remote Login Page**: Built standalone [`RemoteLoginPage.tsx`](../web/src/features/remote-login/RemoteLoginPage.tsx) at route `/remotelogin` (isolated from AppShell navbar/footer), supporting both QR scan auto-fill and manual 5-digit code entry with auto-advancing inputs, Google sign-in redirect preservation, friendly device naming, and success screen.
   - **Automated Integration Test**: Added `qr_device_auth_flow_test` in [`rust/tests/auth_flow_test.rs`](../rust/tests/auth_flow_test.rs) validating end-to-end flow with PostgreSQL (100% pass).

11. **QR Sign-In Security, Test-Isolation & Coverage Hardening** — ✅ **RESOLVED (2026-10-20)**:
   - **Full walkthrough:** [`docs/QR_SIGNIN_WALKTHROUGH.md`](QR_SIGNIN_WALKTHROUGH.md) — the complete feature design, the four defects that shipped with it, the test-database isolation work, and the verification record.
   - **Pair-code entropy collapse (P0, security)**: `generate_pair_code()` derived all five characters from one 64-bit LCG, taking `seed % 32` per step. Because the LCG's multiplier and increment are both odd, the low 5 bits of every step depend only on the low 5 bits of the first one — so the whole code collapsed to **32 possible values (5 bits)** instead of 32^5 (25 bits). Measured on the running server: 40 sessions produced 15 distinct codes. Since `POST /api/auth/qr/lookup` resolves a code to a live pairing session, any signed-in account could try all 32 and hijack another user's active TV pairing. Now drawn character-by-character from the OS CSPRNG (`getrandom`), failing closed if the random source is unavailable. Verified live: **200 sessions → 200 distinct codes**.
   - **Predictable session tokens (P0, security)**: `generate_random_token()` hashed a clock-derived seed (`nanos ^ counter ^ pid ^ (nanos_low64 ^ const)`) — guessable to anyone who could narrow the creation time. It mints `sess_` session tokens, `ms_` device tokens, the OAuth `state`/`nonce`, the PKCE `verifier`, and the `qr_id` that is the only key to the unauthenticated `/finalize` endpoint. Now 256 bits from `getrandom`, failing closed.
   - **Pair code and `qr_id` logged in plaintext (P0, security)**: `info!("QR: created pair session qr_id={} code={}")` handed an account-takeover token to every log reader. The log now carries a 12-hex-character reference that is neither the code nor the full id.
   - **Frontend suite regression (P0)**: `useQrSession` constructed an `EventSource` in an effect and **jsdom implements no `EventSource`**, so `ReferenceError: EventSource is not defined` tore down the whole `AccountPage` tree and failed every assertion in that file. `web/src/test/setup.ts` now stubs it (the established home for such stubs). The `Sign in with Admin PIN` accessible name was also restored.
   - **QR panel flashed for signed-in users**: the panel was gated on `!authenticated` only, and `authenticated` is `false` for everyone while `/api/auth/me` is in flight — so the panel mounted for signed-in users and fired `POST /api/auth/qr`, creating a pair session server-side on every account-page visit. Now gated on `!authLoading && !authenticated`.
   - **StrictMode double session creation**: the countdown expiry check lived *inside* a `setSecondsLeft` updater, which React deliberately double-invokes in development — so every expiry created two pair sessions. The expiry check now lives in the interval callback, where side effects belong.
   - **Test database isolation (AGENTS.md §9)**: every Rust integration test built its config with `AppConfig::from_env()`, which falls back to the **production** `media_server` database when `MEDIA_SERVER_DATABASE_URL` is unset — which it was. A new [`rust/src/test_support.rs`](../rust/src/test_support.rs) provisions a dedicated `media_server_test` database (override with `MEDIA_SERVER_TEST_DATABASE_URL`), redirects the cache directory to a temp path, and provides a helper that seeds a catalog row for a real, probeable media file. The suite no longer writes to production at all.
   - **Complete schema bootstrap**: `ensure_schema()` created 7 of the 13 tables — `movies`, `progress`, `devices`, `device_watch_history` and `ip_cache` came only from the SQLite→PostgreSQL migration script, so a fresh database was half-formed. Those tables are now created with DDL matching the migrated production tables exactly (idempotent no-ops against the live database).
   - **Idempotent test teardown**: `qr_device_auth_flow_test` inserted a user with a plain `INSERT` and never removed it, so it passed once and then failed on **every** subsequent run with `23505 duplicate key value violates unique constraint "users_google_sub_key"`, leaving a phantom user and session in the live catalog. It now has setup-time purging, an explicit async teardown hook, idempotent inserts, and a residue assertion. Two residue rows left by the earlier session were removed from production.
   - **Hermetic live-library tests**: `scanner_engine_test` asserted against a hardcoded production title (`Oculus.2013...`), so it broke if that title was ever removed; it now owns its fixture. The `api/contracts` and `media_info` tests discover a real media file and seed their own row.
   - **New frontend coverage**: 21 new Vitest tests across [`useQrSession.test.ts`](../web/src/hooks/useQrSession.test.ts), [`QrSignInPanel.test.tsx`](../web/src/components/QrSignInPanel.test.tsx) and [`RemoteLoginPage.test.tsx`](../web/src/features/remote-login/RemoteLoginPage.test.tsx), plus 4 new Rust unit tests that pin the entropy (`>= 5,000` distinct codes from 10,000 draws — the collapsed generator produced 32).

12. **Database Backup & Recovery — PostgreSQL Runbook Rewrite** — ✅ **RESOLVED (2026-10-20)**:
   - **The runbook documented a retired system.** [`docs/BACKUP_AND_RESTORE.md`](BACKUP_AND_RESTORE.md) described `app/services/backup_service.py`, `scripts/backup_database.py` and `scripts/restore_database.py` — all decommissioned with the Flask backend — and `media.db` itself, which was migrated away in Phase 3. An operator following it would have found a runbook for a database that is not in use. It now documents the deployed system: PostgreSQL 18.4, `pg_dump -Fc` custom-format archives, the restore procedure, the SQLite WAL sidecar hazard replaced by the real PostgreSQL hazards, and what `ensure_schema()` does and does *not* repair after a restore. The retired SQLite material is retained in §8 as history.
   - **A restore tool was missing entirely.** The old restore path was a decommissioned Python script, so the runbook would have had nothing to point at. [`scripts/restore_postgres.ps1`](../scripts/restore_postgres.ps1) is new: it verifies the archive is readable *before* touching anything, takes a pre-restore rollback point and **refuses to proceed if it cannot take one**, requires `-Confirm` to act, and reports row counts afterwards.
   - **Nothing ran the backup automatically.** The `MediaServerBackup` Scheduled Task now runs `pg_dump` daily at 03:00 as `SYSTEM`, logging to `E:\MediaServer\logs\backup_postgres.log`. Install with `scripts\install_backup_task.bat`, remove with `scripts\uninstall_backup_task.ps1`. The task calls a dedicated wrapper because `backup_postgres.bat` ends with a `pause` that would hang a non-interactive run.
   - **Rotation split.** Scheduled backups and pre-restore rollback points are pruned on separate budgets, so a rollback point can never displace a scheduled backup.
   - **Verified by a live drill against the production database:** backup → stop the service → restore over the live database → restart. All eight checked tables matched (movies 33, users 3, sessions 13, progress 8, devices 393, settings 3, auth_tokens 21), 13/13 tables restored, health 200 and the public API 200 afterwards. (`auth_tokens` was retired on 2026-10-23; a repeat drill expects 12 public tables.) The task was then triggered manually: *Last Result 0*, a valid 73-object archive produced.
   - **Orphaned bytecode purged.** 168 `.pyc` files whose source modules no longer exist were removed across `app/`, `tests/`, `tests/integration/`, `scripts/` and the repository root; `app/` and `tests/integration/` are now gone entirely. `tests/load/` (7 git-tracked benchmark JSONs) and `tests/screenshots/` (17 verification screenshots) were deliberately kept.

13. **Public Ingress Hardening — TLS-Only Exposure** — ✅ **RESOLVED (2026-10-20)**:
   - **The origin was reachable over plain HTTP from the internet.** The router forwarded 443, 80 **and 8000**, so `http://171.50.176.119:8000/health` answered 200 from the public internet, bypassing Caddy and TLS entirely — taking the `session_token` cookie and the Admin PIN header with it. The `MediaServer` forward was removed; only 443 and 80 now reach the host. The LAN path (`http://192.168.1.16:8000`) and loopback are unaffected, because LAN traffic never traverses the forward.
   - **New [`scripts/router_port_forward.ps1`](../scripts/router_port_forward.ps1)** manages the Airtel Zyxel gateway's NAT table (`-Action List | Remove | Add`). The router's `delnum` is **zero-based** while the table displays 1-based row numbers, so a naive delete would have taken down the **HTTPS** rule and with it the public site. The script identifies a rule by its *content* and only then acts on the index, and re-reads the table afterwards to confirm every other rule survived. Both directions were proven by a round-trip on a throwaway port before the real rule was touched.
   - **Obsolete firewall rule removed.** `Media Server WSGI (Waitress Port 8000)` allowed *any* program on port 8000 under *any* profile — for a service decommissioned in Slice 7E. The program-scoped `MediaServerRust` rule remains.
   - **Conditional `Secure` cookie flag.** `AuthService::session_cookie()` now appends `Secure` **only when the request arrived over TLS** (`X-Forwarded-Proto: https`, which Caddy sets and overwrites). It cannot be unconditional: the LAN path is plain HTTP, and a browser refuses to store or send a `Secure` cookie over plain HTTP, so an unconditional flag would break LAN sign-in. All five cookie sites now use the shared helper.
   - **`MEDIA_SERVER_PUBLIC_BASE_URL` pins the public origin.** `get_base_url` (the QR URL the phone is told to open) and `get_host_url` (the Google OAuth redirect URI) both derived their value from the client-controlled `Host` header. A configured origin now takes precedence, and it is set in the NSSM service environment and in `.env`.
   - **The pairing signature was keyed by a published constant.** `hmac_pair_code` read `MEDIA_SERVER_SECRET` while the deployment sets `MEDIA_SERVER_SECRET_KEY`, so the signature was being computed with the literal fallback string published in the source — anyone reading the repository could reproduce it. It now reads either name and falls back to a **random process-local key**, never a known constant.

14. **Missed Migration Backlog — The Web Brand Opening Sequence** — ✅ **RESOLVED (Phase 11 Slices 11.1–11.3)**:
   - The opening sequence was restored in native React 19 + Canvas + Web Audio API (`web/src/lib/intro/`, `BrandIntroOverlay.tsx`, `useIntroSequence.ts`, `audio.ts`).
   - Frame-for-frame pixel-identical to the archived original across 5 viewports (`web/e2e/intro-frame.spec.ts`) and identical audio synthesis graph (`web/e2e/intro-audio.spec.ts`).

15. **Phase 11 — Opening Sequence Unification (Web + Android Phone + Android TV)** — ✅ **DELIVERED (Slices 11.1–11.8)**:
   - Unified cross-platform brand intro across Web, Android Phone, and Android TV:
     - Web: Pure canvas `renderAt(t)` + Web Audio score with non-blocking autoplay.
     - Android Phone: Pure Flutter `CustomPaint` with all 7 FX layers above the curtain, responsive lockup, and byte-for-byte WAV score.
     - Android TV: 60fps pre-rendered H.264 video playback on PowerVR GE8300 GPU eliminating runtime Skia shader jank.
     - Hardening: Fixed wordmark ambient text underlines (`TextDecoration.none`), enforced 2.57s touch handover, and zero Skip/Replay controls.
   - All 8 code slices complete and passing; on-device physical verification batched as recorded in the Open Items register.
   - Master plan: [`docs/PHASE_11_OPENING_SEQUENCE_PLAN.md`](PHASE_11_OPENING_SEQUENCE_PLAN.md); Canonical spec: [`docs/OPENING_SEQUENCE.md`](OPENING_SEQUENCE.md).

- **Modernization & Parity 100% Complete**: All modernization phases (Phases 0–10, Slices 7A–7E, Phase 11 Slices 11.1–11.8) are 100% delivered, hardened, and verified. Legacy Flask (`app/`), Jinja templates (`templates/`), legacy static files (`static/`), and legacy tests have been decommissioned. See [`docs/SLICE_7E_WALKTHROUGH.md`](SLICE_7E_WALKTHROUGH.md) and [`docs/PHASE_11_OPENING_SEQUENCE_PLAN.md`](PHASE_11_OPENING_SEQUENCE_PLAN.md).

---

## Flutter Client Migration (active â€” read before touching `flutter_client/`)

Full handoff document: **[`docs/FLUTTER_CLIENT_STATUS.md`](FLUTTER_CLIENT_STATUS.md)**

| Phase | Title | Status |
|-------|-------|--------|
| 1 | Flutter Client Foundation | âœ… Committed (`5b0b1fa`, `eadb257`) on `feat/flutter-player-poc` |
| 2 | Video Player POC | âœ… COMPLETE â€” All 6 stages (2Aâ€“2E + 2F Acceptance Report) PASS on LAN & WAN (`f8e8c23`) |
| 3A | Production Player Architecture | âœ… COMPLETE â€” Committed on `feat/flutter-production-player` |
| 3B | Android-First Timeline & Live Seek Preview | âœ… COMPLETE â€” Committed (`2e95246`) |
| 3C | Audio & Subtitle Track Selectors, Speed & Controls Polish | âœ… COMPLETE â€” 58/58 tests passed, zero analyzer issues |
| 4.1 | Library Data Layer & API Endpoints | âœ… COMPLETE â€” API contracts frozen |
| 4.2 | Library UI, Movie Card Grid, Continue Watching Rail | âœ… COMPLETE â€” physical device verified |
| 4.3 | Library Search, Sort, Filter | âœ… COMPLETE â€” debounced search, 3 sort modes, genre filter |
| 4.4 | Movie Details Screen & Direct Playback Handshake | âœ… COMPLETE â€” details â†’ play â†’ back flow verified |
| 4.5 | Multi-Channel Distribution & In-App Update Architecture | âœ… COMPLETE â€” update subsystem operational |
| 4.6 | Persistent Bottom Navigation & Settings Integration | âœ… COMPLETE â€” 3-tab shell (Home, Library, Settings), device-verified; 143 passed / 10 skipped (live-server tests opt-in) |
| 4.7 | Fire TV & Android TV 10-Foot Experience (Universal APK) | âœ… COMPLETE â€” Single universal APK (`in.anisparvez.media_server_client`) for Mobile & TV. Runtime capability detection, collapsible obsidian side rail (`TvSideNavigationRail`), borderless fullscreen TV player, autofocus action triggers, D-pad remote navigation, physical Fire TV Stick 4K (`AFTMM`) & Vivo mobile verified |

---

## 0. Recent work

> **Session handoffs live in `Handoffs/`** (`YYYY-MM-DD_HH-MM_<agent>.md`, IST). The newest,
> `Handoffs/2026-10-14_16-00_antigravity_cast-polish-complete.md`, describes the tree at `72c89f1`
> and carries the paste-ready prompt, the P0-P7 migration phase table, the test coverage,
> and the traps. Read it first; this log remains the detailed record of *why* each change was made.
> Migration state: `docs/MIGRATION_STATUS.md`; phase gates: `docs/FLASK_RUST_REACT_POSTGRES_MIGRATION_ROADMAP.md`.

### 2026-10-23 — Access control Phases 1–3: admin bootstrap, per-user devices, scoped history & admin oversight

**Phase 1 (`f9df666`, docs `6111ae5`).** `MEDIA_SERVER_ADMIN_EMAILS` decides who is `admin` at Google
sign-in; everyone else is `viewer`, and the role is re-read from `users` on every request rather than
trusted from the session row, so removing an address takes effect immediately. Upload was already
admin-only and now accepts a signed-in admin alongside the Admin PIN; viewers and anonymous callers
still get 403. Sign-in stays open (guest browsing and per-user history are the point) and the media
library stays public — gating it would break DLNA, cast and device tokens.

**Phase 2 (`7bfe34c`).** `devices.user_id` (`BIGINT REFERENCES users(id) ON DELETE SET NULL`,
`idx_devices_user`) records which account a physical client belongs to. The column is additive and
nullable — `NULL` means unowned (guests and every pre-Phase-2 row), so nothing was backfilled. The
device list is scoped in SQL: admin sees all, a signed-in caller sees the devices they own plus the
one they are using, an anonymous caller sees only the one they are using. Watch history follows
*ownership*, not visibility: a device owned by somebody else is listed when it is the caller's
current device, with an empty history — the answer to a shared browser. Ownership is claimed exactly
once by the first signed-in devices request (`UPDATE ... WHERE user_id IS NULL`) and is never
reassigned. Rename/delete allow admin, current device, or an owned device. The legacy filename-keyed
`progress` table stays global (tracked debt) and `/api/devices` keeps its shape, so the Flutter
client is untouched.

Verified: 123 unit + all integration suites and `devices_test` 21/21; web 42 files / 309 tests and
build; release 25.54 s deployed with the binary newer than the newest source; a live two-viewer
matrix on temporary rows (scoping, hidden history, cross-user 403s) cleaned to zero residue;
`probe_android_api.py` 22/22. Runbook: `Handoffs/2026-10-23_02-27_opencode_access-control-phase2.md`.

**Phase 3 (`753c901`, `2e4109e`, `2781c51`).** Admin oversight of what Phase 2 made sticky.
`GET /api/devices` carries an additive `owner {id, email, name, role}` for an admin (Admin PIN **or**
admin session) and `owner: null` for everyone else — attribution is admin-only and the Phase 2
WHERE-clause scoping is untouched. `GET /api/admin/users` (admin-gated, never returns `google_sub`)
lists accounts with server-computed `device_count`/`history_count`. Two mutations:
`POST /api/admin/devices/assign` `{device_id, user_id|null}` — the one explicit exception to
claim-once, where an absent `user_id` is a 400, `null` unassigns, and an unknown device or user is a
404 — and `POST /api/admin/devices/history/delete` `{device_id, filename?}`, which deletes one entry
(404 on a miss) or the device's whole history (idempotent). No media file is touched, and the legacy
filename-keyed `progress` table is not involved. The `/devices` page gains an admin view (Accounts
panel, owner badges and filter, reassign modal, clear-history and per-entry delete) that renders only
after `/api/admin/users` answers 200, so a stale PIN hides the controls instead of offering actions
the server refuses; an admin session no longer sees the PIN-unlock prompt.

Verified: Rust **343 passed / 0 failed** over 33 suites; web **42 files / 314 tests** and a clean
`npm run build`; release deployed at **03:00:14** with the binary newer than the newest source
(02:58:07); a live matrix on temporary rows (admin vs viewer attribution, accounts without
`google_sub`, assign A→B→null, one-entry/clear history, 403s that left state unchanged) cleaned to
`0/0/0/0`, production unchanged at **403 devices / 3 users**; `probe_android_api.py` **22/22**.
Runbook: `Handoffs/2026-10-23_03-03_opencode_access-control-phase3.md`.

### 2026-10-16 — Catalog Reconciliation & USB-Dropout Service Watchdog

**1. Outage & diagnosis.** `media.anisparvez.in` returned 502 with
`dial tcp 127.0.0.1:8000: refused` in `C:\Cloudflared\cloudflared.log`:
`MediaServer` (`:8000`), `MediaServerRust` (`:8001`) and PostgreSQL were
all Stopped. Structural cause: everything except Cloudflared lives on USB
`E:` (`nssm.exe`, PG binaries + `pgdata`); E: glitched mid-run (USB
paging error + volume re-enumeration in System log, PG crash-recovery
traces) and SCM never restarts Stopped services on volume return — NSSM
cannot self-heal because `nssm.exe` itself was on the missing volume.
All three restored (elevated restarts); public site 200.

**2. Catalog reconciliation (PG `media_server` vs SQLite `media.db`).**
Flask served 36 titles, Rust 39. Full disk audit: SQLite 36/36 valid
(truth); PG held 6 stale rows — 3 bare keys for files now under
`subdir/file` layout (28 Days, Hail Mary, Oak Street) fixed by `UPDATE
filename`, 1 bare-key duplicate (28 Weeks) deleted, 2 fully orphaned rows
(Odyssey, WALL-E) deleted plus 1 orphaned WALL-E progress row (user
approved full clean). One transaction, JSON backup of affected rows.
Result: **36/36 parity, 0 missing on disk**; `cargo test` re-run
**61/61 green**, zero post-suite artifacts. Full account:
[`docs/SERVICE_WATCHDOG.md`](SERVICE_WATCHDOG.md).

**3. Watchdog delivered, drill-passed, then removed.** A `MediaServerWatchdog`
scheduled task was built and proven (stopped Rust → next tick restarted it,
`:8001` 200), then **unregistered by user decision** once NSSM's own restart
covered the crash case, because its 5-minute interactive run flashed a
console window on the desktop. `scripts/service_watchdog.ps1` /
`install_watchdog.ps1` / `uninstall_watchdog.ps1` were retained at the time, but Slice 7E.1
(2026-10-18) subsequently removed them as obsolete Flask-era tooling. The task remains
uninstalled. Three traps recorded in the walkthrough: repo `.ps1` files
must stay pure ASCII (PS 5.1 mangles UTF-8 dashes into parse errors);
repetition on AtLogOn triggers never fires (use Once+Repetition); and
`pg_ctl status` reports a healthy NetworkService cluster as stopped, so PG
liveness must be probed with a TCP connect to 127.0.0.1:5432.

**Follow-up, same session:** NSSM rehomed to `C:\MediaServer\bin` and
PostgreSQL binaries to `C:\postgres` (data stays `E:\pgdata`),
registered as `MediaServerPG` (NetworkService, Automatic, restart-x3
recovery). Catalog still 36/36 after the move; `:8000`/`:8001`/public
all 200.

### 2026-10-14 — Frontend Technical Debt Resolution: ManagePage Modularization & Typed API Client (Option C)

**1. Typed Library & Storage Management API Engine ([`web/src/lib/api/manage.ts`](../web/src/lib/api/manage.ts))**
- Eliminated all bare `fetch()` calls from `ManagePage.tsx`, routing all network traffic through the typed API client with request deadlines (`DEFAULT_TIMEOUT_MS = 20_000`, `MEDIA_PROBE_TIMEOUT_MS = 45_000`).
- Implemented strongly typed endpoints:
  - `fetchManageMovies()`: Fetches movie inventory with deadline and error mapping.
  - `fetchStorageSettings(adminPin)`: Reads post-transcode retention policies with `X-Admin-Pin`.
  - `fetchStorageAudit(adminPin)`: Evaluates storage pool allocation and HLS cache integrity.
  - `verifyAdminPin(pin)`: Verifies Admin PIN without triggering false-positive session locks.
  - `updateStoragePolicy(policy, adminPin)`: Updates retention policy.
  - `purgeOrphanedCaches(adminPin)`: Purges unreferenced transcode directories.
  - `triggerLibraryScan(adminPin)`: Triggers library ingestion and metadata synchronization.
  - `archiveMovieMedia(filename, adminPin)`: Offloads raw MKVs to cold storage (`D:\Flicks\.archive`).
  - `deleteMovieMedia(filename, adminPin)`: Performs permanent deletion and cache purging.
- Extended base `RequestOptions` in [`web/src/lib/api/client.ts`](../web/src/lib/api/client.ts) to support `DELETE` and `PUT` methods along with custom `headers`.
- Authored test suite in [`web/src/lib/api/manage.test.ts`](../web/src/lib/api/manage.test.ts) (11/11 tests passing).

**2. Modular Subcomponent Decomposition (`web/src/features/manage/components/`)**
- Decomposed monolithic `ManagePage.tsx` (1,284 lines → 430 lines, ~66% code reduction) into 7 single-responsibility, highly reusable presentation components:
  - `AdminAccessGate.tsx`: Ambient obsidian Access Denied shield, 4 capability overview cards, and PIN unlock action.
  - `AdminPinModal.tsx`: Portaled modal with auto-focus PIN input, live error alerts, and escape-key dismissal.
  - `StoragePoolHud.tsx`: Utilization progress bar with aggregate free/total space and drive-by-drive breakdown (`E:` SSD runtime, `D:` raw media).
  - `RetentionPolicyCard.tsx`: Interactive policy selection cards (*Keep Both*, *Move to Archive*, *Purge After Watch*).
  - `OrphanedCacheAudit.tsx`: Orphaned directory telemetry, reclaimable space calculator, and one-click cache purge button.
  - `InventoryToolbar.tsx`: Search input with clear button, category filter chips (All, HLS, Direct, Watched, Unwatched), and sort dropdown.
  - `InventoryList.tsx`: Responsive media cards with poster thumbnails, stream badges (*Cached HLS*, *Direct Stream*, *On-Demand HLS*), watch progress, and actions (Watch, Details, Archive, Delete).
  - `DeleteConfirmationModal.tsx`: Portaled destructive deletion confirmation modal with media details, wipe checklist, and inline PIN authorization.
- Validated with Vitest: all 172 tests passed across 25 test files (up from 161 tests). Production bundle compiled cleanly in 780ms.

### 2026-10-14 — Production Concurrency Tuning & Remote Streaming Benchmark (Waitress WSGI & Cloudflare Tunnel)

**1. Cross-Platform Concurrency Benchmark Engine** *(harness `scripts/benchmark_streaming.py` — retired with the Flask backend in Slice 7E; the measurements live on in [`docs/STREAMING_BENCHMARK_REPORT.md`](STREAMING_BENCHMARK_REPORT.md))*
- Developed an automated benchmark suite tailored for Windows 11 host architecture and the production Waitress WSGI server (PID 17644) under NSSM.
- Evaluated 3 distinct workload profiles across concurrency levels 1, 2, 4, 8, 12, 16:
  - **Direct RFC 7233 Byte-Range Streaming:** Simulates full 1080p MP4/AAC playback via staggered 2 MB byte-range chunks across *2001: A Space Odyssey* (2.44 GB).
  - **HLS Segment Delivery:** Simulates HLS players polling playlists and streaming consecutive transport segments across *Ghost in the Cell* (4K) and *2001: A Space Odyssey* (1080p).
  - **Mixed Workload:** 75% video streaming + 25% interactive API queries (`/api/movies`, `/api/system/status`, `/api/devices`, `/api/admin/status`) measuring latency and thread starvation under load.
- Integrated Windows host hardware and process telemetry via `psutil`: tracks CPU utilization, RAM usage, Waitress RSS memory, Waitress OS thread count, and network throughput.
- Enforced descriptive Client `User-Agent` (`MediaServerClient/1.0`), preventing Cloudflare WAF bot-mitigation false positives (`403 Forbidden`).

**2. Local Origin Scaling & 448 Mbps Throughput Validation**
- Validated that the 16-thread Waitress WSGI server effortlessly scales on LAN/Local loopback (`http://127.0.0.1:8000`), achieving **447.88 Mbps** aggregate throughput (~56 MB/s) with 100% request success and zero dropped connections.
- Direct stream TTFB scaled smoothly from 57ms (2 clients) to 543ms (16 clients), with per-client bandwidth averaging ~30–32 Mbps at 16 concurrent streams—well above the 5–8 Mbps bitrate required for 1080p playback.
- Waitress RSS memory remained completely flat between **80.6 MB and 94.9 MB**, and OS thread count remained constant at 22–24 threads.

**3. Cloudflare Tunnel Characteristics & Upload Pipe Bottleneck Identification**
- Characterized the remote streaming capacity through the Cloudflare named tunnel (`https://media.anisparvez.in`):
  - Remote aggregate throughput capped at **18.43 Mbps** regardless of concurrency, directly matching the host ISP's home broadband WAN upload ceiling (~20 Mbps).
  - Direct stream TTFB increased from ~2.8s at 1 client to ~15.4s at 16 clients, identifying an optimal operational limit of **3–4 concurrent 1080p remote streams**.
  - HLS segment streaming exhibited lower and flatter TTFB (~1.2s–1.5s) over the tunnel than raw MP4 byte ranges, confirming HLS's advantage for remote mobile and WAN playback.
  - Mixed API traffic under full remote video saturation revealed head-of-line tunnel queuing (~15–19s latency), while local origin API requests remained instantaneous (29–115ms), proving the bottleneck is the WAN uplink pipe, not Waitress thread exhaustion.

**4. Comprehensive Master Benchmark Report ([`docs/STREAMING_BENCHMARK_REPORT.md`](STREAMING_BENCHMARK_REPORT.md))**
- Authored a publication-grade benchmark report comparing current Windows 11 Waitress results (+328% local throughput over Gunicorn) against the September 2026 Linux baseline, complete with full data matrices, operational capacity guidelines, and reproducibility commands.

### 2026-10-14 — Database Backup, Recovery & Disaster Runbook (Phase 3 Blocker Resolved)

**1. Crash-Safe Online SQLite WAL Backup Engine** *(SQLite-era engine, retired with the Flask backend in Slice 7E — the current mechanism is [`scripts/backup_postgres.ps1`](../scripts/backup_postgres.ps1))*
- Implemented zero-lock online SQLite database backup using the native SQLite Online Backup API (`source_conn.backup(dest_conn, pages=100)`). Transfers data page-by-page without blocking concurrent HTTP readers or writers, incorporating all committed WAL frames into a defragmented single-file database.
- Created atomic companion cryptographic manifests (`media_backup_<timestamp>_<label>.json`) recording SHA-256 file hashes, byte size, schema migration versions, and exact row counts across all database tables (`movies`, `progress`, `devices`, `device_watch_history`, `settings`, `users`, etc.). The `auth_tokens` table these manifests also counted was retired on 2026-10-23.
- Integrated configurable retention rotation (`prune_backups()`, default: retain 7 newest) safely pruning older snapshots and matching manifests.

**2. Atomic Database Restoration & Pre-Restore Rollback Points**
- Engineered safe atomic database restoration (`restore_database()`) with mandatory pre-verification (`verify_backup()`) guarding against corrupt or truncated files.
- Automatically captures a pre-restore safety rollback point of the active database before overwriting.
- Implemented Windows SQLite WAL/SHM cleanup: unlinks stale `media.db-wal` and `media.db-shm` sidecars prior to atomic staging swap, eliminating database disk image corruption from mismatched WAL replay.
- Post-validates the restored database with `PRAGMA integrity_check` and ensures `PRAGMA journal_mode=WAL` is active.

**3. CLI Automation & Windows Scheduled Task Batch Script**
- Created CLI utilities `scripts/backup_database.py` and `scripts/restore_database.py` *(both retired with the SQLite backend in Slice 7E; superseded by [`scripts/backup_postgres.ps1`](../scripts/backup_postgres.ps1) and [`scripts/backup_postgres.bat`](../scripts/backup_postgres.bat))* with options for target directories, labels, retention counts, JSON output, and interactive confirmation prompts.
- Created `scripts/backup_database.bat` *(retired — see above)* for one-click backups and Windows Task Scheduler automated daily execution.
- Added `BACKUP_DIR = Path(os.environ.get("MEDIA_SERVER_BACKUP_DIR", BASE_DIR / "backups")).resolve()` to `app/config.py` *(now `rust/src/config.rs`)* and added `backups/` to [`.gitignore`](../.gitignore).

**4. Comprehensive Master Runbook & Verification Suite**
- Authored master operational guide in [`docs/BACKUP_AND_RESTORE.md`](BACKUP_AND_RESTORE.md) covering crash-safety architecture, CLI commands, Task Scheduler recipe, emergency disaster recovery, and Phase 3 rollback window ($\le 30$ seconds point of no return). *(The runbook was **rewritten for PostgreSQL on 2026-10-20** — it now documents `pg_dump -Fc` backups, a verified `pg_restore` procedure, and the current failure modes. The SQLite-era material is retained in its §8 as history.)*
- Authored test suite `tests/test_backup_restore.py` *(retired with the SQLite backend)* passing 8/8 tests with 100% coverage.
- Captured live host baseline backup (`E:\MediaServer\backups\media_backup_20261014_160426_pre-migration-baseline.db`, 516,096 bytes, SHA-256 `f5287598106a...`, 852 rows) and successfully verified with an end-to-end recovery drill.

### 2026-10-14 — Issues 1–7 Resolution & Comprehensive User Manual Overhaul

**1. Manage Page Performance & Instant Cache Detection (Issue 1)**
- Implemented `probe_hls_cache_instant()` in `app/services/media_service.py` performing synchronous directory existence probing without invoking FFmpeg or directory walking.
- Hydrated `/manage` media inventory in `< 100ms`, displaying real-time accurate badges (*Cached HLS* vs *Direct Play* vs *On-Demand HLS*) immediately without 5–20s delay or false optimistic labels.
- Added animated skeleton loading shimmer placeholders for the Storage Pool HUD and audit cards.

**2. Auth Architecture Clarification & Guest Mode Polish (Issues 2 & 3)**
- Documented open-door Guest Mode vs enforced `MEDIA_SERVER_AUTH=1` security model.
- Transferred device pairing from `/devices` to `/account`, reserving `/devices` purely for client presence and network telemetry.
- Replaced confusing "Signed in as Unknown" with an informative obsidian **Guest Mode** card explaining hardware cookie identification (`ms_device_id`), and replaced the unauthenticated Sign Out button with a prominent **Sign in with Google** button.

**3. Device Token Pairing, Admin PIN Support & Watch History Drawer (Issues 4, 5, 6)**
- Added passwordless TV pairing workflow (`POST /api/auth/pairing-token/mint` and `POST /api/auth/pairing-token/claim`) in `app/routes/auth.py`. 15-minute 6-character codes mint 1-year cryptographically secure bearer tokens (`ms_device_token`) for Android TV / Fire TV without typing passwords. *(Retired: the Flask routes were removed in the Rust migration, the Add-device UI was removed on 2026-10-23, and the Rust token API and `auth_tokens` table were retired the same day — see `docs/Current issues.md` Issue 14, fault 6.)*
- Added user-scoped interactive Watch History Drawer on `/account` with poster thumbnails, timestamps, watch percentages, resume points, and a **Clear All History** action.
- Permitted non-admin authenticated users (`role: 'viewer'`) to pair devices in their own scope.
- Added Admin PIN authorization support to token minting, eliminating 403 barriers for administrators.

**4. Admin-Only Gating, Fleet Privacy Scoping & Route Hardening (Issue 7)**
- Gated `/manage` storage pool settings and audits behind administrator authorization (`role: 'admin'` or verified Admin PIN). Unauthorized visitors are presented with a rich obsidian Access-Denied card with ambient radial lighting, glowing pulse shield, 4 capability overview cards, and a portaled Admin PIN unlock modal.
- Scoped `GET /api/devices` to the caller's current device only (`is_current == True`) when unauthorized as admin, concealing other household IP addresses and sessions. Added an amber privacy scoping notice and an **"Unlock Fleet Telemetry"** header button.
- Restricted `POST /api/devices/rename` and `POST /api/devices/delete` to the caller's own `device_id` unless authorized as admin.
- Hardened `POST /api/scan`, `POST /upload`, `POST /upload/chunk/init`, and `GET /api/storage/audit` to require admin authorization (`403 Forbidden` on non-admin).

**5. Comprehensive Structured Manual & In-App Guide Overhaul**
- Fully rewrote and structured [`docs/MANUAL.md`](MANUAL.md) into a comprehensive 13-section master operator guide covering dual-drive storage tiering (E: SSD + D: Mass storage; C: strictly unused), authentication & PIN security, TV remote 2-zone navigation, touch gestures, device pairing, dual-GPU chunked transcoding, casting, retention policies, and Windows persistent services.
- Overhauled [`web/src/features/manual/ManualPage.tsx`](../web/src/features/manual/ManualPage.tsx) with modern web guidance and rich obsidian UI elements: quick-jump category navigation rail, keyboard shortcuts table, gesture grid, 10-foot TV remote focus cards, and pairing workflow cards.
- Added test coverage in [`web/src/features/manual/ManualPage.test.tsx`](../web/src/features/manual/ManualPage.test.tsx).

### 2026-10-14 — React Modal Portaling, CSS Transform Isolation & Manage Loading Latency Tracking

**1. Modal Dialog Viewport Centering & CSS Transform Isolation (`ManagePage.tsx`, `CastModal.tsx`, `AppShell.tsx`, `index.css`)**
- *The Issue:* Confirmation and unlock dialogs in `/manage` (Delete & Purge Confirmation, Admin PIN Unlock) were rendered "way off in position... very down", protruding into the bottom edge of the viewport with contents cut off below the screen.
- *Root Cause:* Under W3C CSS Transforms Module Level 1, any non-`none` value for `transform` (including `translateY(0)` retained by `forwards` on `.animate-fade-in`) turns the container into the containing block for all `position: fixed` descendants. The modal backdrop (`fixed inset-0`) was bound to the multi-thousand-pixel height of `<ManagePage />` rather than the viewport, centering the modal thousands of pixels down the page.
- *The Fix:*
  - Portaled all dialogs directly to `document.body` via `createPortal(..., document.body)` in `ManagePage.tsx` (`deleteTarget` and `pinModalOpen`), `CastModal.tsx`, and `AppShell.tsx` (`privacyOpen`).
  - Updated `@keyframes fadeIn` in `web/src/index.css` to terminate on `to { opacity: 1; transform: none; }`, ensuring container animations do not retain containing block traps indefinitely.
  - Added `.animate-overlay-fade` and `.animate-scale-in` keyframes.
  - Added `overflow-y-auto` to the backdrop and `my-auto` to the modal card for responsive centering and safe vertical scrolling without clipping on compact screens.
  - Added an Escape key listener in `ManagePage.tsx` for accessible dismissal.
  - Added `testTimeout: 15000` to `vite.config.ts` to prevent worker timeouts during Windows test executions.

**2. Open Issue Tracked: Manage Page Loading Latency & Optimistic Transcode Status Desync (`docs/Current issues.md`)**
- *Reported Issue:* When loading `/manage`, the page takes ~20 seconds to fetch and process storage audit data with zero loading skeleton or indicator. During this window, media files initially display optimistically as "On-Demand HLS" even when already fully transcoded, before abruptly updating to "Transcoded" once the audit payload completes.
- *Backlog Action Item:* Add an intermediate loading shimmer/skeleton for the storage pool and media inventory cards, and preserve known transcode states during the audit fetch.

### 2026-10-14 — Cast Remote Control Hardening: Volume Anti-Reset, 3-State Mute, In-Cast Subtitles & Clean Disconnect

**1. Volume Slider Reset & Anti-Jump (`app/services/cast_service.py`, `web/src/features/playback/CastBar.tsx`)**
- `cast_status()` and `dlna_status()` now query real receiver hardware volume (`volume_level * 100` and `volume_muted` for Cast; `GetVolume` / `GetMute` for DLNA).
- Added `scrubVolume` state isolation in `CastBar` preventing status poll ticks from overwriting slider position during adjustments.
- Applied progressive bold red gradient fill (`#e50914`) to `#castVolume` matching the web player slider, with numeric `#castVolumePercent` indicator.

**2. Dynamic 3-State Mute Toggle (`#castMuteBtn`)**
- Integrated dynamic SVG mute button with 3 states: Muted ($0\%$), Low ($< 50\%$), and High ($\ge 50\%$).
- Toggling dispatches `action: 'mute'` across Google Cast (`cast.set_volume_muted`) and DLNA (`SetMute`).

**3. In-Cast Subtitle Track Delivery & Live Selector**
- Google Cast `cast_load()` now attaches sidecar subtitle tracks via `media_info['tracks']` with fully-qualified LAN WebVTT URLs and high-contrast styling (`textTrackStyle`).
- Added a `CC ⚙` button and obsidian glass popover (`#castSubMenu`) in the remote transport row for live subtitle switching (`action: 'subtitle'`) and turning subtitles Off.

**4. Clean Google Cast Receiver App Quit & Disconnect**
- Disconnecting from Google Cast now calls `cast.quit_app()` (`socket_client.receiver_controller.stop_app()`), `cast.disconnect()`, and cache eviction.
- The TV terminates the default media receiver cleanly and returns to its ambient/home screen, matching DLNA behavior.

### 2026-10-14 - Request deadlines and retry; two defects caught before commit

**Context.** Committing the previous session's uncommitted work surfaced two defects and one
real gap. All three are fixed here; the commit of the underlying work is separate.

**1. A hung request was indistinguishable from a slow one (the "stuck page").**

`web/src/lib/api/client.ts` `request()` had no deadline, and neither did `useAsync`. A fetch
that never settled therefore produced an **indefinite skeleton with no error and no recovery**
short of a full page reload - which is exactly how the details page presented.

The deadline is measured, not guessed. Against this server:

| Observation | Cost |
|---|---|
| Cold `/api/movie/{filename}`, unseen title | 2.5s |
| Cold control title, first request | 7.79s |
| Ten simultaneous cold details requests | 3.5s wall |
| One request during service restart | **>30s (timed out)** |

So `DEFAULT_TIMEOUT_MS = 20_000`, and `MEDIA_PROBE_TIMEOUT_MS = 45_000` for
`/api/movie/`, `/api/media-info/` and `/api/transcode-status/`, which probe the file
server-side and would otherwise fail the slowest titles *deterministically* rather than by
accident. `/api/movies` keeps the 20s default.

Implementation notes worth keeping:

- One `AbortController` covers both reasons to stop (caller cancellation and the deadline),
  wired **by hand** rather than with `AbortSignal.any()` so no polyfill is carried.
- `timedOut` is checked **before** rethrowing, so a deadline reports as
  `ApiTimeoutError` instead of the platform's opaque "The operation was aborted".
- A caller abort stays an `AbortError`. If it were reported as a timeout, every route
  change away from a slow page would flash a spurious "server took too long" on the way out.
- The timer is cleared in `finally`, so a response that already arrived is never
  retroactively converted into a timeout.

`useAsync` gained `reload()`, and `StateMessage` renders a **Try again** button. The
failure state is no longer terminal. Verified in a browser, not by inspection: the first
details request aborted, the alert and button appeared, the button was clicked, the request
re-issued, the alert cleared and the content rendered - with no page reload.
Covered by six new tests (hang, no-fire-after-resolve, caller override, socket actually
released, caller-abort-is-not-a-timeout, probe endpoints get the longer budget).

**2. Hard-coded default Admin PIN - removed (`app/routes/api.py`).**

The uncommitted admin work defaulted to `get_setting('admin_pin', '<hard-coded>')`. On a host
reachable from the public internet through the Cloudflare tunnel that is equivalent to
publishing **permanent unauthenticated access** to everything behind `@require_admin`,
which includes *deleting the library*, purging caches, moving originals into the archive
and rewriting the retention policy. The default was four digits on a box with a known catalogue.

`get_setting('admin_pin', '')` now, via `_configured_admin_pin()`. Unset means **no PIN
channel at all**, leaving only a Google admin session to set the first one - which is also
what `api_admin_status.has_pin` already reported, so the two can no longer disagree.
Pinned by `test_no_configured_pin_means_no_pin_is_accepted`, which asserts both that
`/api/admin/verify` returns 401 *and* that the destructive route stays shut, because a
closed probe with an open door would pass the weaker test.

The PIN is also no longer accepted from `?pin=`. A secret in a query string lands in
Waitress access logs, Cloudflare's edge logs, browser history and `Referer` headers -
four more places to leak the one secret guarding media deletion. Header and JSON body only.

**3. ENDLIST written from label arithmetic - reverted (`app/services/transcode_service.py`).**

`_is_hls_truly_complete()` was appending `#EXT-X-ENDLIST` when
`cumulative / source_duration >= 0.98`. Three separate problems:

- **The measure is the one this project proved untrustworthy.** A cache read 100% by
  duration while missing 277.2s of frames across 101 chunks; a 99.88% "repair" masked that
  same loss. Label arithmetic is precisely what the frame-accounting work exists to replace.
- **It would seal exactly the caches the frame accounting exists to catch** - a cache
  refused ENDLIST for measured loss would get it back from a duration ratio.
- **It wrote from a predicate, in a 1Hz progress callback, unserialised and non-atomically**,
  against the project's `_PLAYLIST_WRITE_LOCK` + `write_text_atomic` rule. A torn playlist
  read is exactly what `_hls_resume_point` then freezes into both the playlist and its `.bak`.

Reverted; the function is a predicate again, with the reason recorded at the branch.
Sealing a complete cache remains `scripts/hls_restore_endlist.py`, which re-checks with
frame counting. The same commit keeps a genuine fix in that file: Matroska track tags are
locale-suffixed (`DURATION-eng`), so `tags.get('DURATION')` missed them and
`source_video_duration` fell through to a container duration.

**Standing at this commit.**

| Suite | Result |
|---|---|
| Frontend `tsc -b` | clean |
| Frontend `oxlint` (changed files) | clean |
| Frontend `vitest` | **91 passed** (11 files) |
| Python `pytest tests/` | **2 failed, 902 passed, 28 skipped** |
| Android guardrail `scripts/probe_android_api.py` | **18/18 per contract** |

Progress on the open decision from the previous entry: **38 failed -> 2**. The 36 legacy
Jinja HTML assertions were ported to assert SPA shell status and real API contracts.

**The two remaining Python failures, honestly:**

1. `test_startup_errors_when_on_without_secret` - pre-existing and documented, unrelated to
   the migration.
2. `test_seek_preview_and_playback_advancement` (`test_selenium_seek_playback.py`) - **the
   last unmigrated casualty**, and not merely "needs a browser". The captured log shows it
   loading `/`, receiving the SPA shell and then failing `NoSuchElementException` on markup
   the migration removed. It needs the same porting the other 36 received; it was missed
   because a Selenium test is easy to read as environmental rather than as a contract
   failure. That is the one piece of the migration still outstanding.

### 2026-10-13 (later) - Modern & Intuitive React SPA UI/UX Redesign

**Deliverable:** Redesigned the React web application across all core views (`/`, `/watch/*`, `/account`, shell & footer) to deliver a modern, cinematic, and intuitive streaming experience adhering to rich dark-obsidian glass aesthetics and web guidelines.

**1. Atmospheric Obsidian Design System & Styling (`web/src/index.css`).**
- Implemented ambient red-tinted radial gradient on `body` for depth.
- Created reusable glassmorphism utilities (`.glass-card`, `.glass-pill`, `.brand-glow`, `.brand-glow-sm`, `.animate-fade-in`) with high-performance CSS backdrop filters and subtle inner borders.

**2. Cinematic Hero Billboard & Interactive Library (`LibraryPage.tsx`, `HeroSpotlight.tsx`, `MovieCard.tsx`).**
- **Hero Spotlight:** Full-bleed cinematic banner showcasing featured titles with dark vignetted backdrop, release metadata, and instant "▶ Watch Now" & "ℹ Details" triggers.
- **Instant Search & Genre Filtering:** Added real-time instant search input with clear trigger (`✕`), dynamic genre filter pills extracted from the active catalog ("All Genres", "Sci-Fi", "Action", etc.), and multi-criteria sorting (Recently Added, Title A-Z, Rating, Release Year).
- **Movie Card Polish:** Added smooth hover lift, image scale zoom (`group-hover:scale-105`), floating rating star badges (⭐), and center circular play ripple overlay.

**3. Streamlined Player, Movie Details & Account Experience (`PlayerPage.tsx`, `MovieDetailsPage.tsx`, `AccountPage.tsx`, `StateMessage.tsx`, `Avatar.tsx`).**
- **Movie Details Shimmer Skeleton:** Replaced the unstyled and misplaced `"Loading library…"` fallback with a cinema-grade shimmer skeleton (`MovieDetailsSkeleton`) rendering a full-bleed backdrop shimmer, 2:3 poster outline, title/tagline bars, metadata pills, action button skeletons, and cast/specs rail placeholders.
- **Modern Orbital Loading Indicators:** Replaced plain paragraphs in `StateMessage`, `PlayerPage`, and `AccountPage` with hardware-accelerated dual-ring spinning brand loaders, pulsing glow auras, and smooth `.shimmer` gradient waves.
- **Player View:** Integrated top navigation bar with "← Back to Movie" button and stream status badge (Direct Play vs HLS Stream), modern glass controls ribbon, and polished transcode ETA/speed progress indicators.
- **Account View:** Enhanced profile section with large avatar support (`size="lg"`), online status indicator, glass cards for connected devices, and streamlined token minting.
- **Scroll Restoration on Navigation:** Added automatic scroll-to-top on route changes (`AppShell.tsx` and `MovieDetailsPage.tsx`), preventing detail pages from inheriting the library list's vertical scroll offset when opening titles further down the catalog.

**4. Shell & Telemetry Footer (`AppShell.tsx`).**
- Added live system status pill ("🟢 ONLINE") to the top navigation bar.
- Added cinematic dark footer with dual AMD GPU telemetry and navigation links.

**5. Verification & Guardrails:**
- **Vitest Suite:** **80 passed** (10/10 test files passed).
- **TypeScript:** `npm run typecheck` clean (0 errors).
- **Production Build:** `npm run build` compiled clean into `web/dist`.
- **Android API Probe:** **18/18 endpoints pass** (`python scripts/probe_android_api.py`).
- **Backend Pytest Suite:** All core app tests passing.

### 2026-10-13 (later) - Legacy test migration (Open Decision §4 resolved: Option A) & SPA catch-all routing isolation

**Deliverable:** Resolved the open decision regarding 36 failing legacy Jinja HTML tests by migrating coverage to verify the React SPA shell delivery alongside real backend API contracts. Fixed a subtle Werkzeug routing leak where a naive catch-all intercepted POST-only API routes.

**1. Werkzeug SPA catch-all isolation (`app/__init__.py`).**
- *The Issue:* The React SPA catch-all `@app_instance.route("/<path:path>")` matched GET requests for any route. Because Flask/Werkzeug prioritizes matching rules that support the requested HTTP method over raising 405 MethodNotAllowed on non-matching blueprint rules, GET requests to POST-only API endpoints (such as `GET /api/transcode/start/...`) and unknown API routes were intercepted by the catch-all, returning 200 with `index.html` instead of 405 or 404.
- *The Fix:* Implemented `SpaPathConverter(BaseConverter)` with negative lookahead regex `r'(?!(?:api|auth|media|hls|subtitles|poster|tmdb-poster|tmdb-backdrop|static)/).+'` and registered it as `/<spa_path:path>`. Backend API/media/auth routes are now fully isolated from SPA HTML rewriting without duplicating route rules.

**2. Migration of 36 legacy Jinja HTML tests (Option A).**
- Rather than deleting coverage, all 36 failing tests were migrated across:
  - `tests/test_manage.py`: Verified SPA shell on `/manage` and service discovery via `get_managed_media_items()`.
  - `tests/test_storage_retention.py`: Verified SPA shell on `/manage` and storage telemetry via `GET /api/storage/audit`.
  - `tests/test_system.py`: Verified SPA shell on `/` and telemetry payload via `GET /api/system-status`.
  - `tests/test_devices.py` (6 tests): Migrated tests to verify real API endpoints (`/api/devices`, `/api/devices/rename`, `/api/progress`) and SPA shell status.
  - `tests/test_app.py` (26 tests): Migrated tests to verify SPA shell status (`<div id="root">`) on `/`, `/movie/*`, `/watch/*`, `/manage`, `/devices`, `/manual` and verified corresponding API contracts (`/api/media-info`, `/api/subtitles`, `/api/scan`, `/api/progress`, `/api/movie`, `/api/upload`, `/api/transcode-status`).
- Obsolete player CSS assertions (`.sub-modal`, `box-shadow`, `#shell` aspect ratio, etc.) were retired in favor of the Vitest component test suite (78 tests).

**Verification:**
- Full backend pytest suite: **888 passed**, 28 skipped, 1 failed (the documented pre-existing `.env` secret key test). Zero legacy HTML failures remaining.
- Android guardrail (`scripts/probe_android_api.py`): **18/18 endpoints respond per contract**.
- Frontend: `tsc -b` clean, **78/78 vitest pass**, `npm run build` compiled clean.

### 2026-10-13 - QR pairing regression from the session fix, two order-dependent tests, and the commit record

**The one that matters: adding `sub` to the session broke QR pairing, and it was caught only at commit time.** `issue_session()` became the single place that mints a session for every credential class, and it read `user["sub"]`. The pairing route (`app/routes/auth.py::pair_device_submit`) was built from a *device token* record, which carries only `user_id` / `email` / `role` - it never sees Google's claims - so the lookup raised `KeyError` and **pairing returned 500**. This is precisely the "a working thing must keep working" rule, and it was broken by my own change.

**Why it nearly shipped unnoticed:** `test_auth_tokens.py` had not been run in isolation at any earlier point in this work, so the "auth suite is green" claim made earlier in this log was measured over a *different file set*. A green subset is not evidence about a file you did not run.

**Fix, in two parts.**

- The pairing route now resolves the full identity row through the new
  `google_auth.get_user_by_id()`, which is what a caller authenticating a *local*
  record rather than a Google callback needs. If the token outlived its user row
  the route refuses with `401` rather than minting a session with no identity
  behind it.
- `issue_session()` now reads every field with `.get()` and lets `sub` be absent.
  With `sub` missing the session is still valid and authorization still works -
  only the name/avatar lookup degrades. That is the correct severity for an
  optional field in the one function every credential class routes through: one
  caller forgetting a key must never turn a working sign-in path into a 500.
  Note the two fixes are not redundant - the lookup makes pairing *correct*, the
  `.get()` makes the shared helper *safe*.

**Two tests were order-dependent, not broken.**

- `test_second_sign_in_reuses_the_same_row` counted rows by **e-mail**, so a row seeded
  by `test_auth_tokens.py` (same `owner@example.com`) made it fail purely on file
  ordering. The comment above it already claimed to have fixed exactly this class of
  bug, by scoping to the identity rather than counting globally - but scoping by e-mail
  is not identity, because e-mail is not the natural key. Now scoped by `google_sub`,
  which is what `upsert_user()` keys on.
- `test_callback_succeeds_with_dropped_session_cookie` asserted that `Set-Cookie[0]` is
  the session cookie. The app-level device-cookie fix means a response now legitimately
  carries two cookies, and the device cookie comes first. Asserted now that the session
  cookie is *among* the `Set-Cookie` headers. Header ordering was never a property worth
  asserting, and pinning it would have turned an unrelated, correct change into a failure.

**Session commits** (branch `feat/react-web-frontend`):

| Commit | Contents |
|---|---|
| `96ecc56` | auth identity/profile fixes, device cookie, pairing regression + both test fixes |
| `1b16f56` | account menu, avatar affordance, details page rebuild, cast rail, icons |
| `dbec07a` | `AGENTS.md` migration invariant + `scripts/probe_android_api.py` guardrail |
| `b2af86c` | `docs/HANDOFF_GEMINI_AGENT.md` |

**Standing of the suites at this commit.** Frontend: `tsc -b` clean, `oxlint` clean in
every changed file, **78/78 vitest**. Auth + API contract subset: **101 passed**.
Android guardrail: **18/18 endpoints respond per contract**. Full Python suite:
**38 failed, 852 passed, 28 skipped** - down from 41 as the three auth failures above
were fixed. The 36 legacy Jinja HTML assertions remain the one **open decision**;
see `AGENTS.md` for the migration invariant and `docs/HANDOFF_GEMINI_AGENT.md` §4 for
the options and the recommendation not to bulk-delete them.

### 2026-10-12 - Header account menu, profile avatar name/picture, and account affordance

**Deliverable:** The signed-in user's header control is now a recognisable account button that opens a menu which stays open while you move onto it, and whose avatar shows the Google picture (or a person glyph) rather than a bare letter.

**1. The menu closed as soon as the pointer moved toward it (`web/src/app/AppShell.tsx`).** Clicking the avatar did open the menu, but it vanished the moment the pointer moved down toward an item, so nothing could be selected. This took **two** fixes, and the first one shipped an incomplete repair:

- *First attempt:* the `<div role="menu">` carried `onMouseEnter={stop}`, `onMouseLeave={stop}`, `onFocus={stop}`, `onBlur={stop}` with `stop = useCallback(() => setMenuOpen(false), [])`. Entering the menu fired `onMouseEnter` and set `menuOpen` to `false`. Removing those four handlers fixed the menu's own trigger but **not the symptom** — the same handlers were also still attached to the **trigger button** and the **Sign out** button. Because the menu is positioned *below* the button (`mt-2`), moving the pointer from the button down to the menu necessarily crosses the button's edge, firing its `onMouseLeave` and closing the menu. The reported behaviour therefore survived the first fix.
- *Actual fix:* **every** `onMouseEnter`/`onMouseLeave`/`onFocus`/`onBlur` handler was removed from the header. A dropdown that closes because the pointer left its trigger is not a menu, it is a tooltip; dismissal is now owned **solely** by the outside-click listener, which ignores a click whose target is inside either the trigger (`buttonRef.current.contains(...)`) or the menu (`menuRef.current.contains(...)`). `stop` survives only as the `onClick` of the account-link row, where closing is the intended result.

**Verified in a real browser, not by inspection.** A Playwright harness serves the built SPA with a signed-in session and drives it (`verify_menu.py`, kept out of the repo). All five behaviours pass: opens on click; **stays open while hovering the menu body and while hovering the "Device tokens & settings" row**; closes on the account link and navigates to `/account`; closes on an outside click; reopens and toggles closed. A green reading here is meaningful because the first fix was verified by reasoning and was wrong — the regression had to be reproduced in the browser to be found.

**2. Profile name/picture always NULL (`app/services/google_auth.py`, `app/routes/auth.py`).** `resolve_identity()` built the identity `subject` from `session.get("email")`, so `/api/auth/me` called `get_user_by_sub(email)` — i.e. `SELECT name, picture_url FROM users WHERE google_sub = ?` with the *e-mail address*. But `google_sub` is Google's stable subject ID (e.g. `1135675135...`), never the e-mail, so the lookup never matched and `name` / `picture_url` were always `None` even though the user was signed in. That is why the header showed a fallback instead of "Anis Parvez". **Fixes:** `issue_session()` now stores `session["sub"]`; `resolve_identity()` uses `subject = session.get("sub") or session.get("email") or "session"`; `/api/auth/me` returns the e-mail from the session instead of `identity.subject`. `upsert_user()`'s UPDATE now uses `COALESCE(?, name)` and `COALESCE(?, picture_url)`, so a later sign-in whose ID token omits the profile claims can no longer erase values already stored.

**3. The avatar reads as an account control, not as a letter (`web/src/components/Avatar.tsx`, `AppShell.tsx`).** A single capital in an unstyled circle does not present itself as a button, so the control did not look like something you click. Precedence is now **Google picture -> person glyph**, with a person silhouette (head + shoulders) as the default rather than an initial: it is the universally understood account affordance and it renders identically regardless of what the profile claims happen to contain. An explicit `fallback` prop still yields an initial for callers that ask for one. The frame carries its own `rounded-full object-cover`, which also fixes the **menu** avatar — it sits outside the header button's `overflow-hidden`, so a picture there was previously square. The trigger gained a real control surface (translucent plate, hover fill/border, `active:scale-95`) and the picture is fetched with `referrerPolicy="no-referrer"`.

**Deployment:** the React build in `web/dist` was rebuilt and is served via the catch-all routes already in `app/__init__.py`; restart with `restart_service.bat`. **Operator action still required:** the live session predates the `sub` fix and the account row still holds NULL name/picture, so **sign out and sign in again** — a fresh sign-in re-saves the profile from Google (`openid email profile` returns `name` and `picture`), after which the header shows the real name and Google picture.

**Verification:** auth suite — 106 passed, 1 failed, the failure being the pre-existing `test_startup_errors_when_on_without_secret` (its "no `SECRET_KEY`" scenario cannot coexist with a `.env` that already has one; it passes in a full-suite run). `tsc -b` clean; `oxlint` reports no new findings. Enforcement remains OFF, so TV and Flutter clients are unaffected.


### 2026-10-12 (later) - Movie details page rebuilt: header overlap, richer metadata, modern OTT layout

**Deliverable:** The React details page is rewritten. The reported layout bug (poster top edge sitting under the sticky header) is fixed and *measured*, and the page now surfaces the metadata the legacy Jinja page showed - cast, genres, crew, technical specs - with an icon set and a scrolling cast rail.

**1. The reported overlap (`MovieDetailsPage.tsx`).** The hero sat inside `<main>`'s padding, so its top began below the header, while the poster was pulled up with a negative top margin and landed in the header's band. The fix is structural rather than a nudge: the hero now **breaks out** of `<main>` with `-mx-4 -mt-8 sm:-mx-6` so the backdrop runs edge-to-edge and *under* the sticky glass header, and the inner column restores the padding with `pt-24 sm:pt-28` - comfortably more than the ~61px header. Verified in a real browser by measuring both rects, not by eye: `overlapPx: 0`, `posterTop: 174`, `headerBottom: 61`, at 1440x1000 and 414x900.

**2. Two data bugs found while building it, both silent.**

- *Extended metadata never rendered.* `parseDetails()` accepted only a JSON **string**, but `GET /api/movie/<file>` parses `details_json` server-side and sends `extended` as an **object** (`app/routes/api.py:940`). Every extended field therefore degraded to absent - no tagline, no cast, no directors - with no error anywhere. This was true of the page before this rewrite too, which is why the old React details page looked so much emptier than the legacy one. It now accepts both shapes, and the test asserts on the **object** shape because that is what the server sends.
- *A 404 per title without artwork.* The page built the backdrop URL from `movie.tmdb_id`, bypassing the `backdrop_tmdb_id` the server deliberately gates on real artwork (`app/routes/api.py:950`). Every title without a backdrop requested an image that does not exist. Now reads `data.backdrop_tmdb_id` and falls back to a brand-gradient panel - the same lesson as the profile lookup in the entry above: **trust the value the server computed as safe.** Caught only because the preview harness surfaces console errors; a page that renders fine while logging a 404 is otherwise invisible.

**3. Content now shown** (all fields verified present in a live API response before being rendered): tagline, certification, rating, year, runtime, genres as chips, Director / Writers / Studios / Release Date, Top Billed Cast with TMDb portraits and a two-letter initials fallback, and Media Information as five spec cards (Video, Audio, Container, Bitrate, Subtitles) including `resolution_badge`, `file_size`, `bitrate`, `aspect_ratio` and subtitle track names. Actions: Play/Resume (Resume only once a position exists), Replay (`?replay=1`), Trailer, IMDb, TMDB. `TechnicalSpecsDrift` was added to `spec-drift.ts` because the generated `TechnicalSpecs` declares 7 of the 10 keys the server sends and spells one `filesize` against the real `file_size`; the OpenAPI spec itself is Phase 1 contract work and is reported, not edited.

**4. Design and guidance.** Built against the `modern-web-guidance` skill. Two scroll-driven features, both **progressive enhancement** behind `@supports`, with no polyfill (the guide is explicit that `scroll-timeline-polyfill` is incomplete):

- The cast rail's edge fades are driven by `animation-timeline: scroll(self inline)`, so each edge appears only at the end of the scroll range where it means something.
- The header opts into `container-type: scroll-state` (defined in `web/src/index.css`, applied in `AppShell`) and restyles itself when actually stuck, replacing a scroll listener. `overflow-anchor: none` sits on `<main>`, the sticky element's parent, precisely so scroll anchoring cannot oscillate against the height change - the failure mode the guide warns about.

The rail fade is gated on `[data-scrollable="true"]`, set by `CastRail` only after **measuring** real overflow. A CSS scroll-timeline cannot express "is scrollable": with nothing to scroll the timeline is inactive and the base mask would paint a fade promising content that does not exist. A one-member cast correctly shows no fade. `ResizeObserver` is feature-detected.

The trailer is a native `<dialog>` using `showModal()` for top-layer stacking and Escape-to-close, with the **iframe mounted only while open** so the YouTube player is never fetched speculatively. `showModal()` is feature-detected too - a missing method would otherwise throw inside a click handler and leave a state flag set with no dialog. The dialog is rendered *only* when the title actually has a trailer, so there is no dead dialog in the DOM.

**Verification.** Frontend: `tsc -b` clean, `oxlint` reports **no findings in any new or changed file**, **78/78 vitest pass** (10 files; the details file grew 7 -> 14 tests, including regression tests for both bugs above). Visual: rendered against the **live API** through a local reverse-proxy preview and screenshotted at desktop and mobile, plus a deliberately sparse title (no backdrop, no genres, one cast member) to exercise every absence path - `overlapPx: 0` and **no console errors** on both.

**Outstanding, and not caused by this work: the Python suite is red.** Full run: **41 failed, 849 passed, 28 skipped**. Measured against a clean `HEAD` worktree as the baseline (**12 failed, 877 passed**; those 12 were the `google_auth` session bug fixed earlier in this session, now resolved). The ~29 extra failures are **all** tests asserting on legacy Jinja page HTML - `const filename` in the player page, `Total Devices` on `/devices`, `Connected Devices & Telemetry` - which the React SPA migration removed from `pages.py` (202 lines deleted) in favour of the `app/__init__.py` catch-all. They now receive the SPA shell (`<div id="root">`). They assert on markup that no longer exists, not on behaviour that broke. **This needs a decision: update those tests to the SPA, or keep the Jinja pages behind a flag.** It is not fixed here because it is a migration-wide question, not a details-page defect.

One genuine regression *was* fixed here, found by the same baseline comparison: `app/__init__.py` gained the SPA catch-all, so `pages_bp`'s `after_request` no longer ran for `/` and the SPA's HTML responses silently stopped carrying `ms_device_id` - which `device_service.current_device_id()` reads. The stamping moved to the app level so it applies whichever route served the response; `tests/test_api_contracts.py::test_html_and_asset_endpoints_contract` passes again.

### 2026-10-12 (latest, part 1) - Details page: hero space reclaimed, "Synopsis" retired, cast scroll rebuilt

**Three changes, all from review feedback on the previous entry's layout.**

**1. The hero's empty right column now carries soft details.** The backdrop is edge-to-edge, so the area to the right of the title was a large unspent field. The hero became three columns at `lg` - poster, identity block (title / meta / genres / actions), and a glass panel - and the panel holds the **overview prose plus Director / Writers / Studios / Released**.

Those crew facts moved *out* of their own "Cast & Crew" section rather than being copied, which is the whole point: keeping both would have printed "Stanley Kubrick" twice on a wide screen while the hero column stayed empty. The sections that remain are Top Billed Cast and Media Information. Below `lg` the panel simply stacks under the actions, so the overview is still the first thing read on a phone.

**2. The "Synopsis" heading is gone.** It was the only heading on the page doing nothing but naming the paragraph beneath it. The overview is now a single panel with no title, and there is no second copy in the body - one home per fact is what keeps the page from repeating itself.

**3. The native cast scrollbar is gone, replaced by real controls.** It rendered as a heavy grey slab under the portraits - unstyled browser chrome in the middle of a composed page. Suppressed with both `scrollbar-width: none` (Firefox) and `::-webkit-scrollbar` (Chromium/Safari), and replaced with hover-revealed circular arrow controls that scroll by one card plus its gap, so a click always lands on a tile edge.

Nothing was lost by hiding the bar: the rail still scrolls natively (trackpad, touch, keyboard, shift+wheel), and the arrows cover pointer users. The edge fades driven by `animation-timeline` are unchanged. Each arrow is **disabled at its own end**, measured on scroll, so it never offers a scroll that would do nothing - a control that is merely invisible on hover is unreachable by keyboard, so the fade is visual only and focus reveals it too.

**Verification.** `tsc -b` clean, `oxlint` no findings in any new or changed file, **78/78 vitest pass**. Rendered in a real browser against the live API and measured rather than eyeballed: `overlapPx: 0` still holds, no horizontal overflow, both arrows present, and an arrow click moved `scrollLeft` 0 -> 108px (i.e. the control actually scrolls). Screenshot budget includes desktop, mobile and a hovered close-up of the rail.

One tooling bug worth recording because it cost real time and looked like an app bug: the local preview server's SPA fallback was changed to trigger only on paths with an *empty* file extension. Media filenames end in `.mp4`, so every `/movie/<name>.mp4` route 404'd and the app appeared not to render at all. The fallback must key on "is this a real file in the build", never on the absence of an extension.


### 2026-10-12 (latest, part 2) - Details page: synopsis into the hero dead space, vertical rhythm tightened, Android guardrail

**1. Synopsis moved into the hero, italic, under the actions.** The band of backdrop below the action buttons was still unspent. The overview now sits exactly there, which is also where Netflix and Apple TV put it, and the right-hand panel keeps only the crew facts. Styling: **italic**, so it reads as the title's own voice rather than as another metadata block, and `text-wrap: pretty` because it is body copy — the guidance is explicit that `text-wrap: balance` is for short headings and must not be put on paragraphs (it can leave visibly empty space inside a box). A long overview is clamped to 3 lines on mobile / 4 at `lg` behind an explicit **More** control, because unbounded prose is what drives a hero tall.

**2. Vertical space tightened without crowding.** `pt-24 sm:pt-28 -> pt-20 sm:pt-24` and `pb-10 sm:pb-12 -> pb-7 sm:pb-9`, with the gaps between genres, actions and synopsis pulled in from `mt-4/6` to `mt-3.5/5` and the rail gap `gap-2.5`. Top padding still clears the ~61px sticky header with real margin, and the hero deliberately stops there: compressing further starts to crowd the poster. Measured after: `deadSpacePx: 36` on a well-tagged title, down from an empty band roughly three times that height.

**3. The Android client cannot break — verified, not assumed.** This was the stated migration constraint, so it was proven rather than reasoned about:

- Enumerated the client's server surface from `flutter_client/lib` (85 Dart files): **17 `/api/*` endpoints plus `/media/`, `/hls/`, `/subtitles/`, `/poster/*`**. The seven `/`-prefixed names that look like pages (`/home`, `/library`, `/player`, `/movie-details`, `/connection`, `/settings`) are **`GoRoute` definitions in a `GoRouter`**, i.e. in-app navigation. There is **no `WebView`** anywhere in `lib/` (zero matches), so the client never requests an HTML page — template work cannot reach it, and `/api/*` must not change shape.
- `scripts/probe_android_api.py` now calls all 18 endpoints against the live server and exits non-zero on a break. It is committed as the guardrail, not run once and discarded.
- **Three endpoints first looked broken and all three were the probe's fault, not the app's:** `/api/cast/status` returned `400` because the probe omitted `device_id`; and it still returns `400` when no cast is running, which is the documented idle answer — `CastRepository.status()` catches the `DioException` and returns `null`, so polling while idle is normal. `/api/app/update` and `/api/app/download` return `404` when no manifest or APK is published for the channel — a working route with nothing to serve. The probe now encodes each route's **contract**, not a wish for `200`; the `AGENTS.md` note says so explicitly, because "fixing" those into `200`s would change documented behaviour to satisfy a bad assertion.

Recorded in `AGENTS.md` as a standing invariant so a later migration does not have to rediscover it.

**Consequence for the outstanding test work, now stated plainly:** because the Android app never touched the Jinja pages, retiring them is a **product decision, not a compatibility constraint**. What is *not* optional is the coverage — the ~29 HTML-assertion tests must be migrated to their React equivalents or retired deliberately. That decision is still open.

**Verification.** `tsc -b` clean, `oxlint` no findings in changed files, **78/78 vitest pass**, `scripts/probe_android_api.py` green on 18/18. Rendered against the live API and measured: `overlapPx: 0`, `deadSpacePx: 36`, synopsis `font-style: italic`, More toggle grows the hero 490px -> 539px, no horizontal overflow at 1440 and 414.

### 2026-10-11 â€” Transcode correctness, throughput and telemetry

Full detail and the measurements behind every number:
`docs/TRANSCODE_CORRECTNESS_AND_TELEMETRY.md`. Three separate defects:

**1. Frame accounting reported "unknown" as "empty" (throughput and correctness).**
`measure_segment_frame_count()` documented `-1` for unmeasurable and `0` only for a
segment ffprobe actually read and found empty. It returned `0` in two of those three
cases. The damaging one was the freshness guard that deliberately refuses to probe a
segment younger than `_SEGMENT_PROBE_FRESH_SECONDS` â€” so a chunk re-rendered by the
serial repair measured its own brand-new segments as empty, was reported ~15s short,
had its ENDLIST refused, and was then re-rendered again despite being complete.
Measured cost on a fixed 96s clip: **26.2s -> 13.7s**. This is the `AGENTS.md`
"Unknown is never empty" invariant, which the code did not implement at the one place
that decides it. It reproduced identically on both filter paths, which is what made
it look like a pipeline regression rather than a measurement fault.

**2. Per-source pipeline and chunk worker sizing (throughput).** Concurrency was
capped at two because the scheduler started one thread per detected GPU.
`select_amf_strategy()` now picks the filter chain from the probed source: `vpp_amf`
is a *depth converter* first (h264_amf rejects 10-bit on drivers older than 23.30,
and the encode fails outright), so 10-bit and oversized sources keep it, while an
8-bit source within the 1080p profile skips it â€” worth ~19% on its own.
`expand_workers()` sizes the pool per class, discrete-weighted, with distinct names so
retiring one duplicate cannot take down its siblings. Verified aggregate throughput on
an idle machine with frame-checked runs: 4K10 1.62x->1.86x, 1080p10 4.01x->4.51x,
1080p8 6.06x->7.19x. Gated behind `MEDIA_SERVER_TRANSCODE_STRATEGY`, default
`legacy`, so the deployed pipeline is unchanged until explicitly enabled.

Worker-count acceptance criterion is **completeness, not speed**: a finished transcode
with zero missing frames, ENDLIST written, no `hls.loss.json`. A 2/3/4/6-worker sweep
on a 600s clip passed all four (peak 5.26x at 4 workers) and every run produced a
**byte-identical output layout** â€” worker count changes speed, never content.

**3. Speed and ETA telemetry (user-visible).** `_initial_cached_sec` walked segment
indices densely from 0, stopping at the first inter-chunk gap on the strided layout: a
resumed cache holding 2447s reported 60s, so the UI showed **16.84x on a job running
near 2x**. Speed was also a lifetime average, and no ETA was emitted, so the API
divided the remainder by an instantaneous number. Observed on the live job: claimed
5.3x with a 7m53s ETA against a real ~2.2x and ~16 minutes. Speed is now a trailing
90s window rate, the job publishes its own `eta_s`/`rate_window_s`, and the figure is
withheld entirely until the window spans 20s â€” the UI shows "Calculating..." rather
than a confident wrong number. Live after: speed holds 7.2-7.5x and the ETA falls
monotonically.

Also in this pass: the deployed service environment pointed `MEDIA_SERVER_MEDIA_ROOT`
at `C:\Flicks`, an **empty** directory, while `.env` and the project docs both say
`D:\Flicks`. `app/config.py` resolves the library only because `get_media_roots()`
falls back to `UPLOAD_TARGET_DIR`, which hardcodes `D:`. Corrected to `D:\Flicks` in
the NSSM `AppEnvironmentExtra` (backup kept, other entries byte-identical); `.env`
was not touched. Seven 23/57-byte test artifacts (`Mayday (2026)*.mkv`, contents
literally `dummy-mkv-video-content`) written into the deployed library by the
isolation defect were cascaded out through `/api/media/delete`; the real
`Mayday 2026 ... BONE.mkv` and its cache were verified untouched.

Suite on `main` after these changes: **410 passed, 0 failed** (46 new tests across four
new files).

### 2026-10-11 (later) â€” adaptive strategy enabled, and two invisible configs made visible

The adaptive transcode strategy described above is now **live in the deployed service**
(`mode=adaptive workers(10-bit/oversized)=4 workers(8-bit)=2`, confirmed in the startup log).

Getting there surfaced a Windows service trap worth recording: **an empty entry in NSSM's
`AppEnvironmentExtra` silently truncates every variable stored after it.** The three new
variables were correctly present in the registry and the service still reported
`mode=legacy`. Compounding it, `Restart-Service` is *not* sufficient â€” the NSSM wrapper
survives and keeps the environment block it built at its own launch. A full
`Stop-Service` + `Start-Service` is required; **no machine reboot is ever needed.** Both
facts are now in `AGENTS.md` and the transcode write-up.

Also enabled: `media_root_health()` (`app/services/media_service.py`), called at startup
from `run_production.py`. The service ran with `MEDIA_SERVER_MEDIA_ROOT` on an empty
`C:\Flicks` for an unknown period and nothing said so, because the library still resolved
through `get_media_roots()`'s fallback â€” a misconfiguration that appears to work is the
dangerous kind. It now reports missing, non-directory, unreadable and empty roots, and is
diagnostic only.

**Corrected a claim rather than propagating it.** The note "h264_amf cannot encode 10-bit
on drivers < 23.30" repeated ffmpeg's wording, which reads like a stale-driver problem.
Re-measured on both adapters: the driver is current (`31.0.21923.1000`, June 2025) and
10-bit input is still rejected (`exit=-1313558101`). The check is against the **AMF
runtime**, and H.264 High10 is unavailable on this VCN hardware regardless of driver age.
The conclusion (`vpp_amf` required for 10-bit) stands; the stated reason did not.

### 2026-10-11 (later still) — a zero-frame tail chunk spuriously retired GPU workers

Queue item 3 is closed. `plan_chunks` emitted a final chunk with `duration ~1e-13s` whenever the
source duration divided (near-)exactly — `600.0000000000002` planned an eleventh chunk of 2.3e-13s.
Because `expected_segs` is `max(1, round(dur/4))`, that unrenderable window still **claimed one
segment**; no render could satisfy it, `_chunk_output_ok` failed, and the caller retired the worker
for the job. A cascade at the very end of a run, after all real work was done — which is why the
worker sweeps completed with ENDLIST and zero deficits and *still* logged four alarming
`GPU worker ... retiring it for this job` lines. Worst case the last chunk cannot be produced by any
healthy worker and the job aborts.

Fixed in `plan_chunks` (the defect is upstream — the yield-ratio check is correct as written for any
chunk that has a real window, it was being handed a degenerate one). A final window shorter than
`MIN_PLANNABLE_CHUNK_SECONDS = 1e-3` is dropped rather than emitted. The threshold is
**zero-frames-at-any-rate**, not a round number: `plan_chunks` has no frame rate, but at 120fps one
frame lasts 8.3ms, so any window under ~1ms holds zero frames at every rate. It is deliberately not
`0.5s`, which would silently discard half a second of real video from the tail of every source that
has one. The residue is not lost — it is absorbed into the final *genuine* chunk's `duration`, so
coverage stays exact. `_chunk_output_ok` carries a companion guard as a second line of defence.

**Index safety, asserted rather than assumed.** The degenerate window is always last (it is the
leftover of the final `min()`), and `start_seg = chunk_id * SEGMENTS_PER_CHUNK_STRIDE`, so ending
the loop leaves ids contiguous `0..N-1` and changes no existing chunk's range. An off-by-one here
would corrupt the strided layout — the cause of real past data loss — so
`tests/test_chunk_tail_chunk.py` (50 tests) pins structural identity against the clean duration
across a residue sweep.

**Verified on real renders** (isolated throwaway tree, idle machine, no production cache touched):

| source | plan | tail frames | ENDLIST | `hls.loss.json` |
|---|---|---|---|---|
| 120.0s (exact 2x60s) | 2 chunks, no tail | **1500/1500** (exactly 60s @25fps) | yes | no |
| 125.5s (genuine 5.5s tail) | 3 chunks, tail preserved | **137/137** (exactly 5.48s @25fps) | yes | no |
| 120.000000000000014 (residue) | 2 chunks, was 3 | **3000/3000**, 0 retirement lines | yes | no |

Frames asserted present, not merely that ENDLIST was written — the standard that let a 99.88%
"repair" once mask 277s of missing frames. Suite on `main`: **707 passed, 28 skipped, 0 failed**.
Isolation verified the hard way: library file list (90 files), production `movies` rows (44) and
`cache/hls` listing (22 dirs) with per-directory content hashes were **bit-identical** before and
after the full run.

**Latent bug found while verifying, now FIXED (2026-10-11, same session).**
`_record_accepted_loss()` (`chunk_transcode_service.py:815`) called `chunk_content_deficits` with
**no import in its scope** — the three sibling call sites (`:580`, `:783`, `:879`) each do a
function-local import and this one did not. A module-level import would be circular, since
`transcode_service` imports from `chunk_transcode_service`, so the import belongs inside the
function. The resulting `NameError` was swallowed by a blanket `except` logged at `debug`, so it
failed silently. **The accepted-shortfall record this document and `AGENTS.md` describe as being
written had therefore never actually been written.**

Fixed by adding the function-local import. The record now appears with every documented field
(`media`, `recorded_utc`, `missing_frames`, `missing_s`, `chunks_measured`,
`per_chunk_tolerance_frames`, `aggregate_ceiling_frames`, `reason`) and announces itself at `INFO`
rather than failing at `debug`.

**How the verification was done.** `tests/test_accepted_loss_record.py` (9 tests) asserts on the
*file*, not on the absence of an exception — because the defect was invisible by design: the method
returned `None` on the buggy path exactly as it does on success. The regression test was
**proven to catch the bug**: with the import removed (stashed to the committed version), 4 of the 9
fail; with it restored, all 9 pass. Also pinned: a clean cache writes nothing, a negative
measurement (rounding surplus) writes nothing, an accounting failure still does not block sealing,
and the end-to-end `_finalize` path records the shortfall when a cache is sealed within tolerance.

**Standing caveat, now that it is fixed but still true of the `except`.** The blanket `except
Exception` is deliberate — accounting must never prevent sealing — but it means a future typo in
this area would again fail quietly. Assert on the file, never on the absence of an exception.
Recorded in `AGENTS.md` so the next person does not trust "no `hls.loss.json`" as proof of a clean
cache without checking frames.

Suite after this fix: **716 passed, 28 skipped, 0 failed**. Library file list (90), production
`movies` rows (44) and `cache/hls` listing (22 dirs) remained bit-identical across three full runs.

### 2026-10-11 (later still) — `CachePurgeSafetyTests` could purge another test's fixtures

Queue item 2 is closed. Every test in `CachePurgeSafetyTests` drives a **live** purge
(`purge_orphaned_caches(dry_run=False)`), and a purge deletes every cache directory under the active
root that no enumerated media maps to. `setUp` took that root from `get_cache_dir()` — the **shared
session cache** — so those four purges could remove directories belonging to other tests.

**Reproduced before fixing.** A directory planted in the shared root by an unrelated test was
destroyed by `CachePurgeSafetyTests`' purges, with the whole run reporting `16 passed`. Nothing
failed, because the planted directory's owner had no assertion about its own survival: **a green
suite was the symptom, not the reassurance.** After the fix the same sequence leaves the directory
and its contents intact.

Fixed by establishing isolation in `setUp` via the module's existing `_dedicated_cache_root()` and
`_assert_dedicated_cache_root()`, restoring in `tearDown` and removing the tree. **`setUp`, not
import time** — conftest's `_point_app_at_temp()` re-imposes the shared session cache before every
test, so the module's import-time `app.CACHE_DIR` assignment was already dead code before any test
body ran. That assignment and its two orphaned `mkdir` calls have been removed rather than left as
a trap for the next reader. The validator runs **before** the app is pointed at the new root and
before any purge-capable call, so a failure leaves the process as it found it.

`tests/test_cache_purge_isolation.py` (4 tests) pins the blast radius by **snapshotting** the
shared root around the whole class and asserting it is byte-identical — a single planted directory
would miss a purge that removes several things. **Proven to catch the defect:** with the fix
reverted, all 4 fail and the headline test reports
`{'hls/BELONGS_TO_ANOTHER_TEST': [...]} != {}` — the shared root emptied. Also pinned: each test
gets a distinct root, the root does not outlive its test, and `tearDown` restores both `app.CACHE_DIR`
and `app.config.CACHE_DIR`. Verified order-independent across 3 random seeds plus both files alone.

**The related `:68` item is already resolved** and needed no change: `TestActiveMovie.2026.mkv` is
written under `_CACHE_TMP`, not `config.MEDIA_ROOT`. The only remaining `MEDIA_ROOT` references in
the file are a read-only comment and a `get_media_roots` patch.

**Pre-existing leak found, not fixed:** `test_audit_and_purge_orphaned_caches` creates a dedicated
root with no matching cleanup — **40 `mscache_purge_orphans_*` trees** had accumulated in `%TEMP%`
(all from real runs, dates back to 13:54). Harmless but unbounded. Left alone to keep this change
scoped; recorded in `AGENTS.md`.

Suite after this fix: **720 passed, 28 skipped, 0 failed**. Zero `purge_safety` roots leaked.
Library file list (90), production `movies` rows (44) and `cache/hls` listing (22 dirs) remained
bit-identical.

### 2026-10-05 â€” Site-wide Android APK download flow and production release

**Deliverable:** Added the responsive `/download` page titled **Install the
Android app**, site-wide **Get the app** navigation, footer links, production
manifest metadata, and graceful unavailable-state handling. The public page
uses only `/api/app/download?channel=production`; the developer channel is not
exposed.

Published production APK `1.2.19` (version code `139`) for package
`in.anisparvez.media_server_client`, targeting Android SDK 36 with minimum SDK
24. The artifact is 102,222,801 bytes and has SHA-256
`b7cbcb036dd2066e844d0313d574729505e0630fbda7cc4b6dff974b3b885a77`.

The complete release and deployment procedure is in
[`docs/ANDROID_APP_DISTRIBUTION.md`](ANDROID_APP_DISTRIBUTION.md). The
`MediaServer` Waitress service was restarted after deployment; Cloudflared was
not restarted. Live verification returned HTTP 200 for `/download` and the
production APK endpoint, including range-download headers.

### 2026-10-04 â€” Frame-exact chunk accounting; the two auditors made to agree

**Deliverable:** `chunk_content_deficits()` (server) and `scripts/hls_frame_audit.py` (diagnostics) measured the same cache differently and disagreed. Both now share one implementation in `chunk_transcode_service`: `frame_index_at()`, `expected_frames_for_window()`, `chunk_boundary_frame_tolerance()`, `aggregate_loss_ceiling_frames()`.

Three defects fixed, each verified against real caches:

1. **Fractional expectation.** `expected = duration * fps` is fractional at 23.976 / 29.97 / 30000Ã·1001, so complete chunks measured short and every boundary added a phantom deficit. Replaced by a difference of rounded frame indices â€” always an integer, always exactly the frames whose presentation times fall in the window.
2. **Duration-scaled tolerance.** `max(0.6s, 1% of chunk)` gave a 60s chunk 0.6s and a 2h feature 72s, so identical damage was judged by whichever window it landed in. Now a fixed 0.7s of alignment slack expressed in frames, never multiplied by chunk length.
3. **Audit script on the wrong window.** It used the old dense-grid `range(start_seg, start_seg + expected_segs)`. A chunk legitimately emits 15, 16 or 17 segments, so it undercounted and invented deficits up to **104,601 frames (72 minutes)** in a cache the server called complete. It also returned `0` for an unreadable segment where the server returns `-1` unknown. Cross-check over 21 caches: **17 AGREE**, and all 4 divergences were exactly the 4 legacy **dense** caches where the server judges whole-cache on purpose and the script had no layout guard.

**Measured, not assumed â€” encoder priming.** A single fresh render of a 4K HDR/AMF chunk (3840Ã—2160 HEVC, 24fps) reproducibly loses exactly **15 frames (0.625s) at the head of the window**, and the loss is **identical for 60s, 61s and 65s windows** â€” fixed decode-pipeline priming, not a seek-position error. Seeking 1s earlier and extending `-t` by 1s recovers it (1440 â†’ 1449 frames). This is why a strict 2-frame tolerance produced an **unbounded re-render loop** over the same chunk ids; repeated serial repair converges it away, which is why that loop eventually stopped.

**Whole-cache ceiling added.** Per-chunk allowances multiply: 17 frames Ã— 157 chunks is ~111s a feature could shed with nothing tripping. Bounded to `max(10s, 0.1% of runtime)`, applied to **both** layouts so dense and strided are judged identically. It fires only when no chunk was flagged. Verified all 7 dense caches measure 1 frame or negative, so tightening from 73â€“115s to 10s triggers no re-renders.

**Accepted shortfall is now recorded.** `_finalize()` writes `hls.loss.json` (frames, seconds, chunks, both thresholds, timestamp, reason) when sealing a short cache â€” not into `hls.progress`, which is ffmpeg's own `-progress` file.

**Also fixed:** `hls_restore_endlist.py` passed `source_video_duration(media, fallback=0.0)`. Any non-`None` fallback disables that function's container-duration fallback, so a title whose video end cannot be measured returns `0`, `plan_chunks(0)` is `[]`, and the cache is judged **vacuously complete**. This is why *28 Weeks Later* sat 101/101 rendered and frame-complete but unsealed; `hls_frame_audit.py:_video_end` had the same defect and silently skipped such titles.

**Measured outcome, 4K HDR reference film (Project.Hail.Mary):** 157/157 chunks rendered, chunk **seams clean** (0â€“3 frames, ~0.46s across 10 boundaries), residual ~133 frames (5.5s over 156 min) scattered as **1â€“4 frame (42â€“167 ms)** shortfalls inside individual segments. No stall is possible â€” no data is missing from the playlist â€” and no cut is visible at that scale. Verified on the Fire TV Stick over LAN.

**Verified:** `py_compile` clean; **361 passed / 1 skipped**; 18 new tests in `tests/test_hls_frame_accounting.py`.

**Library state after the work:** all 21 caches sealed with ENDLIST, none re-rendering, 0 frame loss on 20 of 21. *Teenage Sex and Death at Camp Miasma* (user upload) transcoded first-pass at 6721.6s of 6721.6s with zero deficit.

### 2026-10-04 â€” Flutter test isolation from the live server; media_kit temp-state accumulation

**Deliverable:** `scripts/run_flutter_tests.ps1`; network guard in `flutter_client/test/support/test_network_guard.dart`.

Two live-server leaks closed. (1) `app_shell_test.dart` mounted the real router, whose `/player` route falls back to a hard-coded production origin, and wired `serverBaseUrlProvider` to `https://media.anisparvez.in`. (2) `runtime_player_3b_test.dart` nulled `HttpOverrides.global` unconditionally and left its first test ungated, so **every full-suite run made real GETs to `http://127.0.0.1:8000`** â€” the running service â€” and passed only because production answered.

The guard installs an allowlist `HttpOverrides` that refuses any non-sentinel host. The sentinel is `http://test.invalid:8000`, deliberately **non-loopback**: `PlayerMediaResolver.resolveServerOrigin` skips loopback media hosts and would then fall through to the production `connectionControllerProvider`. Tests needing a live server stay behind `liveServerSkip`.

**Never run a bare `flutter test`.** `NativeReferenceHolder` writes a reference-buffer address to `â€¦NativeReferenceHolder.$pid`, creates it empty before writing, and never deletes it. Windows recycles PIDs, so a new test process inherits a dead run's file and either parses `''` or adopts a dead heap pointer via `Pointer.fromAddress`, hanging every `add()`/`remove()` awaiting the never-completed `_completer` â€” a whole file reports "did not complete". Measured 415 orphans (70 empty) over 10 days causing 2 failures in 6 runs **including one `--concurrency=1` run**, so serial is **not** a fix. The script purges before and after; after it, repeated runs leave 0.

### 2026-10-02 â€” Playback Overlay State Management (Phase 4 Complete)

**Deliverable:** Resolved clashing, stacked, and lingering playback status overlays on the video canvas (Issue 3). Unified independent boolean layers (`isOpening`, `_isBuffering`, `_isHudVisible`, Center Play/Pause) into a single, mutually exclusive state model:
1. **`PlaybackOverlayStatus` & `PlaybackOverlayType`:** Created a dedicated domain model (`none`, `opening`, `buffering`, `seeking`, `toast`) with deterministic priority ordering: user-initiated actions (`seeking` / `toast`) take precedence over background stream states (`opening` / `buffering`).
2. **Buffering Suppression During Seeking:** While the user is actively seeking (remote D-pad Left/Right, media keys Rewind/Fast-Forward), the "Buffering Stream" loading indicator is suppressed, displaying only the seek feedback pill and eliminating stacked cards. If buffering persists after the 1000ms seek settle window, it transitions smoothly to "Buffering Stream".
3. **Accumulated Seek Delta:** Rapid successive seek inputs accumulate delta (`+10 sec` â†’ `+20 sec` â†’ `+30 sec`) and refresh the settle timer in a single unified HUD toast.
4. **Center Play/Pause Suppression:** Passed `isOverlayActive: overlayStatus.isVisible` to `PlayerControlsOverlay`, preventing center play/pause collision with active toasts or seek indicators.
5. **Timeline Scrubbing Protection:** Suppressed buffering indicator while user is actively scrubbing the timeline scrubber.
6. **Automated Verification:** Added 13 unit and widget tests in `test/features/player/player_overlay_state_test.dart`. All 102 player tests and 261 total client tests pass with 0 static analysis issues.

### 2026-10-02 â€” Android TV & Fire TV Player Back Behaviour (Phase 3 Complete)

**Deliverable:** Resolved the TV Back button regression during video playback where pressing Back immediately terminated playback and exited to library/details. Re-established the intuitive 2-step TV remote transport model:
1. **First Back Press (Controls Hidden):** When controls are hidden during active playback, pressing Back (`LogicalKeyboardKey.escape`, `LogicalKeyboardKey.goBack`, or Android OS `PopScope`) reveals the player controls, resets the auto-hide timer, restores player focus to the timeline scrubber (`_tvFocusZone = TvPlayerFocusZone.timeline`), and consumes the event without stopping playback or exiting.
2. **Second Back Press (Controls Visible):** When controls are already visible, pressing Back executes the standard player exit lifecycle: cancels timers, flushes/disposes watch progress, stops the media controller, and pops the player route cleanly.
3. **Removed Force-Exit Bypass:** Eliminated `forceExit: isTv` from `PopScope` and `onHandleBack(forceExit: true)` from `PlayerKeyDispatcher` when controls are hidden. All 248 Flutter tests pass with zero analyzer issues.

### 2026-10-02 â€” 2D Weighted Spatial Focus Traversal Policy (Phase 2 Complete)

**Deliverable:** Fixed intermittent D-pad Up/Down navigation skipping where visually adjacent focusable elements were bypassed due to Flutter's default 1D band-culling in `DirectionalFocusTraversalPolicyMixin`.
1. **`TvSpatialFocusTraversalPolicy`:** Created a custom 2D directional traversal policy (`lib/core/navigation/tv_spatial_focus_traversal_policy.dart`) implementing weighted vector scoring (`score = Î”primary * 4.0 + Î”orthogonal * 1.0 + Î”align * 0.25`) with a 60% row/column visual overlap gate.
2. **App-Wide Registration:** Attached policy to `MediaServerApp` root builder in `app.dart` and `tvContentFocusScopeProvider` in `app_shell.dart`. Upgraded preset server chips in `connection_screen.dart` to `TvFocusable`. All spatial focus tests pass.

### 2026-10-01 â€” Fire TV Stick 4K Hardware Playback Hardening & Driver Lock Prevention

**Deliverable:** Resolved low-level MediaTek Display Processor (MDP) kernel fence deadlock and PowerVR GE9215 GPU desynchronization on Amazon Fire TV Stick 4K (`AFTMM`), enabling zero-stutter hardware-accelerated playback across all standard and non-16-byte-aligned video files (e.g. *Scary Movie* at 1916Ã—800) alongside automatic dynamic software decoding (CPU fallback).

**Key Architectural Changes:**
1. **`mediacodec-copy` Decoupled Pipeline:** Configured `VideoControllerConfiguration(hwdec: 'mediacodec-copy')` on Android in `MediaKitPlayerAdapter`. By copying decoded frames rather than sharing raw zero-copy `SurfaceTexture` hardware buffers with EGL, PowerVR texture inconsistency (`E IMGSRV : IsTextureConsistent: IMGEGLImage is not consistent`) and MediaTek MDP fence lockups (`E MDP : wait input fence[353] timeout`) are eliminated completely.
2. **Dynamic Software Fallback (`fallbackToSoftwareDecoder`):** If hardware decoding encounters any driver errors or if the first video frame is not rendered within 4 seconds (`_firstFrameRendered` tracking via `videoController.waitUntilFirstFrameRendered`), the adapter dynamically sets `hwdec: 'no'` (libavcodec CPU decoding) and flushes decoder buffers via a position seek without interrupting audio or requiring an app restart.
3. **Broadened Driver Error Keyword Detection:** Catch and recover from `video`, `codec`, `mediacodec`, `vd`, `decoder`, `hwdec`, and `surface` errors from the mpv stream error dispatcher.
4. **Physical Verification:** Verified full-screen hardware-accelerated video playback on physical Amazon Fire TV Stick 4K (`192.168.1.70:5555`) with *Batman: Knightfall* (1920Ã—1080) and *Scary Movie* (1916Ã—800) with zero dropped frames. Built and deployed APK `1.2.12` (build 132). Unit tests: 205 passed, 0 analyzer issues.

### 2026-10-01 â€” PlayerScreen Architecture Segregation & Modularization (2,283 â†’ 1,232 lines)

**Deliverable:** Modularized the monolithic `player_screen.dart` (which exceeded 2,280 lines) into dedicated, highly focused domain, infrastructure, and presentation components. Extracted 5 decoupled modules, reducing `player_screen.dart` by over 1,050 lines (~46% line reduction) while preserving 100% backward compatibility, mobile portrait split-view, and 10-foot Fire TV / Android TV borderless fullscreen cinema invariants.

**Segregated Architecture:**
1. **`tv_player_focus.dart` (`domain/`):** Dedicated domain enum `TvPlayerFocusZone` (`none`, `timeline`, `controls`), exported cleanly from `player_screen.dart`.
2. **`player_cast_bar.dart` (`presentation/widgets/`):** Encapsulated `PlayerCastBar` widget for active Chromecast / DLNA casting sessions, showing device name, live progress bar, and status badges.
3. **`player_details_panel.dart` (`presentation/widgets/`):** Self-contained `PlayerBrandHeader` and `PlayerDetailsPanel` handling the portrait mobile split-view layout, synopsis, metadata pills, stream specifications, and server connection modal.
4. **`player_key_dispatcher.dart` (`presentation/widgets/`):** Extracted `PlayerKeyDispatcher` static helper encapsulating all universal media keys (`mediaPlayPause`, `mediaRewind`, `mediaFastForward`), 2-zone 10-foot TV D-pad remote navigation (Zone 1 Timeline, Zone 2 Controls), and desktop keyboard shortcuts (`Space`, `K`, `J`, `L`, `M`, `F`, etc.).
5. **`player_media_resolver.dart` (`infrastructure/`):** Isolated media resolver service handling filename recovery (`/media/`, `/hls/`, path segments), effective media URL mapping, API server origin resolution, seek-preview frame metadata probing (`/api/seek-preview-meta/`), WebVTT sidecar subtitle discovery (`/api/subtitles/`), and `/api/media-info` metadata probing.

**Verification & Quality:**
- All 86 player unit & widget tests passed (`flutter test test/features/player/`).
- All 118 shell, library, cast, home, intro, settings, devices, updater tests passed (`flutter test ...`).
- `flutter analyze`: 0 issues found across all Dart packages.

### 2026-10-01 â€” Fire TV Stick 4K & Android TV (Pass 2 Refinements: Focus Traversal, Debounced Exit & 10-Foot Leanback UI)

**Deliverable:** A polished second-pass leanback experience on the universal Android APK (`in.anisparvez.media_server_client`), hardening D-pad remote navigation, edge-to-rail focus transitions, exit confirmation debouncing, and TV Settings UI on physical Amazon Fire TV Stick 4K (`AFTMM`) connected to a 4K TV.

**Key Architecture & Invariants:**
1. **Debounced Double-Back & Root Exit Focus Trap:** Converted `TvExitDialog` to a stateful dialog with an internal `_isShowing` static guard, `barrierDismissible: false`, and a 350ms dismissal gate (`_canDismissOnBack`). In `AppShell._handleBack()`, implemented a 350ms timestamp debounce (`_lastBackTime`), resolving twin-event dispatch from physical TV remotes (key down + activity pop route). Default focus is locked to "Cancel" in obsidian glass with red glow; D-pad Right navigates to "Exit". Back press while dialog is open safely cancels without quitting.
2. **Directional Traversal Bridge (`TvDirectionalFocusAction`):** Content area in `AppShell` is wrapped in a custom `DirectionalFocusAction`. When pressing D-pad Left at the leftmost column of any content screen (e.g., column 0 of "Continue Watching", "All Movies" grid, or Settings), the action intercepts the boundary traversal, collapses any in-flight content focus, shifts focus directly to the active rail item (`tvRailFocusNodesProvider[currentIndex]`), and expands `TvSideNavigationRail` smoothly.
3. **Rail-to-Content D-pad Right Restoration:** Navigating D-pad Right from an expanded rail item collapses the rail back to 68dp and restores focus cleanly to the first visible content card without losing scroll position. Removed `escape` and `goBack` overrides from rail items so physical Back keys bubble unconditionally to `AppShell`.
4. **TV Settings 10-Foot Architecture:** Stripped redundant top logo/subtitle on TV (`!isTv`), displaying a single clean "Settings" heading. Transformed Server Connection, Device ID, and Update Channel into full-width focusable cards with glowing borders. Wrapped `Switch.adaptive` in `ExcludeFocus` to prevent trapped focus on non-interactive toggle controls.
5. **TV Remote Player Polish:** Bound 2-zone remote transport model; D-pad Up/Down volume manipulation was eliminated to avoid conflicting with TV hardware CEC volume and vertical navigation.
6. **Automated Verification:** 99/99 shell and player tests passed, 47/47 library tests passed, 0 analyzer issues across `flutter_client`.

### 2026-09-30 â€” Fire TV Stick 4K & Universal Android APK (10-Foot Leanback UI)

**Deliverable:** A single universal APK (`in.anisparvez.media_server_client`) operating seamlessly across both Android mobile phones (touch UI + persistent bottom navigation + portrait player) and Amazon Fire TV Stick 4K / Android TV (10-foot D-pad remote UI + collapsible obsidian side rail + borderless fullscreen cinema player). Zero separate APKs, zero Android product flavors.

**Key Architecture & Invariants:**
1. **Device Capability Model:** Runtime detection via native platform channel (`in.anisparvez.media_server_client/device_mode`) in `MainActivity.kt` inspecting `android.software.leanback`, Amazon Fire TV model signatures (`Build.MODEL.startsWith("AFT")`), UI mode type (`Configuration.UI_MODE_TYPE_TELEVISION`), and absence of touch screen. Exposes `deviceCapabilitiesProvider`, `isTvModeProvider`, and `isFireTvProvider`. Includes a debug "Force TV UI Mode" switch in Settings for phone/tablet testing.
2. **TV Navigation Shell:** Collapsible obsidian left rail (`TvSideNavigationRail`, 68dp collapsed / 220dp expanded) with brand-red glowing focus pill and D-pad navigation. Replaces mobile bottom navigation completely on TV (`isTv == true`).
3. **10-Foot Cinema Details:** Two-column 16:9 layout on TV with poster/specs pills on left and title/synopsis/cast on right. Primary action ("â–¶ Resume" or "â–¶ Play Movie") is autofocus-highlighted in brand red (`autofocus: true`), enabling instant one-click playback upon opening any movie details.
4. **TV Fullscreen Player & Remote Transport:** Video player automatically enforces 100% borderless fullscreen on TV, eliminating portrait split view. Redundant Cast and Fullscreen buttons are completely hidden on TV. Back key state machine dismisses controls overlay first if visible; otherwise flushes progress and returns to Movie Details. D-pad Center, Up/Down (volume), Left/Right (seek Â±10s), Play/Pause, Rewind/Fast Forward keys mapped for remote responsiveness.
5. **Physical Device Verification:** Built release APK (97.3 MB) and installed on physical Amazon Fire TV Stick 4K (`AFTMM` on `192.168.1.70:5555`) connected to a 4K Samsung TV. Tested D-pad navigation, card focus, details autofocus, and fullscreen playback of *Batman: Knightfall*. Installed identical APK on physical Vivo phone (`192.168.1.13:38595`), confirming 100% preservation of mobile touch UI and bottom bar.
6. **Automated Verification:** 233/233 tests passed, 0 analyzer issues across entire repository.

### 2026-09-30 â€” Opening sequence (brand sting): delivered, wired, and prompt-free autoplay

**Deliverable:** a 3.00-second branded opening â€” build-up â†’ logo impact â†’ two-note motif â†’ wordmark â†’
curtain â€” for the server, with an original synthesized score (no samples, nothing licensed). The outro
is an **overlay over the running app**: when the curtain parts what is revealed is the app's own page,
already loaded and already interactive â€” its header, its posters and its live telemetry, not a copy of
them.

**Prompt-Free Autoplay & In-App Integration:** Delivered and wired into the app. The click-to-start `#gate` prompt card ("Play with sound") was eliminated so the animation runs fully and automatically upon entry without requiring user clicks (`mode = 'auto'`). `#gate` is hidden by default and preserved solely for explicit manual testing (`?intro=gate`). Web Audio API playback starts immediately with transparent one-time interaction listeners (`pointerdown`, `keydown`, `touchstart`) to resume suspended audio contexts without delaying visual playback. The overlay is gated once per browser session via `sessionStorage` in `templates/library.html`, and `?intro=off` cleanly omits all overlay DOM nodes in Jinja. Artifacts reside in `docs/opening-sequence/`. Full detail in [`docs/OPENING_SEQUENCE.md`](OPENING_SEQUENCE.md).

**Android Mobile Client Opening Sequence (Flutter):** Delivered to the Android Flutter client (`flutter_client/`). Bundled the synthesized 1080Ã—1920 portrait MP4 ident (`assets/videos/intro-demo-portrait.mp4`), implemented Riverpod `IntroController` (`IntroState` session gating once per app launch), edge-to-edge `BrandIntroOverlay` with `media_kit` hardware video & audio decode, tap-anywhere / skip pill dismissal with 300ms fadeout, and unconstrained underlying `AppShell` mount. Added "Replay Brand Intro" control in Settings (`SettingsContent`). Passed full test suite (210/210 passed, 0 analyzer issues), compiled `v1.2.2+122`, and installed & launched on connected Vivo I2217 (Android 16).

**Verification:** `verify_overlay.py` â€” 12 behavioural checks against the running server, all pass: the
app's DOM is present under the layer (12 cards, 11 posters), the AudioContext reaches `running` on a real
click, the veils cover the app at 1.35 s, the layer removes itself by 3.2 s, **a real click afterwards
reaches the app's own search field**, capture mode stops the app's clock, and the 0.25 s tail hold is
byte-identical while the sequence itself is not. Both rendered videos `ffprobe` at 90 frames and
`duration 3.000000` with a real AAC track (RMS âˆ’18.88 dB, peak âˆ’3.08 dB).

**Three defects found and fixed while rebuilding:** the capture mode was filming the click-to-start gate
instead of the sequence (90 identical frames); the layer's `html,body` CSS was overriding the app's body
background and stopping its scrolling; and `Emulation.*` needs a page session before it can set a
viewport. The capture/render lessons that generalise are recorded in Â§8 of the doc.

### 2026-09-28 â€” Casting to DLNA TVs and Chromecast (web player + Android app)

**Feature:** a Cast button in the web player and in the app's player that hands the current movie to
a device on the LAN: DLNA/UPnP renderers and Chromecast (the family's Samsung DU7000 answers both).
Owner chose both protocols and both surfaces.

**Design:** the **server** drives casting. A phone cannot send SSDP and a web page cannot open mDNS
sockets; the Google CAF sender additionally requires HTTPS (the LAN origin is plain HTTP). So
discovery and control live in `app/services/cast_service.py` behind `app/routes/cast.py`:
`GET /api/cast/devices` (SSDP + mDNS, TTL-cached, `?refresh=1` forces a scan), `POST /api/cast/play`,
`POST /api/cast/control` (play/pause/stop/seek/volume), `GET /api/cast/status`. Both clients are thin
remotes, so one implementation serves them, and the media URL is built for the device's own network
position (`<LAN IP>:<port>/media/<file>`), never for the caller's origin.

**Notes:**
- A Chromecast cannot play MKV: casting one requires an existing HLS cache, and the API says so
  instead of letting the TV fail quietly.
- DLNA volume goes to the **RenderingControl** endpoint; devices without it report that.
- The load runs off-thread (a TV can take seconds to answer) and failures surface as `last_error` in
  `/api/cast/status`, so a remote never sits on "starting" forever.
- The app player only receives `mediaFilename` from the details screen; the cast button now falls back
  to `_resolveFilename()` (which reads `/media/<name>` and `/hls/<name>/playlist.m3u8`), so a
  deep-linked player can cast too.
- The web player route is `/watch/<file>`; the page keeps its single `<script>` invariant (the cast JS
  is inside the existing block, the picker reuses the `.sub-modal` styles).
- The cast bar shows the device's live position while playback runs and only falls back to an error when
  nothing is playing, because this TV refuses every seek (UPnP 701) and the refusal would otherwise hide
  the position for the whole cast. Its label separator had been double-encoded as `Ã‚Â·` on the app side -
  fixed, and a widget test (`player_cast_bar_test.dart`, 3 cases) pins the label rule.

**Verification:** `tests/test_cast_api.py` (44) and `tests/test_cast_dlna_integration.py` (6, driving
the real SOAP flow against a stub UPnP renderer that mimics the TV's faults); server suite
**296 passed / 1 skipped**, Flutter **197 passed / 12 skipped**; `node --check` clean on the rendered
player script. Live discovery found the real TV: `UA43DU7000KLXL` at 192.168.1.8 with AVTransport +
RenderingControl, announced as a Cast device too.

**Hardware acceptance (real Samsung DU7000):** discover â†’ cast â†’ the TV reports `playing` with its own
position advancing â†’ pause â†’ play â†’ volume â†’ stop, all with `last_error` empty. Two hardware-only
defects were found and fixed in the process:

- **SSDP left the wrong interface.** This host is dual-homed (Ethernet 192.168.1.16, Wi-Fi 192.168.1.12
  plus link-local virtuals) and an unbound multicast socket took the OS default route â€” the M-SEARCH
  went out over Wi-Fi and discovery found nothing, even though the TV answered a ping and its DLNA
  description on the Ethernet address. `discover_dlna()` now sends from every usable IPv4 interface
  (`_multicast_interfaces()`, loopback/link-local excluded), which finds the TV immediately.
- **A Seek sent before Play aborted the entire cast.** The renderer answers UPnP **701 (Transition not
  available)** to a seek while its transport is stopped; the old `SetAVTransportURI â†’ Seek â†’ Play`
  order therefore 500'd and the load never started, so casting with a resume point silently did
  nothing. The order is now `SetAVTransportURI â†’ Play â†’ (wait for transport) â†’ Seek`.
- **This TV refuses Seek altogether** (701 on every form â€” `REL_TIME`, `ABS_TIME`, `REL_COUNT`; it does
  not accept `SeekMode` either, answering 402), so a cast on this model starts at the beginning and its
  own remote is needed to jump. Chromecast handles seek natively, so that path is unaffected. UPnP
  faults are now translated (`UPNP_FAULTS`) instead of surfacing as a bare "HTTP 500" â€” 701 reads
  "This TV does not allow seeking from another app - use its own remote to jump ahead." 

**Live means now:** the /api/cast/* endpoints run against the real TV from the owner's restarted
service (192.168.1.16:8000) â€” discovery locates `TV (UA43DU7000KLXL)`, /api/cast/play hands it the
media and the TV reports `buffering` â†’ `playing` with its own position advancing, /api/cast/stop ends
it. The app's picker lists the TV, clicking it plays, the cast bar appears (`TV Â· Startingâ€¦` â†’ `TV Â· 0:01`)
and its stop button ends the cast; the cast button itself shows `is-casting`. The web player does the
same on both surfaces, through the live API.

### 2026-09-28 â€” Player swipe controls (volume & brightness) + progress persistence (`a0877ce`)

**Gestures:** swiping up/down on the video surface drives the phone's own levels â€” **left half =
brightness, right half = system media volume** â€” with a HUD readout (`N% Brightness` / `N% Volume`).
A full-height swipe covers the whole range; the value at drag start is captured and the drag
fraction is applied as an offset, so the mapping stays absolute however many events arrive.

- Vertical drags are **opt-in** on `DoubleTapSeekDetector` (`onVerticalDragBegin/Delta/End`): a drag
  never satisfies the tap (toggle controls) or double-tap (seek Â±10 s) recognizers, and the detector
  reports the cumulative fraction `(dragStartY - currentY) / surfaceHeight` (positive = up), not one
  frame of movement.
- Two new MethodChannels in `MainActivity.kt`, no permissions needed: `â€¦/screen_brightness` â†’
  `WindowManager.LayoutParams.screenBrightness` (clamped 0.01-1.0; `-1` hands brightness back to the
  system when the player goes away) and `â€¦/media_volume` â†’ `AudioManager.STREAM_MUSIC` â€” the level
  the volume keys control and the level actually heard. The app's own player volume stays at full so
  the HUD matches what is audible. Both services swallow every failure (a desktop host or a widget
  test has no plugin): a gesture must never break playback.
- A volume drag re-reads the system volume at drag start, so it continues from where the phone's
  volume keys left it instead of from a stale mirror.
- The gesture HUD renders **outside `PlayerControlsOverlay`** â€” that overlay fades to opacity 0 when
  the controls auto-hide, which used to hide the readout of a swipe that had already changed the
  value. `PlayerHudToast` wraps itself in `IgnorePointer`, and the loading/buffering indicator now
  does too (it used to swallow swipes while the stream probed). The rotate button is gone.

**Progress persistence (leaving the player wrote 0):** the app read the resume point but never wrote
it, and the back path flushed *after* `stop()` had already reset the position. New
`PlaybackProgressReporter` (`lib/features/player/application/`) mirrors the web player's cadence â€”
autosave on a 10 s playback delta, on pause, on seek (2 s debounce so scrubbing writes once), on end,
and on leaving the player; positions under 1 s are never persisted, and `onEnded()` marks *watched*
(0) only when the position really is at the end (media_kit reports `completed` for torn-down streams
too). `dispose()` deliberately does not flush â€” a save started during teardown leaves Dio's
scheduling timer pending ("A Timer is still pendingâ€¦" in widget tests); the exit save belongs to
`_handleBack`, before the controller is stopped.

**Reactive `serverBaseUrlProvider`:** repositories call `updateBaseUrl()` only after reading the
saved server, and the first frame renders before that â€” sampling `dio.options.baseUrl` once pinned
artwork to the loopback default (the phone itself), so every poster fell back to a letter avatar
while API calls kept working. The provider now listens to the client's `baseUrlNotifier` and
invalidates itself on change.

**Continue Watching rail refresh:** the rail and grid resume from their own `MovieItem`, so after
playback the library list is reloaded (`loadLibrary(isRefresh: true)`) on return from the player â€”
otherwise the next tap replays the position the list was loaded with.

**Also:** `kotlin.incremental=false` in `flutter_client/android/gradle.properties` â€” Kotlin's
memory-mapped incremental caches fail on the USB volume (`Could not close incremental caches â€¦`),
and neither clearing the cache nor `flutter clean` helps.

**Verification:** new `test/features/player/player_gesture_controls_test.dart` (7 cases: left/right
half, cumulative fraction, negative on swipe down, a drag never fires tap/double-tap, tap and
double-tap still work with drags enabled, inert without a callback), plus
`playback_progress_reporter_test.dart`, `playback_progress_persistence_test.dart`,
`player_screen_test.dart`, `server_base_url_provider_test.dart`, `library_screen_test.dart` and
`movie_details_screen_test.dart`; `flutter analyze lib test` 0 issues. On the Vivo I2217 a
right-half swipe moves the system media volume (`dumpsys audio` â†’ `VOLUME GROUP AUDIO_STREAM_MUSIC`),
and leaving the player persists the position the web player then resumes from.

### 2026-09-28 â€” Watch progress is per device (resume no longer bleeds across devices)

**Symptom:** seeking in the laptop's web player moved the phone app's resume point â€” whichever
device played last set the position for every device.

**Cause:** reads were global. `/api/progress` POST already wrote the shared `progress` row *and*
`device_watch_history` (per-device rows were correct all along), but `GET /api/progress` and
`media_service.movie()` â€” hence `/api/movies`, the details page and the player page â€” read only the
shared row, so every client saw the last writer's position.

**Fix (server-side only; both clients already identify themselves):**
- `device_service.current_device_id()` â€” the request's device id, `None` outside a request.
- `movie(path, db, device_id=None)` / `get_movies(device_id=None)` read the calling device's
  `device_watch_history` row (relative path or basename), with **no cross-device fallback**: a device
  that never watched a title starts at 0. Callers without a request (scripts, tools) still read the
  shared `progress` row.
- Same scoping in `GET /api/progress`; call sites updated in `/api/movies`, `/api/movie/<filename>`,
  `pages.home`, `pages.details` and `pages.watch`. Media deletion also purges that title's
  `device_watch_history` rows.
- Clients need no change: the app sends `X-Device-Id` on every request (Dio interceptor), and the web
  receives a persistent `ms_device_id` cookie from `pages.py`.

**Verification:** 2 new tests in `tests/test_movies_api.py`, RED-checked (disabling both read paths
fails exactly those two: `2 failed, 6 passed`); full pytest **252 passed / 1 skipped**; live DB
untouched by the suite. Live on the restarted service, same title across four devices:
1602.000 / 4332.411 / 3543.375 / 0.000 with per-device "continue watching" rails (2 / 1 / 1 / 0).

### 2026-09-27 â€” Flutter device presence + authoritative playback mode

**Device presence (the phone now registers itself):**
- `DeviceIdentityService` produced a stable `dev_â€¦` id and `DeviceAuthInterceptor` sent it as
  `X-Device-Id`, but `ApiEndpoints.deviceHeartbeat` had **no caller** â€” so the client never appeared in
  the Connected Devices dashboard (playback alone registers nothing; only `/api/devices/heartbeat`
  creates a row).
- Added `features/devices/data/repositories/device_repository.dart` (`sendHeartbeat`, failures
  swallowed â€” presence is telemetry and must never disturb playback),
  `presentation/controllers/device_presence_controller.dart` (registration ping on start, then one
  every **45 s** â€” the web client's cadence â€” paused while backgrounded, immediate ping on resume, no
  overlapping requests, timer cancelled on dispose) and `presentation/widgets/device_presence_scope.dart`
  (mounted once in `main.dart`, forwards `didChangeAppLifecycleState`; widget tests that build
  `MediaServerApp` directly never open a heartbeat timer).
- The server upserts on `X-Device-Id` (`record_device_heartbeat`), so repeated pings refresh one row
  instead of creating duplicates.
- The client User-Agent now carries `Android <ver>; Mobile` on Android: `parse_user_agent` reports a
  phone only when it sees a `Mobile` token, so the client was being filed as "Android Tablet".

**Authoritative playback mode (the badge was guessing):**
- The badge was `subtitle?.toLowerCase().contains('direct')`, but `subtitle` is the details screen's
  display string (`'2026 â€¢ 1h 43m'`) â€” it can never contain "direct", so every stream showed
  "HLS STREAM". Label *and* stream URL now come from the server's `direct_play` flag in
  `/api/media-info` via `features/player/domain/playback_mode.dart`; an unresolved mode renders a
  neutral `STREAM` badge rather than a claim.
- Containers the server does not serve directly (MKV/HEVC) now play through the designed HLS path
  (`/hls/<file>/playlist.m3u8`); direct-playable MP4/M4V/WebM keeps RFC 7233 byte-range `/media/<file>`.
- **Cold-start origin fix (found only on the device):** the player built its API/HLS origin from the
  *media* URL, which is the route's `http://127.0.0.1:8000` default when the player is opened without
  an explicit `server` â€” so on a cold start the mode probe (and the subtitle/preview calls and the HLS
  URL) hit the phone itself: `DioException [connection error]: Connection refused` in `adb logcat`.
  `_resolveApiOrigin()` now prefers the saved/active server over a loopback media origin (mirroring
  `_resolveEffectiveMediaUrl`), every call goes through the shared `apiClientProvider` client, and the
  probe logs its outcome so a failure is visible in logcat instead of silent.
- Regression tests: `test/features/player/playback_mode_indicator_test.dart`,
  `test/features/devices/device_presence_controller_test.dart`, `test/device_user_agent_test.dart`.

**Verification:** Flutter **143 passed / 10 skipped**, analyzer **0 issues**; Python **250 passed /
1 skipped**; production DB byte-identical before/after the suite run; installed **developer
1.0.6-dev.106** on the Vivo I2217 and confirmed the phone registers in `devices` (one row, refreshed)
while playing.

### 2026-09-27 â€” Flutter release hardening, test isolation, and end-to-end device verification

**Release integrity (the APK is the source of truth):**
- `scripts/publish_update.py` now reads `packageId`/`versionCode`/`versionName`/`minSdk`/`targetSdk`
  back out of the built APK with `aapt2 dump badging` and **refuses to publish** if they disagree
  with the manifest it is about to write (`ApkIdentityError`, fail-closed). `--min-supported-code`
  publishes the enforced floor. Build-tools 36 prints `minSdkVersion:` (legacy `sdkVersion:`), both
  spellings are parsed â€” a real APK round-trip test caught that.
- New `scripts/release_android.py` makes build and publish one step: allocate versionCode â†’ build
  with `--build-name/--build-number` â†’ re-read the APK identity â†’ publish. `pubspec.yaml` is pinned
  to the `1.0.3+103` floor so a bare `flutter build apk` cannot outrun the registry.
- Published through that path: **developer `1.0.4-dev.104`** and **developer `1.0.5-dev.105`**
  (`updates/version_registry.json` â†’ `lastVersionCode: 105`).

**Signing:**
- The hardcoded keystore password was removed from `build.gradle.kts`. Credentials now come from
  git-ignored `flutter_client/android/key.properties` â†’ env vars â†’ **fail closed** (no silent
  debug-signed release). The literal remains in git history; the `.jks` was never committed (see
  the Signing section of `docs/FLUTTER_CLIENT_STATUS.md`).

**Test isolation (no test may touch the live service or library):**
- Flutter live-server tests are gated behind `MEDIA_SERVER_LIVE_TESTS=1` + `MEDIA_SERVER_TEST_ORIGIN`
  (`test/support/live_server_gate.dart`): `live_server_connection_test.dart`,
  `streaming_http_contract_test.dart`, `runtime_player_3a_test.dart`, `runtime_player_3b_test.dart`.
  The heartbeat test writes to the production device registry, which is why it must stay opt-in.
- `tests/test_selenium_multi_seek_coyote.py` no longer drives the live port-8000 service: it starts
  its own in-process server on port 0 and skips honestly when no Coyote segments exist in the
  isolated cache.
- Proof, not assertion: the full suite ran with the production DB snapshotted before/after â€”
  `movies` / `devices` / `device_watch_history` / `progress` / `settings` were **byte-identical**.
- Results: Python **250 passed, 1 skipped** (72.7 s); Flutter **128 passed, 10 skipped**, analyzer
  clean.

**Update-floor enforcement:**
- `minSupportedVersionCode` is now enforced client-side (install below the floor â‡’ mandatory update,
  the prompt cannot be dismissed) and `minAndroidSdk` is taken from the APK (24), not the stale 26.

**Fixture cleanup (via the application's own purge route):**
- `POST /api/media/delete/...` removed the two leaked test fixtures â€” a 23-byte
  `Mayday (2026).mkv` stub (under the media root as it was configured then, recorded as `C:\Flicks` in the original notes) and the file-less `Moana.2016.mp4` DB row. Library went
  **14 â†’ 12 rows**; no collateral (the real `Mayday 2026 â€¦ BONE.mkv` kept its 1656-segment cache,
  every other cached title intact). The transcoder had been re-probing that stub every ~30 s
  (5542 log lines); **zero retries after the purge**.

**Service + device verification:**
- `MediaServer` restarted (new PID) so the live process serves `/api/app/*`: `/api/app/update?channel=developer`
  returns the 104â†’105 manifest (sha256 matches the APK byte-for-byte), `?channel=production` 404s
  (channel isolation), `/api/app/download` returns 206 + `application/vnd.android.package-archive`.
- On the physical device (vivo I2217, Android 16): 104 installed over 103 â†’ 4.6 shell verified live
  (`Home â€” Tab 1 of 3` / `Library â€” Tab 2 of 3` / `Settings â€” Tab 3 of 3`, Continue Watching Ã—6,
  Recently Added); the app's **own** update path found 105, downloaded, verified the hash and
  installed it â†’ the app reports `Version 1.0.5-dev.105 / Build 105` and then
  `Your application is up to date`; the device id (`dev_e15e113a80629ba6`) survived the update.
- Playback on the device: direct-play MP4 streamed over `/media/â€¦` byte ranges (position advanced
  5:31 â†’ 5:54 in 20 s), and the HEVC MKV played via **HLS from its existing cache** (playlist
  `atime` = 14:37:42, cache untouched, no re-render).

**Newly observed (not fixed â€” outside this pass's scope):**
- The Flutter client defines `ApiEndpoints.deviceHeartbeat` but **never calls it**, and only
  `POST /api/devices/heartbeat` creates a device row â€” so the phone never appears in the Connected
  Devices dashboard.
- `player_screen.dart:1125` derives its DIRECT PLAY / HLS STREAM label from a *subtitle string*
  heuristic (`contains('direct') ?? true`) instead of the server's `direct_play` flag: the direct-played
  MP4 was labelled `HLS STREAM`.

### 2026-09-27 â€” Phase 4.6 Complete: Persistent Mobile Navigation Shell (Home, Library, Settings)

- **Persistent Bottom Navigation Shell (`AppShell`):**
  - Integrated GoRouter `StatefulShellRoute.indexedStack` managing three primary branches:
    1. **Home (`/home`):** Landing dashboard with Continue Watching rail, quick catalog summary card with 1-tap navigation to Library, responsive Recently Added grid, and empty/loading/error states with retry and scan actions.
    2. **Library (`/library`):** Preserved complete Phase 4 media catalog (responsive movie card grid, 300ms debounced search, A-Z / Year / Rating sort, multi-genre filter, pull-to-refresh, manual server scan).
    3. **Settings (`/settings`):** Embedded full-tab settings reusing `SettingsContent` with active server configuration, CSPRNG device identity, Production/Developer update channels with downgrade protection, and live update checking/installing.
  - Symmetrical 64dp Material 3 `NavigationBar` styled to the obsidian theme (`AppColors.surface`, frosted glass aesthetic, brand red highlight indicators).
  - Android system navigation back-stack handling (`PopScope` returns to Home from Library/Settings before exiting).
  - Preserved Riverpod caching (`libraryControllerProvider` and `updateControllerProvider` keep in-memory cache without duplicate network hits on tab transitions).
- **Player & Details Route Isolation:**
  - `PlayerScreen` (`/player`) and `PlayerPocScreen` (`/player-poc`) remain top-level fullscreen destinations strictly outside the navigation shell (zero bottom bar, zero regressions on Phase 3 invariants).
  - Direct intent cold-boot routing (`adb shell am start -n in.anisparvez.media_server_client/.MainActivity --es route "/player"`) strictly preserved.
  - `MovieDetailsScreen` (`/movie-details`) pushed over shell; back navigation returns cleanly to the active shell tab.
- **Connection Screen Flow Hardening:**
  - `ConnectionScreen` remains the setup gate (`/`) when initial configuration is required.
  - Added primary `Enter Media Server (Home)` action transitioning cleanly into `AppRoutes.home` (`context.go`).
  - Added pop-safe back navigation header and auto-pop when pushed from Settings ("Change Server"), eliminating navigation loops.
- **Testing & Verification:**
  - Added `app_shell_test.dart`, `home_screen_test.dart`, and `settings_screen_test.dart`.
  - Flutter tests: **134 / 134 passed** (0 failures).
  - Flutter analyze: **0 issues found** across `lib/` and `test/`.
  - Python backend tests: **239 / 239 passed**.

### 2026-09-26 â€” Phase 4 Complete: Library Browsing, Movie Details, & Multi-Channel Update Architecture

- **Phase 4 Library & Movie Details (Milestones 4.1â€“4.4):**
  - Added `GET /api/movies` and `GET /api/movie/<filename>` Flask API endpoints for Flutter client consumption.
  - Built complete Flutter library feature: `LibraryScreen` with responsive poster grid, `MovieDetailsScreen` with TMDb metadata/cast/specs, `ContinueWatchingRail`, search/sort/filter bottom sheet.
  - All search/sort/filter is client-side (300ms debounced search, Aâ†’Z/Year/Rating sort, genre multi-select).
  - Direct playback handshake: Movie Details â†’ Player â†’ Back navigation chain verified on physical device.
- **Phase 4.5 Multi-Channel Distribution & In-App Update Architecture:**
  - Implemented production/developer update channels with single Android package ID (`in.anisparvez.media_server_client`).
  - Global monotonic versionCode shared across channels (registry: `updates/version_registry.json`).
  - Fail-closed manifest validation (7 independent gates: channel, packageId, versionCode, SDK, URL, SHA-256, fileSize).
  - Native APK installation via MethodChannel + FileProvider + `REQUEST_INSTALL_PACKAGES`.
  - `scripts/publish_update.py` for atomic channel publication with SHA-256 checksums.
  - Channel switching with downgrade protection persisted via SharedPreferences.
  - Release signing: external keystore (`~/.android/media_server_release.keystore`), v1+v2, env-var override.
- **Test Results:**
  - Flutter tests: **121/121 passed**.
  - Flutter analyze: **0 issues found**.
  - Python backend tests: **239/239 passed**.
  - Player feature directory: **zero changes** (invariant preserved).
- **Physical Device Verification:**
  - Full flow verified on Vivo I2217 (Android 16): Library â†’ Details â†’ Player â†’ Back â†’ Settings â†’ Channel Selection.
  - APK built, signed, installed, and update subsystem tested.

### 2026-09-25 â€” Player Controls Transparency, Equidistant Timeline Layout, & Direct Intent Routing

- **Controls Transparency & Timeline Layout:**
  - Removed opaque solid slate container gradient (`Color(0xEE0D111A)`); replaced with subtle translucent gradient (`Colors.black.withValues(alpha: 0.50)` fading to `Colors.transparent`) so video frames and subtitles behind controls remain fully visible.
  - Symmetrical equidistant vertical spacing: balanced ~6dp clearance above and below the seekbar track.
  - Dual-time anchors: Elapsed time on the left (`0:00`), total runtime / remaining time on the right (`1:18:37`, tap-to-toggle `-remaining`) via `MainAxisAlignment.spaceBetween`.
  - Reordered controls row: Replay `â†º` button first, followed by Play/Pause `â¸`/`â–¶`, Mute `ðŸ”Š`, Speed `1Ã—`, Audio, and Subtitles.
  - Pure white circular scrubber thumb with elevation shadow matching web player aesthetic.
- **Direct-to-Player Intent Routing & Live Testing Optimization:**
  - Added `getInitialRoute()` and `getDartEntrypointArgs()` overrides in `MainActivity.kt` and `--route`, `--server`, and `--media-url` parsers in `lib/main.dart`.
  - Added dynamic fallback resolution in `PlayerScreen`: when cold-booting directly via intent or CLI without explicit media extra, automatically resolves localhost URLs to the saved server base URL from `SettingsService` or connection state (`http://192.168.1.16:8000`), preventing connection refused errors on physical Android devices.
  - Enables instant 1-second cold boot directly into live playback (`adb shell am start -n in.anisparvez.media_server_client/.MainActivity --es route "/player"`), eliminating slow multi-turn manual navigation.
  - Added desktop mirror helper `run_scrcpy.bat` for seamless physical phone mirror sessions.
- **Verification:**
  - Automated tests: **58 / 58 tests passed** across `flutter test`.
  - Static analysis: **0 issues found** via `flutter analyze lib test`.
  - Live hardware verification: validated on physical Vivo I2217 (Android 16) with instant intent routing and live playback.

### 2026-09-24 â€” Phase 3C: Audio & Subtitle Track Selectors, Playback Speed, & Controls Polish

- **Android-First Modal Sheets:**
  - Added `PlaybackSpeedSheet` for variable rate playback (0.5Ã—â€“2.0Ã—) with \(\ge 52\)dp touch targets.
  - Added `AudioTrackSheet` for live multi-audio track switching with channels, codec, and language tags.
  - Added `SubtitleTrackSheet` supporting subtitle disable, demuxed embedded streams, and sidecar WebVTT files via `GET /api/subtitles/<path:filename>` (`EXT` badge indicator).
- **Controls & HUD Polish:**
  - Integrated `PlayerHudToast` transient HUD pill for instant state feedback (speed, volume, mute, seek, subtitles).
  - Replay `â†º` button for instant restart to `0:00`.
  - Responsive mobile clamping: volume slider automatically hidden on compact widths (< 620dp) where hardware buttons govern volume.
  - System back navigation handled via `PopScope`, exiting native fullscreen, aborting cancel tokens, stopping playback, and preventing timer leaks.
- **Verification:**
  - Automated tests: **58 / 58 tests passed** across `flutter test`.
  - Static analysis: **0 issues found** via `flutter analyze lib test`.

### 2026-09-24 â€” Waitress process-inspection optimization (~240x speedup) & Android native media_kit setup

- **Root Cause of Unbrowsable / Timeout Behavior:**
  On Windows, `find_ffmpeg_info_for_path()` called `psutil.process_iter(['pid', 'name', 'cmdline'])` eagerly querying `cmdline` across every running system process (~2.1s per invocation). In `get_active_transcodes()`, this ran sequentially for every video file needing transcoding (~10 files), locking Waitress worker threads for 21â€“25 seconds per full HTML render (`/`, `/movie/<filename>`, `/watch/<filename>`).
  With 8 Waitress worker threads, concurrent browser requests caused task queue depth warnings (`Task queue depth is 33`) and triggered `"The operation has timed out"` on any client/health probe with standard 4â€“6s timeouts.
- **Resolution:**
  1. Implemented `get_active_ffmpeg_processes()` in `app/services/transcode_service.py` filtering by process name (`'ffmpeg' in name`) *before* accessing command-line memory (`proc.cmdline()`).
  2. Batched inspection in `get_active_transcodes()` to query active FFmpeg processes once per cycle rather than once per video file, immediately skipping remaining files if no FFmpeg process is running.
  3. Increased `WAITRESS_THREADS=16` in `.env` for expanded concurrent range streaming headroom.
  4. Benchmark: `get_active_transcodes()` reduced from 21.0s to **0.088s** (~240Ã— speedup).
  5. Test suite verification: **226 / 226 tests passed** (0 failures).
- **Android Physical Device Runtime Setup:**
  Integrated `media_kit_libs_android_video: ^1.3.8` to provide native `libmpv.so` (arm64-v8a) on Android 16 / SDK 36 for the Vivo I2217 physical test device. Verified clean `MediaKit.ensureInitialized()` runtime lifecycle.


### 2026-09-22 â€” root cause found: segment-index collision between chunks (content loss)

**Correction to the first version of this entry.** It claimed the AMF encoders "mislabel" the first
segment of every chunk and that a measurement-based label rewrite fixed it. That was wrong, and
the "99.88 %" repair of the Spider-Man playlist was actively harmful: ffmpeg's `#EXTINF` labels are
**honest** (a segment labelled 2.4 s really holds 60 frames = 2.4 s at 25 fps). The label looked
short only because it was being compared against `ffprobe -show_entries format=duration`, which
includes the segment's **audio pre-roll** (measured 4.33 s container vs 2.4 s of video for the same
segment). Rewriting labels from that quantity inflated the playlist and hid the loss behind an
ENDLIST. The label-rewrite code (`measured_label_overrides`, `repair_playlist_labels`) has been
**removed**, and the playlist builder now deliberately keeps ffmpeg's labels.

- **The real defect: a 60 s chunk does not emit the 15 segments the plan assumes, and the dense
  index grid let it overwrite the next chunk.** The plan gives chunk N `start_seg =
  round(start/4)`, contiguous with chunk N+1. Measured with the real pipeline and the real AMF
  encoders, a 60 s chunk emits **15, 16 or 17** segments depending on source/GPU/driver (Vega 8
  and RX 560X differ; pinning `-g` to a 4 s GOP - 15 x 4.0 s on the Vega 8 - makes the RX 560X
  emit a **single 60 s segment**, so no encoder-side setting fixes it). When a chunk emitted an
  extra segment, its last segment was written at the **next chunk's first segment index**;
  whichever render finished last won, and ~1.25 s of the previous chunk's tail was destroyed at
  every overflowing boundary.
- **Live proof, exact match.** Of the ten caches, the nine whose chunks emitted exactly 15
  segments each have **0 packet gaps**; Spider-Man - the only cache with overflowing chunks
  (**16 segments x70, 17 x15 = 85**) - has exactly **85 gaps / 279.4 s / 6,900 frames missing**
  (independent packet-PTS inventory). The earlier "resume-from-wrong-labels" explanation was a
  symptom of the same dense grid, not the cause.
- **Fix: strided, collision-proof segment indices.** Each chunk owns
  `chunk_id x SEGMENTS_PER_CHUNK_STRIDE` (32), so an extra segment can never reach the next
  chunk whatever the encoder does. Everything that assumed dense indices was fixed:
  `plan_chunks`, `_chunk_output_ok` (fails a chunk that leaves its stride), `_update_master_playlist`
  (walked indices densely from 0 - it stopped at the first inter-chunk gap and silently dropped
  every later chunk; coverage read 50 % for a fully rendered 120 s source), `_hls_resume_point`'s
  playlist reconstruction, `chunk_content_holes`, and `chunk_content_deficits` (now measures a
  chunk's **own run** of segments, not a fixed 15, which made complete chunks look 1.25 s short).
- **Legacy caches are migrated, not thrown away.** `_prepare_cache_layout()` runs before the queue
  is planned: an intact dense cache (chunk playlists that do not overlap) is **renumbered onto the
  strided grid by renaming files and rewriting the playlists - no re-encode**, preserving hours of
  GPU work; a cache whose chunk playlists **overlap** has already lost the content at those
  boundaries and is cleared for a full re-render. Validated against the real caches via a
  same-volume copy/hardlink harness: 1656- and 1356-segment caches migrated with **0 missing
  playlist entries** and the live directories asserted unchanged; Spider-Man's overlapping layout
  was detected as unrepairable. `.seg_layout` (value `stride32`) marks a migrated cache.
- **No label rewriting anywhere.** `repair_understated_caches()` (maintenance worker) now only
  strips ENDLIST from a cache that is short of **frames**, so the pipeline re-renders it; a
  genuinely short cache must be re-rendered, never relabelled.
- **Kept from the first round** (all still correct): frame accounting as the sole content measure
  (`chunk_content_deficits`; `-1` = unknown, never empty), ENDLIST refused while any chunk is
  short, video-stream-end denominator for completeness, memoised segment probes with a 3 s
  freshness guard, serialised atomic playlist writes, the phantom-cache-key guard, and
  fail-closed orphan auditing.
- Tests: **218 passing**, including the strided plan, migration vs clear, per-chunk frame
  accounting, boundary-stride rejection, resume-from-label-sum, and "unknown frames are not a
  deficit".
- Tools added: `scripts/hls_frame_audit.py` (per-chunk frame accounting),
  `scripts/hls_pipeline_regression.py` (real pipeline over a synthetic source - expect "deficient
  chunks: 0", full frame total, 100 % coverage, ENDLIST),
  `scripts/hls_layout_migration_check.py` (migration validated against real caches, read-only),
  `scripts/hls_per_gpu_segments.py` (per-GPU segment counts / why the plan cannot be trusted), in
  addition to `hls_content_gap_inventory.py`, `hls_gop_matrix.py`, `final_verification_battery.py`,
  `snapshot_live_data.py`.


#### Live rollout findings (same day, after the first restart)

The fix behaved correctly on the real movie - a full heal on a copy of Spider-Man's cache
(detect -> clear -> re-render 137 chunks -> `rc=0`, **0 deficient chunks, 204,595 frames =
8183.8 s = exactly the source's count**, 2146 playlist entries / 0 missing, ENDLIST, live cache
byte-identical) - but going live surfaced two more defects, both now fixed and tested:

1. **Frame measurement ignored the cache's layout (introduced by this round).**
   `chunk_content_deficits()` walked *strided* windows on caches still on the *legacy dense* grid.
   Chunk N's overflow segment sits on chunk N+1's first index, so for most chunks the walk read a
   neighbour's 32 segments (over-counting) and for the last ones a near-empty tail - reporting
   **complete caches as missing 38.5 s / 24.2 s / 33.2 s / 34.2 s / 13.7 s** and stripping their
   ENDLIST (5 live caches: Coyote, I Want Your Sex, Lust Stories 3, Moana, The Invite). No content
   was lost - only the ENDLIST line was removed. Fixed by dispatching on
   `cache_uses_strided_layout()`: a dense cache is judged on its whole-cache frame total (one
   aggregate entry, `chunk_id` -1); per-chunk windows are used only where they are exact. Verified
   live: Coyote 38.5 s -> **0 s**, I Want Your Sex 13.7 s -> **0 s**. The 5 caches were restored
   with ENDLIST after re-measuring (`_restore_endlist.py`, backup + atomic write).
2. **The ENDLIST strip was never wired to a re-render.** `_is_hls_truly_complete()` is label-based
   and a frame-deficient cache's labels can still sum to 100 %, so the auto-transcoder called such
   a cache complete and skipped it - exactly why Spider-Man sat at 99.88 % after the label
   "repair" hid its 277.2 s gap. `repair_understated_caches()` now calls `ensure_hls_transcode()`
   for every cache with a real deficit (including one already stripped by an earlier pass), so the
   heal completes instead of stranding.

Lesson recorded in `AGENTS.md`: frame measurement must respect the layout, and stripping ENDLIST
is not a heal on its own.
### Incident investigated: mass transcode-cache deletion
- ~25.7 GB of `cache/hls` (9 directories, incl. the `Punjab.95.Satluj` cache) vanished around 15:45â€“15:46 while the service was running. **No media file was affected** (all 9 MKVs in `D:\Flicks` intact); the server rebuilt the caches automatically.
- Root-cause class identified in code: orphan detection was **fail-open**. `audit_orphaned_caches()` wrapped `video_paths()` in `try/except` and set `active_videos = []` on any exception, and skipped individual files whose cache key raised â€” so a transient error (e.g. `database is locked`; SQLite here has no WAL and no `busy_timeout` under 8 Waitress threads) marked *every* directory orphaned. Two automatic non-dry-run purges consume that result: `cleanup_cache_on_startup()` (every service start) and `cache-maintenance-worker` (every 2 hours). The log holds 92 historical `Purged orphaned cache directory` events including multi-GB ones (`3536856922`, `3041758276`, `2811899673` bytes), i.e. this failure mode is recurring, not new.
- Evidence limits: the app log had **no timestamps** (see below), so individual purge events could not be dated; no single purge of ~25 GB was logged, so the exact trigger of this instance remains unproven. The service was not restarted manually around the event.

### Safety fixes applied
- `audit_orphaned_caches()` now **fails closed**: enumeration exceptions, per-file cache-key failures, and "no videos found while cache directories exist" all set `degraded` + `degraded_reasons`, and the orphan lists are returned **empty** rather than complete.
- `purge_orphaned_caches()` **refuses to delete** when the audit is degraded (`refused: True`, `reason`), and skips directories holding `hls.progress`/`playlist.m3u8` written within `RECENT_CACHE_GRACE_SECONDS` (600 s) â€” previously a purge could delete a directory an FFmpeg worker was still writing, producing `failed to rename ... Operation not permitted` storms.
- `cleanup_cache_on_startup()` no longer purges orphans; it only clears `.part` files and enforces the transcode-cache cap. Opt in with `MEDIA_SERVER_PURGE_ON_STARTUP=1`.
- `run_production.py` configures logging with `force=True` and `%(asctime)s` â€” `create_app()`'s earlier `basicConfig` had won, so service logs carried no timestamps and incident timelines were unreconstructable.

### Resolved: the disappearances were caused by the test suite, not by the app or the OS
- **Root cause proven.** `cache/hls` was being deleted by `pytest` runs on this host. Cache isolation was done by rebinding Python attributes at import, and two other modules silently undo that:
  - `tests/test_app.py::MediaServerTests.tearDownClass` restores the environment and then calls `importlib.reload(app.config)`, so `app.config.CACHE_DIR` becomes the live `E:\MediaServer\cache` again;
  - `tests/test_selenium_multi_seek_coyote.py` then executes `app_module.CACHE_DIR = app_module.config.CACHE_DIR`, rebinding the app back to the live cache and defeating `tests/test_storage_retention.py`'s import-time patch.
  From that point the non-dry-run purge tests in `test_storage_retention.py` walked the **live** cache, treated every directory as orphaned (the "active" set is derived from a temporary `MEDIA_ROOT`), and deleted real transcodes.
- **Reproduced deterministically**, not inferred: a 1-second cache watchdog caught the suite deleting four real directories at 18:43:48 (`372fdd0e`, `512dd05c`, `71f81790`, `9bf62fc5` gone; `f3ec5869` shrunk 1826 â†’ 262 MB) while test-created directories (`ActiveDualGpuPurâ€¦`, `orphan_hls_fakehashâ€¦`, `orphan_enum_error`) appeared **inside the live cache**. The service log has no purge line in that window, so the deletions were not the service's.
- This also accounts for the **17:27:52** loss of the 3.3 GB `c4d01521â€¦` (Moana) directory: it coincided with a full-suite run, and no application purge was logged at that time.
- The **15:45** loss of ~25.7 GB is the *service-side* mechanism: `audit_orphaned_caches()` was fail-open, so a transient enumeration failure marked every directory orphaned and the automatic non-dry-run purges removed them (92 `Purged orphaned cache directory` events are in the log, including multi-GB ones). The suite shares the production database after `test_app`'s teardown reloads `app.config`, so DB contention from a concurrent test run is a plausible trigger â€” that part remains inference, but the fail-open path itself is proven and fixed.
- Corrections to earlier notes in this section: the deletions were **not** attributable to Storage Sense, `SilentCleanup`, Defender or the recycle bin (no events, no records, and the USN journals on `C:` cover only ~15 minutes so they cannot reach the incident). `RefreshCache` is a `\Flighting\OneSettings\` telemetry task, unrelated to disk cleanup. Kernel object-access auditing and 1-second cache watching were installed during the investigation and are what produced the proof.
- The `MEDIA_SERVER_PURGE_ON_STARTUP` recommendation is unaffected: relocating `cache/` to `D:` remains a reasonable hardening step, but it is no longer needed to explain or stop these losses.

### Test-suite isolation fix (2026-09-21)
- New `tests/conftest.py` gives the suite two independent protections:
  1. `pytest_runtest_setup` re-points `config.CACHE_DIR`, `POSTER_CACHE`, `BACKDROP_CACHE`, `SUBTITLE_CACHE`, `SUBTITLE_EMBEDDED_CACHE` and `SUBTITLE_ONLINE_CACHE` at a throwaway tree **before every test**, so no import-order accident or module reload can leave the live cache active, and it fails the test if the live cache is ever resolved;
  2. the removal primitives (`shutil.rmtree`, `os.remove`/`os.unlink`, `Path.unlink`, `Path.rmdir`) refuse any deletion inside the checkout's `cache/` tree with a loud `TEST ISOLATION VIOLATION` error.
- The rest of the environment (media root, database, archive) is intentionally left at the host's real configuration: the page-rendering tests assert against the template/CSS constants that `app/__init__.py` reads from `BASE_DIR`, and the library tests need the real media root.
- Verified: full suite **184 passed** with `cache/hls` byte-identical before and after (5 directories / 11 GB), zero watchdog events and zero violations; the guard's teeth were confirmed by a temporary probe that attempted to delete a planted file and directory inside the live cache and was refused both times.

 ### Second leak fixed: the suite also wrote into the live library and database
 - The upload fixtures in `tests/test_app.py` (`Upload_Test_Movie.2025.mp4` 22 bytes, `Mayday (2026).mkv` 23 bytes) were written into the real media library (recorded as `C:\Flicks` in the original notes; the media root is now `D:\Flicks`), because `app/config.py::_resolve_upload_dirs()` returns `MEDIA_ROOT` while pytest is running and no upload target is configured. Fixture rows also went straight into the production database â€” `Mock.mkv` (tmdb 999999) is inserted by `tests/test_app.py`, plus `RichMovie.2026.mp4` and `Moana.2016.mp4`.
 - `tests/conftest.py` now redirects the database, upload target/staging, archive and deleted directories onto the throwaway tree **through the environment before the app is imported**, so an `importlib.reload(app.config)` recomputes throwaway paths instead of live ones; `pytest_runtest_setup` re-asserts every cache, database and upload path before each test and fails the test if the live cache or the live database is ever resolved.
 - Verified after the change: library **35 files**, production database **18 rows** and live cache **11 dirs / 17,957 segments** all hash-identical before and after a full **186-test** run. The artefacts were then removed through the application's own `purge_media()` (files, stub HLS/transcode caches, subtitle cache, metadata and database rows), leaving **13** real movie rows.

 ### Playback duration honesty: report the video stream's end for HLS
 - `/api/media-info` used the container duration, so a mux whose audio/subtitles outlive the picture advertised a seek-bar tail that can never play â€” the same "83 % complete" wall as the transcode denominator bug, but on the player side. It now returns `_source_progress_duration(path)` (video stream's end) for HLS playback and keeps the container duration for direct play, where the browser's own timeline comes from the file.
 - Motivating case: `Punjab.95.Satluj.2026.1080p.WEBRip.DD+5.1.Atmos.x264-KIN.mkv` â€” the **video track ends at 8254.6 s** while audio (9839.04 s), both subtitle streams (9839.07 s) and the container (9839.07 s) run to 2:43:59, and TMDb gives the runtime as 164 min. The container matches the intended length, so the **video track itself is truncated**; the HLS cache is complete and faithful (2064 segments covering all 8254.6 s of picture), and playback correctly stops where the picture ends.


### Security finding (fixed): unauthenticated arbitrary file deletion via /api/media/delete
- `purge_media()` caught `safe_path()`'s `abort(404)` and fell back to `config.MEDIA_ROOT / filename`, then unlinked that path with no containment check. Because the Waitress service runs as **LocalSystem**, a traversal name let `POST /api/media/delete/<name>` delete **any file on the host**.
- Verified live before the fix: `..%5C..%5C..%5CMediaServer%5C<file>` returned `{"file_deleted": true}` for a file outside the library, the absolute-path variant deleted the same way, and the `..%5C..%5C..%5CWindows%5CSystem32%5Cdrivers%5Cetc%5Chosts` variant **removed the Windows hosts file** (restored from `hosts.rollback`; the exact pre-deletion content is not recoverable). There is still no authentication in front of this route.
- Fix: the fallback is accepted only when `_is_within_media_roots(candidate)` is true, otherwise the call returns `{'success': False, 'error': 'Unsafe or unknown media path'}`; the unlink itself is additionally gated on containment. Regression tests: `tests/test_media_delete_safety.py` (fail without the fix).

### Transcode completeness fix (container vs video duration)
- `source_video_duration()` measures the **video stream's end** (`ffprobe -read_intervals <midpoint>%+99999`, ~0.3 s, memoised per path/size/mtime) instead of trusting `format.duration`.
- `DualGPUTranscodeJob` plans chunks and validates coverage against that value. `cleanup_cache_on_startup`/`transcode_status` report it too.
- `_finalize()` writes `#EXT-X-ENDLIST` **only when coverage validates** (â‰¥ `MIN_COVERAGE_RATIO`, 0.98 of video duration); a failed validation leaves an EVENT playlist plus `progress=error`, bounded by `MAX_VALIDATION_ATTEMPTS` (3) so the auto-transcoder cannot re-encode the same tail forever.
- Per-chunk underproduction detection: a chunk that exits 0 while rendering < `MIN_CHUNK_YIELD_RATIO` (0.5) of its expected duration retires that GPU for the job and the chunk is retried on a healthy worker.
- Motivating case: a WEBRip whose audio/subtitles run ~26 min past the last video frame (video ends 8254.6 s inside a 9839.1 s container) was scored 83.9 % complete forever â€” every tail chunk could only emit a zero-duration segment.

---

## 1. Executive summary

This is a Flask-based personal media server designed for LAN playback and remote access. The codebase has been substantially modularized from the earlier monolithic application into an `app/` package containing routes, services, utilities, configuration, and database code. The server supports direct media streaming, on-demand HLS transcoding, dynamic multi-GPU chunked transcoding, TMDb metadata, local subtitles, resumable uploads, library management, device telemetry, live playback telemetry, live video seek preview thumbnails, storage retention policies, automated orphaned cache governance, and Cloudflare Tunnel remote access.

The system is deployed on Windows 11 as persistent background Windows Services (`MediaServer` via NSSM and `Cloudflared`), surviving reboots without user login and supporting automatic crash recovery. Hardware transcoding is fully operational using dual AMD GPUs (Radeon RX 560X discrete + Radeon Vega 8 integrated).

---

## 2. Current repository architecture

### Application entry points

- `app.py` â€” lightweight executable entry point.
- `app/__init__.py` â€” application factory, route registration, and compatibility exports.
- `app/config.py` â€” environment-driven paths, limits, and runtime settings.
- `app/db.py` â€” SQLite connection, schema, and migration support.
- `run_production.py` â€” production WSGI entry point (Waitress on Windows, Gunicorn on Linux).

### HTTP routes

- `app/routes/pages.py` â€” HTML pages and page navigation (`/`, `/library`, `/details/<file>`, `/watch/<file>`, `/devices`, `/manage`).
- `app/routes/api.py` â€” JSON/API endpoints including devices, metadata, seek preview thumbnails, transcode progress, and playback state.
- `app/routes/media.py` â€” media streaming, RFC 7233 byte-range delivery, and HLS segment serving.
- `app/routes/subtitles.py` â€” local subtitle/WebVTT delivery and format conversion.
- `app/routes/upload.py` â€” resumable/chunked upload workflow with smoothed ETA.

### Services

- `chunk_transcode_service.py` â€” dynamic multi-GPU chunked transcoding engine dividing source media across multiple GPU workers.
- `gpu_service.py` â€” hardware GPU capability detection, adapter binding, and engine utilization telemetry.
- `transcode_service.py` â€” FFmpeg/HLS transcoding, hardware acceleration (AMF/VAAPI), caching, resume, and cleanup.
- `preview_service.py` â€” video seek hover preview thumbnail extraction and caching.
- `media_service.py` â€” media probing, paths, and media operations.
- `media_resolver.py` â€” automatic/forensic media identification and TMDb matching.
- `scanner_service.py` â€” library discovery and ingestion.
- `tmdb_service.py` â€” TMDb API integration.
- `subtitles_service.py` â€” subtitle discovery/conversion/processing.
- `device_service.py` â€” client/device identification, telemetry, heartbeats, and device history.
- `worker_service.py` â€” background worker coordination.
- `system_service.py` â€” system-level status/telemetry functionality and multi-GPU utilization reporting.

### Utilities

- `filesystem.py` â€” safe filesystem/path helpers.
- `formatting.py` â€” display formatting helpers.
- `subtitles.py` â€” subtitle parsing/conversion helpers.

---

## 3. Completed major work

### Multi-GPU chunked transcoding & hardware acceleration
- **Dual-GPU Utilization:** Treated discrete AMD Radeon RX 560X (`dx11:1` or Task Manager GPU 0) and integrated AMD Radeon Vega 8 (`dx11:0` or Task Manager GPU 1) as independent parallel transcoding workers.
- **Dynamic Chunk Scheduling:** Implemented keyframe-aligned chunk allocation across available GPUs, enabling both GPUs to transcode separate segments simultaneously.
- **Hardware Telemetry:** Multi-GPU utilization tracking via Windows Performance Counters / PyNVML exposed through `/api/system/stats` and displayed directly on the System Telemetry HUD.
- **Cadence Optimization:** Reduced transcode status polling interval to 1-second cadence for real-time progress, speed (fps/multiplier), and smoothed ETA calculations.

### Video seek hover preview thumbnails
- **Live Frame Previews:** Hovering over the YouTube-style seekbar renders an accurate, high-fidelity frame preview thumbnail extracted at the cursor's hover timestamp.
- **Dynamic Thumbnail Caching:** Implemented `preview_service.py` with fast keyframe extraction (`-ss` before `-i`) and server-side disk caching under `cache/previews/`.
- **Seamless Player Integration:** Updated seekbar JavaScript and CSS to position hover previews smoothly with boundary clamping across desktop and mobile screens.

### Windows persistent services & automatic startup
- **MediaServer Windows Service:** Registered Waitress WSGI server as an automatic Windows Service via NSSM. Operates independently of user login sessions, restarts automatically on crash, rotates logs at 10 MB (`logs/waitress.log`), and injects FFmpeg paths.
- **Cloudflared Windows Service:** Named Cloudflare Tunnel (`media.anisparvez.in`) operates as a persistent Windows Service with dynamic DNS overwrite capabilities.
- **Lifecycle Management Scripts:** Created `scripts/install_service.bat`, `scripts/uninstall_service.bat`, `scripts/restart_service.bat`, and `scripts/service_status.ps1`.

### Upload lifecycle UX hardening
- **Post-Upload Abort Concealment:** Immediately hides the Cancel/Abort button upon 100% byte upload completion (`offset >= total`), preventing client-side cancellation during backend ingestion.
- **Dynamic Cycling Ingestion Indicator:** Restored animated dynamic processing card showing cycling indexing labels (*Probing video stream...*, *Querying TMDb...*, *Caching posters...*, *Synchronizing subtitles...*).
- **Resumable & Smoothed ETA:** Chunked transfers with exponential moving average speed smoothing.

### Player UX & controls polish
- **Hold-to-Speed Removal:** Completely removed hold-to-accelerate (2Ã—) gesture from player pointer events and removed its entry from `#shortcutsModal` while preserving the standard speed dropdown.
- **Dark Mode Native Selects:** Fixed broken white-on-white dropdown popups on Windows Chromium by applying `color-scheme: dark !important;` and custom dark option backgrounds to `#speed` and `#controls select`.
- **Control Button Focus Boundary:** Added vertical padding (`padding: 4px 0 !important;`) to `.controls-row` to prevent hover lift (`translateY(-1px)`) and focus outlines from getting truncated at the top boundary.
- **Circular Geometries & Icon Prominence:** Enforced uniform 36px circular button geometries and enlarged SVG icons from 18px to 21px for touch and desktop accessibility.
- **Continue Watching Rail:** Compacted carousel cards to 140px width on desktop (115px on mobile) with sub-scroll gesture isolation (`overscroll-behavior-x: contain; touch-action: pan-x;`).

### Core library, media & subtitle features
- Direct byte-range streaming for MP4/M4V/WebM media with zero-copy RFC 7233 delivery.
- On-demand HLS transcoding for MKV/HEVC with cache resume and cleanup.
- **In-Progress Transcode HLS Timeline Synchronization:** Enforced `#EXT-X-START:TIME-OFFSET=0` and `#EXT-X-PLAYLIST-TYPE:EVENT` during active chunked transcoding, monotonic `-output_ts_offset` preventing PTS resets, and dynamic `#EXTINF` duration parsing to resolve timeline drift and mid-stream stalling.
- **Subdirectory Subtitles & Language Auto-Detection:** Resolved Werkzeug route collision (`<path:filename>/<name>`) for media in subdirectories, and integrated `detect_subtitle_language()` heuristic for local `.srt`/`.vtt` content language classification and local default precedence over OpenSubtitles.
- **Purge Worker Termination Safety:** Thread-safe chunk worker tracking (`DualGPUTranscodeJob.get_active_pids()`) and process self-termination guards ensuring background FFmpeg workers terminate cleanly without affecting the server process.
- **Periodic (4-Hour) TMDb Metadata Refresh & Manual Scan Trigger:** Implemented automated daemon worker (`metadata-refresh-worker`) in `worker_service.py` to refresh TMDb metadata (ratings, vote averages, runtime, tagline, certifications, cast, artwork) every 4 hours, added `last_metadata_refresh` schema migration in SQLite, and synchronized manual UI "â†» Scan" trigger to refresh both filesystem additions and existing metadata.
- **Server-Wide Manual Subtitle Upload with Language Auto-Detection:** Built full subtitle upload interfaces on `/movie/<filename>` and directly inside the in-player Subtitle Settings modal (`#subSettingsModal`). Auto-detects subtitle language from content text via script heuristics and stop-word frequency analysis, persisting files in canonical format `<short_movie_name>_<detected_language>_<incremental_number>.<ext>` alongside media, with dynamic `<track>` DOM creation and track dropdown selection without requiring page reload or interrupting playback.
- Local `.srt` and `.vtt` discovery, delivery, and in-memory WebVTT conversion with dual-axis positioning (horizontal and vertical elevation).
- **Cross-Root Mirror Subtitle Discovery & Route Authorization:** Enhanced `tracks()` in `subtitles_service.py` and `subtitle()` in `routes/subtitles.py` to resolve mirror subdirectories across all active media roots (stripping `.archive` prefix paths), ensuring original sidecar subtitles residing in primary roots are automatically discovered and authorized for playback when media is archived to secondary volumes (e.g. *The Odyssey*).
- **HLS Seeking Stabilization & Snapback Elimination:** Guarded `jumpStartGap()` and seek/transcode event listeners in `templates/player.html` against in-flight user scrubbing (`isScrubbingNow()`), native seek requests (`v.seeking`), and active seek targets (`currentSeekTarget !== null`), while suppressing redundant transcode progress polling once streams are 100% cached, resolving seeking stalls and unintended jumps back to `0:00`.
- TMDb metadata resolution with forensic filename identification.
- Connected device telemetry dashboard (`/devices`) with Chromium High-Entropy Client Hints, network classification, and heartbeats.
- Technical Stats for Nerds HUD (`n` / `N` key) reporting dropped frames, viewport resolution, forward buffer, and stream state.

---

### Post-transcode storage retention & safe orphaned cache purge
- **Configurable Retention Policies:** Implemented user-configurable post-transcode retention policies (`keep`, `archive`, `delete_source`) persisted in the `settings` database table. Default `'keep'` guarantees non-destructive operation, `'archive'` moves original source files to `D:\Flicks\.archive` (preserving primary SSD headroom while leveraging high-capacity secondary storage), and `'delete_source'` **moves the uploaded raw file to a `.deleted` staging area** (`D:\Flicks\.deleted`) to reclaim 100% of the raw file space while preserving the completed HLS stream and library metadata so files never require re-transcoding. The source file is recoverable from the staging area until manual cleanup.
- **Zero-Byte Corruption Fix:** Fixed critical bug where `delete_source` policy truncated source files to 0 bytes, causing `video_paths()` to rediscover them and trigger infinite re-transcoding loops that overwrote valid HLS caches. Added defensive size check in `is_video()` (`p.stat().st_size > 0`) and changed `apply_post_transcode_policy()` to move files to `.deleted` staging instead of truncating.
- **HLS Cache Preservation Fix (ENDLIST Authoritative):** Fixed `_is_hls_truly_complete()` to treat any playlist with `#EXT-X-ENDLIST` as complete, regardless of EXTINF duration sum accuracy. Previously, caches with ENDLIST but mismatched EXTINF durations (< 90% source duration) were incorrectly flagged incomplete and purged by `audit_orphaned_caches()`. Now ENDLIST (the authoritative FFmpeg completion signal) is trusted absolutely, preventing loss of valid completed transcodes.
- **Automated Orphaned Cache Auditing:** Implemented `audit_orphaned_caches()` in `transcode_service.py` to reconcile all directories under `cache/hls/` and `cache/previews/` against active video paths and in-flight transcodes. Hardened active mapping to track canonical `hls_cache_dir()` and `preview_dir()` directories rather than whole candidate sets, allowing obsolete duplicates and partial transcode stubs to be detected and reclaimed.
- **Safe Orphaned Cache Purge Engine:** Built `purge_orphaned_caches(dry_run=False)` with bounded Windows file-lock retry semantics (`_remove_path_with_retries`), automatically executed during server startup (`cleanup_cache_on_startup`) and by background daemon worker every 2 hours (`cache-maintenance-worker`). Reclaimed redundant duplicate transcode artifacts (3.55 GB), reducing transcode cache footprint from 17.0 GB to 13.7 GB across all 5 library titles.
- **REST API Endpoints:** Added `/api/storage/audit`, `/api/storage/purge-orphans`, `/api/storage/settings`, and `/api/storage/archive/<filename>` with input validation and dry-run preview support.
- **Management UI & Governance Dashboard:** Enhanced `/manage` with Storage Retention & Cache Governance card showing host storage pool utilization, interactive retention policy selector with instant persistence toast, real-time orphaned cache counter badge, clean orphaned caches confirmation modal (`#cleanOrphansModal`), and per-item source archiving action. Bounded `.sc-policy-select` within card boundaries (`min-width: 0`, `max-width: 100%`, `text-overflow: ellipsis`) preventing horizontal blowout.
- **Desktop Search Header & Mobile Player Controls Polish:** Expanded desktop header form layout (`flex: 1 1 200px`, `max-width: 58rem`) ensuring the library searchbox remains wide and prominent. Corrected CSS specificity cascade on `#controls button` by removing `!important` from `display: inline-flex` and enforcing mobile-only hiding of secondary controls (`#volume`, `#skipBackBtn`, `#skipForwardBtn`, `#shortcutsBtn`, `#mute`, `#restartBtn`, `#pipBtn`, `#nerdStatsBtn`), ensuring the `#rotateBtn` is fully visible and accessible on mobile viewports alongside Play, Speed, CC, and Aspect Ratio. Added responsive horizontal scroll isolation to `.player-header-actions` on mobile.

### Dual-drive storage tiering & cross-volume cache resilience
- **Tiered Drive Architecture:** Tiered the media server across the fast primary SSD (`E:`) and the high-capacity mass volume (`D:`):
  - **Fast Primary SSD (`E:\MediaServer`):** Hosts the application, Waitress WSGI server, SQLite database (`media.db`), in-progress transcode scratch, seek-preview thumbnails (`cache/previews`), and completed multi-GPU HLS stream segments (`cache/hls`) for zero-stutter RFC 7233 delivery.
  - **Mass Secondary Volume (`D:`):** Hosts raw media library storage (`D:\Flicks`), resumable upload staging (`D:\Flicks\.uploads`), cold original file archives (`D:\Flicks\.archive`), and deleted-source staging (`D:\Flicks\.deleted`).
- **Multi-Root Dynamic Media Discovery:** Implemented `config.get_media_roots()` returning all active roots (`[MEDIA_ROOT, UPLOAD_TARGET_DIR, ARCHIVE_DIR]`). Updated `video_paths()`, `safe_path()`, `movie()`, and `poster_for()` to discover and serve media seamlessly regardless of which configured drive volume it resides on.
- **Cross-Volume Cache Key Continuity:** Enhanced `hls_cache_dir()` and `preview_dir()` to compute relative paths against alternative roots (`root / rel`). When media files move between roots (e.g. `D:\Flicks` to `D:\Flicks\.archive`, or across volumes), their cache keys remain 100% deterministic and active, preventing cache invalidation, playback 404s, or false-positive orphaned directory deletion.
- **Cross-Volume Subtitle Discovery & Authorization:** Updated `tracks()` in `subtitles_service.py` to compute relative filenames against all active roots and search both `path.parent` and `config.MEDIA_ROOT` for sidecar `.srt`/`.vtt` files. Hardened `/subtitles/<path:filename>/<name>` to verify filesystem authorization across all configured media roots.
- **Host Headroom Reclaimed:** Reclaimed over **24.2 GB of SSD space** on the then-primary SSD, increasing free headroom from 14.3 GB to **38.59 GB** while all 4 library titles (*Coyote vs. Acme*, *Moana*, *Star Wars*, *The Odyssey*) remain fully playable with complete subtitle coverage. *(Drive recorded as `C:` when this was measured; the primary runtime SSD is now `E:` â€” see `docs/DEVELOPMENT_STATUS.md`. The measurement itself is historical and unchanged.)*
- **Multi-Chunk HLS Discontinuity Alignment & Monotonic Timestamp Preservation:** Eliminated playback resets to `0:00` during forward seeking across chunk boundaries on transcoded media (*Coyote vs. Acme*). Removed `-avoid_negative_ts make_zero` in `chunk_transcode_service.py` ensuring `-output_ts_offset` preserves timeline timestamps, integrated RFC 8216 `#EXT-X-DISCONTINUITY` insertion between chunk boundaries in `_update_master_playlist()`, and added automatic on-the-fly disk playlist reconciliation (`reconcile_hls_playlist_discontinuities()`) in `app/routes/media.py`. Hardened `templates/player.html` error listeners to preserve seek positions on fallback. Verified via 163-test pytest suite, Selenium forward-seek test, and live Chrome DevTools MCP inspection with zero `DEMUXER_ERROR_COULD_NOT_PARSE` events.

### Unified navigation header, custom select pickers & mobile rail polish
- **Frosted Obsidian Glass Header:** Redesigned top navigation header across all 5 primary pages (`/`, `/movie/<filename>`, `/player/<filename>`, `/manage`, `/devices`) with frosted glass background (`rgba(11, 15, 23, 0.88)` with `backdrop-filter: blur(24px)`), translucent border, and ambient shadow.
- **3D Glossy Play Brand Identity:** High-fidelity vector SVG brand icon with multi-stop crimson linear gradients, radial specular highlights, and ambient drop shadows, paired with two-tone typography (**Anis'** + **Home Media Server**) and brand subtitle (**PLAY â€¢ ORGANIZE â€¢ ENJOY**).
- **Responsive Mobile Action Rail:** Replaced non-functional hamburger menus on mobile viewports (\(\le 768\text{px}\)) with touch-friendly, horizontal swipeable action rails (`overscroll-behavior-x: contain; touch-action: pan-x; -webkit-overflow-scrolling: touch;`), allowing instant single-tap access to primary actions.
- **Desktop & Mobile Search Density Polish:** Completely removed the redundant A-Z sort dropdown across both desktop and mobile views in favor of natural library browsing and direct search input filtering.
- **Home Page Section Hierarchy (Telemetry at Footer):** Repositioned the System Telemetry HUD (`#systemTelemetryCard`) to the footer of the home page (strictly after "All Movies"), prioritizing user media and continue-watching cards while keeping technical stats accessible at the bottom.
- **Universal Top-Layer Customizable `<select>` Popovers:** Adopted modern Customizable Select API (`appearance: base-select` and `select::picker(select)`) to replace sharp, bright blue Windows system menus with top-layer frosted obsidian glass popovers (`rgba(18, 22, 32, 0.96)`, `backdrop-filter: blur(24px)`), rounded corners (`12px`), brand red active highlights (`#e50914`), white checkmarks (`select option::checkmark`), and smooth rotating chevrons (`select:open::picker-icon`). Applied universally across `/manage` storage retention policy, playback speed (`#speed`), and in-player subtitle settings modal dropdowns.
- **Chromium Hls.js Precedence Invariant:** Enforced `window.Hls && Hls.isSupported()` precedence over native `canPlayType` before falling back in `templates/player.html`. Resolves broken multi-chunk discontinuity seeking on Windows Chromium browsers where `canPlayType` evaluates to `"maybe"` (truthy) but cannot demux multi-chunk timeline offsets. Verified via automated Selenium multi-seek test across 5 seek points (60s, 180s, 360s, 450s, 600s).
- **Mobile Player Controls Expansion & Dedicated Seekbar Spacing:** Restored primary player controls (`â†º` Restart, `â–¶`/`â¸` Play, `ðŸ”Š` Mute, `1Ã—` Speed, `CC âš™` Subtitles/Settings, Aspect Ratio, Rotate Screen, PiP, Nerd Stats) on mobile viewports within a swipeable non-overflowing rail (`overflow-x: auto`), cleanly hid desktop-only controls (`#volume` and `#shortcutsBtn`), explicitly hid redundant `-10s`/`+10s` buttons on mobile in favor of seekbar/double-tap gestures, and eliminated the dead space between `.seek-time-row` and seekbar (`margin-bottom: -9px !important`).
- **Unified "Anis' Home Media Server" Branding & In-App User Manual:** Standardized brand identity across all pages to **Anis' Home Media Server** with fluid clamp typography preventing text wrapping or horizontal clipping on compact mobile devices (320pxâ€“480px). Implemented comprehensive in-app User Manual (`/manual`) with quick category navigation pills, full shortcut cheatsheet, multi-GPU streaming explanations, and added "How to use" link across all site footers. Authored offline markdown manual (`docs/MANUAL.md`).


---

## 4. Next steps & active roadmap

### Secondary / parked
1. **Automatic OpenSubtitles behavior:** local subtitles work; incorrect automatic OpenSubtitles behavior is parked.
2. **Authentication/access control:** delivered — Google sign-in (`/auth/google`), the Account page (`/account`), and the header profile menu/avatar are live (see `## 0. Recent work`, 2026-10-12); the long-lived device-token API (`/api/auth/tokens`) was retired on 2026-10-23, leaving QR sign-in as the only pairing path. Enforcement is **intentionally OFF** so TV and Flutter clients remain unauthenticated, and the account row no longer silently loses name/picture. **Phase 1 (2026-10-23)** scopes account creation by `MEDIA_SERVER_ADMIN_EMAILS` (admin vs viewer, re-checked per request) and lets a signed-in admin past the upload gate; the media library stays public. **Phase 2 (2026-10-23)** adds `devices.user_id` (nullable, `ON DELETE SET NULL`) and scopes the device list and its watch history per user — a signed-in caller sees the devices they own plus the device they are using, anonymous callers see only their current device, and admins see everything. Ownership is claimed once by the first signed-in request from a device and is never reassigned. A device owned by someone else may still be listed when it is the caller's current device, but its history is empty. **Phase 3 (2026-10-23)** adds admin oversight on `/devices`: admin-only owner attribution on `/api/devices`, `GET /api/admin/users`, device reassignment (the one explicit exception to claim-once) and watch-history deletion (one entry or a whole device, never a media file), with every route admin-gated and covered by the live matrix. Nothing in this phase remains; the library itself is intentionally public. The Cloudflare hostname alone is still not authentication.
3. **Cloudflare media-delivery architecture:** review current Cloudflare service-specific video/large-file policies before treating the public tunnel/CDN path as a scalable distribution system.
4. **Production concurrency tuning:** benchmark any change to worker or thread pools. Remote capacity is primarily constrained by ISP upload bandwidth and tunnel/network latency.

---

## 5. Platform requirements

### Windows hosting (Current production workstation)
- Windows 10/11 or supported Windows Server.
- Python 3.14.3 in virtual environment `E:\MediaServer\venv`.
- Dual AMD GPUs: Radeon RX 560X (discrete) + Radeon Vega 8 (integrated).
- FFmpeg 9.0.1 essentials build with AMF & D3D11va support.
- NSSM (Non-Sucking Service Manager) for persistent WSGI hosting (`MediaServer`).
- Cloudflared 2026.9.1 running as an automatic Windows Service (`Cloudflared`).

### Linux / Kali / Debian-family hosting
- Python 3.10+; current development uses Python 3.14.x.
- `pip` and `venv`.
- FFmpeg and FFprobe on `PATH`.
- Production WSGI: Gunicorn with `gthread` worker class (1 worker, 8 threads).
- Systemd service with user lingering enabled.
- Cloudflared named tunnel for remote access.

---

## 6. Testing & verification protocol

Before committing or deploying changes:

```powershell
# Compile validation
python -m py_compile app/config.py app/services/transcode_service.py app/services/chunk_transcode_service.py app/services/gpu_service.py

# Full automated test suite (748 tests: 720 passed, 28 skipped, 70 subtests)
.\venv\Scripts\python.exe -m pytest tests/
```

Manual playback & telemetry verification:
1. Direct MP4/AAC playback (`Oculus`, `Spider-Man`).
2. MKV/HEVC HLS playback (`The Odyssey`, `Moana`).
3. Seek to `0:00` and arbitrary timestamps.
4. Hover seekbar to verify live frame thumbnail previews.
5. System Telemetry HUD displays active GPU engine utilization.
6. Storage Retention & Cache Governance card on `/manage` reports accurate cache and storage telemetry.
7. Verify no mobile horizontal or vertical layout overflow.

---

## 7. Immediate work queue

> **Merged 2026-10-11 into `main` (`987f182`, "merge: fold the cache-safety review and isolation
> branches into main").** Both suite ordering defects are fixed: 18 `test_write_guard.py` failures
> (resolving `conftest` by module name when `tests/conftest.py` and `tests/integration/conftest.py`
> collide on that name, so the guard silently used its own path set) and 36 `test_app.py` failures (a
> test module setting `MEDIA_SERVER_MEDIA_ROOT` at import time before `import app`, so it only worked
> when it happened to be the first module to import the app). Both were order-dependence landmines
> that every subset run hid. Details in `AGENTS.md` and the commit message. Suite is now
> **707 passed, 28 skipped**.

1. ~~**Merge `fix/test-isolation-vectors`.**~~ **DONE** — merged to `main` in `987f182`.
2. ~~**`CachePurgeSafetyTests` still runs against the shared session cache root.**~~ **CLOSED
   2026-10-11.** Its four live purges could delete other tests' fixtures — reproduced, with the
   suite still green. Isolation now established in `setUp` with restore in `tearDown`;
   `tests/test_cache_purge_isolation.py` snapshots the shared root around the class and is proven to
   fail without the fix. The related `TestActiveMovie.2026.mkv` write was already isolated. See §0.
   **Residual, not fixed:** `test_audit_and_purge_orphaned_caches` leaks its dedicated root — 40
   `mscache_purge_orphans_*` trees had built up in `%TEMP%`. Harmless, unbounded, and in the same
   file if you want it swept.
3. ~~**A zero-duration tail chunk spuriously retires GPU workers.**~~ **CLOSED 2026-10-11.** Fixed in
   `plan_chunks` with `MIN_PLANNABLE_CHUNK_SECONDS = 1e-3`; the companion guard in
   `_chunk_output_ok` covers other routes. Index stability is asserted in
   `tests/test_chunk_tail_chunk.py`; verified on real renders (tail frames present, 0 retirement
   lines). See §0.
4. ~~**`_record_accepted_loss()` never writes `hls.loss.json`.**~~ **FIXED 2026-10-11.** It called
   `chunk_content_deficits` with no import in its scope; the `NameError` was swallowed by the blanket
   `except` at `debug`, so the accepted-shortfall record was never written and "no `hls.loss.json`"
   could not distinguish a clean cache from a broken recorder. Fixed with a function-local import
   (module-level would be circular); `tests/test_accepted_loss_record.py` pins the file appears with
   every documented field, proven to fail without the import. See §0. **Residual caveat:** the blanket
   `except` remains by design, so a future typo here fails quietly — assert on the file.
5. **`scripts/hls_frame_audit.py` still has no layout guard.** It now shares the strided window and the
    shared measurement, but on the 4 legacy dense caches per-chunk windows are meaningless by design
    (the server judges whole-cache there on purpose). It should fall back to whole-cache accounting or
    say so explicitly instead of reporting per-chunk figures that read as real deficits.
6. **ADB direct-intent: `--es mediaUrl` does not survive the shell.** Verified working form is
    `--es route '/movie-details?filename=<name>'` (extras with query params work; a URL *value* is
    mangled in transit, so `/player` silently falls back to its hard-coded Batman entry). Worth
    recording in ``GEMINI.md`` A21 alongside the existing rapid-device-testing guidance.
7. **E: is removable media.** `E:\MediaServer` (app, `media.db`, entire HLS cache, previews, venv) is a
    `Micro PS SD` reader, while `D:` is a 1TB HDD and `C:` a 256GB SSD. Volume reports healthy and
    dirty-bit clear, and throughput is SSD-like, but database and cache on removable media means
    ejection/contact risk and no SMART signal. Worth a deliberate decision.
8. **Production Concurrency Tuning & Benchmarking:** Benchmark worker and thread pools against remote
    stream latency and Cloudflare tunnel limits.
9. **Playwright E2E writes to the production `media.db`.** `web/e2e/journey.spec.ts` asserts that a
    resume point is persisted, which necessarily POSTs `/api/progress` against the live server, so each
    run leaves a row in `progress` and/or `device_watch_history`. Labelling it with a distinct
    `X-Device-Id` does **not** isolate it: `register_device_request()` normalises the supplied id into a
    server-generated `dev_*` value, so the E2E label never reaches the table. Either make the spec
    self-cleaning (record the rows it creates and delete them in an `afterAll`), or accept the write as
    realistic coverage and stop treating the database as read-only for E2E. Parked by user decision
    2026-10-12; raised while building `web/`.
