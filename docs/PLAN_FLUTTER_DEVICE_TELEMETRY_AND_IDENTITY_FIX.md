# Implementation Plan: End-to-End Client Device Telemetry, Proxy Attribution & Identity Fix

## 1. Objective

Resolve all root causes that prevented the 2026-11-28 Sony BRAVIA TV playback session (`BRAVIA VU31`) from capturing accurate client telemetry presence:
1. Eliminate the Flutter cold-start `X-Device-Id` race condition and reuse the singleton `DeviceIdentityService`.
2. Report accurate Android OS version (`Build.VERSION.RELEASE`), TV vs. Mobile form factor, and hardware model (`Build.MODEL`) from the Flutter client.
3. Update the Rust backend to trust `X-Forwarded-For` from the local Caddy reverse proxy (`127.0.0.1`), enrich bare `'Client Device'` stub rows created by `POST /api/progress`, and refresh telemetry when a device changes network/IP or User-Agent.
4. Remove the misleading `'Localhost'` fallback in the Web UI when `city`/`isp` are unpopulated.
5. Merge/backfill the split Nov 28 Sony BRAVIA TV rows (`dev_c6fabb693e3b4ec4` and `dev_f18674e1aab1b803`) in PostgreSQL `media_server`.

---

## 2. Current State & Constraints

### Forensic Findings (2026-11-28)
- `E:\MediaServer\logs\caddy_access.log` and PostgreSQL `media_server` show:
  - At `2026-11-28 08:57:16 GMT` (`14:27:16 IST`), concurrent first-launch requests (`GET /api/movies` and `POST /api/devices/heartbeat`) from `223.181.29.62` (`BRAVIA VU31`) generated two different device IDs: `dev_c6fabb693e3b4ec4` (initial heartbeat) and `dev_f18674e1aab1b803` (`GET /api/movies`, `POST /api/progress`, and all subsequent heartbeats).
  - `POST /api/progress` (`08:57:39 GMT`) arrived before the second heartbeat (`08:57:57 GMT`), so `ProgressService::update_progress` (`rust/src/services/catalog/progress_service.rs:165-177`) inserted a bare stub row (`device_name = 'Client Device'`, `device_type = 'Device'`, all IP/OS/UA/GeoIP fields `NULL`).
  - `DeviceService::record_heartbeat` (`rust/src/services/identity/device_service.rs:771-783`) only runs `register_from_facts` when `rows_affected == 0` on `UPDATE devices SET last_seen = CURRENT_TIMESTAMP`, leaving the stub permanently blank across all subsequent heartbeats on Nov 28 & Nov 29.
  - `DeviceService::classify_connection` (`rust/src/services/identity/device_service.rs:489-536`) only reads `X-Forwarded-For` when Cloudflare headers are present; direct Caddy proxy traffic (`Caddyfile` -> `127.0.0.1:8000`) lacks Cloudflare headers, causing remote clients to classify as `Localhost (127.0.0.1)` with `client_ip = 127.0.0.1`.
  - `buildClientUserAgent()` (`flutter_client/lib/core/api/api_interceptors.dart:16-33`) parsed `"1.240726.001"` from the BRAVIA build string and hardcoded `Mobile; Dart`, causing `parse_user_agent` to label `dev_c6fabb693e3b4ec4` as `Dart` / `Mobile` / `Android 1.240726.001`.
  - `DevicesPage.tsx:728` displays `{d.city || d.isp || 'Localhost'}`, masking `NULL` telemetry as `'Localhost'`.

### Constraints
- **Stack invariants**: Rust Axum (`:8000`) + React 19 SPA (`web/dist/`) + PostgreSQL 18.4 (`MediaServerPG`) + Flutter client (`flutter_client/`). Preserve `/api/*` contract shapes (`DeviceDetail`, `DeviceStats`, `/api/devices/*`, `/api/progress`).
- **Loopback proxy trust boundary**: Only loopback peer addresses (`127.0.0.1`, `::1`, `localhost`) may honor `X-Forwarded-For` for direct Caddy proxying (matching `qr_auth.rs:293-313`, taking the rightmost non-empty IP entry). Non-loopback LAN clients must still ignore spoofed `X-Forwarded-For`.
- **GeoIP & playback safety**: Heartbeats and `/api/progress` must stay fast and never block playback on external `ip-api.com` lookups.

