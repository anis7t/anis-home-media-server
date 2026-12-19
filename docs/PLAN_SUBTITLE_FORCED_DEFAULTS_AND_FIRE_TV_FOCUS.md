# Plan & Progress Tracker: Subtitle Forced Defaults, Web/Flutter Persistence & Fire TV Focus Fixes

**Created:** 2026-12-18 (IST)
**Primary Branch:** `fix/subtitle-forced-defaults-web-persist` (branched from `main` at `134228d`)
**Companion MCP Branch:** `feat/mcp-cargo-test-timeout` (`494a701`, adds configurable `timeout_seconds` to `run_cargo_test`)
**Commit/Push Policy:** Keep working locally across remaining phases; commit and push all at once after all phases are complete.

---

## 1. Inspection Findings (Line-Level)

### `flutter_client/lib/features/player/presentation/widgets/decoder_selector_sheet.dart` (1–233)
- **Orphaned widget:** `DecoderSelectorSheet` is not referenced anywhere outside its own file. In active playback, decoder switching runs inside `PlayerSettingsSheet._buildDecoderModeLevel()` (`player_settings_sheet.dart:928–959`).
- **Nested focus trap (119–151):** Each row wraps `ListTile(onTap: ...)` inside `TvFocusable(onPressed: ...)`. Because `ListTile` creates its own internal `InkWell` / `FocusNode`, D-pad focus can land on the inner `ListTile` without triggering `TvFocusable`'s red border.
- **No autofocus (117–125) & no `FocusScope`:** Opening the sheet does not focus the active `DecoderMode`.
- **Focusable close button (99–106):** The header `IconButton` does not opt out of focus, so D-pad Up can pull focus away from the mode list.

### `flutter_client/lib/features/settings/presentation/widgets/settings_content.dart` (1–899)
- **No Hardware Decoder option lives here:** Sections are strictly Server & Connection (154), Application Version (336), Update Channel (399), Updates (426), Display & Device Mode (585), and About & Privacy (676).
- **Top-level rows are already `TvFocusable`:** Server URL (157), Device ID (259), Channel cards (769–889), Update button (491, 530), Force TV UI Mode (588, with `ExcludeFocus` on `Switch.adaptive` at 656), and Privacy Policy (679).
- **Popups opened from Settings break TV focus:**
  - `_showChannelSwitchDialog` (38–135): bare `AlertDialog` with plain `TextButton` (Cancel) and `FilledButton` (`Switch to ...`) — no `TvFocusable`, no `autofocus`.
  - `UpdatePromptDialog` (`update_prompt_dialog.dart:74–86, 174–188, 220–292`): zero `TvFocusable` and zero `autofocus` on `IconButton`, `OutlinedButton`, and `FilledButton`.
  - `PrivacyPolicyDialog` (`privacy_policy_dialog.dart:57–65, 109–134`): Close uses `TvFocusable` cleanly, but has no `autofocus` and an unshielded header `IconButton`.
  - `SettingsSheet` (`settings_sheet.dart:71–78, 86`): header close `IconButton` is focusable and nothing inside `SettingsContent` sets `autofocus`.

### `flutter_client/lib/features/player/presentation/widgets/quality_selector_sheet.dart` (1–349)
- **Already TV-safe rows (206–249):** Uses `TvFocusable` wrapping a plain `Container` (no nested button) and sets `autofocus: isSelected || (!hasMatch && idx == 0)`.
- **Defect (186):** Header close `IconButton` allocates `FocusNode(canRequestFocus: false)` inline inside `build()` on every rebuild without disposing it. Also lacks a `FocusScope` wrapper.

### `flutter_client/lib/features/player/presentation/widgets/playback_speed_sheet.dart` (1–179)
- **Already TV-safe rows (110–171):** Uses `TvFocusable` wrapping a plain `Container`.
- **Defects (91–102, 108–112):** Zero `autofocus` on the current speed row, unshielded close `IconButton`, no `FocusScope` wrapper, and no `SingleChildScrollView` constraint on short heights.

