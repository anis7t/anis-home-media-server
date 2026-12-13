# Implementation Plan: Unified Player Controls, Multi-Level Gear Menu, Quality Tier Renaming & Responsive Mobile UX

## 1. Objective
Unify and modernize the video player controls across both the **React 19 Web App** (`web/`) and the **Flutter Android / Android TV App** (`flutter_client/`) so that:
1. **No buttons clip or overflow horizontally** on any Android phone resolution/density (fixing the unreachable rightmost Fullscreen button observed on compact/narrow phones such as `I2217` at `1080x2400` / `440 dpi`).
2. **No top-right on-screen icons remain** on either Webapp or Flutter player overlays.
3. **Icons are reduced and consolidated** cleanly on a single bottom control bar: **Quality** and **Speed** pills remain directly accessible, secondary controls (**Aspect Ratio**, **Audio Channel / Track**, **Subtitle Settings**, **Decoder Mode** [Flutter], **Cast**, **PiP** [Web], **Stats for Nerds**, **Shortcuts**) live inside a modern **multi-level Gear (`⚙`) menu**, and **Fullscreen** is strictly the **rightmost** control across **all screen sizes** (Webapp desktop/tablet/mobile, Flutter Android mobile, and Flutter Android TV).
4. **Webapp mobile seekbar vertical positioning** is lowered cleanly toward the bottom edge without multi-row control wrapping pushing it into the video canvas, and **Aspect Ratio** defaults safely to **Fit (`contain`)** with user-selectable modes inside the Gear menu.
5. **Quality tiers** are consistently labeled across both apps:
   - `2160p` → `2160p (4K UHD)`
   - `1440p` → `1440p (2K QHD)` *(confirming exact 1440p suffix in Open Decisions)*
   - `1080p` → `1080p (FHD)`
   - `720p` → `720p (HD)`

---

## 2. Scope
### In Scope
- **Webapp (`web/src/features/playback/`, `web/src/index.css`)**:
  - Remove top-right `#full` button and ensure zero top-right on-screen icons.
  - Consolidate bottom control bar so Play/Pause, Skip/Replay (adaptively compact on narrow phones), Time, Mute/Volume (slider on desktop/tablet, compact mute on phone), Speed, Quality, Gear (`⚙`), and Fullscreen (strictly rightmost) stay on a single non-wrapping row with zero horizontal clipping down to `320px`.
  - Build a modern multi-level Gear (`⚙`) menu using **Modern Web Guidance** (`menu`, `viewport-aware-dropdowns`, `form-factor-adaptation`, `slider`): Popover API + CSS Anchor Positioning (`@supports` / `@supports not` viewport-clamped fallback), keyboard arrow/`Esc`/`Tab` navigation, smooth drill-down submenus (Root → Aspect Ratio, Audio Channel/Track, Subtitles & Appearance, Tools [PiP, Cast, Stats, Shortcuts]), and ≥44×44px coarse-pointer touch targets without adjacent hit-box overlap.
  - Add Aspect Ratio modes (`Fit` [default, `object-contain`], `Fill` [`object-cover`], `16:9`, `4:3`, `Stretch` [`object-fill`]) with clean container sizing (no forced `aspect-video` clipping/stretching when toggled) and persisted preference.
  - Add Web Audio Channel / Track submenu: expose HLS.js `audioTracks` when multiple audio streams are present, plus Web Audio API channel routing (`Auto (Original)`, `Stereo Downmix`, `Mono`) when CORS/media pipeline permits (graceful fallback when unavailable).
  - Lower mobile seekbar placement by removing multi-row wrap inflation and tightening mobile `#controls` bottom padding and seekbar margin.
  - Rename quality tier display labels (`2160p (4K UHD)`, `1440p (2K QHD)`, `1080p (FHD)`, `720p (HD)`) in `QualitySelectorModal` and badge formatting.
  - Update unit tests (`PlayerPage.test.tsx`, `PlayerSeekbar.test.tsx`, `ShortcutsModal.test.tsx`, plus new Gear menu & Aspect Ratio tests).

