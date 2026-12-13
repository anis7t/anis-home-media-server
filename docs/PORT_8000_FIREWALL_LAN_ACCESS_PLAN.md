# Implementation Plan: Inbound Port 8000 Windows Firewall Rule Update

## 1. Problem Statement & Root Cause Analysis
The media server is active and accessible via `https://media.anisparvez.in` (port 443 via Caddy), but requests to `http://192.168.1.16:8000/` from LAN devices (such as the user's phone at `192.168.1.5`) fail.

### Root Cause:
1. When the laptop booted without the USB pendrive (`E:` drive) attached, Windows Firewall encountered the existing rule `MediaServerRust LAN TCP 8000`, which was strictly bound to `Program: E:\MediaServer\cache\release-build\dual-gpu-validation\release\media-server-api.exe`.
2. Because the path `E:\...` did not exist during startup, the Windows Filtering Platform (WFP) failed to resolve the Application ID (AppID) binding.
3. Furthermore, the rule was restricted to `RemoteAddress: LocalSubnet` and `Profile: Private`. In contrast, the working Port 80 and Port 443 rules (`Media Server HTTP` and `Media Server HTTPS`) have `Program: Any`, `RemoteAddress: Any`, and `Profile: Any`, making them completely immune to drive disconnects, removable volume mounts, and network profile switching.

---

## 2. Proposed Changes

### Scope:
- Update or reconfigure the Windows Firewall rule for TCP port 8000 (`MediaServerRust LAN TCP 8000`) so that:
  - **LocalPort**: `8000`
  - **Protocol**: `TCP`
  - **Direction**: `Inbound`
  - **Action**: `Allow`
  - **Program**: `Any` (removes executable path dependency on the removable USB drive `E:`)
  - **RemoteAddress**: `Any` (allows LAN traffic from all subnet and Wi-Fi variations)
  - **Profile**: `Any` (ensures traffic is allowed across Private and Domain profiles)
- Remove any stale duplicate rules pointing to deprecated build paths (`E:\MediaServer\rust\target\release\media-server-api.exe`).

### Deliberately Not Changed:
- No changes to Axum source code, routes, or configuration.
- No changes to Caddyfile, ports 80/443, or reverse proxy settings.
- No changes to database or systemd/NSSM service parameters.

---

## 3. Exit Criteria
1. The firewall rule `MediaServerRust LAN TCP 8000` is active and configured with `LocalPort: 8000`, `Protocol: TCP`, `Program: Any`, and `Action: Allow`.
2. The user can access `http://192.168.1.16:8000/` from their phone (`192.168.1.5`) and receive the React SPA / API response.
3. Live verification of `/api/health` over port 8000 confirms zero regression.

---

## 4. Risks & Mitigations
- **Risk**: Opening port 8000 to `Any` profile.
  - **Mitigation**: Port 8000 is already behind your home router NAT; external access is governed by the router's port forwarding. Only port 80 and 443 are forwarded externally by your router.
- **Risk**: Accidental deletion of other firewall rules.
  - **Mitigation**: Targeted command modifying only the specific rule name `MediaServerRust LAN TCP 8000`.

---

## 5. Open Decisions
- None. User has explicitly selected to update the rule unconditionally.
