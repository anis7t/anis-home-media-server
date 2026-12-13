# Session Handoff — Hybrid MKVToolNix Subtitles, Fast Seek Previews, MSE Timeline Repair, APK v1.4.15 & Docker Alignment

**Date:** 2026-12-08 (IST)  
**Branch / HEAD:** `main` at `5db835d` (PR [#28](https://github.com/anis7t/anis-home-media-server/pull/28) -> `412d72d`, PR [#29](https://github.com/anis7t/anis-home-media-server/pull/29) -> `5db835d`)

---

## 1. Completed Work

1. **Single-Pass Hybrid MKVToolNix Subtitle Extraction & Aspect Ratio Removal (`412d72d`):**
   - Installed `MoritzBunkus.MKVToolNix` (`v103.0 ('The Darkness') 64-bit`) on Windows at `C:\Program Files\MKVToolNix`, added to host & `MediaServerRust` NSSM service `PATH`, [`scripts/install_rust_service.ps1`](../scripts/install_rust_service.ps1), [`scripts/deploy_dual_gpu_service.ps1`](../scripts/deploy_dual_gpu_service.ps1), [`Dockerfile`](../Dockerfile) (`mkvtoolnix` `v74.0.0`), [`.github/workflows/ci.yml`](../.github/workflows/ci.yml), [`scripts/phase0/phase0-regression.ps1`](../scripts/phase0/phase0-regression.ps1), [`docs/WINDOWS_SETUP.md`](../docs/WINDOWS_SETUP.md), [`docs/CONTAINER_DEPLOYMENT.md`](../docs/CONTAINER_DEPLOYMENT.md), and [`docs/TESTING.md`](../docs/TESTING.md).
   - Updated [`rust/src/services/media_pipeline/subtitle_service.rs`](../rust/src/services/media_pipeline/subtitle_service.rs), [`rust/src/routes/media_pipeline/subtitles.rs`](../rust/src/routes/media_pipeline/subtitles.rs), [`rust/src/services/catalog/scanner/engine.rs`](../rust/src/services/catalog/scanner/engine.rs), and [`web/src/features/playback/useSubtitles.ts`](../web/src/features/playback/useSubtitles.ts) with single-pass `mkvextract` (`SRT` -> `WebVTT`) + FFmpeg `-vn -an -dn` fallback, `clean_vtt_header()` deduplication, single-flight batch coordination (`EMBEDDED_BATCH_JOBS`), non-blocking `202 Accepted` (`Retry-After: 5`) polling, and `proactive_subtitle_sweep` warmup.
   - Removed `#aspectBtn`, `aspectMode`, the `'a'` shortcut, `aspect-*` CSS rules, and persisted `media_aspect_mode` across [`PlayerPage.tsx`](../web/src/features/playback/PlayerPage.tsx), [`web/src/index.css`](../web/src/index.css), [`ShortcutsModal.tsx`](../web/src/features/playback/ShortcutsModal.tsx), and [`ManualPage.tsx`](../web/src/features/manual/ManualPage.tsx).

2. **Web Seek-Preview Latency & HLS Segment Fast-Path (`412d72d`):**
   - Updated [`web/src/features/playback/PlayerSeekbar.tsx`](../web/src/features/playback/PlayerSeekbar.tsx) with `PREVIEW_DEBOUNCE_MS = 80` hover debounce, `AbortController`-cancelled `fetch()` requests, and bounded `Blob` URL cache (`MAX_PREVIEW_BLOB_CACHE = 64`), verified by [`PlayerSeekbar.test.tsx`](../web/src/features/playback/PlayerSeekbar.test.tsx).
   - Added `resolve_cached_hls_segment()`, `try_extract_from_cached_hls()`, and `ensure_thumbnail_target_with_hls()` in [`rust/src/services/media_pipeline/preview_service.rs`](../rust/src/services/media_pipeline/preview_service.rs) and [`rust/src/routes/media_pipeline/preview.rs`](../rust/src/routes/media_pipeline/preview.rs) (SSD cached HLS segments `720p -> 1080p -> 1440p -> 2160p`, `-an -sn -dn`, `.kill_on_drop(true)`, `TempFileGuard`), reducing cold extraction on *The Odyssey* from `2,480–4,162 ms` to `627.5 ms` (`thumb_00777.jpg`).

3. **MSE Chunk Yield, `elst`, Generalized 2-Pass `tfdt` Repair & Literal `+` URL Path Fix (`412d72d`):**
   - Tightened `chunk_output_ok()` (`MIN_FULL_CHUNK_DURATION = 30.0`, `MIN_FULL_CHUNK_YIELD_RATIO = 0.96`), added `repair_init_chunk_elst()` / `repair_all_init_chunk_elsts()`, updated `stamp_chunk_segments_tfdt()` floor to `(chunk_start_time - 0.5).max(0.0)`, and generalized `repair_cached_video_tfdt()` into a 2-pass monotonic repair covering both unstamped audio/video segments (e.g., `seg 39..46`, `seg 78`) and legacy `12288`-mis-stamped segments in [`chunk_transcode.rs`](../rust/src/services/media_pipeline/chunk_transcode.rs).
   - Fixed `percent_decode()` in [`rust/src/routes/ops/jobs.rs`](../rust/src/routes/ops/jobs.rs) so literal `+` in filenames (`HDR10+`) is preserved on `/api/transcode/start/*` and `/api/transcode/jobs/*`.
   - Removed & re-transcoded *The Odyssey*'s `28` truncated chunk bundles (`173/173` complete across `720p`/`1080p`/`1440p`/`2160p`, `bad_segments=0`) and ran `media-server-api repair-hls` across all `41` HLS cache directories (`32,598` segments/init maps repaired).
   - **Operational Note (AMD RX 560X ULPS):** When RX 560X enters Windows PCIe D3cold ULPS sleep during chunk breathers at `85+°C`, HWiNFO freezes at the last active temperature until D3D11 adapter `1` is queried (`ffmpeg -init_hw_device d3d11va=hw:1 -f lavfi -i nullsrc=s=64x64:d=0.1 -f null -`).

4. **Production Windows Deploy, APK `v1.4.15` (`161`) & Comprehensive Docker Docs (`412d72d`, `5db835d`):**
   - Deployed `media-server-api.exe` (`16,932,352` bytes) and `web/dist/` to `MediaServerRust` (`/api/health` -> `200`).
   - Built & published signed production APK `v1.4.15` (`versionCode: 161`, `102,530,020` bytes, SHA-256 `a1831698d8e40c5cd71d0718babbcb4dcf13dac5a2542dfd7b5f40845e1531e7`) into `updates/production/` + [`updates/version_registry.json`](../updates/version_registry.json), shipping Android security hardening (`4f7f7a3`) and local LAN cast (`1a20550`).
   - Updated [`docs/PROJECT_STATUS.md`](../docs/PROJECT_STATUS.md), [`docs/CONTAINER_RUNTIME_CONTRACT.md`](../docs/CONTAINER_RUNTIME_CONTRACT.md), and [`docs/CONTAINER_DEPLOYMENT.md`](../docs/CONTAINER_DEPLOYMENT.md) with container runtime parity, `repair-hls` persistent-volume upgrade commands, and Docker verification results.

---

## 2. Verification Summary

- **Rust CI (local `media_server_test` + GitHub Actions):** `cargo fmt --check`, `cargo clippy --all-targets -- -D warnings`, `160/160` unit + `276/276` integration tests passed (`0` failed).
- **React CI (local + GitHub Actions):** `tsc -b`, `oxlint`, `46` test files (`348/348` tests), `vite build` passed.
- **Flutter CI (local + GitHub Actions):** `flutter analyze` (`0` issues), `.\scripts\run_flutter_tests.ps1` (`452` passed, `13` gated live-server tests skipped), release APK `v1.4.15+161` built (`510.9s`).
- **Live *The Odyssey* Playwright E2E & Contracts:** `bad_segments=0` on all 4 tiers; continuous MSE buffers at `66s` (`[40.04, 128.76]`), `128s` (`[40.04, 192.51]`), `185s` (`[180, 248.76]`), and `785s` (`[780, 848.76]` & `1080p` `[783.7, 819.65]`) with exact subtitle cue timing; `1` debounced preview request on hover sweep (`627.5ms` cold SSD extract); `23/23` `scripts/probe_android_api.py` checks passed.
- **Docker Runtime & Isolated Smoke Test (`2026-12-08`):** `docker build --target runtime -t media-server:ci-aligned .` (`mkvextract v74.0.0`, `ffmpeg 5.1.9`) + isolated `docker compose -p media-server-smoke` (`:18000`) passed `/readyz -> 200`, `/api/subtitles/smoke_test.mkv -> 200`, `/seek-preview/smoke_test.mkv/thumb_00000.jpg -> 200` (`7,633` bytes); both PR [#28](https://github.com/anis7t/anis-home-media-server/pull/28) and PR [#29](https://github.com/anis7t/anis-home-media-server/pull/29) passed all 5 GitHub Actions checks (including `Container Image & Helm Contract` and `Secrets & Security Scan`).

---

## 3. Pending / Next Steps Queue

1. **Container Roadmap Phase 5 (Non-AWS):** Extract background daemons (`TranscodeWorker`, `TranscodeSweeperService`, `ScanService`, `StorageService`) into a separate `worker` binary/container so `api` pods can scale past `replicaCount: 1`.
2. **Security Alerts on `main`:** Remediate open Dependabot vulnerabilities (`2` high, `1` moderate reported on `origin`) in `web/package-lock.json` / `rust/Cargo.lock`.
3. **Live AWS Stage 3 Provisioning (`infra/aws-pilot/`):** Once the AWS support ticket resolves, run `aws login`, generate CloudFront RSA keys in gitignored `secrets/`, run `terraform apply`, and run the S3 smoke/API probe suite.
4. **Optional Host Improvement:** Consider a lightweight D3D11 keep-alive / ULPS guard in `gpu_thermal.rs` on Windows so RX 560X doesn't freeze HWiNFO at its last active temperature (`85+°C`) when entering D3cold between chunks.
5. **Untracked pre-existing local items on disk:** Review whether to merge or clean pre-existing untracked agent folders (`.adal/`, `.claude/`, etc.), `GLOSSARY.md`, `docs/adr/`, `docs/agents/`, and earlier handoffs in `Handoffs/`.