- **Flutter Android / TV (`flutter_client/lib/features/player/`)**:
  - Remove top-right Cast and Aspect Ratio `IconButton`s from `PlayerControlsOverlay` header (leaving only Back + Title/Subtitle in top-left, zero top-right icons).
  - Refactor bottom control row so left/right groups never overflow horizontally on any phone width/DPI: keep Replay/Play/Pause/Mute on left (with adaptive compact spacing/hiding on ultra-narrow widths if needed), and on the right keep **Speed**, **Quality**, **Gear (`⚙`)**, and **Fullscreen** strictly **rightmost** (pinned outside any shrinking/flexible spacer).
  - Enable rightmost Fullscreen button for **both mobile and TV** (`isTv` toggles immersive/system fullscreen or aspect-fit immersive state cleanly while preserving D-pad `tvFocusedControlIndex` navigation and Back button behavior).
  - Create a modern multi-level **Player Settings Sheet** (`PlayerSettingsSheet` — drill-down root menu → Aspect Ratio, Audio Tracks, Subtitles [Tracks/Size/Position], Decoder Mode, Cast, Media Details) triggered by the Gear (`⚙`) button, fully supporting touch and TV D-pad focus.
  - Rename quality tier display labels in `QualitySelectorSheet` and badge helpers (`2160p (4K UHD)`, `1440p (2K QHD)`, `1080p (FHD)`, `720p (HD)`).
  - Update TV focus index mapping (`_tvControlCount` and `_triggerTvControlAction`) and Flutter widget/unit tests (`flutter_client/test/features/player/`).

### Out of Scope
- Changing Rust backend `/api/*` JSON contracts or `quality` slugs (`2160p`, `1440p`, `1080p`, `720p`) — guarded by `scripts/probe_android_api.py` and existing HLS directories.
- Changing non-player pages (Library, Home, Details, Settings) or the Brand Opening Sequence.
- Modifying FFmpeg transcode pipelines or server-side audio downmixing.

---

## 3. Current State & Constraints
- **Webapp (`PlayerPage.tsx`, `PlayerSeekbar.tsx`, `index.css`)**:
  - `#full` is rendered at `absolute top-3 right-3 sm:top-5 sm:right-5`.
  - Bottom controls bar uses `flex flex-wrap` with 12+ controls (`play`, `restartBtn`, `skipBackBtn`, `skipForwardBtn`, `time`, `mute`, `volume`, `volumePercent`, `speed`, `qualityBtn`, `ccMergedPill`, `pipBtn`, `castBtn`, `nerdStatsBtn`, `shortcutsBtn`), causing multi-row wrapping on mobile that pushes `#seekTrack` upward into the video area.
  - Legacy aspect ratio logic was previously stripped (`localStorage.removeItem('media_aspect_mode')`), and `<video>` uses `aspect-video w-full`.
  - Duplicate `.seek-track` CSS blocks exist in `web/src/index.css` (lines 277–510 and 1476–1795); we must consolidate/keep them clean without breaking desktop or mobile previews.
- **Flutter (`player_controls_overlay.dart`, `player_screen.dart`, `quality_selector_sheet.dart`)**:
  - Top bar renders Cast and Aspect Ratio icons on top-right (`!widget.isTv`).
  - Bottom `Row` packs Replay, Play/Pause, Mute, Speed, Quality, Decoder (`HW`), Audio, Subtitles, Aspect Ratio (`isTv`), and Fullscreen (`!isTv`) with no overflow protection, pushing Fullscreen off-screen on narrower phone layouts.
  - `tvControlCount` is hardcoded to `9` in `player_screen.dart` and `PlayerKeyDispatcher`.
