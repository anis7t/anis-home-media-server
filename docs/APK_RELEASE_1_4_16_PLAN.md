# Implementation Plan: Production Android APK Release v1.4.16

## Objective
Build and publish a new production Android APK (`1.4.16`, versionCode `162`) incorporating the latest Flutter player controls consolidation changes, update distribution and project documentation, commit the approved working-tree changes on a feature branch, push, pass all 4 GitHub Actions CI checks, and merge to `main`.

## Scope
**In scope:**
- Creating a feature branch from `main` (preserving all current uncommitted changes).
- Running Flutter, Web (React 19), and Rust verification checks on the consolidated player controls and existing codebase.
- Building and atomically publishing production APK `1.4.16` (versionCode `162`) via `scripts/release_android.py`.
- Verifying live production endpoints (`https://media.anisparvez.in/download` and `https://media.anisparvez.in/api/app/download?channel=production`).
- Updating `docs/ANDROID_APP_DISTRIBUTION.md` (syncing release metadata to `1.4.16` / `162` and replacing stale Flask/Waitress notes with `MediaServerRust`) and adding a session handoff / walkthrough.
- Staging and committing:
  - Flutter & Web player controls consolidation changes (`flutter_client/`, `web/`)
  - New documentation, glossary, ADRs, handoffs, and skills (`GLOSSARY.md`, `docs/`, `Handoffs/`, `data/`, `skills/`)
  - `updates/version_registry.json`
- Pushing the feature branch, opening a PR to `main`, waiting for all 4 required CI checks (`Rust Backend (Axum)`, `React 19 Frontend (SPA)`, `Flutter Client (Android / TV)`, `Secrets & Security Scan`), and merging to `main`.

**Out of scope (deliberately excluded):**
- Agent-specific dot-folders (`.adal/`, `.claude/`, `.windsurf/`, etc.) remain untracked and uncommitted.
- No changes to Rust backend `/api/*` contract shapes or database schema.
- No manual `flutter build apk --release` outside `scripts/release_android.py`.

## Current State & Constraints
- **Branch:** `main` (`5db835d`), with uncommitted modifications in `flutter_client/` and `web/`, plus untracked docs (`GLOSSARY.md`, `docs/*`, `Handoffs/*`, `docs/adr/`, `docs/agents/`, `data/`, `skills/`) and untracked agent dot-folders.
- **Current production APK:** `1.4.15` (versionCode `161`, SHA-256 `a1831698d8e40c5cd71d0718babbcb4dcf13dac5a2542dfd7b5f40845e1531e7`).
- **Branch protection:** `main` requires 4 passing CI status checks (`Rust Backend (Axum)`, `React 19 Frontend (SPA)`, `Flutter Client (Android / TV)`, `Secrets & Security Scan`) with `strict: true` before PR merge.
- **Signing & artifacts:** `flutter_client/android/key.properties` and `updates/production/media-server-client.apk` + `manifest.json` are gitignored deployment artifacts; `updates/version_registry.json` is tracked.

## Prerequisites & Safety Checks
1. Verify `.\venv\Scripts\python.exe`, `flutter`, `npm`, `cargo`, and `gh` are available.
2. Verify `updates/version_registry.json` has `lastVersionCode: 161` so `162` is strictly monotonic.
3. Ensure no secrets (`key.properties`, `.env`, tokens) are staged before committing.

## Step-by-Step Plan

1. **Create Feature Branch**
   - Command: `git checkout -b release/apk-1.4.16`
   - Expected result: Switched to `release/apk-1.4.16` with all working-tree changes intact.

2. **Run Pre-Release Verification**
   - Flutter static analysis & tests:
     - `cd flutter_client; flutter analyze; cd ..`
     - `.\scripts\run_flutter_tests.ps1`
   - Web frontend typecheck, lint, tests, and build:
     - `cd web; npm run typecheck; npm run lint; npm run test; npm run build; cd ..`
   - Rust backend tests:
     - `cargo test --manifest-path rust/Cargo.toml -- --test-threads=1`
   - Expected result: All checks pass with zero errors.