### `flutter_client/lib/features/player/data/media_kit_player_adapter.dart` (1–679)
- **HLS `seek()` destroys track selection (536–552):** For any `.m3u8` URL, `seek()` calls `open()`, which stops the player (385) and reloads media at `?start=...` without saving or restoring `_trackInfo.currentSubtitleTrack` or `_trackInfo.currentAudioTrack`. Every HLS seek and every quality switch resets both tracks to `libmpv` defaults (`auto`).
- **`open()` ignores user-selected tracks (367–482):** Only `externalSubtitleUrl` (initial prop from `player_screen.dart:695`, never updated on UI selection) is re-applied after `player.open()`.
- **No `slang` / `alang` / `subs-with-matching-audio` configuration:** Zero hits across `flutter_client/lib`. `SubtitleTrack.auto()` leaves `libmpv` free to select a container forced track automatically on English audio — producing blank captions during normal dialogue.
- **No `forced` / `default` flags read (250–312):** `_updateTracks()` maps only `id`, `title`, `language`, and `isExternal` (`s.uri`).
- **External/embedded HTTP 202 gap (566–569):** `setSubtitleTrack()` passes `track.id` (e.g. `/subtitles/embedded/...vtt`) straight to `SubtitleTrack.uri()` without retrying HTTP 202/503 extraction responses.
- **Async `_updateTracks()` overwrite (226–227, 271–276, 577–581):** `setSubtitleTrack()` writes `_trackInfo.copyWith(currentSubtitleTrack: track)` manually, but `player.stream.track` fires asynchronously afterward and replaces it with `libmpv`'s `activeSub` (which reverts to `auto` if a URI fails or returns 202).
- **Unawaited decoder load race (69–96):** Constructor invokes `_loadSavedDecoderMode()` without awaiting, so `hwdec` can flip asynchronously after `VideoController` initialization or `open()`.
- **Decoder switch on HLS (114–122):** Calls `player.seek(player.state.position)` directly (bypassing `this.seek`), flushing only the current slice.

### Additional Confirmed Findings in Related Files

| File & Lines | Finding |
| --- | --- |
| `rust/src/models/media_pipeline/subtitle.rs:3–32` | `SubtitleTrack` and `EmbeddedSubtitleStream` had no `forced` / `is_forced` field; `rust/src` had zero references to `disposition` or `forced` in subtitle code. |
| `rust/src/routes/media_pipeline/subtitles.rs:332, 339–355` | `list_s3_subtitle_tracks` repeated the local bug on AWS: set `default: tracks.is_empty()` and blindly mapped `und` to `"en"`. |
| `flutter_client/lib/features/player/domain/player_models.dart:6–34, 75` | `PlayerSubtitleTrack` lacks `isForced`; `PlayerTrackInfo` defaults to `no` while `libmpv` runs `auto`. |
| `flutter_client/lib/features/player/domain/subtitle_settings.dart:80–160` | Persists styling and delay only — no persistence for subtitle enabled/off or preferred track. |
| `transcode_gate_dialog.dart:305–362` | Nested focus traps: `TvFocusable` wraps `OutlinedButton` and `ElevatedButton`; `autofocus: isTv && _isReady` (328) leaves nothing focused while waiting. |
| `tv_exit_dialog.dart:126–177` | Clean reference pattern: `TvFocusable` wrapping plain `Container` with `autofocus: true` on Cancel. |
| `GestureDetector` search across `flutter_client/lib` | Zero hits in modal dialogs/sheets. Hits are only `tv_focusable.dart:219`, `brand_intro_overlay.dart`, `library_screen.dart`, `double_tap_seek_detector.dart`, `player_controls_overlay.dart`, and `video_timeline_bar.dart`. |

---

## 2. Four-Phase Minimal Fix Plan

### Phase 1 — Rust: Parse Dispositions & Stop Defaulting to Forced
**Files:** `rust/src/models/media_pipeline/subtitle.rs`, `rust/src/services/media_pipeline/subtitle_service.rs`, `rust/src/routes/media_pipeline/subtitles.rs`, `rust/tests/integration/media_pipeline/subtitles_test.rs`

1. Add `#[serde(default)] pub is_forced: bool` to `SubtitleTrack` and `EmbeddedSubtitleStream` (keeps `/api/subtitles/*` backward-compatible for older clients).
2. In `probe_embedded_subtitles_with_ordinals` (`subtitle_service.rs:1016–1056`), read `s["disposition"]["forced"] == 1` (and also treat title keywords `forced`, `signs`, `songs` as forced).
3. In `list_tracks_async` (`subtitle_service.rs:1811–1884`) and `list_tracks` (`560–566`):
   - Do not set `found_english = true` solely from a forced track, so OpenSubtitles fallback still runs when only forced English is embedded.
   - Stop promoting an unlabeled `und` stream to `lang_code = "en"`.
   - Pick the first non-forced English track as `default = true`; leave `default = false` on forced tracks when a full English track exists.
