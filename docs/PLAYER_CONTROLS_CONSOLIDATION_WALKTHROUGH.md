# Walkthrough: Unified Player Controls, Multi-Level Gear Menu, Quality Tier Renaming & Live Verification

## 1. Summary of Deliverables
All approved changes from [PLAYER_CONTROLS_CONSOLIDATION_PLAN.md](file:///e:/MediaServer/docs/PLAYER_CONTROLS_CONSOLIDATION_PLAN.md) have been implemented across both the **React 19 Web App** (`web/`) and the **Flutter Android / Android TV App** (`flutter_client/`), and verified via automated test suites, live browser testing against `http://127.0.0.1:8000`, and live wireless ADB testing on `192.168.1.4:5555` (`I2217`, `1080x2400`).

---

## 2. Web App Changes (`web/`)
### Modified & Added Files
- [PlayerPage.tsx](file:///e:/MediaServer/web/src/features/playback/PlayerPage.tsx)
- [PlayerSettingsMenu.tsx](file:///e:/MediaServer/web/src/features/playback/PlayerSettingsMenu.tsx) *(new)*
- [QualitySelectorModal.tsx](file:///e:/MediaServer/web/src/features/playback/QualitySelectorModal.tsx)
- [playbackLabels.ts](file:///e:/MediaServer/web/src/features/playback/playbackLabels.ts) *(new)*
- [index.css](file:///e:/MediaServer/web/src/index.css)
- Tests: [PlayerPage.test.tsx](file:///e:/MediaServer/web/src/features/playback/PlayerPage.test.tsx), [PlayerSettingsMenu.test.tsx](file:///e:/MediaServer/web/src/features/playback/PlayerSettingsMenu.test.tsx), [QualitySelectorModal.test.tsx](file:///e:/MediaServer/web/src/features/playback/QualitySelectorModal.test.tsx), [ShortcutsModal.test.tsx](file:///e:/MediaServer/web/src/features/playback/ShortcutsModal.test.tsx)

### Key Improvements
- **Zero Top-Right Icons**: Removed the floating top-right `#full` fullscreen button from `PlayerPage.tsx`.
- **Single-Row Bottom Bar & Rightmost Fullscreen**: Consolidated bottom controls into a single `flex-nowrap` row with `#full` strictly rightmost across all screen sizes (`320px` mobile, `768px` tablet, `1280px+` desktop, and `#shell:fullscreen`). Kept **Speed** (`#speed`), **Quality** (`#qualityBtn`), and **Cast** (`#castBtn`, positioned just left of Gear) outside the Gear menu, while gating secondary transport/volume controls cleanly across breakpoints so nothing wraps or overflows.
- **Lowered Mobile Seekbar**: Eliminated multi-row control wrapping on mobile, placed a compact elapsed/total time row above the seekbar below `640px`, and tightened mobile `#controls` padding (`px-2.5 pt-1.5 pb-1.5 sm:p-5`, `mb-1 sm:mb-2.5`) with ≥44×44px coarse-pointer hit targets (`::after` pseudo-elements without overlapping neighbors).
- **Modern Multi-Level Gear (`⚙`) Menu (`PlayerSettingsMenu.tsx`)**: Implemented using **Modern Web Guidance** (`menu`, `viewport-aware-dropdowns`, `form-factor-adaptation`, `slider`) with Popover API, CSS Anchor Positioning + `@supports not (position-area: block-end)` viewport-clamped fallback, keyboard navigation (`Esc` backs up a level or closes, Arrow/`Home`/`End`/`Tab`), and shell pointer/click guards so dismissing the menu never accidentally toggles play/pause.
  - Submenus: **Aspect Ratio** (`Fit` default [`contain`], `Fill / Cover`, `16:9`, `4:3`, `Stretch` [`fill`], persisted to `media_aspect_mode`), **Audio Channel / Track** (HLS.js `audioTracks` + lazy Web Audio `Auto (Original)` / `Stereo` / `Mono` with safe fallback), **Subtitles** (quick CC toggle + full Subtitle Settings), and **Playback Tools** (`PiP`, `Stats for Nerds`, `Shortcuts`).
- **Quality Tier Labels**: Updated display labels to `2160p (4K UHD)`, `1440p (2K QHD)`, `1080p (FHD)`, and `720p (HD)` while preserving `Auto (Adaptive)` and `Direct Play (Source)`.

---

## 3. Flutter Android & TV App Changes (`flutter_client/`)
### Modified & Added Files
- [player_controls_overlay.dart](file:///e:/MediaServer/flutter_client/lib/features/player/presentation/widgets/player_controls_overlay.dart)
- [player_settings_sheet.dart](file:///e:/MediaServer/flutter_client/lib/features/player/presentation/widgets/player_settings_sheet.dart) *(new)*
- [player_screen.dart](file:///e:/MediaServer/flutter_client/lib/features/player/presentation/screens/player_screen.dart)
- [player_key_dispatcher.dart](file:///e:/MediaServer/flutter_client/lib/features/player/presentation/widgets/player_key_dispatcher.dart)
- [quality_option.dart](file:///e:/MediaServer/flutter_client/lib/features/player/domain/quality_option.dart)
- [quality_selector_sheet.dart](file:///e:/MediaServer/flutter_client/lib/features/player/presentation/widgets/quality_selector_sheet.dart)
- [player_models.dart](file:///e:/MediaServer/flutter_client/lib/features/player/domain/player_models.dart)
- Tests: `flutter_client/test/features/player/` (`player_controls_3c_test.dart`, `tv_player_pass2_test.dart`, `tv_player_screen_test.dart`, `quality_option_test.dart`, `quality_selector_sheet_test.dart`, `player_settings_sheet_test.dart`)

### Key Improvements
- **Zero Top-Right Icons**: Removed top-right Cast and Aspect Ratio `IconButton`s from the overlay header.
- **No Horizontal Overflow & Rightmost Fullscreen (Mobile + TV)**: Consolidated bottom bar to Left (`Replay` [hidden `<360dp` on mobile], `Play/Pause`, `Mute`, desktop/tablet Volume slider) and Right (`Speed`, `Quality` inside `Expanded`/`FittedBox(scaleDown)`, `Cast` outside Gear when `!isTv`, `Gear (⚙)`, and `Fullscreen` strictly rightmost on both mobile and TV with ≥40dp tappable bounds and zero overflow down to `320dp`).
- **Modern Multi-Level Gear (`⚙`) Sheet (`PlayerSettingsSheet`)**: Dark frosted-glass (`#141822`) drill-down sheet with animated transitions, back breadcrumb header, `Escape`/Back level pop, and `TvFocusable` D-pad support for **Aspect Ratio** (`Fit` default, `Fill / Crop`, `Stretch`), **Audio Tracks**, **Subtitles** (`Tracks`, `Size`, `Position`), **Decoder Mode** (`HW-DIRECT`, `HW-COMPAT`, `SW-CPU`), and **Media Info**.
- **TV D-Pad Focus**: Updated `_tvControlCount = 7` (`0: Replay`, `1: Play/Pause`, `2: Mute`, `3: Speed`, `4: Quality`, `5: Settings`, `6: Fullscreen`) and wired `keyF` + rightmost Fullscreen action on TV.
- **Quality Tier Labels**: Updated `QualitySelectorSheet` and pill badges to `2160p (4K UHD)`, `1440p (2K QHD)`, `1080p (FHD)`, `720p (HD)` (`4K UHD`, `2K QHD`, `FHD`, `HD`, `DIRECT` on compact pills).

---

## 4. Verification & Live Test Results
### Automated Suites & Builds
- **Web (`web/`)**:
  - `npm --prefix web run typecheck`: **0 errors**
  - `npm --prefix web run lint`: **0 errors**
  - `npm --prefix web run test`: **47 test files, 361 tests passed**
  - `npm --prefix web run build`: **Succeeded (2.95s)**
- **Flutter (`flutter_client/`)**:
  - `flutter analyze`: **No issues found**
  - `.\scripts\run_flutter_tests.ps1`: **460 passed, 13 skipped (`MEDIA_SERVER_LIVE_TESTS`), 0 failed**

### Live Web Browser Verification (Playwright against `http://127.0.0.1:8000`)
*(Note: Initial `768x1024` tablet run caught a `flex-nowrap` horizontal overflow and a 2-line `DIRECT PLAY` badge wrap at `360x800`; `web-player` fixed and rebuilt `web/dist/`, and `verifier` re-verified all viewports.)*
- **Desktop (`1280×720`)**: 0 top-right icons, `#full` rightmost (`right: 1236 <= 1280`), 0 overlaps, 0 console errors.
- **Tablet (`768×1024`)**: `#full` rightmost (`right: 730 <= 768`), 0 overflow.
- **Mobile Portrait (`360×800` & `375×667`)**: Single-row bottom controls, lowered seekbar, single-line `DIRECT PLAY` pill, `#full` rightmost (`338.4 <= 360` and `349 <= 375`).
- **Mobile Landscape (`800×360`) & Fullscreen (`#shell`)**: `#full` rightmost (`762 <= 800` and `1260 <= 1280`), unclipped Gear popover (`Fit` default, Audio Channel/Track, Subtitles, Playback Tools), closing Gear menu did not toggle play/pause, Quality modal labels verified.

### Live Android Phone Verification (Wireless ADB `192.168.1.4:5555`, `I2217` `1080×2400`)
- Built debug APK (`flutter build apk --debug`) and installed onto `192.168.1.4:5555`.
- **Portrait (`1080×2400`)**: 0 top-right icons; single-row bottom bar with `Fullscreen (f)` rightmost (`[948,700][1058,810]`), zero clipping or overlap.
- **Landscape Fullscreen (`2400×1080`)**: 0 top-right icons; `Exit Fullscreen (f)` rightmost (`[2241,954][2356,1069]`), clean fullscreen enter/exit.
- **Interactive Menus**: Verified Speed (`0.5×`–`2×`), Quality (`Auto (Adaptive Stream)`, `Original (Direct Play)`, `1080p (FHD)`, `720p (HD)`), Cast (`Cast to device`), and Gear (`Player Settings`) multi-level submenus (Aspect Ratio, Audio Tracks, Subtitles, Decoder Mode, Media Info).