3. **Build & Publish Production APK (`1.4.16` / `162`)**
   - Command:
     ```powershell
     .\venv\Scripts\python.exe scripts\release_android.py `
       --channel production `
       --version 1.4.16 `
       --version-code 162 `
       --notes "Consolidate player controls and settings menus across mobile, TV, and web"
     ```
   - Expected result: Signed APK built, `aapt2` identity verified, `updates/production/media-server-client.apk`, `updates/production/manifest.json`, and `updates/version_registry.json` updated atomically.

4. **Verify Production Endpoints**
   - Check `/download` and `/api/app/download?channel=production` against `https://media.anisparvez.in`:
     ```powershell
     curl.exe -sS -o NUL -w "%{http_code}\n" https://media.anisparvez.in/download
     curl.exe -sS -I "https://media.anisparvez.in/api/app/download?channel=production"
     ```
   - Confirm `200 OK`, `Content-Type: application/vnd.android.package-archive`, updated `Content-Length`, and `Accept-Ranges: bytes`. (Restart `MediaServerRust` only if manifest/download metadata is cached.)

5. **Update Documentation**
   - Update `docs/ANDROID_APP_DISTRIBUTION.md` with the `1.4.16` / `162` release table (version, versionCode, exact APK byte size, SHA-256, release notes) and update the stale Flask/Waitress deployment notes to reflect `MediaServerRust`.
   - Create a walkthrough (`docs/APK_RELEASE_1_4_16_WALKTHROUGH.md`) and session handoff (`Handoffs/2026-12-13_20-15_gemini_apk-1.4.16-release.md`).

6. **Stage, Commit, and Push**
   - Stage only the scoped paths (explicitly excluding agent dot-folders like `.adal/`, `.claude/`, etc.).
   - Verify `git status` and `git diff --cached --stat` contain no secrets or unintended files.
   - Commit with a clear conventional commit message and push `release/apk-1.4.16` to `origin`.

7. **Create PR, Pass CI, and Merge to `main`**
   - Create PR via `gh pr create --base main --head release/apk-1.4.16`.
   - Monitor/wait for all 4 CI checks to pass (`gh pr checks --watch`).
   - Merge PR to `main` (`gh pr merge --squash --delete-branch` or `--merge`), then `git checkout main && git pull`.

## Risks & Fallback / Rollback
- **Build or `aapt2` verification failure:** `scripts/release_android.py` aborts before modifying `updates/production/` or `version_registry.json`, leaving `1.4.15` live.
- **Test or CI failure:** Fix on `release/apk-1.4.16`, re-run local checks, and push a follow-up commit; `main` remains protected.
- **Live endpoint serving stale manifest:** Restart `MediaServerRust` service and re-verify `curl.exe` headers.
- **Accidental staging of dot-folders or secrets:** Mitigated by explicit path staging and `git status` / `git diff --cached` review prior to commit, plus GitHub Secret Scanning.

## Exit Criteria & Verification Criteria
- `flutter analyze`, `run_flutter_tests.ps1`, `web` (`typecheck`, `lint`, `test`, `build`), and `cargo test` all pass.
- `updates/production/manifest.json` and `updates/version_registry.json` report `1.4.16` (`162`) matching the built APK's `aapt2` metadata and SHA-256.
- `https://media.anisparvez.in/download` and `/api/app/download?channel=production` return `200` with the new APK size.
- `docs/ANDROID_APP_DISTRIBUTION.md` and walkthrough/handoff docs are updated and committed.
- PR passes all 4 CI checks and is merged into `main`.

## Open Decisions
- None remaining (version `1.4.16` / `162` and commit scope confirmed).

## Approval Gate
Awaiting explicit user approval to execute this plan.
