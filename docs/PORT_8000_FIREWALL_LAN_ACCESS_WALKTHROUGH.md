# Walkthrough: Restoring Direct LAN Access on Port 8000

## 1. Overview
Direct access to the media server via `http://192.168.1.16:8000/` from LAN devices (such as smartphones or Fire TV sticks on the local Wi-Fi) failed following a system restart where the USB pendrive (`E:` drive) was unplugged, even though `https://media.anisparvez.in` worked.

---

## 2. Root Cause Identified
1. **Application-Bound Rule on Removable Drive**:
   - The inbound firewall rule `MediaServerRust LAN TCP 8000` was previously configured with:
     - `Program: E:\MediaServer\cache\release-build\dual-gpu-validation\release\media-server-api.exe`
     - `RemoteAddress: LocalSubnet`
     - `Profile: Private`
   - When the host rebooted without drive `E:` mounted, Windows Filtering Platform (WFP) could not resolve the AppID for the binary located on `E:`. Even after the pendrive was reconnected, the rule failed to properly bind to incoming traffic.
   - Additionally, `RemoteAddress: LocalSubnet` caused packet drops for requests routed across Wi-Fi or virtual interfaces.

---

## 3. Changes Applied
We updated the Windows Firewall rule for TCP port 8000 to follow the exact same resilient configuration as the production Port 80 and Port 443 rules:
- **Rule Name**: `MediaServerRust LAN TCP 8000`
- **Direction**: Inbound
- **Protocol**: TCP
- **Local Port**: 8000
- **Action**: Allow
- **Profile**: Any
- **Program**: Any (eliminated removable drive path vulnerability)
- **Remote Address**: Any (ensures clean connectivity from Wi-Fi devices, phones, and bridges)

---

## 4. Verification & Test Outcomes

### A. Firewall Filter Inspection
```powershell
DisplayName : MediaServerRust LAN TCP 8000
Profile     : Any
Direction   : Inbound
Action      : Allow
Enabled     : True
Protocol    : TCP
LocalPort   : 8000
Program     : Any
RemoteAddress : Any
```

### B. Remote / Cross-Interface Network Test
- Tested from an isolated network interface (WSL on `172.20.16.1`) attempting to connect to `http://192.168.1.16:8000/api/health`:
  - **Before Fix**: Connection hung and timed out (dropped by Windows Firewall).
  - **After Fix**: **200 OK** in <10ms:
    ```json
    {"engine":"rust","service":"media-server-api","status":"healthy","version":"0.1.0"}
    ```

---

## 5. Instructions for the User
1. Open your phone's browser (at `192.168.1.5`).
2. Navigate to: `http://192.168.1.16:8000/`
3. You should now see the media server React frontend load immediately.
