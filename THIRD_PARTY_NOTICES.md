# Third-Party Notices & Attribution

This repository's original source code and documentation are licensed under the [MIT License](LICENSE). The original opening-sequence audio/video assets (`flutter_client/assets/audio/intro-theme.m4a` and `flutter_client/assets/intro/intro-tv-1080p.mp4`) are synthesized originals created for this project without third-party samples (see `docs/OPENING_SEQUENCE.md`).

The project also integrates, invokes as external subprocesses, or dynamically loads third-party open-source components and external data services that remain governed by their own licenses and terms.

---

## 1. Media Playback Engine (`libmpv` / `mpv` & Embedded `FFmpeg`)

The Flutter client (`flutter_client/pubspec.yaml` & `pubspec.lock`) uses the MIT-licensed Dart wrappers `media_kit` (`1.2.6`) and `media_kit_video` (`2.0.1`), which load native `libmpv` shared libraries dynamically at runtime. Those native binaries are **not** relicensed under MIT.

| Platform / Target | Package / Artifact | Components & License | Upstream Source |
|---|---|---|---|
| **Android APK** (production client) | `media_kit_libs_android_video` `1.3.8` (bundles the `default` flavor of `libmpv-android-video-build` `v1.1.7`, tag commit `fe8c3ac1a9`) | **mpv** (LGPL-2.1-or-later) and **FFmpeg** `6.0` (configured with `--disable-gpl --disable-nonfree`; LGPL-2.1-or-later or LGPL-3.0-or-later depending on `--enable-version3` and linked libs). The Dart/Java wrapper itself is MIT. | https://github.com/media-kit/libmpv-android-video-build |
| **Windows desktop / host tests** | `media_kit_libs_windows_video` `1.0.11` (fetched on demand by `scripts/fetch_libmpv.ps1`, never committed): `mpv-dev-x86_64-20230924-git-652a1dd.7z` (MD5 `a832ef24b3a6ff97cd2560b5b9d04cd8`) | **mpv** `v0.36.0-403-g652a1dd907` (`-Dgpl=false`, LGPL-2.1-or-later) + embedded **FFmpeg** `n6.0` (`--disable-gpl --disable-nonfree --enable-version3`, LGPL-3.0-or-later). | https://github.com/media-kit/libmpv-win32-video-build/releases/tag/2023-09-24 |
| **Linux CI** (`.github/workflows/ci.yml`) | Debian/Ubuntu `libmpv-dev` & `libmpv2` | Distribution `libmpv` packages (not redistributed in source repo). | https://github.com/mpv-player/mpv |

### LGPL Redistribution Notes

- `libmpv` is dynamically loaded as a separate shared library (`libmpv.so` on Android, `libmpv-2.dll` on Windows). Users receiving compiled builds may replace the shared library with a compatible modified version as permitted by the LGPL.
- Corresponding source for the exact prebuilt binaries referenced above is available from the upstream `media-kit`, `mpv`, and `FFmpeg` repositories:
  - https://github.com/mpv-player/mpv
  - https://github.com/FFmpeg/FFmpeg
  - https://github.com/media-kit/libmpv-android-video-build
  - https://github.com/media-kit/libmpv-win32-video-build

---

## 2. Server Media Pipeline Subprocesses (`FFmpeg` & `MKVToolNix`)

The Rust API server (`rust/`) invokes `ffmpeg`, `ffprobe`, `mkvmerge`, and `mkvextract` exclusively as **standalone external OS subprocesses**; it does not statically or dynamically link against them.

