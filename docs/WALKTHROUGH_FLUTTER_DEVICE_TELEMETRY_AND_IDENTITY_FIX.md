# Walkthrough: End-to-End Client Device Telemetry, Proxy Attribution & Identity Fix

## 1. Summary

Resolved the root causes behind the missing telemetry for the 2026-11-28 remote Sony BRAVIA TV (`BRAVIA VU31`) playback of `Spiderman Brand New Day.mkv`, consolidated the split Nov 28 database records, verified all Rust/React/Flutter checks, redeployed `MediaServerRust`, and published production Android APK `v1.4.14` (`versionCode 160`).

---

## 2. Deliverables & Code Changes

### Rust Backend (`rust/`)
- **`rust/src/services/identity/device_service.rs`**:
  - Updated `DeviceService::classify_connection` to parse the rightmost non-empty IP from `X-Forwarded-For` when `remote_addr` is loopback (`127.0.0.1`, `::1`, `localhost`), classifying private forwarded IPs as `Local Network (LAN)` and public forwarded IPs (such as direct Caddy HTTPS proxy traffic on `media.anisparvez.in`) as `Internet (Direct)` instead of `Localhost (127.0.0.1)`. Non-loopback peers continue ignoring `X-Forwarded-For` unless Cloudflare headers are present.
  - Updated `DeviceService::register_device` `ON CONFLICT (device_id) DO UPDATE` `CASE` guard to include `'Client Device'` and `'Dart'` placeholders so real parsed device names overwrite bare stubs and legacy Dart labels.
  - Updated `DeviceService::record_heartbeat` to check for bare stub rows (`device_name` missing or `'Client Device'`/`'Dart'`, missing `connection_type`/`client_ip`/`user_agent`) or changed `client_ip`/`connection_type`/`user_agent` and call `register_from_facts`, while preserving the single-`UPDATE` fast path when telemetry is already current.
  - Added unit tests in `windows_and_lan_are_classified_from_headers` covering Caddy loopback `X-Forwarded-For` WAN, LAN, and non-loopback spoof rejection.
- **`rust/tests/integration/identity/devices_test.rs`**:
  - Added `test_heartbeat_enriches_progress_stub_and_updates_moved_proxy_ip` verifying stub enrichment from `POST /api/progress` and network-transition updates across heartbeats.

### Flutter Client (`flutter_client/`)
- **`flutter_client/lib/core/storage/device_identity_service.dart`**:
  - Added `_inFlight` `Future<String>?` deduplication in `getOrCreateDeviceId()` (`_resolveOrCreateDeviceId()`) and reset `_inFlight` in `clearDeviceId()` so concurrent cold-start requests share one generated `dev_<16 hex>` ID.
- **`flutter_client/lib/features/player/presentation/screens/player_screen.dart`**:
  - Updated `_openMedia()` to read `ref.read(deviceIdentityServiceProvider).getOrCreateDeviceId()` instead of instantiating a separate `DeviceIdentityService()`, and removed the unused import.
- **`flutter_client/android/app/src/main/kotlin/in/anisparvez/media_server_client/MainActivity.kt`**:
  - Added `"androidVersion" to (Build.VERSION.RELEASE ?: "")` to the `getDeviceCapabilities` method-channel payload.
- **`flutter_client/lib/core/device/domain/device_capabilities.dart`**:
  - Added `androidVersion` field to `DeviceCapabilities`, `fromMap`, `copyWith`, `==`, `hashCode`, and `toString`.
- **`flutter_client/lib/core/api/api_interceptors.dart` & `flutter_client/lib/core/api/api_client.dart`**:
  - Updated `buildClientUserAgent()` with `isTv` and `androidVersion` parameters, avoiding matching build tags like `UKR1.240726.001` and emitting `AndroidTV` for TVs (`MediaServer-Flutter/1.0 (Android <ver>; AndroidTV; Dart)`).
  - Added `buildAndroidClientHintHeaders()` and wired `capabilitiesReader: () => ref.read(deviceCapabilitiesProvider)` in `apiClientProvider` so `DeviceAuthInterceptor` attaches `Sec-CH-UA-Platform`, `Sec-CH-UA-Mobile`, `Sec-CH-UA-Model`, and `Sec-CH-UA-Platform-Version` on Android requests.
