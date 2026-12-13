# Merge User PATH in SSH PowerShell Sessions via AllUsersAllHosts Profile

Status: accepted

## Context

Win32-OpenSSH `10.4.0.0p1-Preview` (`sshd-session`) loads user-scoped environment variables from `HKCU\Environment` but builds `$env:Path` using only Machine `PATH`, omitting User `PATH` entries such as `C:\Users\anis7\AppData\Local\bin` (`router-info`), `.cargo\bin`, and `flutter\bin`. Because `sshd` invokes `powershell.exe -c ...` without `-NoProfile`, we created `C:\Windows\System32\WindowsPowerShell\v1.0\profile.ps1` (`$PROFILE.AllUsersAllHosts`) gated on `if ($env:SSH_CONNECTION)` to dynamically append missing User `PATH` entries at shell startup.

## Considered Options

- **Add `C:\Users\anis7\AppData\Local\bin` to Machine `PATH`**: rejected because it only fixes `%LOCALAPPDATA%\bin` (leaving `.cargo\bin`, `flutter\bin`, `gh`, etc. broken over SSH) and leaks user-profile paths into system-wide Machine `PATH`.
- **Use `$PROFILE.CurrentUserAllHosts` inside OneDrive**: rejected because `C:\Users\anis7\OneDrive\Documents\WindowsPowerShell\profile.ps1` depends on OneDrive path availability, whereas `AllUsersAllHosts` on `C:\Windows\System32\...` is local and `AllowUsers anis7` already restricts SSH to one account.
- **Enable `PermitUserEnvironment` with `~/.ssh/environment`**: rejected because a static snapshot goes stale whenever tools update User `PATH`.

## Consequences

- Default PowerShell SSH sessions (`ssh mediaserver` and `ssh mediaserver <cmd>`) automatically resolve `router-info` and all User `PATH` binaries while keeping Machine `PATH` precedence first.
- Non-PowerShell SSH invocations (`cmd.exe` or `powershell -NoProfile`) still inherit only Machine `PATH` and must invoke user tools by full path.
- Local (non-SSH) PowerShell sessions skip the merge (`$env:SSH_CONNECTION` is unset).