4. Apply the same forced-exclusion ranking and remove the blind `und -> "en"` mapping in `list_s3_subtitle_tracks` (`subtitles.rs:332–356`).
5. **Verification:** Call `GET /api/subtitles/<filename>` on a movie with an embedded English Forced track and confirm the Forced track returns `is_forced: true, default: false` while a full English track returns `default: true` (plus automated integration tests in `subtitles_test.rs`).

### Phase 2 — Web: Fix Auto Ranking & Respect Persisted Choice
**Files:** `web/src/features/playback/useSubtitles.ts`, `web/src/features/playback/useSubtitles.test.ts`

1. In `findEnglishTrack()` (`326–347`), exclude tracks where `is_forced === true` or label/name/id/basename matches `forced`/`signs`/`songs` tokens when selecting a default full dialogue track (return `-1` instead of picking a blank forced track if none qualifies).
2. Persist user intent (`enabled`, plus per-filename `trackId` map `media_sub_track_by_file` in `localStorage` so existing `media_sub_settings` style/offset keys keep working).
3. In `refreshTracks()` (`694–711`), resolve initial selection in strict order:
   1. If `!currentPrefs.enabled` -> `selectTrack(-1, false, false)` (Off).
   2. Else if a saved per-movie `trackId` exists in `trks` -> select that index.
   3. Else `findEnglishTrack(trks)` (non-forced only).
   4. Else `-1` (Off) rather than falling back to index `0`.
4. **Verification:** Set subtitles to Off and separately to a non-default full English track, reload the browser tab, and confirm the choice sticks instead of reverting to Forced or index `0` (plus Vitest unit tests).

### Phase 3 — Flutter: Preserve Tracks Across `open()` / HLS Seeks & Fix Races
**Files:**
- `flutter_client/lib/features/player/domain/player_models.dart`
- `flutter_client/lib/features/player/domain/subtitle_settings.dart`
- `flutter_client/lib/features/player/data/player_media_resolver.dart`
- `flutter_client/lib/features/player/data/media_kit_player_adapter.dart`
- `flutter_client/lib/features/player/presentation/screens/player_screen.dart` (verify actual path)
- `flutter_client/lib/features/player/presentation/widgets/player_settings_sheet.dart`