| Tool | Where Installed / Used | License & Notes | Upstream Source |
|---|---|---|---|
| **FFmpeg / ffprobe** | **Docker runtime image** (`Dockerfile`, `public.ecr.aws/docker/library/debian:bookworm-slim` package `ffmpeg`). **Linux CI** (`.github/workflows/ci.yml` package `ffmpeg`). **Windows host** (`docs/WINDOWS_SETUP.md`: FFmpeg `9.0.1` essentials build with AMD AMF & D3D11va). | FFmpeg's base license is **LGPL-2.1-or-later**, with optional GPL components (e.g., `libx264`, `libx265`) upgrading the compiled binary to **GPL-2.0-or-later** (or GPL-3.0 if `--enable-version3` is combined). Debian Bookworm's `ffmpeg` package ships with `--enable-gpl` libraries such as `libx264`, so container images bundling it distribute a **GPL** `ffmpeg` binary. | https://ffmpeg.org/legal.html |
| **MKVToolNix** (`mkvmerge`, `mkvextract`) | **Docker runtime image** (`Dockerfile`, Debian Bookworm package `mkvtoolnix`). **Linux CI** (`.github/workflows/ci.yml` package `mkvtoolnix`). **Windows host** (`docs/WINDOWS_SETUP.md`: `MoritzBunkus.MKVToolNix` `v103.0` via `winget`). | **GPL-2.0-only** (confirmed by upstream maintainer). Used as an optional standalone subprocess for single-pass Matroska subtitle demuxing with automatic FFmpeg fallback. | https://mkvtoolnix.download/ |

> **Container image redistribution:** If you redistribute built Docker images based on `Dockerfile`, those images also bundle Debian Bookworm system packages (`ca-certificates`, `curl`, `ffmpeg`, `libssl3`, `mkvtoolnix`, `procps`). Comply with Debian's and each upstream package's redistribution and source-offer obligations (including GPL-2.0-only for `mkvtoolnix` and the applicable GPL/LGPL terms for Debian's `ffmpeg` build).

---

## 3. External Metadata & Artwork Service (TMDB)

- **Service:** The Movie Database (TMDB) API (`api.tmdb.org/3`, `api.themoviedb.org/3`, `image.tmdb.org/t/p`)
- **Attribution:** *"This product uses the TMDB API but is not endorsed or certified by TMDB."*
- **Usage Terms:** The TMDB developer API is free **for non-commercial use only**, provided TMDB is attributed as the source of data and/or images (and any displayed TMDB logo complies unmodified with TMDB's brand guidelines). **Commercial deployments** or forks using the TMDB API must obtain a commercial API license directly from TMDB (`sales@themoviedb.org`).
- **Media Ownership:** Movie titles, synopses, ratings, cast details, posters, and backdrops retrieved from TMDB remain the intellectual property of their respective studios, distributors, and rights holders; they are not covered by this repository's MIT License.
- **Terms & Documentation:** https://www.themoviedb.org/ · https://developer.themoviedb.org/docs/faq

---

## 4. Application Ecosystems & Direct Dependencies

Full locked dependency graphs live in `rust/Cargo.lock`, `web/package-lock.json`, `flutter_client/pubspec.lock`, and `tools/mcp-repo-server/requirements.txt`.

- **Rust API (`rust/Cargo.toml`):** Predominantly **MIT** / **Apache-2.0** dual-licensed crates (`axum`, `tokio`, `sqlx`, `tower`, `tower-http`, `serde`, `reqwest`, `native-tls`, `rsa`, `windows-sys`, etc.).
- **React 19 Web SPA (`web/package.json`):** Permissive **MIT** / **Apache-2.0** packages (including `react`, `react-router-dom`, `tailwindcss`, `vite`, and `hls.js` under **Apache-2.0**).
- **Flutter Client (`flutter_client/pubspec.yaml`):** Flutter SDK & Dart (**BSD-3-Clause**), plus permissive packages (`flutter_riverpod`, `dio`, `go_router`, `flutter_secure_storage`, `shared_preferences`, `audioplayers`, `qr_flutter`, `app_links`, etc.). Use Flutter's built-in license registry (`LicensePage`) for complete per-package texts.
- **MCP Repo Server (`tools/mcp-repo-server/requirements.txt`):** Permissive **MIT** / **BSD** Python packages (`httpx`, `mcp`, `PyJWT`, `pytest`, `starlette`, `uvicorn`).
- **Reverse Proxy (deployment prerequisite, not committed):** **Caddy** (**Apache-2.0**).
- **Database (deployment prerequisite, not committed):** **PostgreSQL** (**PostgreSQL License**).

*Note: This document is provided for informational attribution and does not constitute formal legal advice.*
