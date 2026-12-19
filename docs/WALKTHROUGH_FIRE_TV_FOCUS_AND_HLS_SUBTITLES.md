# Walkthrough: Fire TV D-Pad Focus, Authenticated HLS/Forced Subtitles, MCP Tools & Production Release `1.4.18`

> **Date:** 2026-12-19
> **Repository:** `anis7t/anis-home-media-server` (`e:\MediaServer`)
> **Merged PRs:**
> - **PR #54** (`fix/subtitle-forced-defaults-web-persist` → `main` squash commit `fd871e4`)
> - **PR #57** (`release/android-1.4.18` → `main` squash commit `16d2c09`)
> **Production Release:** `1.4.18` (`versionCode 167`, `in.anisparvez.media_server_client`)
> **Related Plan:** [`PLAN_FIRE_TV_FOCUS_AND_HLS_SUBTITLES.md`](PLAN_FIRE_TV_FOCUS_AND_HLS_SUBTITLES.md)

---

## 1. Executive Summary

This walkthrough records the end-to-end resolution, verification, tooling expansion, and production release covering:

1. **Authenticated HLS & Sidecar Subtitle Playback (Flutter):** Eliminated unauthenticated remote WebVTT fetches in `libmpv`, ensured proper `202`/`503` `Retry-After` polling into a managed temporary `.vtt` file, guarded auth headers across quality switches, prevented `auto` from choosing forced tracks, and preserved active subtitle state/delay/position on HLS quality changes.
2. **Fire TV 10-Foot D-Pad Focus & Navigation Fixes (Flutter):** Removed nested `InkWell` traps inside `TvFocusable`, added deterministic post-frame `FocusNode.requestFocus()` transfers across `PlayerSettingsSheet` drill-down levels, and updated the 4 remaining unpatched popups (`TranscodeGateDialog`, `CastDeviceSheet`, `SortFilterSheet`, `PlayerDetailsPanel`). Also resolved two `RenderFlex` layout overflows in `TranscodeGateDialog`.
3. **CI / Formatting / Lint Fixes (Rust, Flutter, GitHub Actions):** Fixed `cargo fmt` diffs in 2 Rust files, resolved `shellcheck` `SC2034` in `.github/workflows/ecr-release.yml`, and ran `dart format` across 13 Flutter files.
4. **MCP Server Tooling Expansion (`tools/mcp-repo-server/server.py`):** Added 4 new quality-gate tools (`run_dart_format`, `run_cargo_fmt`, `run_cargo_clippy`, `run_web_lint`) so formatting and lint checks can be executed directly over MCP.
5. **Android Debug & Production Release `1.4.18` (`versionCode 167`):** Built and verified both `app-debug.apk` and the obfuscated production `app-release.apk`, published atomically to `updates/production/`, and merged the updated `updates/version_registry.json` via PR #57.

---

## 2. Root Causes & Code Changes

### 2.1 Authenticated HLS & Forced Subtitle Loading

- **Root causes:**
  1. `/subtitles/*` routes are protected by `auth_middleware`, while `MediaKitPlayerAdapter` previously drained the poll response and passed the raw remote URL to `SubtitleTrack.uri(url)` without authentication headers.
  2. On HLS, `libmpv` exposes no native embedded subtitle tracks, so `auto` only searched `player.state.tracks.subtitle` (empty on HLS).
  3. Switching HLS quality in `PlayerScreen` called `_controller.open(...)` with `headers: null` and without re-applying the active subtitle track, delay, or vertical position.