- **Connected Test Targets**:
  - Wireless ADB phone attached: `192.168.1.4:5555` (`I2217`, `1080x2400`, `440 dpi`).
  - Local server/frontend can be verified live in Chrome DevTools (`inspect-in-devtools`) at desktop, tablet, and mobile viewports plus fullscreen.
- **Guardrails**:
  - `AGENTS.md` 0.2: 100% Rust + React + PostgreSQL + Flutter; no API contract breaks.
  - `GEMINI.md` §4 & §9: Video viewport clamping, `#shell` isolation, modal portaling / no ancestor `transform` traps, no lingering background test processes.
  - `native_swarm`: Execute implementation via `/swarm` with isolated `workspace:"share"` workers (`web-player`, `flutter-player`) and a `verifier` worker (`workspace:"inherit"`).

---

## 4. Prerequisites & Safety Checks
1. Verify clean build/test baseline before editing (`npm --prefix web run test`, `flutter analyze`).
2. Confirm wireless ADB connectivity (`adb -s 192.168.1.4:5555 get-state`) and local Rust/React server availability (`http://127.0.0.1:8000`) prior to live verification.
3. Ensure no existing `localStorage` or `SharedPreferences` keys cause regressions (migrate/preserve safely; default Web Aspect Ratio to `'fit'`).

---

## 5. Step-by-Step Plan

### Phase A — Swarm Setup & Parallel Implementation
Spawn a `/swarm` (`title: "Unified Player Controls & Gear Menu"`) with:
- **`web-player` (`workspace:"share"`)**:
  1. **Web Multi-Level Gear Menu (`web/src/features/playback/PlayerSettingsMenu.tsx`)**:
     - Implement a modern frosted-glass multi-level popover menu (`Root` ↔ `Aspect Ratio`, `Audio Channel / Track`, `Subtitles`, `Tools`) following Modern Web Guidance (`menu`, `viewport-aware-dropdowns`, `form-factor-adaptation`).
     - Support native Popover + CSS Anchor Positioning with `@supports not (position-area: block-end)` viewport-clamped fallback so it works cleanly in both normal and fullscreen `#shell` modes without clipping on 320px–2560px viewports.
     - Keyboard accessible (`Esc` backs up one level or closes, Arrow keys move items, `Tab` exits cleanly) and click-outside/backdrop-safe (opening/closing menu never accidentally toggles video play/pause).
  2. **Web Controls Consolidation, Mobile Seekbar & Aspect Ratio (`PlayerPage.tsx`, `PlayerSeekbar.tsx`, `web/src/index.css`)**:
     - Remove top-right `#full` button and move Fullscreen strictly rightmost on the bottom control bar across all screen sizes.
     - Keep `Play/Pause`, `Mute` (volume slider hidden on narrow mobile `< 640px` or collapsed cleanly), `Time`, `Speed`, `Quality`, `Gear (⚙)`, and `Fullscreen` on a **single non-wrapping bottom row**; compact or move secondary transport/tool buttons so nothing wraps or clips on mobile (`320px–430px`).
     - Lower mobile seekbar vertical position by reducing bottom overlay padding (`p-2 pb-1.5 sm:p-4`) and gap between seekbar and controls (`mb-1 sm:mb-2.5`), while keeping ≥44×44px touch hit targets on coarse pointers without overlapping adjacent buttons.
     - Implement Aspect Ratio state (`fit` [default = `contain`], `fill` [`cover`], `16-9`, `4-3`, `stretch` [`fill`]) applied cleanly to `<video>` + `#shell` without breaking `NerdStatsHud` or fullscreen layout.
     - Implement Audio Channel / Track handling (HLS.js `audioTracks` switcher + Web Audio channel router `Auto` / `Stereo` / `Mono` with safe fallback if `createMediaElementSource` is unavailable or already attached).
     - Rename quality tier labels in `QualitySelectorModal.tsx` (`2160p (4K UHD)`, `1440p (2K QHD)`, `1080p (FHD)`, `720p (HD)`).
     - Update and add Vitest tests (`PlayerPage.test.tsx`, `ShortcutsModal.test.tsx`, `QualitySelectorModal.test.tsx`, `PlayerSettingsMenu.test.tsx`).

