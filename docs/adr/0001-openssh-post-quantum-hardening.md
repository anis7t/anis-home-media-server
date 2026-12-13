# Use Win32-OpenSSH Preview 10.4 with Strict Post-Quantum KEX

Status: accepted

## Context

Windows inbox `OpenSSH_for_Windows_9.5p2` (`C:\WINDOWS\System32\OpenSSH\sshd.exe`) omits post-quantum key exchange algorithms (`mlkem768x25519-sha256` and `sntrup761x25519-sha512@openssh.com`), causing modern SSH clients (OpenSSH 10.1+) to warn against "store now, decrypt later" exposure. Because `mediaserver` exposes SSH remotely on WAN port `2222`, we chose to upgrade to `Microsoft.OpenSSH.Preview` (`10.4.0.0p1-Preview` in `C:\Program Files\OpenSSH\`) and enforce post-quantum-only KEX (`mlkem768x25519-sha256,sntrup761x25519-sha512@openssh.com`), modern AEAD/EtM algorithms, Ed25519-only host/user keys, `AllowUsers anis7`, `AllowTcpForwarding local`, and `PerSourcePenalties`.

## Considered Options

- **Keep inbox Windows OpenSSH 9.5p2** (and optionally silence client warnings via `WarnWeakCrypto no-pq-kex`): rejected because traffic remains vulnerable to harvest-now-decrypt-later attacks.
- **Run OpenSSH 10.x inside WSL2**: rejected because remote administration targets the native Windows host/PowerShell environment and WSL2 adds boot/network lifecycle complexity.
- **Upgrade to Win32-OpenSSH 10.4 Preview with classical KEX fallback (`curve25519-sha256`)**: rejected because allowing classical fallback permits downgrade/legacy connections instead of guaranteeing PQ key exchange.

## Consequences

- `sshd` runs from `C:\Program Files\OpenSSH\sshd.exe` (`OpenSSH_for_Windows_10.4p1`), which is a Microsoft `Preview` package rather than the inbox `System32\OpenSSH` binary.
- Legacy SSH clients that lack `mlkem768x25519-sha256` or `sntrup761x25519-sha512@openssh.com` (or lack `ssh-ed25519` keys) are rejected at handshake (`no matching key exchange method found`).
- Reverse TCP forwarding (`-R`), agent forwarding (`-A`), X11 forwarding, and tunneling are disabled; local TCP forwarding (`-L` / VS Code Remote-SSH) remains available bound to loopback (`GatewayPorts no`).
- Pre-upgrade configuration and host keys are preserved at `C:\ProgramData\ssh.bak-20261127\`.