---

## 3. Scope

### Included (In Scope)
1. **Flutter Client (`flutter_client/`)**:
   - Deduplicate concurrent `DeviceIdentityService.getOrCreateDeviceId()` calls and reuse `deviceIdentityServiceProvider` in `PlayerScreen._openMedia()`.
   - Expose `Build.VERSION.RELEASE` (`androidVersion`) from `MainActivity.kt` into `DeviceCapabilities`.
   - Update `buildClientUserAgent()` to emit `AndroidTV` on TVs and accurate Android release versions, attach `Sec-CH-UA-*` headers in `DeviceAuthInterceptor`, and send one-shot `POST /api/devices/client-hints` after first acknowledged heartbeat in `DeviceRepository`.
2. **Rust Backend (`rust/`)**:
   - Update `DeviceService::classify_connection` to honor `X-Forwarded-For` (last entry) when `remote_addr` is loopback (`127.0.0.1` / `::1` / `localhost`) and classify private vs. public forwarded IPs accurately.
   - Update `DeviceService::record_heartbeat` to enrich bare/stub rows (`device_name IN ('Client Device', 'Dart')`, `connection_type IS NULL`, `client_ip IS NULL`, or empty `user_agent`) and re-register when `client_ip`, `connection_type`, or non-empty `user_agent` changes, while keeping the single-`UPDATE` fast path when unchanged.
   - Update `DeviceService::register_device` `ON CONFLICT` `CASE` guard so `'Client Device'` and `'Dart'` placeholders are overwritten by real device names.
   - In `ProgressService::update_progress` (`rust/src/services/catalog/progress_service.rs`) / `post_progress_handler` (`rust/src/routes/catalog/progress.rs`), keep stub creation minimal without blocking playback on GeoIP, and ensure `record_heartbeat` / `list_devices` immediately enriches any stub row (or optionally pass `client_ip`/`connection_type` non-blocking if needed — see Step 4).
3. **Web UI (`web/`)**:
   - Update `web/src/features/devices/DevicesPage.tsx` lines 720–728 so `NULL`/empty `client_ip`, `connection_type`, and `city`/`isp` display `'Unknown'` (or `'—'`) instead of `'Localhost'` or blank text.
4. **PostgreSQL Cleanup (`media_server` DB)**:
   - Backfill `dev_f18674e1aab1b803` with observed `BRAVIA VU31` / `Smart TV` / `Android 14` / `Internet (Direct)` / `223.181.28.61` telemetry (preserving its `Spiderman Brand New Day.mkv` watch history and `first_seen = 2026-11-28 14:27:16.344156+05:30`).
   - Delete orphaned duplicate `dev_c6fabb693e3b4ec4` (0 watch history rows).
5. **Automated Tests**:
   - Rust unit + integration tests (`device_service.rs`, `devices_test.rs`).
   - Flutter unit tests (`device_identity_service_test.dart`, `device_user_agent_test.dart`, `api_interceptors_test.dart`, `device_presence_controller_test.dart`).
   - React unit test (`DevicesPage.test.tsx`).

### Deliberately Excluded (Out of Scope)
- Modifying Cloudflare Tunnel / `Caddyfile` configuration.
- Rebuilding/re-deploying production binaries (`media-server-api.exe`, `web/dist/`, `media-server-client.apk`) unless explicitly requested in the Open Decisions below.

---

## 4. Prerequisites & Safety Checks

1. Run baseline checks before modifying files:
   - `cargo test --manifest-path rust/Cargo.toml --test integration -- devices` (or `device_service` unit tests)
   - `npm --prefix web run test -- DevicesPage`
   - `cd flutter_client; flutter analyze`