- **Changes made (PR #54, commit `ce500c8`):**
  - `flutter_client/lib/features/player/data/media_kit_player_adapter.dart`:
    - Added `_activeTempSubtitleFile` and `_cleanupTempSubtitleFile()` invoked on `no` track switch, `open()`, and `dispose()`.
    - Replaced drain-only `_waitForExternalSubtitleReady(...)` with `_prepareExternalSubtitleUri(...)`: polls `202`/`503` using `_currentHeaders` (honoring `Retry-After`), writes `200 OK` WebVTT payload bytes to a scoped temp file (`ms_sub_<hash>_<seq>.vtt`) in `Directory.systemTemp`, and passes its `file://` URI to `SubtitleTrack.uri(..., title: ..., language: ...)`.
    - Guarded `_currentHeaders` so a `null` argument does not overwrite existing headers during quality switches.
    - Updated `auto` selection to recurse into `_applySubtitleTrackInternal(best, applySeq)` whenever `best.effectiveUri != null`.
  - `flutter_client/lib/features/player/presentation/screens/player_screen.dart`:
    - Updated `_handleQualitySelected(...)` to capture `previousSubtitle` before `_controller.open(...)`, then re-apply subtitle delay, vertical position, and either the user's active subtitle track or `_applyInitialSubtitlePreference(...)`.

### 2.2 `PlayerSettingsSheet` Drill-Down Focus

- **Root cause:** `FocusScope(autofocus: true)` wrapped `AnimatedSwitcher`. During the 200 ms transition into a sub-level (`Decoder Mode`, `Audio Tracks`, `Subtitles`, `Aspect Ratio`, `Media Info`), the outgoing root `TvFocusable` retained focus, causing Flutter to ignore `autofocus: true` on incoming widgets. Additionally, `_buildHeader` nested an `InkWell` inside `TvFocusable`.
- **Changes made (PR #54, commit `ce500c8`):**
  - `flutter_client/lib/features/player/presentation/widgets/player_settings_sheet.dart`:
    - Removed the nested `InkWell` inside `TvFocusable` in `_buildHeader`.
    - Added `_rootRowNodes` (per `PlayerSettingsLevel`), `_levelInitialFocusNode`, `_headerBackFocusNode`, and `_lastOpenedLevel`.
    - Added post-frame `_scheduleLevelFocus(PlayerSettingsLevel level)` using `WidgetsBinding.instance.addPostFrameCallback(...)` so focus deterministically moves to:
      - the active option in `aspectRatio`, `audioTracks`, `subtitles`, and `decoderMode`;
      - `_headerBackFocusNode` in `mediaInfo`;
      - the previously opened row (`_rootRowNodes[_lastOpenedLevel]`) when returning to `root`.

### 2.3 Remaining Fire TV Popups & Dialogs

- **Changes made (PR #54, commit `ce500c8`):**
  - `flutter_client/lib/features/library/presentation/widgets/transcode_gate_dialog.dart`:
    - Wrapped dialog in `FocusScope(autofocus: true)` and `ExcludeFocus` on the close `IconButton`.
    - Replaced nested `OutlinedButton`/`ElevatedButton` inside `TvFocusable` with styled `Container`s (`autofocus: isTv && !_isReady` on *Wait in Background*; `isTv && _isReady` on *Play Now*).
    - **Overflow fix caught by widget test:** Converted the action button `Row` to `Wrap` (`alignment: WrapAlignment.end`, `spacing: 12`, `runSpacing: 8`) and wrapped telemetry time/ETA labels in `Flexible` with `TextOverflow.ellipsis`.
  - `flutter_client/lib/features/cast/presentation/widgets/cast_device_sheet.dart`:
    - Wrapped sheet in `FocusScope(autofocus: true)` and `ExcludeFocus` on header `IconButton`s.
    - Converted device tiles (`_tile`) from `InkWell` to `TvFocusable` + styled `Container` (`autofocus` on active or first device) and replaced `TextButton.icon` (*Stop casting*) with `TvFocusable`.
  - `flutter_client/lib/features/library/presentation/widgets/sort_filter_sheet.dart`:
    - Wrapped sheet in `FocusScope(autofocus: true)` and `ExcludeFocus` on the close `IconButton`.
    - Converted filter chips and sort rows from `InkWell` to `TvFocusable` + styled `Container` (`autofocus: isSelected` on active sort option).
  - `flutter_client/lib/features/player/presentation/widgets/player_details_panel.dart`:
    - Wrapped the server connection bottom sheet in `FocusScope(autofocus: true)` and `ExcludeFocus` on the close `IconButton`.
    - Converted both the Server URL chip and *Save Active Server* button to `TvFocusable` + styled `Container`s.

### 2.4 Formatting & CI Lint Fixes

- **Commit `e97be8a`:**
  - `rust/src/services/media_pipeline/subtitle_service.rs:1070` — Applied `cargo fmt` diff.
  - `rust/tests/integration/media_pipeline/subtitles_test.rs:1173` — Applied `cargo fmt` diff.
  - `.github/workflows/ecr-release.yml:251` — Changed unused loop variable `i` to `_` in `for _ in $(seq 1 60); do` to resolve `shellcheck` `SC2034`.
- **Commit `b4d2ffa`:**
  - Ran `dart format lib test` inside `flutter_client/` (formatted 13 files out of 241).

### 2.5 MCP Repo Server Tooling Expansion

- **Commit `dd0c4bb` (`tools/mcp-repo-server/server.py`):**
  - Added `DART_BIN` resolution (`dart.bat` from `PATH` or `D:\src\flutter\bin\dart.bat`) and included it in `_build_subprocess_env`.
  - Added 4 new MCP tools:
    - `run_dart_format(paths, check_only, wait_seconds)`
    - `run_cargo_fmt(check_only, wait_seconds)`
    - `run_cargo_clippy(wait_seconds)`
    - `run_web_lint(wait_seconds)`
  - Verified with `run_mcp_tests` (**19/19 passed**, `job_id: 6af4ebbec6aa`).

---

## 3. Tests Added & Verification Results

### 3.1 New / Updated Tests
- `flutter_client/test/features/player/player_settings_sheet_test.dart`:
  - Added `D-pad drill-down transfers focus into Decoder Mode and back to root` asserting focus moves to `settings_level_initial` on drill-down and back to `root_decoderMode` on `Escape`.
- `flutter_client/test/features/player/fire_tv_popups_focus_test.dart` *(new)*:
  - `TranscodeGateDialog wraps content in FocusScope and uses TvFocusable buttons`
  - `SortFilterSheet uses FocusScope and TvFocusable sort options`
  - `CastDeviceSheet renders inside FocusScope without errors`

### 3.2 Local Verification Runs
| Command / Job | Job ID | Result | Notes |
|---|---|---|---|
| `run_flutter_analyze` | `881146fc3b08` | **PASS** (`exit_code: 0`) | `No issues found! (ran in 9.0s)` |
| `player_settings_sheet_test.dart` | `6f6ca8c6e290` | **PASS** (`exit_code: 0`) | `6/6 passed` |
| `fire_tv_popups_focus_test.dart` | `b117d6ed5cda` | **PASS** (`exit_code: 0`) | `3/3 passed` |
| Full `flutter test` | `cd2e2842c9f6` | `471 passed, 13 skipped, 1 failed` | Single pre-existing headless runner failure in `test/features/shell/app_shell_test.dart` (`MediaKit.ensureInitialized` not called) |
| `run_mcp_tests` | `6af4ebbec6aa` | **PASS** (`exit_code: 0`) | `19/19 passed` |

### 3.3 GitHub Actions CI Verification
- **PR #54 (`dd0c4bb`, runs `50469192694` & `50469192693`):** **14/14 checks passed** (`Flutter Client`, `Rust Backend`, `React 19 Frontend`, `Container Image & Helm Contract`, `Workflow Lint`, `PowerShell`, `Python`, `Secrets & Security Scan`, `CodeQL` + all 5 `Analyze` jobs). Squash-merged as `fd871e4`.
- **PR #57 (`264cb1e`, runs `50473035276` & `50473035278`):** **14/14 checks passed**. Squash-merged as `16d2c09`.

---

## 4. Android Build & Production Release (`1.4.18` / `versionCode 167`)

| Build | Job ID | Elapsed | Output / Details |
|---|---|---|---|
| Debug APK | `1bacb42080c6` | `302.09s` | `flutter_client\build\app\outputs\flutter-apk\app-debug.apk` |
| **Production Release** | `b5f8adeb2187` | `199.6s` | `updates/production/media-server-client.apk` (`98,516,676` bytes / `94.0 MB`) |

### Release Metadata (`updates/production/manifest.json`)
- **Channel:** `production`
- **Version / Code:** `1.4.18` / `167` *(bumped past `166` to avoid colliding with earlier local `1.2.19`–`1.2.21` builds)*
- **Git Commit:** `fd871e4`
- **Package ID:** `in.anisparvez.media_server_client`
- **SDKs:** `minAndroidSdk: 24`, `targetAndroidSdk: 36`
- **SHA-256:** `0ce93d602fc03c82d8fe7920a72cc74e449bf121621fc5b654c0fbd5bc5cb077`
- **Download Endpoint:** `/api/app/download?channel=production` (public WAN: `https://media.anisparvez.in/api/app/download?channel=production`; also served directly on your local LAN host port `8000`).
- **Registry PR:** PR #57 (`release/android-1.4.18` → `main`, squash commit `16d2c09`) updated `updates/version_registry.json`.

---

## 5. Follow-Up Operational Items

1. **Restart `MediaServerMCP` service** (elevated PowerShell) so the live MCP server exposes `run_dart_format`, `run_cargo_fmt`, `run_cargo_clippy`, and `run_web_lint`:
   ```powershell
   .\tools\mcp-repo-server\restart_services.ps1
   ```
2. **Fire TV On-Device Smoke Test (`1.4.18`):**
   - Verify opening a movie defaults to non-forced English (or persisted preference), never blank forced English.
   - Verify selecting an HLS quality (`1080p`) renders authenticated subtitles and preserves the selected track across resolution switches and re-opens.
   - Verify D-pad + Select + Back navigation in `PlayerSettingsSheet` (including `Decoder Mode`), `TranscodeGateDialog`, `CastDeviceSheet`, and `SortFilterSheet`.
3. **Dependabot Security Alerts:** GitHub reported 2 vulnerabilities on `main` (1 critical, 1 moderate) and opened `origin/dependabot/npm_and_yarn/web/npm_and_yarn-ab4088e3aa`.
4. **Generated Flutter Desktop Registrant Files:** 7 unstaged LF→CRLF files remain under `flutter_client/{linux,macos,windows}/flutter/` from the build and were intentionally left uncommitted.