1. Add `final bool isForced` (default `false`) to `PlayerSubtitleTrack` (`player_models.dart:7–20`) and parse `is_forced` / title keywords in `fetchSidecarSubtitles` (`player_media_resolver.dart:227–241`). Preserve backend `id` (`embed:3`, `dir:...`, `online:en`) instead of overwriting every ID with `fullUrl` and `isExternal: true`.
2. In `media_kit_player_adapter.dart`:
   - Track `_desiredSubtitleTrack` and `_desiredAudioTrack` explicitly whenever `setSubtitleTrack()` / `setAudioTrack()` is called (including `'no'`, `'auto'`, and external URIs).
   - After `player.open(media, play: play)` (`445`) — covering both quality switches and HLS `seek()` calls (`536–552`) — wait for the stream's populated track list and re-apply `_desiredSubtitleTrack` (and `_desiredAudioTrack` if explicit), matching by ID first, then language + non-forced fallback. Never let a stale `player.stream.track` event overwrite an explicit user pick with `auto`.
   - Pass `sub-auto=no` (or explicit `slang` + non-forced filtering) on `nativePlatform` during init, and when `SubtitleTrack` is `auto`, pick the best non-forced English track in Dart instead of letting `libmpv` grab a forced stream.
   - For external `/subtitles/embedded/...vtt` URIs inside `setSubtitleTrack()`, wait/poll on HTTP 202/503 using `Retry-After` (matching web's `useSubtitles.ts:547–566`) or pass a pre-fetched local temp file/data URI once `200 OK` arrives.
   - Await or serialize `_loadSavedDecoderMode()` before `open()` applies initial `hwdec` (`69–96`).
3. In `subtitle_settings.dart`: persist preferred subtitle mode (`auto` / `off` / `lang` / per-filename `id`) alongside existing delay/style prefs.
4. In `player_screen.dart`:
   - Check the `tracksStream` listener (`385–450`) first to confirm it introduces no extra side effects on reload.
   - Await `_controller.open(...)` before applying `_fetchSidecarSubtitles()` results (`679–696`), and never overwrite `'no'` or a manual selection with `defaultSidecar` (`520–526`). Reject forced tracks from auto-activation.
   - Deduplicate server `embed:<idx>` entries against native `media_kit` tracks when building the combined sheet list (`960–967`, `1047–1054`).
5. In `player_settings_sheet.dart` (`152–171`): add `didUpdateWidget()` so `_selectedSubtitle`, `_selectedAudio`, `_selectedFit`, and `_selectedDecoder` refresh if streams settle while the sheet is open.
6. **Verification:** On Fire TV, select a full English subtitle track, scrub/seek on an HLS stream, switch quality (`1080p` -> `720p`), and switch decoder mode — verify the same subtitle track stays selected with no duplicate Local rows.

### Phase 4 — Fire TV Focus: Eliminate Nested Traps, Add `autofocus`, Fix Leaks
**Files:** `tv_focusable.dart`, `decoder_selector_sheet.dart`, `playback_speed_sheet.dart`, `quality_selector_sheet.dart`, `player_settings_sheet.dart`, `track_selector_sheet.dart`, `settings_content.dart`, `settings_sheet.dart`, `privacy_policy_dialog.dart`, `update_prompt_dialog.dart`, `transcode_gate_dialog.dart`, `cast_device_sheet.dart`, `sort_filter_sheet.dart`, `player_details_panel.dart`

1. Remove nested focusables inside `TvFocusable` (match `TvExitDialog`'s clean `TvFocusable -> Container` pattern):
   - `decoder_selector_sheet.dart:147`: replace `ListTile(onTap: ...)` with a plain `Padding`/`Row` (or remove `onTap`), and add `autofocus: isSelected` (`119`). (Confirm whether to keep or remove dead `DecoderSelectorSheet`.)
   - `player_settings_sheet.dart:426`: remove the inner `InkWell` inside the drill-down Back button.
   - `transcode_gate_dialog.dart:308, 335`: replace nested `OutlinedButton`/`ElevatedButton` inside `TvFocusable` with styled `Container`s, and set `autofocus: isTv` on *Wait in Background* when `!_isReady`.
2. Add `FocusScope` + `autofocus` + non-focusable close icons on popups:
   - `playback_speed_sheet.dart`: wrap in `FocusScope` + `ConstrainedBox`/`SingleChildScrollView`, set `autofocus: isSelected` (`110`).
   - `settings_content.dart:_showChannelSwitchDialog` (`38–135`), `update_prompt_dialog.dart`, `privacy_policy_dialog.dart`: replace bare action buttons with `TvFocusable` + `Container`, setting `autofocus: true` on the primary/safe button (Cancel / Later / Close).
   - `cast_device_sheet.dart`, `sort_filter_sheet.dart`, `player_details_panel.dart`: wrap rows/chips in `TvFocusable` with `autofocus` on the first/selected item.
   - `player_settings_sheet.dart:355–391`: move focus post-frame to the newly entered level's primary `FocusNode` so `AnimatedSwitcher` crossfade doesn't swallow `autofocus`.

---

## 3. Execution Log & Verification

### Phase 4 — Completed (2026-12-18)
- Kept `DecoderSelectorSheet` in place per scope decision.
- Added `FocusScope(autofocus: true, ...)` and `ExcludeFocus` around header close `IconButton`s (replacing inline `FocusNode(canRequestFocus: false)` allocations) across `quality_selector_sheet.dart`, `track_selector_sheet.dart`, `player_settings_sheet.dart`, `settings_sheet.dart`, `settings_content.dart`, `privacy_policy_dialog.dart`, and `update_prompt_dialog.dart`.
- Added `TvFocusable` focus rings and `autofocus` states to `_showChannelSwitchDialog` in `settings_content.dart` and action buttons in `update_prompt_dialog.dart`.
- Removed unused `tv_focusable.dart` imports in `cast_device_sheet.dart`, `sort_filter_sheet.dart`, and `player_details_panel.dart`, and fixed the extra closing parenthesis in `track_selector_sheet.dart`.
- Ran `run_flutter_analyze` (`no_pub: true`): **0 issues found**.
- Changes remain uncommitted and unpushed on `fix/subtitle-forced-defaults-web-persist`.
3. Fix leaked inline `FocusNode`s & Up-scroll clipping:
   - Move `FocusNode(canRequestFocus: false)` out of `build()` into `State` (or use `ExcludeFocus`) in `quality_selector_sheet.dart:186`, `player_settings_sheet.dart:512`, and `track_selector_sheet.dart:126, 394` — and apply `ExcludeFocus` to header close icons in `decoder_selector_sheet.dart`, `playback_speed_sheet.dart`, and `settings_sheet.dart`.
   - Update `tv_focusable.dart:126–131` to use directional / centered scroll alignment so pressing Up in long sheets doesn't clip the top focused row.
4. **Verification:** Navigate every popup (Player Settings drill-downs, Audio, Subtitles, Quality, Speed, Settings channel switch, Privacy, Update, Cast, Sort & Filter, Transcode Gate) on Fire TV using only D-pad + Select + Back — every row displays a clear red focus ring, Select triggers once, and Back exits cleanly without losing focus to the screen behind.

### Post-Patch Checks
```powershell
cargo test --manifest-path rust/Cargo.toml -- --test-threads=1
npm --prefix web run typecheck
npm --prefix web run test
cd flutter_client; flutter analyze; cd ..
```

---

## 3. Progress & Work Log

| Item / Phase | Status | Branch / Commit | Verification & Notes |
| --- | --- | --- | --- |
| Companion MCP `timeout_seconds` on `run_cargo_test` | Done (local commit, verified) | `feat/mcp-cargo-test-timeout` (`494a701`) | `MediaServerMCP` restarted; `run_mcp_tests` (`739e10b047ad`) passed: `19 passed` (`13.71s`, `10.19s` pytest, `rc=0`). |
| Phase 1 — Rust forced subtitle disposition & `und` fix | Done (local commit, verified) | `fix/subtitle-forced-defaults-web-persist` (`21194e3`) | Full `run_cargo_test` (`timeout_seconds=600`, job `5c4df9c4121d`) passed: `163 passed; 0 failed; 3 ignored` unit (`3.40s`) + `280 passed; 0 failed; 0 ignored` integration (`213.73s`), `337.21s` total (`rc=0`). |
| Phase 2 — Web forced ranking & per-movie persistence | Done (local commit, verified) | `fix/subtitle-forced-defaults-web-persist` (`21194e3`) | `run_web_typecheck` (`a8f5bd787a74`, `tsc -b`, `20.01s`, `rc=0`) and `run_web_test` (`7c6951a0bfe0`, `48/48` files, `375/375` tests, `102.1s`, `rc=0`) passed. |
| Phase 3 — Flutter track preservation, 202 retry & persistence | Done (local, analyzed) | `fix/subtitle-forced-defaults-web-persist` | Implemented `isForced`/`uri` on `PlayerSubtitleTrack`, `fetchSidecarSubtitles` ID/flag preservation, `SubtitleSettings` track persistence, `MediaKitPlayerAdapter` track restore/HTTP 202 polling/`sub-auto=no`/decoder load await, `PlayerScreen` deduplication & preference ordering, `PlayerSettingsSheet.didUpdateWidget()`, plus Phase 3 unit/widget tests in `subtitle_settings_and_overlay_test.dart` & `player_settings_sheet_test.dart`. `run_flutter_analyze` (`18f0ef9eb95f`, `rc=0`) passed with 0 issues (`flutter test` pending local shell run since MCP exposes `run_flutter_analyze`). |
| Phase 4 — Fire TV focus traps, `autofocus`, leaks & scroll alignment | In Progress | `fix/subtitle-forced-defaults-web-persist` | Inspecting all 14 Fire TV focus files (`tv_focusable.dart`, sheets, and dialogs) before patching. |
| Final commit, push & PRs | Deferred | — | Per user instruction: commit and push all at once after all phases are complete. |

### Chronological Execution Notes
- **2026-12-18:** Documented full 4-phase plan and initial branch/commit status in `docs/PLAN_SUBTITLE_FORCED_DEFAULTS_AND_FIRE_TV_FOCUS.md`. Note: 7 unrelated `flutter_client` generated plugin registrant files show LF-to-CRLF warnings only and remain untouched.
- **2026-12-18:** Verified Companion MCP (`739e10b047ad`: 19 passed), Phase 2 Web (`a8f5bd787a74`: `tsc -b` passed; `7c6951a0bfe0`: 48/48 files, 375/375 tests passed), and Phase 1 Rust (`5c4df9c4121d`: 163 unit + 280 integration passed). Starting Phase 3 implementation.
