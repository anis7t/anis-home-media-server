# Session Handoff: AWS Staging Pilot, Full S3 Migration, Parallel S3 Uploads & Burst Transcode Microservice

**Timestamp (IST):** 2026-12-14 19:15
**Branch:** `docs/aws-pilot-and-transcode-microservice` → `main` (following PRs #31–#36 through `f1a194a`)
**Live Staging URL:** `https://staging.anisparvez.in` (`ap-southeast-2`, project `025579956958`)

## What Was Done
- **AWS Infrastructure & Supply Chain (PRs #31–#34, `infra/aws-pilot/`):**
  - Provisioned live staging infrastructure in `ap-southeast-2` (`t3.small` API host `i-07d48c296711f6d44`, `40 GB` root EBS + `150 GB` `gp3` `/opt/media-server/cache` EBS `vol-0d2095d603f311fd7`, S3 bucket `media-server-pilot-media-8ff2bf28`, ECR repo `media-server-pilot`, and `$40/mo` AWS Budget alert).
  - Configured Cloudflare DNS (`staging.anisparvez.in -> 15.134.23.57`, proxied `false`), Caddy HTTPS + edge `basic_auth` (`secrets/staging-basic-auth.txt`), Google OAuth allowlist, and refreshed `TMDB_API_TOKEN`.
  - Added keyless OIDC image releases (`.github/workflows/ecr-release.yml`) with immutable GitHub `sub` claims matching.
- **Full Media Migration & Zero-CPU Pre-Seeded HLS:**
  - Synced `31` films and `21` subtitles (`52` objects, `90.43 GiB`, excluding `.uploads/` and `.archive/`) from `D:\Flicks` to S3 (`~22 MB/s`).
  - Unpacked `20/20` pre-seeded Windows AMD AMF HLS caches onto `/opt/media-server/cache/hls` (`105 GB` used / `35 GB` free) and verified all `31/31` TMDb-enriched titles, Direct Play `302 -> 206`, 4K HLS, subtitles, and seek previews (`verify_full_library.py`).
- **Direct-to-S3 Presigned Multipart Upload (PR #35, `a43572d`):**
  - Added scoped `PUT` CORS exposing `ETag` on `aws_s3_bucket_cors_configuration.media`, SigV4 `UploadPart` presigning + multipart API routes (`/api/upload/s3/{upload_id}/parts`, `/complete`, S3 abort on `DELETE`), and `16 MiB` × `4` concurrent XHR `PUT` streams in `web/src/features/upload/`.
  - Benchmarked a live `2.13 GB` `.mkv` browser upload at **`~20.1 MB/s` end-to-end** (up from `~1.5 MB/s`), with `media-server-api-1` at `3.94%` CPU during upload.
- **Extracted Transcode Microservice + S3 HLS + 10-Bit `libx265` Burst Node (PR #36, `f1a194a`):**
  - Extracted `media-server-transcode-worker` (`rust/src/transcode_worker_main.rs`) and disabled the in-process worker on `t3.small` (`MEDIA_SERVER_RUN_TRANSCODE_WORKER=false`).
  - Added `.hls/<hash>/` S3 chunk/playlist publishing (`transcode_worker.rs`), transparent S3 playlist + `302` segment serving (`hls.rs`, `hls_service.rs`, `media_info.rs`, `transcode.rs`, `transcode_sweeper.rs`), multi-chunk CPU concurrency (`MEDIA_SERVER_CPU_CHUNK_WORKERS=2`), opt-in 10-bit HEVC (`MEDIA_SERVER_CPU_HEVC_10BIT=true`), and idempotent `ec2:StartInstances` auto-wake (`burst_worker.rs`).
  - Provisioned auto-waking/auto-stopping `c7i.2xlarge` worker (`i-02f37705f8a4aa85c`, 8 Xeon vCPUs, `600s` idle self-stop). Verified `24s` auto-wake from `t3.small`, `804.83%` worker CPU, and **`1.93×` real-time** 10-bit `libx265` encoding (`hls:1080p` Job #5 at `13.0%` with `hls:720p` Job #6 queued) while `media-server-api-1` stayed at `0.08%` CPU.
- **Documentation Updated:** `docs/PROJECT_STATUS.md`, `docs/CONTAINER_KUBERNETES_CLOUD_ROADMAP.md`, `docs/CONTAINER_RUNTIME_CONTRACT.md`, `docs/CONTAINER_DEPLOYMENT.md`, `infra/aws-pilot/README.md`, `docs/openapi.yaml`, and `AGENTS.md`.

## Remaining Open Item
- **CloudFront OAC Distribution:** Creation of `aws_cloudfront_distribution.media[0]` returns `403 AccessDenied` until AWS Support approves CloudFront verification for project `025579956958` (`aws support` API requires Business/Enterprise Support, so case submission must be done in AWS Support Console). Once approved, restore `cloudfront_public_key_pem` in `infra/aws-pilot/terraform.tfvars`, apply Terraform, and stage `secrets/cf-private.pem` onto EC2 (`/opt/media-server/secrets/`).