2. Snapshot the two target DB rows (`dev_c6fabb693e3b4ec4`, `dev_f18674e1aab1b803`) before executing the SQL backfill/delete transaction so rollback values are preserved.

---

## 5. Step-by-Step Plan

### Step 1: Rust Backend — Caddy Loopback `X-Forwarded-For` & Heartbeat Enrichment
- **Files**:
  - `rust/src/services/identity/device_service.rs`
  - `rust/src/services/catalog/progress_service.rs` (only if needed for non-blocking stub metadata)
  - `rust/tests/integration/identity/devices_test.rs`
- **Changes**:
  1. **`DeviceService::classify_connection` (`device_service.rs:489-536`)**:
     - Keep `if has_cf` branch unchanged.
     - When `remote_addr` is loopback (`127.0.0.1`, `::1`, `localhost`), parse `x_forwarded_for` taking the rightmost non-empty trimmed IP (matching `qr_auth.rs`).
     - If a non-empty, non-loopback forwarded IP exists:
       - If `is_private_ip(&ip)` -> `ConnectionInfo { connection_type: "Local Network (LAN)", client_ip: ip, public_ip: None, is_cloudflare: false }`.
       - Else -> `ConnectionInfo { connection_type: "Internet (Direct)", client_ip: ip.clone(), public_ip: Some(ip), is_cloudflare: false }`.
     - If `x_forwarded_for` is absent/empty/loopback -> preserve `Localhost (127.0.0.1)`.
  2. **`DeviceService::register_device` (`device_service.rs:724-727`)**:
     - Add `'Client Device'` and `'Dart'` to the `NOT IN (...)` placeholder list so real parsed device names overwrite stub/legacy Dart rows.
  3. **`DeviceService::record_heartbeat` (`device_service.rs:771-783`)**:
     - Query `SELECT device_name, connection_type, client_ip, user_agent FROM devices WHERE device_id = $1`.
     - Trigger `Self::register_from_facts(pool, device_id, ctx).await` when:
       - No row exists, OR
       - `device_name` is `None` or in `["Client Device", "Dart"]`, OR
       - `connection_type` / `client_ip` is `None`/empty, OR `user_agent` is `None`/empty (while `!ctx.user_agent.is_empty()`), OR
       - `existing_ip != ctx.conn.client_ip` OR `existing_conn != ctx.conn.connection_type` OR (`!ctx.user_agent.is_empty()` && `existing_ua != ctx.user_agent`).
     - Otherwise execute the fast-path `UPDATE devices SET last_seen = CURRENT_TIMESTAMP WHERE device_id = $1`.
  4. **Tests**:
     - Add unit tests in `device_service.rs` for `classify_connection` with `remote_addr = "127.0.0.1"` + `X-Forwarded-For` public IP (`223.181.29.62`), LAN IP (`192.168.1.25`), multi-hop `X-Forwarded-For`, and `None`.
     - Add integration tests in `devices_test.rs` verifying:
       - A stub `'Client Device'` row inserted by `POST /api/progress` is enriched with full OS/UA/IP/route telemetry on subsequent `POST /api/devices/heartbeat`.
       - A device moving from LAN (`192.168.1.50`) to WAN via local proxy (`127.0.0.1` + `X-Forwarded-For: 223.181.29.62`) updates its `connection_type`, `client_ip`, and `public_ip` on heartbeat.

### Step 2: Flutter Client — Deduplicated Device ID, Native Android Version, TV UA & Client Hints
- **Files**:
  - `flutter_client/lib/core/storage/device_identity_service.dart`
  - `flutter_client/lib/features/player/presentation/screens/player_screen.dart`
  - `flutter_client/android/app/src/main/kotlin/in/anisparvez/media_server_client/MainActivity.kt`
  - `flutter_client/lib/core/device/domain/device_capabilities.dart`
  - `flutter_client/lib/core/api/api_interceptors.dart`
  - `flutter_client/lib/core/api/api_client.dart`
  - `flutter_client/lib/features/devices/data/repositories/device_repository.dart`
  - `flutter_client/lib/features/devices/presentation/controllers/device_presence_controller.dart`
