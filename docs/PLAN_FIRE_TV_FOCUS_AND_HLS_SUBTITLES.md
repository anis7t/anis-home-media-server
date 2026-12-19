# Implementation Plan: Fire TV D-Pad Focus & HLS/Forced Subtitle Fixes

## Objective
Resolve the remaining Fire TV D-pad focus/navigation blockers across player/library/cast popups and fix HLS + forced subtitle selection/persistence bugs on top of PR #54 (`fix/subtitle-forced-defaults-web-persist`).

## Scope
- **In Scope:**
  1. **HLS & Sidecar Subtitle Playback (`flutter_client/lib/features/player/data/media_kit_player_adapter.dart`, `player_screen.dart`):** Fetch authenticated `/subtitles/*` WebVTT tracks using `_currentHeaders` (with existing `202`/`503` `Retry-After` polling) into a managed temp `.vtt` file before passing `SubtitleTrack.uri()` to `libmpv`, and ensure `auto` / quality-switch / re-open subtitle selection respects persisted preferences and non-forced tracks on both Direct Play and HLS.
  2. **`PlayerSettingsSheet` Drill-Down Focus (`flutter_client/lib/features/player/presentation/widgets/player_settings_sheet.dart`):** Remove the nested `InkWell` in `_buildHeader`, and add deterministic post-frame `FocusNode.requestFocus()` when switching between `root` and sub-levels (`decoderMode`, `audioTracks`, `subtitles`, `aspectRatio`, `mediaInfo`) so `AnimatedSwitcher` never strands D-pad focus.
  3. **Remaining Untouched Fire TV Popups:**
     - `flutter_client/lib/features/library/presentation/widgets/transcode_gate_dialog.dart`
     - `flutter_client/lib/features/cast/presentation/widgets/cast_device_sheet.dart`
     - `flutter_client/lib/features/library/presentation/widgets/sort_filter_sheet.dart`
     - `flutter_client/lib/features/player/presentation/widgets/player_details_panel.dart`
  4. **Tests:** Add/update Flutter unit & widget tests covering `PlayerSettingsSheet` D-pad drill-down focus and untouched popup `TvFocusable` behavior.
- **Out of Scope:**
  - Rust backend (`/api/subtitles/*`) and React Web (`useSubtitles.ts`) changes already completed in PR #54 (`21194e3`).
  - Merging PR #55 (`fix/scan-service-initial-delay`) or modifying `updates/version_registry.json` unless explicitly requested after verification.

## Progress Tracker
- [x] Step 1: Switch to `fix/subtitle-forced-defaults-web-persist` (synced with `origin`).
- [x] Step 2: `media_kit_player_adapter.dart` & `player_screen.dart`.
- [x] Step 3: `player_settings_sheet.dart`.
- [x] Step 4a: `transcode_gate_dialog.dart`.
- [x] Step 4b: `cast_device_sheet.dart`.
- [x] Step 4c: `sort_filter_sheet.dart`.
- [x] Step 4d: `player_details_panel.dart`.
- [x] Step 5: Add/update unit & widget tests, run `flutter analyze` and `flutter test`.

## Summary of Changes Made

### Modified Files
1. **`flutter_client/lib/features/player/data/media_kit_player_adapter.dart`**
   - Added `_activeTempSubtitleFile` and `_cleanupTempSubtitleFile()` (invoked on `no` track switch, `open()`, and `dispose()`).
   - Replaced drain-only `_waitForExternalSubtitleReady(...)` with `_prepareExternalSubtitleUri(...)`, which polls `202`/`503` with `_currentHeaders` (respecting `Retry-After`), writes `200 OK` WebVTT bytes to a scoped temp `.vtt` file in `Directory.systemTemp`, and passes its `file://` URI to `SubtitleTrack.uri(...)`.
   - Guarded `_currentHeaders` so a `null` argument on quality switch does not wipe existing auth headers.
   - Updated `auto` subtitle selection to recurse into `_applySubtitleTrackInternal(best, applySeq)` when `best.effectiveUri != null` (HLS sidecar/extracted tracks) and pass `language: track.language`.
2. **`flutter_client/lib/features/player/presentation/screens/player_screen.dart`**
   - Updated `_handleQualitySelected(...)` to capture `previousSubtitle` before `_controller.open(...)` and re-apply subtitle delay, vertical position, and either the user's active subtitle track or `_applyInitialSubtitlePreference(...)` afterward.