- **`flutter-player` (`workspace:"share"`)**:
  1. **Flutter Multi-Level Gear Settings Sheet (`flutter_client/lib/features/player/presentation/widgets/player_settings_sheet.dart`)**:
     - Build a sleek dark frosted multi-level drill-down sheet (`Root` ↔ `Aspect Ratio`, `Audio Tracks`, `Subtitles`, `Decoder Mode`, `Cast`, `Media Info`) with animated level transitions, back breadcrumb header, and full D-pad `TvFocusable` support.
  2. **Flutter Controls Overlay & Screen Integration (`player_controls_overlay.dart`, `player_screen.dart`, `quality_selector_sheet.dart`, `player_key_dispatcher.dart`)**:
     - Remove top-right Cast and Aspect Ratio icons from the top header (zero top-right on-screen icons).
     - Streamline bottom control bar: `Replay` (hidden only on ultra-narrow `< 360px` portrait if needed, or compact), `Play/Pause`, `Mute` (+ desktop/tablet Volume slider), `Spacer`, `Speed` pill, `Quality` pill, `Gear (⚙)` icon button, and `Fullscreen` icon button strictly **rightmost** on **both mobile and Android TV**.
     - Guarantee zero `RenderFlex` overflow on narrow/scaled phones (`320dp–412dp` width) using responsive constraints / `Flexible` / minimum spacing so Fullscreen is always visible and tappable (≥44dp touch area).
     - Update TV focus count & `_triggerTvControlAction` indices for the consolidated control bar (`Replay`, `Play/Pause`, `Mute`, `Speed`, `Quality`, `Settings (Gear)`, `Fullscreen`).
     - Update `QualitySelectorSheet` and badge formatting to display `2160p (4K UHD)`, `1440p (2K QHD)`, `1080p (FHD)`, `720p (HD)`.
     - Update/add widget tests in `flutter_client/test/features/player/` verifying narrow-phone visibility of Fullscreen, zero top-right icons, TV focus navigation, and multi-level Gear menu interactions.

### Phase B — Integration, Automated Suites & Live Device/Browser Verification
- **`verifier` (`workspace:"inherit"` after merging `web-player` and `flutter-player` changes)**:
  1. **Static & Unit Checks**:
     - `npm --prefix web run typecheck`, `npm --prefix web run lint`, `npm --prefix web run test`, `npm --prefix web run build`
     - `cd flutter_client; flutter analyze`, `.\scripts\run_flutter_tests.ps1`
  2. **Live Web Browser Testing (`/inspect-in-devtools`)**:
     - Start/use local server on `:8000` (with built `web/dist/`), open player page in Chrome via DevTools MCP across viewports: Mobile portrait (`360×800`, `375×667`), Mobile landscape (`800×360`), Tablet (`768×1024`), Desktop (`1280×720`), and Fullscreen.
     - Verify via DOM/bounding-box inspection, screenshots, and real pointer/keyboard interactions:
       - Zero top-right icons.
       - Fullscreen button strictly rightmost and fully inside viewport.
       - Seekbar sits low and clean on mobile; scrubbing does not mis-trigger adjacent buttons.
       - Gear (`⚙`) multi-level menu opens, drills into Aspect Ratio / Audio / Subtitles / Tools without clipping or overlap, updates video fit (`contain` default), toggles subtitles, switches quality labels (`2160p (4K UHD)`, etc.), and dismisses cleanly without accidentally pausing/playing.
       - Open DevTools & watch/check console errors (`0` errors).
  3. **Live Android Device Testing (Wireless ADB `192.168.1.4:5555`)**:
     - Build debug APK (`flutter build apk --debug`) and install via `adb -s 192.168.1.4:5555 install -r ...`.
     - Launch app, open a video on the player screen in both portrait and landscape, inspect UI bounds via `uiautomator dump` / screenshots (`adb exec-out screencap -p`), tap Speed, Quality, Gear (`⚙`) multi-level submenus (Aspect Ratio, Audio, Subtitles, Decoder), and tap the rightmost Fullscreen button to verify visibility, zero overlap, zero mistouch, and clean orientation/fullscreen transitions.