- **Changes**:
  1. **Concurrency deduplication**: Add `Future<String>? _inFlight;` to `DeviceIdentityService.getOrCreateDeviceId()`, and change `PlayerScreen._openMedia()` (`player_screen.dart:676`) to use `ref.read(deviceIdentityServiceProvider)`.
  2. **Native Android release**: Return `"androidVersion" to (Build.VERSION.RELEASE ?: "")` in `MainActivity.kt` (`getDeviceCapabilities`) and add `androidVersion` field to `DeviceCapabilities`.
  3. **TV-aware User-Agent & Client Hints headers**:
     - Update `buildClientUserAgent()` with optional `isTv` and `androidVersion` (avoiding matching build IDs like `UKR1.240726.001`), emitting `AndroidTV` when `isTv == true` and `Mobile` otherwise.
     - Wire `DeviceCapabilities Function()?` into `DeviceAuthInterceptor` (from `apiClientProvider`) to send `Sec-CH-UA-Platform: "Android"`, `Sec-CH-UA-Mobile`, `Sec-CH-UA-Model`, and `Sec-CH-UA-Platform-Version`.
  4. **One-shot `/api/devices/client-hints`**: After the first `200` heartbeat in `DeviceRepository.sendHeartbeat()`, send best-effort `POST /api/devices/client-hints` once per session when `model` or `androidVersion` is present.
  5. **Tests**: Update/add tests in `device_identity_service_test.dart`, `device_user_agent_test.dart`, `api_interceptors_test.dart`, and `device_presence_controller_test.dart`.

### Step 3: Web UI — Fix Null Telemetry Fallback in `DevicesPage.tsx`
- **Files**:
  - `web/src/features/devices/DevicesPage.tsx`
  - `web/src/features/devices/DevicesPage.test.tsx`
- **Changes**:
  - Update lines 720–728 in `DevicesPage.tsx`:
    - `Network IP`: `{d.client_ip || 'Unknown'}`
    - `Route`: `{d.connection_type || 'Unknown'}`
    - `ISP & Location`: `{d.city || d.isp || 'Unknown'}`
  - Add a test case in `DevicesPage.test.tsx` confirming a device with null/empty `client_ip`, `connection_type`, `city`, and `isp` renders `'Unknown'` rather than `'Localhost'`.

### Step 4: PostgreSQL Cleanup / Backfill for Nov 28 Sony BRAVIA TV Rows
- **Target database**: `media_server` on local PostgreSQL (`MediaServerPG`).
- **Action (single transaction)**:
  1. Look up GeoIP for `223.181.28.61` (or fall back to `"External ISP"` / `"Remote"` / `"Internet"` if offline), then update `dev_f18674e1aab1b803`:
     - `device_name = 'BRAVIA VU31'`, `device_model = 'BRAVIA VU31'`, `device_type = 'Smart TV'`, `device_os = 'Android 14'`, `browser = 'Unknown Browser'`, `user_agent = 'MediaServer-Flutter/1.0 (Android 14; AndroidTV; Dart)'`, `connection_type = 'Internet (Direct)'`, `client_ip = '223.181.28.61'`, `public_ip = '223.181.28.61'`, `mac_address = 'WAN Proxy (Not L2 routable)'`, `isp`, `city`, `country`, and `first_seen = LEAST(first_seen, '2026-11-28 14:27:16.344156+05:30')`.
  2. Delete orphaned duplicate `dev_c6fabb693e3b4ec4` after verifying it has 0 rows in `device_watch_history`.
- **Expected result**: Connected Devices dashboard shows one clean `BRAVIA VU31` (`Smart TV`, `Android 14`, `Internet (Direct)`, `223.181.28.61`) row owning the `Spiderman Brand New Day.mkv` watch history.

### Step 5: Verification Across All Tiers
- **Rust**:
  - `cargo fmt --manifest-path rust/Cargo.toml --check`
  - `cargo clippy --manifest-path rust/Cargo.toml --all-targets -- -D warnings`
  - `cargo test --manifest-path rust/Cargo.toml -- --test-threads=1`
