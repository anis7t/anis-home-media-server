# Session Handoff — Container Phase 3 Migrations & Lifecycle + PR #24 / #26 Merges

**Date:** 2026-12-07 (IST)  
**Active Feature Branch:** `feat/phase-3-migrations-and-lifecycle` (branched from synced `main` `d2b979a`)

---

## 1. Completed Work

1. **Merged & Verified `feat/aws-pilot-s3-cast` (PR #24, `1a20550`):**
   - Pure-Rust S3 + CloudFront backend (`rust/src/services/catalog/s3_media.rs`, `ResolvedMedia::S3`, `/api/cast/stream-urls/*`), container runtime contract (`docs/CONTAINER_RUNTIME_CONTRACT.md`), Helm `values-staging.yaml` + CI `container` job, Terraform `infra/aws-pilot/`, and Flutter LAN DLNA/CastV2 client (`local_lan_cast_client.dart`).
   - Verified locally against `rustfs/rustfs:latest` + `postgres:17-alpine` + `media-server-api:ci-check` (`media-server-api` S3 scan, `302` presigned `206` byte ranges, VTT subtitles, seek preview meta, MKV HLS transcode, and 23/23 `probe_android_api.py`).
   - Hardened `AGENTS.md` Rule 0.3 & `GEMINI.md` Section 0 requiring `ask_question` with state-assessed `(Recommended)` options first.

2. **Extracted, Verified & Merged Stashed Playback Fixes (PR #26, `d2b979a`):**
   - Landed `PlayerPage.tsx` mixed-codec HLS ABR `hvc1` level pruning + Chrome/Brave 158+ `hls.js` preference and `useSubtitles.ts` non-blocking active `Blob` subtitle prefetch (`345` Vitest tests passed). Dropped `stash@{0}` cleanly (`git stash list` empty).

3. **Rebuilt & Redeployed Local Windows `MediaServerRust` + `web/dist/` (`d2b979a`):**
   - Rebuilt `web/dist/` and `rust/target/release/media-server-api.exe`, backed up the `2026-11-30` executable to `.bak`, swapped `MediaServerRust` preserving existing dual-GPU NSSM settings, and verified `rust_service_status.ps1`, `https://media.anisparvez.in/health`, `/api/cast/stream-urls/*`, and 23/23 `probe_android_api.py`.

4. **Implemented Container Roadmap Phase 3 (`feat/phase-3-migrations-and-lifecycle`):**
   - Replaced runtime startup DDL in `compose.yaml` & Helm with ordered SQLx migrations (`rust/migrations/0001_initial_schema.sql`, `0002_retire_legacy_tokens_and_pin.sql`), `media-server-api migrate` CLI subcommand, and `MEDIA_SERVER_RUN_MIGRATIONS=false` schema verification.
   - Separated `/health` / `/api/health` / `/livez` liveness from `/readyz` / `/ready` (`SELECT 1` + immediate `503` on `SIGTERM` shutdown drain).
   - Added `MEDIA_SERVER_UPDATES_DIR` (gating `E:\MediaServer\updates` behind `cfg!(windows)`) and cgroup v1/v2 CPU/memory quota awareness in `SystemService`.
   - Wired Compose `migrate` service & `/readyz` healthcheck (`compose.yaml`, `scripts/phase0/phase0-regression.ps1`) and Helm `migrate` `initContainer` + `/readyz` probes (`deploy/helm/media-server/`).
   - Verified: Rust (`fmt`, `clippy`, `156` unit + `268` integration tests), React (`typecheck`, `oxlint`, `345` Vitest tests, `vite build`), Helm (`lint` & `template`), Docker `linux/amd64` runtime build (`10001:10001`), and live Compose `postgres -> migrate -> api` `/readyz` + 23/23 `probe_android_api.py` E2E.

---

## 2. Pending / Next Steps Queue

1. **Container Roadmap Phase 5 (Non-AWS):** Extract background workers (`TranscodeWorker`, `TranscodeSweeperService`, `ScanService`, `StorageService`) into a separate `worker` binary/container so `api` replicas can scale horizontally above `replicaCount: 1`.
2. **Security Alerts on `main`:** Remediate the 3 open Dependabot alerts (`react-router` High #12/#13 in `web/package-lock.json`, `rsa` Medium #11 in `rust/Cargo.lock`, reviewing existing Dependabot PRs #23/#25).
3. **Live AWS Stage 3 Provisioning (`infra/aws-pilot/`):** Once the AWS support ticket resolves, run `aws login`, generate the local CloudFront RSA signing keypair in gitignored `secrets/`, run `terraform apply`, verify 1–2 test clips + `probe_android_api.py`, and sync media to S3.
4. **Optional Local Compose S3/TLS Profile:** Add an optional `rustfs` + Caddy profile in `compose.yaml` for offline S3+TLS testing.
5. **Untracked pre-existing local items on disk:** Review whether to merge or remove pre-existing untracked `GLOSSARY.md`, `docs/adr/`, `docs/agents/`, and `Handoffs/2026-12-06_16-06_gemini_container-phase-0-merge.md`.