3. **`flutter_client/lib/features/player/presentation/widgets/player_settings_sheet.dart`**
   - Removed nested `InkWell` inside `TvFocusable` in `_buildHeader`.
   - Added `_rootRowNodes`, `_levelInitialFocusNode`, `_headerBackFocusNode`, and `_lastOpenedLevel`.
   - Added post-frame `_scheduleLevelFocus(...)` so D-pad focus reliably lands on the active option when drilling into any sub-level (`aspectRatio`, `audioTracks`, `subtitles`, `decoderMode`), on the back button for `mediaInfo`, and back on the previously opened row when returning to `root`.
4. **`flutter_client/lib/features/library/presentation/widgets/transcode_gate_dialog.dart`**
   - Wrapped dialog content in `FocusScope(autofocus: true)` and `ExcludeFocus` on the close `IconButton`.
   - Replaced nested `OutlinedButton`/`ElevatedButton` inside `TvFocusable` with styled `Container`s and wired `autofocus: isTv && !_isReady` / `isTv && _isReady`.
   - Fixed two `RenderFlex` overflows caught by widget testing: converted action buttons `Row` to `Wrap` (`alignment: WrapAlignment.end`, `spacing: 12`, `runSpacing: 8`) and wrapped telemetry time/ETA labels in `Flexible` with `TextOverflow.ellipsis`.
5. **`flutter_client/lib/features/cast/presentation/widgets/cast_device_sheet.dart`**
   - Wrapped sheet in `FocusScope(autofocus: true)` and `ExcludeFocus` on header `IconButton`s.
   - Replaced `InkWell` device rows and `TextButton.icon` (Stop casting) with `TvFocusable` + styled `Container`s, setting `autofocus` on the active/first device row.
6. **`flutter_client/lib/features/library/presentation/widgets/sort_filter_sheet.dart`**
   - Wrapped sheet in `FocusScope(autofocus: true)` and `ExcludeFocus` on the close `IconButton`.
   - Replaced `InkWell` filter chips and sort rows with `TvFocusable` + styled `Container`s, setting `autofocus: isSelected` on the active sort option.
7. **`flutter_client/lib/features/player/presentation/widgets/player_details_panel.dart`**
   - Wrapped the server connection bottom sheet in `FocusScope(autofocus: true)` and `ExcludeFocus` on the close `IconButton`.
   - Converted the Server URL chip and *Save Active Server* button to `TvFocusable` + styled `Container`s.

### Added Files & Tests
1. **`docs/PLAN_FIRE_TV_FOCUS_AND_HLS_SUBTITLES.md`** — This plan, progress tracker, and change log.
2. **`flutter_client/test/features/player/player_settings_sheet_test.dart`** (updated) — Added `D-pad drill-down transfers focus into Decoder Mode and back to root` test asserting focus lands on `settings_level_initial` on drill-down and returns to `root_decoderMode` on `Escape`.
3. **`flutter_client/test/features/player/fire_tv_popups_focus_test.dart`** (new) — Added 3 widget tests verifying `FocusScope` + `TvFocusable` behavior for `TranscodeGateDialog`, `SortFilterSheet`, and `CastDeviceSheet`.

## Verification Results (2026-12-19)
- **`flutter analyze` (`job_id: 881146fc3b08`):** `exit_code: 0` — **No issues found** (ran in 9.0s).
- **`test/features/player/player_settings_sheet_test.dart` (`job_id: 6f6ca8c6e290`):** `exit_code: 0` — **6/6 passed**.
- **`test/features/player/fire_tv_popups_focus_test.dart` (`job_id: b117d6ed5cda`):** `exit_code: 0` — **3/3 passed**.
- **Full `flutter test` (`job_id: cd2e2842c9f6`):** **471 passed, 13 skipped, 1 failed** (`exit_code: 1`).
  - Pre-existing/environment failure: `test/features/shell/app_shell_test.dart` (`Phone Side Navigation Shell Tests Production PlayerScreen does NOT display bottom navigation bar`) failed with `Exception: MediaKit.ensureInitialized must be called before using any API from package:media_kit` because it mounts `PlayerScreen` without a fake controller on a headless test runner.

## Completion Record
- **Status:** Complete & Merged
- **PR #54:** Squash-merged into `main` as `fd871e4` (14/14 CI checks passed on `dd0c4bb`).
- **PR #57:** Published Android/Fire TV production release **`1.4.18` (`versionCode 167`)** and squash-merged `updates/version_registry.json` into `main` as `16d2c09` (14/14 CI checks passed).
- **Full Walkthrough:** See [`WALKTHROUGH_FIRE_TV_FOCUS_AND_HLS_SUBTITLES.md`](WALKTHROUGH_FIRE_TV_FOCUS_AND_HLS_SUBTITLES.md).