- **`flutter_client/lib/features/devices/data/repositories/device_repository.dart` & `flutter_client/lib/features/devices/presentation/controllers/device_presence_controller.dart`**:
  - Added one-shot best-effort `POST /api/devices/client-hints` in `DeviceRepository.sendHeartbeat()` after the first `200` acknowledgement when `model` or `androidVersion` is present, wired via `deviceRepositoryProvider`.
- **Flutter Tests**:
  - Updated `flutter_client/test/device_identity_service_test.dart`, `flutter_client/test/device_user_agent_test.dart`, `flutter_client/test/api_interceptors_test.dart`, and `flutter_client/test/features/devices/device_presence_controller_test.dart`.

### Web UI (`web/`)
- **`web/src/features/devices/DevicesPage.tsx`**:
  - Updated `Network IP`, `Route`, and `ISP & Location` fallbacks from blank / `'Localhost'` to `'Unknown'`.
- **`web/src/features/devices/DevicesPage.test.tsx`**:
  - Added test asserting `'Unknown'` (and not `'Localhost'`) renders when telemetry fields are empty.

### PostgreSQL Data Consolidation (`media_server`)
- Cached GeoIP for `223.181.28.61` (`Bharti Airtel Limited`, `Patna`, `India`) in `ip_cache`.
- Backfilled `dev_f18674e1aab1b803` with `device_name = 'BRAVIA VU31'`, `device_model = 'BRAVIA VU31'`, `device_type = 'Smart TV'`, `device_os = 'Android 14'`, `connection_type = 'Internet (Direct)'`, `client_ip = '223.181.28.61'`, `public_ip = '223.181.28.61'`, `user_id = 1` (`anis7t@gmail.com`), and `first_seen = 2026-11-28 14:27:16.344156+05:30`, keeping its `Spiderman Brand New Day.mkv` (`224.224s / 8700.672s`) watch history.
- Deleted orphaned duplicate `dev_c6fabb693e3b4ec4` after confirming `0` rows in `device_watch_history`.

---

## 3. Verification Results

| Tier | Command / Check | Outcome |
|---|---|---|
| Rust format & lint | `cargo fmt --manifest-path rust/Cargo.toml --check`, `cargo clippy --manifest-path rust/Cargo.toml --all-targets -- -D warnings` | Passed (`0` warnings/errors) |
| Rust unit & integration tests | `cargo test --manifest-path rust/Cargo.toml -- --test-threads=1` | Passed: `146` unit tests + `263` integration tests (`0` failed) |
| Web typecheck, lint, test, build | `npm run typecheck`, `npm run lint`, `npm run test`, `npm run build` in `web/` | Passed: `46` test files / `341` tests; `web/dist/` built (`2.80s`) |
| Flutter analysis & tests | `flutter analyze` and `.\scripts\run_flutter_tests.ps1` | `flutter analyze` `0` issues; `440` passed (`13` live-server tests skipped by default when `MEDIA_SERVER_LIVE_TESTS` is unset) |
| PostgreSQL verification | `SELECT` on `devices` & `device_watch_history` | `1` consolidated `BRAVIA VU31` row (`user_id = 1`), `Spiderman Brand New Day.mkv` history intact, `dev_c6fabb693e3b4ec4` deleted |

---

## 4. Production Deployment & Release Artifacts

- **Rust Backend Service (`MediaServerRust`)**:
  - Built release binary (`cargo build --manifest-path rust/Cargo.toml --release`, `15,327,744` bytes).
  - Deployed via `scripts/deploy_dual_gpu_service.ps1`; service confirmed `Running`.
  - Verified live HTTP responses on `http://127.0.0.1:8000/api/health` (`healthy`, version `0.1.0`) and `http://127.0.0.1:8000/api/app/update?channel=production`.
- **Android Production APK (`v1.4.14`, `versionCode 160`)**:
  - Built and published via `scripts/release_android.py --channel production --version 1.4.14`.
  - Package: `in.anisparvez.media_server_client`, `minSdk 24`, `targetSdk 36`, `fileSizeBytes = 102045947`, SHA-256 `4696866279bd81f231db1c6fe99df8930c097e5b6a46167121b36d98c5dc903c`.
  - Verified `/api/app/update?channel=production` serves `version: "1.4.14"` (`versionCode: 160`).
