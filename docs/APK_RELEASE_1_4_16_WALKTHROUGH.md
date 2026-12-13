# Walkthrough: Production Android APK Release v1.4.16

**Date:** 2026-12-13  
**Branch:** `release/apk-1.4.16` → `main`  
**Release:** Production Android APK `1.4.16` (versionCode `162`)

---

## 1. Summary of Deliverables

1. **Consolidated Player Controls & Settings (Flutter + Web):**
   - Verified and committed the player controls consolidation work across `flutter_client/` (`player_models.dart`, `quality_option.dart`, `player_screen.dart`, `player_controls_overlay.dart`, `player_key_dispatcher.dart`, `quality_selector_sheet.dart`, `player_settings_sheet.dart`, and unit/widget tests) and `web/` (`PlayerPage.tsx`, `QualitySelectorModal.tsx`, `PlayerSettingsMenu.tsx`, `playbackLabels.ts`, `index.css`, and Vitest specs).
2. **Production APK `1.4.16` (versionCode `162`) Built & Published:**
   - Built with `--obfuscate --split-debug-info` and published atomically via `scripts/release_android.py`.
   - Verified `aapt2` identity, SHA-256, `updates/production/manifest.json`, and `updates/version_registry.json`.
3. **Live Production Verification:**
   - Confirmed `https://media.anisparvez.in/download`, `/api/app/update?channel=production`, and `/api/app/download?channel=production` are live and serving `1.4.16` (`162`).
4. **Documentation & Repository Hygiene:**
   - Updated [`docs/ANDROID_APP_DISTRIBUTION.md`](ANDROID_APP_DISTRIBUTION.md) with `1.4.16` metadata and current `MediaServerRust` / `MediaServerCaddy` deployment details.
   - Committed project glossary, ADRs, agent docs, and session handoffs while keeping agent dot-folders untracked.

---

## 2. Release Artifact Details

| Field | Value |
|---|---|
| Channel | `production` |
| Version | `1.4.16` |
| Version Code | `162` |
| Package ID | `in.anisparvez.media_server_client` |
| Min / Target SDK | `24` / `36` |
| APK Size | `98,172,300` bytes (93.6 MB) |
| SHA-256 | `1026eaa1741149f43729cf36bc9d52a555332c1d052fce7e1fb43b3c466d10c9` |
| Release Notes | Consolidate player controls and settings menus across mobile, TV, and web |

---

## 3. Verification Results

| Check | Command | Result |
|---|---|---|
| Flutter Static Analysis | `flutter analyze` | Passed (`No issues found!`) |
| Flutter Test Suite | `.\scripts\run_flutter_tests.ps1` | Passed (`460 passed`, `13 skipped` live-server tests) |
| Web Typecheck & Lint | `npm run typecheck && npm run lint` | Passed (0 errors) |
| Web Unit/Component Tests | `npm run test` | Passed (`47` files, `361` tests) |
| Web Production Build | `npm run build` | Passed (`vite build` succeeded) |
| Rust Backend Tests | `cargo test --manifest-path rust/Cargo.toml -- --test-threads=1` | Passed (`160` unit + `276` integration tests) |
| Live `/download` Page | `curl.exe -sS -o NUL -w "%{http_code}" https://media.anisparvez.in/download` | `200` |
| Live APK Endpoint | `curl.exe -sS -I "https://media.anisparvez.in/api/app/download?channel=production"` | `200 OK`, `Content-Length: 98172300`, `Accept-Ranges: bytes` |
| Live Update Manifest | `curl.exe -sS "https://media.anisparvez.in/api/app/update?channel=production"` | Returns `1.4.16` (`versionCode: 162`) |
