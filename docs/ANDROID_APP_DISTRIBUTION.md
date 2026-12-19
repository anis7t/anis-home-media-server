# Android App Distribution

Last updated: 2026-12-19

The server distributes one universal Android APK for Android phones, Android TV,
and Fire TV. The public web entry point is:

- `https://media.anisparvez.in/download`

The page is intentionally APK-only. It does not implement or advertise a PWA
installation flow.

## Current production release

| Field | Value |
|---|---|
| Version | `1.4.18` |
| Version code | `167` |
| Package | `in.anisparvez.media_server_client` |
| Minimum Android SDK | `24` |
| Target Android SDK | `36` |
| APK size | `98,516,676` bytes (94.0 MB) |
| SHA-256 | `0ce93d602fc03c82d8fe7920a72cc74e449bf121621fc5b654c0fbd5bc5cb077` |
| Git commit | `fd871e4` (PR #54); registry merged in `16d2c09` (PR #57) |
| Release notes | Fire TV D-pad focus fixes and authenticated HLS/forced subtitle loading (PR #54) |

The release metadata is stored in `updates/production/manifest.json` on the
host. APK files and manifests under `updates/` are deployment artifacts and are
ignored by Git; `updates/version_registry.json` is the tracked release counter.

## User download flow

1. A user selects **Get the app** from a site header/action rail or **Android
   app** in a footer.
2. `/download` renders the production release metadata.
3. **Download APK** requests the production-only endpoint:
   `/api/app/download?channel=production`.
4. The endpoint provides an attachment with byte-range support, which allows
   interrupted or resumable downloads.

The developer channel is not linked from the public site.

## Publishing a production release

Use the repository's verified release command. It builds the APK, assigns a
monotonic version code, validates the APK identity, calculates the SHA-256,
and writes the channel manifest atomically:

```powershell
.\venv\Scripts\python.exe scripts\release_android.py `
  --channel production `
  --version 1.4.16 `
  --version-code 162 `
  --notes "Consolidate player controls and settings menus across mobile, TV, and web"
```

Do not publish a plain `flutter build apk --release` output manually. The
release script ensures the APK's package ID, version name, version code, SDK
levels, and manifest agree.

Signing uses the local ignored `flutter_client/android/key.properties` file and
the configured release keystore. Never commit either file or its credentials.

## Deployment and troubleshooting

The `/download`, `/api/app/update`, and `/api/app/download` routes are served
directly by the native Rust Axum service (`MediaServerRust` on port `8000`)
behind `MediaServerCaddy`. `release_android.py` updates `updates/production/`
atomically, so live manifest and APK downloads reflect the new release
immediately without requiring a service restart.

If you change Rust route handlers or the React `/download` SPA bundle, rebuild
and restart `MediaServerRust`:

```powershell
nssm restart MediaServerRust
powershell -ExecutionPolicy Bypass -File .\scripts\service_status.ps1
```

`MediaServerCaddy` does not need to be restarted for an application-only change.

Verify both the page and artifact endpoint after the restart:

```powershell
curl.exe -sS -o NUL -w "%{http_code}\n" https://media.anisparvez.in/download
curl.exe -sS -I "https://media.anisparvez.in/api/app/download?channel=production"
```

The page should return `200`, show the current production version, and the APK
endpoint should return `200` with content type
`application/vnd.android.package-archive`, `Content-Length`, and
`Accept-Ranges: bytes`.