---

## 6. Risks & Fallback / Rollback
- **Risk 1: Web Audio `createMediaElementSource()` CORS or single-attachment restriction** on cross-origin or HLS media elements could mute audio if attached unsafely.
  - *Mitigation / Fallback*: Attach `AudioContext` lazily only when the user selects a non-`Auto` channel mode (`Stereo` / `Mono`), wrap in `try/catch` with clean fallback to native `Auto`, and keep `AudioTrack` list active whenever HLS.js exposes multiple audio tracks.
- **Risk 2: CSS Anchor Positioning in older mobile WebViews/browsers** or inside `#shell:fullscreen` top layer.
  - *Mitigation / Fallback*: Follow Modern Web Guidance Option 2 (`@supports (position-area: block-end)` + `@supports not (...)` anchored/fixed bottom-right fallback positioned inside `#shell`) so fullscreen top-layer stacking always shows the Gear popover cleanly above controls.
- **Risk 3: Flutter TV D-pad focus index drift** when reducing buttons on the bottom bar.
  - *Mitigation*: Update `_tvControlCount` and `tvFocusedControlIndex` atomically in `player_controls_overlay.dart`, `player_screen.dart`, and widget tests.
- **Rollback**: Changes are isolated inside `web/src/features/playback/`, `web/src/index.css`, and `flutter_client/lib/features/player/` on worker branches before merging; any step can be cleanly reverted via git without touching backend or database state.

---

## 7. Verification / Exit Criteria
1. All automated suites pass: Web (`typecheck`, `lint`, `test`, `build`) and Flutter (`flutter analyze`, `run_flutter_tests.ps1`).
2. Zero top-right overlay icons on Webapp and Flutter player screens.
3. Fullscreen button is the rightmost bottom-bar button and visibly clickable/reachable across all tested screen sizes (including `320px` Web mobile, `360×800` / `1080×2400` ADB phone `I2217`, tablet, desktop, and Android TV layout).
4. Mobile Webapp seekbar sits cleanly near the bottom without multi-row control wrap pushing it upward.
5. Gear (`⚙`) multi-level menu groups Aspect Ratio (defaulting to `Fit` / `contain`), Audio Channel/Track, Subtitle Settings, Decoder (Flutter), and secondary tools with smooth drill-down, zero clipping, zero mistouches, and clean dismissal.
6. Quality tiers display `2160p (4K UHD)`, `1440p (2K QHD)`, `1080p (FHD)`, and `720p (HD)` consistently in both Webapp and Flutter.
7. Live Chrome DevTools verification + Wireless ADB (`192.168.1.4:5555`) walkthrough screenshots and interaction checks pass with zero console/runtime errors, followed by a comprehensive Walkthrough `.md` report.

---

## 8. Open Decisions
1. **1440p Quality Tier Label**: Your previous reply cut off at `1440p (2k ,` — should we display **`1440p (2K QHD)`** (recommended standard paired with `4K UHD` / `FHD` / `HD`) or **`1440p (2K)`**?
2. **Cast & PiP Placement**: Under Option 3, keeping **Speed** and **Quality** pills on the bottom bar leaves **Cast**, **PiP** (Web), **Stats**, **Shortcuts**, **Aspect Ratio**, **Audio**, **Subtitles**, and **Decoder** (Flutter) inside the **Gear (`⚙`)** menu (so there are zero top-right icons and minimum bottom-bar clutter). Confirm if you want Cast inside Gear (`⚙`) as planned.