- **Web**:
  - `npm --prefix web run typecheck`
  - `npm --prefix web run lint`
  - `npm --prefix web run test`
- **Flutter**:
  - `cd flutter_client; flutter analyze`
  - `.\scripts\run_flutter_tests.ps1`
- **PostgreSQL**:
  - Verify `SELECT` on `devices` and `device_watch_history` confirms `dev_f18674e1aab1b803` has full telemetry + Spider-Man history and `dev_c6fabb693e3b4ec4` is removed.

---

## 6. Risks & Fallback / Rollback

| Risk | Impact | Mitigation / Fallback |
|---|---|---|
| `X-Forwarded-For` spoofing on LAN | A LAN client sending a forged `X-Forwarded-For` header could spoof its IP | Only honor `X-Forwarded-For` when `remote_addr` is loopback (`127.0.0.1`, `::1`, `localhost`), matching `qr_auth.rs`. |
| Extra `register_from_facts` GeoIP call on heartbeat if `client_ip` / `ua` changes | Latency up to 1.5s (`ip-api.com` timeout) on network transitions | `ip_cache` caches previously seen IPs in PostgreSQL; fast-path `UPDATE` runs whenever `ip`, `connection_type`, and `user_agent` are unchanged. |
| Existing Rust unit/integration test expectations | Tests asserting `'Localhost (127.0.0.1)'` or `'Seeded'` name | Verified: `windows_and_lan_are_classified_from_headers` passes `x_forwarded_for = None`, and `test_heartbeat_updates_last_seen_for_a_known_device` only asserts `after > before` on `last_seen`. |
| PostgreSQL row cleanup mutation | Modifying live production rows `dev_f18674e1aab1b803` / `dev_c6fabb693e3b4ec4` | Run inside a single `BEGIN; ... COMMIT;` after verifying 0 history rows on `dev_c6fabb693e3b4ec4` and capturing original column values. |

**Rollback**:
- Git changes across `rust/`, `flutter_client/`, and `web/` can be reverted cleanly without schema migrations (no DDL changes are needed).
- The single merged DB row `dev_f18674e1aab1b803` can be restored from the pre-update snapshot if needed.

---

## 7. Open Decisions

1. **Production Deployment & APK Build**: After code changes and test suites pass, should I also rebuild `web/dist/`, redeploy the `MediaServerRust` Windows service (`scripts/deploy_dual_gpu_service.ps1`), and publish a new production Android APK (`scripts/release_android.py`), or stop after code + tests + DB cleanup?
2. **Owner Attribution for `dev_f18674e1aab1b803`**: Currently `dev_f18674e1aab1b803` has `user_id = NULL` (unassigned, visible only in Fleet Admin View). Should the DB backfill leave it unassigned (`NULL`), or assign it to your admin account (`user_id = 1`, `anis7t@gmail.com`)?

---

## 8. Exit / Verification Criteria

Implementation is complete when:
1. Rust `classify_connection` resolves forwarded public/LAN client IPs behind local Caddy (`127.0.0.1`), and `record_heartbeat` enriches `'Client Device'` stubs and network-moving devices.
2. Flutter `DeviceIdentityService.getOrCreateDeviceId()` is concurrency-safe, `MainActivity.kt` exposes `Build.VERSION.RELEASE`, `buildClientUserAgent()` reports accurate Android OS + `AndroidTV` for TVs, and `DeviceAuthInterceptor` + `DeviceRepository` send Client Hints.
3. `DevicesPage.tsx` renders `'Unknown'` (never `'Localhost'`) when `city` and `isp` are both empty.
4. PostgreSQL `devices` contains the consolidated `dev_f18674e1aab1b803` (`BRAVIA VU31`, `Smart TV`, `Android 14`) row with its `Spiderman Brand New Day.mkv` history and `dev_c6fabb693e3b4ec4` is removed.
5. Rust, React, and Flutter test suites and linters pass cleanly.

---

## 9. Approval Gate

Awaiting explicit user approval and answers to the Open Decisions before starting implementation.
