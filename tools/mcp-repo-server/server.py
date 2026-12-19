"""Self-hosted Streamable HTTP MCP server for e:\\MediaServer (files, admin Git, builds, ECR, AWS EC2/SSM)."""

from __future__ import annotations

import asyncio
import contextlib
import json
import logging
import os
import re
import shlex
import shutil
import subprocess
import sys
import time
from collections.abc import Mapping
from pathlib import Path
from typing import Any

import uvicorn
from mcp.server.auth.settings import AuthSettings
from mcp.server.mcpserver import MCPServer
from mcp.server.transport_security import TransportSecuritySettings
from mcp.types import ToolAnnotations
from pydantic import AnyHttpUrl
from starlette.requests import Request
from starlette.responses import JSONResponse

SERVER_DIR = Path(__file__).resolve().parent
if str(SERVER_DIR) not in sys.path:
    sys.path.insert(0, str(SERVER_DIR))

from oauth import build_oauth_from_env
from runner import BackgroundJobManager, JobRecord, run_command_args
from security import (
    AuditLogger,
    StaticOrJwtTokenVerifier,
    is_protected_main_push,
    is_protected_main_reset,
    is_secret_path,
    load_env_file,
    redact_text,
    resolve_repo_path,
)

logger = logging.getLogger(__name__)

REPO_ROOT = Path(os.environ.get("MCP_REPO_ROOT", str(SERVER_DIR.parent.parent))).resolve()
CARGO_LOCK = asyncio.Semaphore(1)
WEB_LOCK = asyncio.Semaphore(1)
FLUTTER_LOCK = asyncio.Semaphore(1)
DOCKER_LOCK = asyncio.Semaphore(1)

READ_ONLY_LOCAL = ToolAnnotations(
    read_only_hint=True,
    destructive_hint=False,
    idempotent_hint=True,
    open_world_hint=False,
)
READ_ONLY_CHECK = ToolAnnotations(
    read_only_hint=True,
    destructive_hint=False,
    open_world_hint=False,
)
READ_ONLY_REMOTE = ToolAnnotations(
    read_only_hint=True,
    destructive_hint=False,
    open_world_hint=True,
)
MUTATING_LOCAL = ToolAnnotations(
    read_only_hint=False,
    destructive_hint=True,
    open_world_hint=False,
)
MUTATING_REMOTE = ToolAnnotations(
    read_only_hint=False,
    destructive_hint=True,
    open_world_hint=True,
)


def _resolve_bin(name: str, fallbacks: list[str]) -> str:
    """Resolve an executable from PATH or known Windows install locations (for NSSM LocalSystem)."""
    found = shutil.which(name)
    if found:
        return found
    for candidate in fallbacks:
        if Path(candidate).exists():
            return candidate
    return name


CARGO_BIN = _resolve_bin("cargo", [r"C:\Users\anis7\.cargo\bin\cargo.exe"])
FLUTTER_BIN = _resolve_bin("flutter.bat", [r"D:\src\flutter\bin\flutter.bat"])
DART_BIN = _resolve_bin("dart.bat", [r"D:\src\flutter\bin\dart.bat"])
NPM_BIN = _resolve_bin("npm.cmd" if os.name == "nt" else "npm", [r"C:\Program Files\nodejs\npm.cmd"])
GH_BIN = _resolve_bin(
    "gh",
    [
        str(p)
        for p in Path(r"C:\Users\anis7\AppData\Local\Microsoft\WinGet\Packages").glob("GitHub.cli_*/**/gh.exe")
    ],
)
AWS_BIN = _resolve_bin("aws", [r"C:\Program Files\Amazon\AWSCLIV2\aws.exe"])


_MSVC_ENV_PROBED = False
_MSVC_ENV_CACHE: dict[str, str] = {}
_MSVC_ENV_KEYS = {
    "PATH",
    "LIB",
    "LIBPATH",
    "INCLUDE",
    "VCINSTALLDIR",
    "VSINSTALLDIR",
    "VCTOOLSINSTALLDIR",
    "WINDOWSSDKDIR",
    "WINDOWSSDKVERSION",
    "WINDOWSSDKLIBVERSION",
    "UNIVERSALCRTSDKDIR",
    "UCRTVERSION",
    "VSCMD_VER",
    "VSCMD_ARG_TGT_ARCH",
    "VSCMD_ARG_HOST_ARCH",
}


def _find_vcvars64() -> Path | None:
    """Locate Visual Studio / Build Tools `vcvars64.bat` on Windows."""
    override = os.environ.get("MCP_VCVARS64_PATH", "").strip()
    if override and Path(override).is_file():
        return Path(override)

    vswhere_candidates = [
        Path(os.environ.get("ProgramFiles(x86)", r"C:\Program Files (x86)"))
        / "Microsoft Visual Studio"
        / "Installer"
        / "vswhere.exe",
        Path(r"C:\Program Files (x86)\Microsoft Visual Studio\Installer\vswhere.exe"),
        Path(r"C:\Program Files\Microsoft Visual Studio\Installer\vswhere.exe"),
    ]
    for vswhere in vswhere_candidates:
        if not vswhere.is_file():
            continue
        for extra_args in (
            ["-requires", "Microsoft.VisualStudio.Component.VC.Tools.x86.x64"],
            [],
        ):
            try:
                proc = subprocess.run(
                    [str(vswhere), "-latest", "-products", "*", *extra_args, "-property", "installationPath"],
                    capture_output=True,
                    text=True,
                    timeout=10,
                    check=False,
                )
                install_path = proc.stdout.strip().splitlines()[0].strip() if proc.stdout.strip() else ""
                if install_path:
                    vcvars = Path(install_path) / "VC" / "Auxiliary" / "Build" / "vcvars64.bat"
                    if vcvars.is_file():
                        return vcvars
            except (OSError, subprocess.SubprocessError) as exc:
                logger.debug("vswhere probe failed for %s: %s", vswhere, exc)
                continue

    for base in (
        Path(r"C:\Program Files\Microsoft Visual Studio"),
        Path(r"C:\Program Files (x86)\Microsoft Visual Studio"),
        Path(r"D:\Program Files\Microsoft Visual Studio"),
    ):
        if base.is_dir():
            matches = sorted(base.glob("*/*/VC/Auxiliary/Build/vcvars64.bat"), reverse=True)
            if matches:
                return matches[0]
    for direct in (Path(r"D:\BuildTools\VC\Auxiliary\Build\vcvars64.bat"),):
        if direct.is_file():
            return direct
    return None


def _parse_windows_set_output(stdout: str) -> dict[str, str]:
    """Parse `cmd /c set` output into MSVC-relevant environment variables."""
    parsed: dict[str, str] = {}
    for line in stdout.splitlines():
        if "=" not in line or line.startswith("="):
            continue
        key, val = line.split("=", 1)
        upper = key.strip().upper()
        if upper in _MSVC_ENV_KEYS:
            parsed[upper] = val
    return parsed


def _find_windows_kits_roots() -> list[Path]:
    """Locate Windows 10/11 SDK root directories via Registry (`KitsRoot10`) and common paths."""
    candidates: list[Path] = []
    if sys.platform == "win32":
        with contextlib.suppress(ImportError):
            import winreg

            for subkey in (
                r"SOFTWARE\Microsoft\Windows Kits\Installed Roots",
                r"SOFTWARE\WOW6432Node\Microsoft\Windows Kits\Installed Roots",
            ):
                try:
                    with winreg.OpenKey(winreg.HKEY_LOCAL_MACHINE, subkey) as key:
                        val, _ = winreg.QueryValueEx(key, "KitsRoot10")
                        if isinstance(val, str) and val.strip():
                            candidates.append(Path(val.strip()))
                except OSError:
                    continue

    sdk_env = os.environ.get("WINDOWSSDKDIR", "").strip()
    if sdk_env:
        candidates.append(Path(sdk_env))

    candidates.extend(
        [
            Path(r"C:\Program Files (x86)\Windows Kits\10"),
            Path(r"C:\Program Files\Windows Kits\10"),
            Path(r"D:\WindowsKits\10"),
            Path(r"D:\Windows Kits\10"),
        ]
    )

    roots: list[Path] = []
    seen: set[str] = set()
    for p in candidates:
        key = str(p).rstrip("\\/").lower()
        if key not in seen and p.is_dir():
            seen.add(key)
            roots.append(p)
    return roots


def _find_windows_sdk_lib_dirs() -> list[str]:
    """Return `[um\\x64, ucrt\\x64]` from the newest Windows SDK containing `kernel32.lib`."""
    for root in _find_windows_kits_roots():
        kits_lib = root / "Lib"
        if not kits_lib.is_dir():
            continue
        versions = sorted((p for p in kits_lib.iterdir() if p.is_dir()), reverse=True)
        for ver_dir in versions:
            um = ver_dir / "um" / "x64"
            ucrt = ver_dir / "ucrt" / "x64"
            if (um / "kernel32.lib").is_file() and ucrt.is_dir():
                return [str(um), str(ucrt)]
    return []


def _lib_has_kernel32(lib_value: str) -> bool:
    """Return True if any directory in a semicolon-delimited `LIB` string contains `kernel32.lib`."""
    for entry in lib_value.split(os.pathsep):
        cleaned = entry.strip().strip('"')
        if cleaned and (Path(cleaned) / "kernel32.lib").is_file():
            return True
    return False


def _merge_path_lists(primary: str, extra: list[str]) -> str:
    """Append missing directories onto a semicolon-delimited Windows env list without duplicates."""
    parts = [p.strip().strip('"') for p in primary.split(os.pathsep) if p.strip()]
    seen = {p.lower() for p in parts}
    for d in extra:
        if d and d.lower() not in seen:
            parts.append(d)
            seen.add(d.lower())
    return os.pathsep.join(parts)


def _discover_msvc_env_fallback() -> dict[str, str]:
    """Direct filesystem + registry fallback for MSVC `link.exe` and Windows SDK `LIB` directories."""
    msvc_bins: list[Path] = []
    for base in (
        Path(r"C:\Program Files\Microsoft Visual Studio"),
        Path(r"C:\Program Files (x86)\Microsoft Visual Studio"),
        Path(r"D:\Program Files\Microsoft Visual Studio"),
        Path(r"D:\BuildTools"),
    ):
        if base.is_dir():
            msvc_bins.extend(base.glob("**/VC/Tools/MSVC/*/bin/Hostx64/x64/link.exe"))
    if not msvc_bins:
        return {}
    link_exe = max(msvc_bins)
    bin_dir = link_exe.parent
    msvc_root = bin_dir.parent.parent.parent  # .../VC/Tools/MSVC/<ver>
    lib_dirs: list[str] = []
    msvc_lib = msvc_root / "lib" / "x64"
    if msvc_lib.is_dir():
        lib_dirs.append(str(msvc_lib))
    lib_dirs.extend(_find_windows_sdk_lib_dirs())

    result: dict[str, str] = {"PATH": str(bin_dir)}
    if lib_dirs:
        result["LIB"] = os.pathsep.join(lib_dirs)
    return result


def _discover_msvc_env() -> dict[str, str]:
    """Discover and cache MSVC x64 toolchain + Windows SDK environment variables on Windows."""
    global _MSVC_ENV_PROBED, _MSVC_ENV_CACHE
    if os.name != "nt":
        return {}
    if _MSVC_ENV_PROBED:
        return dict(_MSVC_ENV_CACHE)

    _MSVC_ENV_PROBED = True
    if shutil.which("link.exe") and _lib_has_kernel32(os.environ.get("LIB", "")):
        _MSVC_ENV_CACHE = {}
        return {}

    extracted: dict[str, str] = {}
    vcvars = _find_vcvars64()
    if vcvars is not None:
        try:
            probe_env = os.environ.copy()
            probe_env["_MCP_VCVARS"] = str(vcvars)
            proc = subprocess.run(
                ["cmd.exe", "/d", "/c", 'call "%_MCP_VCVARS%" >nul 2>&1 && set'],
                env=probe_env,
                capture_output=True,
                text=True,
                timeout=30,
                check=False,
            )
            candidate = _parse_windows_set_output(proc.stdout)
            if candidate.get("PATH") and shutil.which("link.exe", path=candidate["PATH"]):
                extracted = candidate
        except (OSError, subprocess.SubprocessError) as exc:
            logger.debug("vcvars64 probe failed for %s: %s", vcvars, exc)

    if not extracted:
        extracted = _discover_msvc_env_fallback()

    if not _lib_has_kernel32(extracted.get("LIB", "")):
        sdk_libs = _find_windows_sdk_lib_dirs()
        if sdk_libs:
            extracted["LIB"] = _merge_path_lists(extracted.get("LIB", ""), sdk_libs)

    _MSVC_ENV_CACHE = extracted
    return dict(_MSVC_ENV_CACHE)


_MEDIA_TOOLS_PROBED = False
_MEDIA_TOOLS_CACHE: dict[str, str] = {}
_MEDIA_TOOL_NAMES = ("ffmpeg", "ffprobe", "mkvextract")


def _read_windows_user_path_dirs(username: str = "anis7") -> list[str]:
    """Read existing directories from a local user's Registry `Environment\\Path` (useful under NSSM LocalSystem)."""
    if sys.platform != "win32":
        return []
    try:
        import winreg
    except ImportError:
        return []

    target_suffix = f"\\{username.lower()}"
    profile_sid: str | None = None
    profile_dir: str = rf"C:\Users\{username}"
    try:
        profile_list_key = r"SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList"
        with winreg.OpenKey(winreg.HKEY_LOCAL_MACHINE, profile_list_key) as plist:
            subkey_count = winreg.QueryInfoKey(plist)[0]
            for idx in range(subkey_count):
                sid = winreg.EnumKey(plist, idx)
                try:
                    with winreg.OpenKey(plist, sid) as sk:
                        img_path, _ = winreg.QueryValueEx(sk, "ProfileImagePath")
                        if isinstance(img_path, str) and img_path.rstrip("\\").lower().endswith(target_suffix):
                            profile_sid = sid
                            profile_dir = img_path.rstrip("\\")
                            break
                except OSError:
                    continue
    except OSError:
        return []

    if not profile_sid:
        return []

    raw_path = ""
    try:
        with winreg.OpenKey(winreg.HKEY_USERS, rf"{profile_sid}\Environment") as env_key:
            val, _ = winreg.QueryValueEx(env_key, "Path")
            if isinstance(val, str):
                raw_path = val
    except OSError:
        return []

    if not raw_path:
        return []

    replacements = {
        "%userprofile%": profile_dir,
        "%localappdata%": rf"{profile_dir}\AppData\Local",
        "%appdata%": rf"{profile_dir}\AppData\Roaming",
    }
    dirs: list[str] = []
    seen: set[str] = set()
    for entry in raw_path.split(os.pathsep):
        cleaned = entry.strip().strip('"')
        if not cleaned:
            continue
        lower = cleaned.lower()
        for token, target in replacements.items():
            if token in lower:
                pos = lower.find(token)
                cleaned = cleaned[:pos] + target + cleaned[pos + len(token) :]
                lower = cleaned.lower()
        cleaned = os.path.expandvars(cleaned)
        key = cleaned.rstrip("\\/").lower()
        if key not in seen and Path(cleaned).is_dir():
            seen.add(key)
            dirs.append(cleaned)
    return dirs


def _windows_media_search_dirs(username: str = "anis7") -> list[Path]:
    """Return ordered candidate directories where ffmpeg, ffprobe, and mkvextract commonly live on Windows."""
    profile_dir = Path(os.environ.get("USERPROFILE", rf"C:\Users\{username}"))
    if not profile_dir.is_dir() or profile_dir.name.lower() == "systemprofile":
        profile_dir = Path(rf"C:\Users\{username}")

    candidates: list[Path] = [Path(d) for d in _read_windows_user_path_dirs(username)]
    candidates.extend(
        [
            profile_dir / "AppData" / "Local" / "Microsoft" / "WinGet" / "Links",
            profile_dir / "scoop" / "shims",
            Path(r"C:\ProgramData\chocolatey\bin"),
            Path(r"C:\MediaServer\bin"),
            Path(r"C:\ffmpeg\bin"),
            Path(r"D:\ffmpeg\bin"),
            Path(r"C:\Program Files\ffmpeg\bin"),
            Path(r"C:\Program Files\FFmpeg\bin"),
            Path(r"C:\Tools\ffmpeg\bin"),
            Path(r"C:\Program Files\MKVToolNix"),
            Path(r"C:\Program Files (x86)\MKVToolNix"),
            Path(r"D:\Program Files\MKVToolNix"),
            REPO_ROOT / "bin",
        ]
    )

    unique: list[Path] = []
    seen: set[str] = set()
    for p in candidates:
        key = str(p).rstrip("\\/").lower()
        if key not in seen and p.is_dir():
            seen.add(key)
            unique.append(p)
    return unique


def _resolve_real_exe(path: Path) -> str:
    """Resolve symlinks (e.g. WinGet Links) to the real binary path when accessible."""
    with contextlib.suppress(OSError):
        resolved = path.resolve(strict=True)
        if resolved.is_file():
            return str(resolved)
    return str(path)


def _discover_media_tools(*, force_refresh: bool = False) -> dict[str, str]:
    """Discover and cache `ffmpeg`, `ffprobe`, and `mkvextract` executable paths (handles NSSM LocalSystem)."""
    global _MEDIA_TOOLS_PROBED, _MEDIA_TOOLS_CACHE
    if _MEDIA_TOOLS_PROBED and not force_refresh:
        return dict(_MEDIA_TOOLS_CACHE)

    _MEDIA_TOOLS_PROBED = True
    found: dict[str, str] = {}
    ext = ".exe" if os.name == "nt" else ""

    # 1. Explicit environment overrides (highest precedence)
    env_override_keys = {
        "ffmpeg": ("MCP_FFMPEG_BIN", "FFMPEG_BIN"),
        "ffprobe": ("MCP_FFPROBE_BIN", "FFPROBE_BIN"),
        "mkvextract": ("MCP_MKVEXTRACT_BIN", "MKVEXTRACT_BIN"),
    }
    for name in _MEDIA_TOOL_NAMES:
        for env_key in env_override_keys[name]:
            raw = os.environ.get(env_key, "").strip().strip('"')
            if raw and Path(raw).is_file():
                found[name] = _resolve_real_exe(Path(raw))
                break

    # 2. Current PATH
    for name in _MEDIA_TOOL_NAMES:
        if name not in found:
            which_hit = shutil.which(name)
            if which_hit:
                found[name] = _resolve_real_exe(Path(which_hit))

    # 3. Windows user Registry PATH + common directories + WinGet Packages glob
    if os.name == "nt" and len(found) < len(_MEDIA_TOOL_NAMES):
        search_dirs = _windows_media_search_dirs()
        for name in _MEDIA_TOOL_NAMES:
            if name in found:
                continue
            exe_name = f"{name}{ext}"
            for d in search_dirs:
                candidate = d / exe_name
                if candidate.is_file():
                    found[name] = _resolve_real_exe(candidate)
                    break

        # Sibling check: if ffmpeg was found, ffprobe is almost always next to it (and vice versa)
        for src, sibling in (("ffmpeg", "ffprobe"), ("ffprobe", "ffmpeg")):
            if src in found and sibling not in found:
                sib_path = Path(found[src]).parent / f"{sibling}{ext}"
                if sib_path.is_file():
                    found[sibling] = _resolve_real_exe(sib_path)

        # Targeted WinGet package scan for any still-missing binaries
        if len(found) < len(_MEDIA_TOOL_NAMES):
            winget_roots = [
                Path(r"C:\Users\anis7\AppData\Local\Microsoft\WinGet\Packages"),
                Path(r"C:\Program Files\WinGet\Packages"),
            ]
            glob_patterns = {
                "ffmpeg": ("*FFmpeg*/**/ffmpeg.exe", "*ffmpeg*/**/ffmpeg.exe", "*Gyan*/**/ffmpeg.exe", "*BtbN*/**/ffmpeg.exe"),
                "ffprobe": ("*FFmpeg*/**/ffprobe.exe", "*ffmpeg*/**/ffprobe.exe", "*Gyan*/**/ffprobe.exe", "*BtbN*/**/ffprobe.exe"),
                "mkvextract": ("*MKVToolNix*/**/mkvextract.exe", "*MoritzBunkus*/**/mkvextract.exe"),
            }
            for name in _MEDIA_TOOL_NAMES:
                if name in found:
                    continue
                for wg_root in winget_roots:
                    if not wg_root.is_dir():
                        continue
                    for pat in glob_patterns[name]:
                        matches = sorted(wg_root.glob(pat), reverse=True)
                        if matches:
                            found[name] = _resolve_real_exe(matches[0])
                            break
                    if name in found:
                        break

    _MEDIA_TOOLS_CACHE = found
    return dict(_MEDIA_TOOLS_CACHE)


def _set_env_ci(env: dict[str, str], key: str, value: str) -> None:
    """Set an environment variable case-insensitively on Windows so `Path`/`PATH` never duplicate."""
    if os.name == "nt":
        for existing in list(env.keys()):
            if existing.lower() == key.lower() and existing != key:
                env.pop(existing, None)
    env[key] = value


def _get_env_ci(env: Mapping[str, str], key: str, default: str = "") -> str:
    if os.name == "nt":
        for existing, val in env.items():
            if existing.lower() == key.lower():
                return val
        return default
    return env.get(key, default)


def _build_subprocess_env(*, include_msvc: bool = False) -> dict[str, str]:
    """Ensure toolchain directories, optional MSVC linker env, and CI flags are present under NSSM LocalSystem."""
    env = os.environ.copy()
    extra_dirs: list[str] = []
    for binary in (CARGO_BIN, FLUTTER_BIN, DART_BIN, NPM_BIN, GH_BIN, AWS_BIN):
        p = Path(binary)
        if p.parent.is_dir() and str(p.parent) not in {".", ""}:
            extra_dirs.append(str(p.parent))

    for media_bin in _discover_media_tools().values():
        p = Path(media_bin)
        if p.parent.is_dir() and str(p.parent) not in {".", ""}:
            extra_dirs.append(str(p.parent))

    if os.name == "nt":
        for candidate in (
            r"C:\Users\anis7\.cargo\bin",
            r"D:\src\flutter\bin",
            r"C:\Program Files\nodejs",
            r"C:\Program Files\Git\cmd",
            r"C:\Program Files\Amazon\AWSCLIV2",
            r"C:\Users\anis7\AppData\Roaming\npm",
        ):
            if Path(candidate).is_dir():
                extra_dirs.append(candidate)
        pub_cache = Path(r"C:\Users\anis7\AppData\Local\Pub\Cache")
        if pub_cache.is_dir():
            env.setdefault("PUB_CACHE", str(pub_cache))
        aws_dir = Path(r"C:\Users\anis7\.aws")
        if (aws_dir / "config").is_file():
            env.setdefault("AWS_CONFIG_FILE", str(aws_dir / "config"))
        if (aws_dir / "credentials").is_file():
            env.setdefault("AWS_SHARED_CREDENTIALS_FILE", str(aws_dir / "credentials"))

        if include_msvc:
            msvc_env = _discover_msvc_env()
            msvc_path = msvc_env.pop("PATH", "")
            for k, v in msvc_env.items():
                _set_env_ci(env, k, v)
            if msvc_path:
                extra_dirs.extend([p for p in msvc_path.split(os.pathsep) if p])

    current_path = _get_env_ci(env, "PATH", "")
    path_parts = [p for p in current_path.split(os.pathsep) if p]
    seen_lower = {p.lower() for p in path_parts}
    prepend = [d for d in dict.fromkeys(extra_dirs) if d.lower() not in seen_lower]
    if prepend:
        _set_env_ci(env, "PATH", os.pathsep.join([*prepend, *path_parts]))

    env.setdefault("CI", "true")
    env.setdefault("FLUTTER_SUPPRESS_ANALYTICS", "true")
    env.setdefault("NO_COLOR", "1")
    env.setdefault("CARGO_TERM_COLOR", "never")
    env.setdefault("GIT_TERMINAL_PROMPT", "0")
    return env


def _git_command_args(git_args: list[str], env: Mapping[str, str] | None = None) -> list[str]:
    """Build git argv, wiring `gh auth git-credential` for github.com when GH_TOKEN is set."""
    source_env = env if env is not None else os.environ
    gh_token = (
        _get_env_ci(source_env, "GH_TOKEN", "") or _get_env_ci(source_env, "GITHUB_TOKEN", "")
    ).strip()
    if not gh_token:
        return ["git", *git_args]
    gh_cmd = shlex.quote(GH_BIN.replace("\\", "/"))
    return [
        "git",
        "-c",
        "credential.https://github.com.helper=",
        "-c",
        f"credential.https://github.com.helper=!{gh_cmd} auth git-credential",
        *git_args,
    ]


def _format_cmd_result(res: dict[str, Any]) -> str:
    parts = [f"exit_code: {res['returncode']}"]
    if res.get("timed_out"):
        parts.append("timed_out: true")
    if res["stdout"].strip():
        parts.append(f"stdout:\n{res['stdout'].rstrip()}")
    if res["stderr"].strip():
        parts.append(f"stderr:\n{res['stderr'].rstrip()}")
    return "\n".join(parts)


async def _current_git_branch(repo_root: Path) -> str:
    res = await run_command_args(
        ["git", "rev-parse", "--abbrev-ref", "HEAD"],
        cwd=repo_root,
        timeout=15,
    )
    return res["stdout"].strip()


_EC2_INSTANCE_ID_RE = re.compile(r"^i-[0-9a-f]{8,17}$")
_AWS_REGION_RE = re.compile(r"^[a-z]{2}(?:-[a-z]+)+-\d+$")
_AWS_PROFILE_RE = re.compile(r"^[A-Za-z0-9_.-]+$")
_AWS_PROJECT_TAG_RE = re.compile(r"^[A-Za-z0-9_.:/-]*$")
_SSM_TERMINAL_STATUSES = {"Success", "Failed", "Cancelled", "TimedOut", "Cancelling"}


def _validate_aws_profile_and_region(aws_region: str, aws_profile: str) -> tuple[str, str]:
    clean_region = aws_region.strip()
    clean_profile = aws_profile.strip()
    if not clean_region or not _AWS_REGION_RE.match(clean_region):
        raise ValueError(f"Invalid aws_region: {aws_region!r}")
    if not clean_profile or clean_profile.startswith("-") or not _AWS_PROFILE_RE.match(clean_profile):
        raise ValueError(f"Invalid aws_profile: {aws_profile!r}")
    return clean_region, clean_profile


def _validate_ec2_instance_id(instance_id: str) -> str:
    clean_id = instance_id.strip()
    if not clean_id or not _EC2_INSTANCE_ID_RE.match(clean_id):
        raise ValueError(f"Invalid EC2 instance_id (expected i-<hex>): {instance_id!r}")
    return clean_id


def _validate_ec2_instance_ids(instance_ids: list[str]) -> list[str]:
    if not instance_ids or not isinstance(instance_ids, list):
        raise ValueError("instance_ids must be a non-empty list of EC2 instance IDs.")
    clean_ids = list(dict.fromkeys(_validate_ec2_instance_id(iid) for iid in instance_ids))
    if len(clean_ids) > 20:
        raise ValueError("instance_ids cannot exceed 20 instances per invocation.")
    return clean_ids


def _format_aws_cli_error(prefix: str, res: dict[str, Any], aws_profile: str) -> str:
    msg = f"{prefix}:\n{_format_cmd_result(res)}"
    stderr_lower = str(res.get("stderr", "")).lower()
    if any(tok in stderr_lower for tok in ("expired", "login", "credentials", "unauthorized", "invalidclienttokenid")):
        login_profile = "ahms-aws-project" if aws_profile == "ahms-aws-mcp" else aws_profile
        msg += f"\nHint: Refresh local AWS CLI session with: aws login --profile {login_profile}"
    return msg


def build_mcp_server(
    *,
    repo_root: Path = REPO_ROOT,
    audit_log_path: Path | None = None,
    bearer_token: str | None = None,
    jwt_signing_key: str | None = None,
    jwks_url: str | None = None,
    issuer_url: str | None = None,
    audience: str | None = None,
    allowed_emails: set[str] | None = None,
    resource_url: str = "https://mcp.anisparvez.in/mcp",
) -> MCPServer:
    """Construct and configure the MCPServer instance with all repo, Git, build, and ECR tools."""
    audit = AuditLogger(audit_log_path or (SERVER_DIR / "logs" / "audit.jsonl"))

    verifier = StaticOrJwtTokenVerifier(
        bearer_token=bearer_token,
        jwt_signing_key=jwt_signing_key,
        jwks_url=jwks_url,
        issuer=issuer_url,
        audience=audience,
        allowed_emails=allowed_emails,
        resource_url=resource_url,
        audit=audit,
    )
    auth_settings = AuthSettings(
        issuer_url=AnyHttpUrl(issuer_url or "https://mcp.anisparvez.in"),
        resource_server_url=AnyHttpUrl(resource_url),
        required_scopes=["repo:admin"],
        validate_token_resource=True,
    )

    mcp = MCPServer(
        name="media-server-repo",
        title="Anis MediaServer Repo & Deploy MCP",
        instructions=(
            "You are operating on the e:\\MediaServer repository. "
            "Use feature branches for edits; force-push and hard-reset on main/master are blocked. "
            "Secrets (.env, secrets/, *.pem) are restricted."
        ),
        token_verifier=verifier,
        auth=auth_settings,
    )

    async def _audited(tool: str, args: dict[str, Any], coro: Any) -> str:
        t0 = time.perf_counter()
        try:
            result = await coro
            audit.record(
                caller="authorized",
                tool=tool,
                args=args,
                ok=True,
                duration_ms=(time.perf_counter() - t0) * 1000.0,
            )
            return result
        except Exception as exc:
            audit.record(
                caller="authorized",
                tool=tool,
                args=args,
                ok=False,
                duration_ms=(time.perf_counter() - t0) * 1000.0,
                error=str(exc),
            )
            raise

    # ------------------------------------------------------------------
    # File Tools (strictly jailed to REPO_ROOT, secret-path protected)
    # ------------------------------------------------------------------

    @mcp.tool(annotations=READ_ONLY_LOCAL)
    async def read_file(path: str, start_line: int = 1, end_line: int = 400) -> str:
        """Read a UTF-8 text file inside e:\\MediaServer (1-indexed inclusive line range)."""
        async def _op() -> str:
            target = resolve_repo_path(repo_root, path)
            if not target.is_file():
                raise FileNotFoundError(f"File not found: {path}")
            lines = target.read_text(encoding="utf-8", errors="replace").splitlines()
            s = max(1, start_line)
            e = min(len(lines), max(s, end_line))
            numbered = [f"{idx}: {lines[idx - 1]}" for idx in range(s, e + 1)]
            return f"Lines {s}-{e} of {len(lines)}:\n" + "\n".join(numbered)

        return await _audited("read_file", {"path": path, "start_line": start_line, "end_line": end_line}, _op())

    @mcp.tool(annotations=MUTATING_LOCAL)
    async def write_file(path: str, content: str, overwrite: bool = False) -> str:
        """Create or overwrite a file inside e:\\MediaServer."""
        async def _op() -> str:
            target = resolve_repo_path(repo_root, path)
            if target.exists() and not overwrite:
                raise FileExistsError(f"File already exists (set overwrite=True to replace): {path}")
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_text(content, encoding="utf-8")
            return f"Wrote {len(content)} chars to {target.relative_to(repo_root).as_posix()}"

        return await _audited("write_file", {"path": path, "overwrite": overwrite}, _op())

    @mcp.tool(annotations=MUTATING_LOCAL)
    async def edit_file(path: str, target_text: str, replacement_text: str) -> str:
        """Replace an exact unique substring in a file inside e:\\MediaServer."""
        async def _op() -> str:
            target = resolve_repo_path(repo_root, path)
            if not target.is_file():
                raise FileNotFoundError(f"File not found: {path}")
            raw = target.read_text(encoding="utf-8")
            count = raw.count(target_text)
            if count == 0:
                raise ValueError("target_text not found in file.")
            if count > 1:
                raise ValueError(f"target_text matched {count} times; provide more surrounding context.")
            updated = raw.replace(target_text, replacement_text, 1)
            target.write_text(updated, encoding="utf-8")
            return f"Edited {target.relative_to(repo_root).as_posix()} successfully."

        return await _audited("edit_file", {"path": path}, _op())

    @mcp.tool(annotations=READ_ONLY_LOCAL)
    async def list_dir(path: str = ".") -> str:
        """List files and subdirectories inside e:\\MediaServer."""
        async def _op() -> str:
            target = resolve_repo_path(repo_root, path, allow_dir=True)
            if not target.is_dir():
                raise NotADirectoryError(f"Not a directory: {path}")
            entries: list[str] = []
            for item in sorted(target.iterdir(), key=lambda p: (not p.is_dir(), p.name.lower())):
                rel = item.relative_to(repo_root).as_posix()
                if item.name in {".git", "node_modules", "target", ".venv"} or is_secret_path(rel):
                    continue
                entries.append(f"{'[DIR] ' if item.is_dir() else '[FILE]'} {rel}")
            return "\n".join(entries[:500]) or "(empty)"

        return await _audited("list_dir", {"path": path}, _op())

    @mcp.tool(annotations=READ_ONLY_LOCAL)
    async def search_files(pattern: str, path: str = ".") -> str:
        """Search tracked repository files using `git grep -n`."""
        async def _op() -> str:
            target = resolve_repo_path(repo_root, path, allow_dir=True)
            rel = target.relative_to(repo_root).as_posix()
            res = await run_command_args(
                ["git", "grep", "-n", "-I", "--max-count=50", pattern, "--", rel],
                cwd=repo_root,
                timeout=30,
            )
            return _format_cmd_result(res)

        return await _audited("search_files", {"pattern": pattern, "path": path}, _op())

    # ------------------------------------------------------------------
    # Admin Git Tools (main-branch force-push / hard-reset protected)
    # ------------------------------------------------------------------

    @mcp.tool(annotations=READ_ONLY_LOCAL)
    async def git_status() -> str:
        """Show current branch and working tree status (`git status -sb`)."""
        return await _audited(
            "git_status",
            {},
            _run_git(["status", "-sb"]),
        )

    async def _run_git(git_args: list[str], timeout: int = 60) -> str:
        env = _build_subprocess_env()
        secrets = [
            tok
            for tok in (
                _get_env_ci(env, "GH_TOKEN", "").strip(),
                _get_env_ci(env, "GITHUB_TOKEN", "").strip(),
            )
            if tok
        ]
        res = await run_command_args(
            _git_command_args(git_args, env=env),
            cwd=repo_root,
            timeout=timeout,
            env=env,
            redact_secrets=secrets or None,
        )
        return _format_cmd_result(res)

    @mcp.tool(annotations=READ_ONLY_LOCAL)
    async def git_diff(staged: bool = False, path: str = "") -> str:
        """Show git diff (working tree or staged)."""
        args = ["diff"]
        if staged:
            args.append("--cached")
        if path:
            resolved = resolve_repo_path(repo_root, path, allow_dir=True)
            args.extend(["--", resolved.relative_to(repo_root).as_posix()])
        return await _audited("git_diff", {"staged": staged, "path": path}, _run_git(args))

    @mcp.tool(annotations=READ_ONLY_LOCAL)
    async def git_log(limit: int = 20, branch: str = "") -> str:
        """Show recent commit history (`git log --oneline`)."""
        args = ["log", f"-n{max(1, min(limit, 100))}", "--oneline"]
        if branch:
            args.append(branch)
        return await _audited("git_log", {"limit": limit, "branch": branch}, _run_git(args))

    @mcp.tool(annotations=MUTATING_LOCAL)
    async def git_branch(action: str = "list", name: str = "", force_delete: bool = False) -> str:
        """Manage branches: action in {'list', 'create', 'delete'}."""
        async def _op() -> str:
            if action == "list":
                return await _run_git(["branch", "-vv"])
            if action == "create":
                if not name:
                    raise ValueError("Branch name is required.")
                return await _run_git(["checkout", "-b", name])
            if action == "delete":
                if not name or name in {"main", "master"}:
                    raise PermissionError("Deleting main/master is not permitted.")
                flag = "-D" if force_delete else "-d"
                return await _run_git(["branch", flag, name])
            raise ValueError(f"Unsupported action: {action}")

        return await _audited("git_branch", {"action": action, "name": name}, _op())

    @mcp.tool(annotations=MUTATING_LOCAL)
    async def git_checkout(ref: str) -> str:
        """Switch branches or checkout a ref (`git checkout <ref>`)."""
        return await _audited("git_checkout", {"ref": ref}, _run_git(["checkout", ref]))

    @mcp.tool(annotations=MUTATING_LOCAL)
    async def git_add(paths: list[str]) -> str:
        """Stage file paths (`git add`). Secret paths are automatically rejected."""
        async def _op() -> str:
            safe_paths: list[str] = []
            for p in paths:
                resolved = resolve_repo_path(repo_root, p, allow_dir=True)
                safe_paths.append(resolved.relative_to(repo_root).as_posix())
            if not safe_paths:
                raise ValueError("At least one path is required.")
            return await _run_git(["add", "--", *safe_paths])

        return await _audited("git_add", {"paths": paths}, _op())

    @mcp.tool(annotations=MUTATING_LOCAL)
    async def git_commit(message: str, stage_all: bool = False) -> str:
        """Create a commit (`git commit -m <message>`)."""
        args = ["commit"]
        if stage_all:
            args.append("-a")
        args.extend(["-m", message])
        return await _audited("git_commit", {"stage_all": stage_all}, _run_git(args))

    @mcp.tool(annotations=READ_ONLY_REMOTE)
    async def git_fetch(remote: str = "origin", prune: bool = True) -> str:
        """Fetch refs from remote (`git fetch`)."""
        args = ["fetch", remote]
        if prune:
            args.append("--prune")
        return await _audited("git_fetch", {"remote": remote, "prune": prune}, _run_git(args, timeout=120))

    @mcp.tool(annotations=MUTATING_LOCAL)
    async def git_merge(source_ref: str, no_ff: bool = False) -> str:
        """Merge a branch/ref into the current branch."""
        args = ["merge"]
        if no_ff:
            args.append("--no-ff")
        args.append(source_ref)
        return await _audited("git_merge", {"source_ref": source_ref, "no_ff": no_ff}, _run_git(args))

    @mcp.tool(annotations=MUTATING_LOCAL)
    async def git_rebase(onto_ref: str) -> str:
        """Rebase the current branch onto `onto_ref`."""
        async def _op() -> str:
            cur = await _current_git_branch(repo_root)
            if cur in {"main", "master"}:
                raise PermissionError("Rebasing main/master directly is blocked.")
            return await _run_git(["rebase", onto_ref])

        return await _audited("git_rebase", {"onto_ref": onto_ref}, _op())

    @mcp.tool(annotations=MUTATING_LOCAL)
    async def git_tag(name: str, message: str = "") -> str:
        """Create a Git tag."""
        args = ["tag"]
        if message:
            args.extend(["-a", name, "-m", message])
        else:
            args.append(name)
        return await _audited("git_tag", {"name": name}, _run_git(args))

    @mcp.tool(annotations=MUTATING_REMOTE)
    async def git_push(
        remote: str = "origin",
        branch: str = "",
        force: bool = False,
        set_upstream: bool = True,
    ) -> str:
        """Push commits to remote. Force-push to main/master is blocked."""
        async def _op() -> str:
            cur = await _current_git_branch(repo_root)
            if is_protected_main_push(branch or None, cur, force=force):
                raise PermissionError("Force-push to main/master is blocked by MCP server policy.")
            args = ["push"]
            if set_upstream:
                args.append("-u")
            if force:
                args.append("--force-with-lease")
            args.append(remote)
            if branch:
                args.append(branch)
            return await _run_git(args, timeout=120)

        return await _audited(
            "git_push",
            {"remote": remote, "branch": branch, "force": force},
            _op(),
        )

    @mcp.tool(annotations=MUTATING_LOCAL)
    async def git_reset(mode: str = "soft", ref: str = "HEAD~1") -> str:
        """Reset current branch (`soft`, `mixed`, or `hard`). Hard reset on main/master is blocked."""
        async def _op() -> str:
            if mode not in {"soft", "mixed", "hard"}:
                raise ValueError("mode must be 'soft', 'mixed', or 'hard'.")
            cur = await _current_git_branch(repo_root)
            if is_protected_main_reset(cur, mode):
                raise PermissionError("Hard reset on main/master is blocked by MCP server policy.")
            return await _run_git(["reset", f"--{mode}", ref])

        return await _audited("git_reset", {"mode": mode, "ref": ref}, _op())

    @mcp.tool(annotations=MUTATING_LOCAL)
    async def git_stash(action: str = "list", message: str = "") -> str:
        """Manage git stash: action in {'list', 'push', 'pop', 'apply'}."""
        if action == "list":
            args = ["stash", "list"]
        elif action == "push":
            args = ["stash", "push"] + (["-m", message] if message else [])
        elif action in {"pop", "apply"}:
            args = ["stash", action]
        else:
            raise ValueError(f"Unsupported stash action: {action}")
        return await _audited("git_stash", {"action": action}, _run_git(args))

    # ------------------------------------------------------------------
    # Build, Test, Background Jobs & AWS ECR Deploy Tools
    # ------------------------------------------------------------------

    def _audit_job_complete(job: JobRecord) -> None:
        audit.record(
            caller="background_job",
            tool=f"{job.tool}:complete",
            args={"job_id": job.job_id, "status": job.status, "returncode": job.returncode},
            ok=job.status == "completed",
            duration_ms=job.elapsed_seconds() * 1000.0,
            error=job.error,
        )

    job_manager = BackgroundJobManager(on_complete=_audit_job_complete)

    def _start_cmd_job(
        *,
        tool: str,
        lock_key: str,
        args: list[str],
        cwd: Path,
        timeout: int,
        include_msvc: bool = False,
    ) -> JobRecord:
        async def _runner(job: JobRecord) -> tuple[str, int | None, bool]:
            env = await asyncio.to_thread(_build_subprocess_env, include_msvc=include_msvc)
            res = await run_command_args(
                args,
                cwd=cwd,
                timeout=timeout,
                env=env,
                on_proc=lambda p: setattr(job, "active_proc", p),
                stdout_chunks=job.stdout_chunks,
                stderr_chunks=job.stderr_chunks,
            )
            return _format_cmd_result(res), res["returncode"], bool(res.get("timed_out"))

        return job_manager.start_job(tool=tool, lock_key=lock_key, runner_coro=_runner)

    @mcp.tool(annotations=READ_ONLY_LOCAL)
    async def get_job_status(job_id: str, wait_seconds: int = 15) -> str:
        """Poll a background build/test/deploy job (waits up to 25s for completion without HTTP timeout)."""
        async def _op() -> str:
            job = job_manager.get_job(job_id)
            if job is None:
                raise KeyError(f"Unknown job_id: {job_id}")
            return await job_manager.wait_and_format(job, wait_seconds=wait_seconds)

        return await _audited("get_job_status", {"job_id": job_id, "wait_seconds": wait_seconds}, _op())

    @mcp.tool(annotations=READ_ONLY_LOCAL)
    async def list_jobs(limit: int = 20) -> str:
        """List recent background build/test/deploy jobs and their current status."""
        async def _op() -> str:
            jobs = job_manager.list_jobs()[: max(1, min(limit, 50))]
            if not jobs:
                return "(no jobs recorded in this server session)"
            lines = [
                f"{j.job_id} | {j.tool} | {j.status} | {j.elapsed_seconds()}s | rc={j.returncode}"
                for j in jobs
            ]
            return "\n".join(lines)

        return await _audited("list_jobs", {"limit": limit}, _op())

    @mcp.tool(annotations=MUTATING_LOCAL)
    async def cancel_job(job_id: str) -> str:
        """Cancel a queued or running background job and kill its Windows process tree."""
        return await _audited("cancel_job", {"job_id": job_id}, job_manager.cancel_job(job_id))

    @mcp.tool(annotations=READ_ONLY_CHECK)
    async def run_cargo_test(package_test_filter: str = "", wait_seconds: int = 15) -> str:
        """Run `cargo test --manifest-path rust/Cargo.toml -- --test-threads=1` (non-blocking if >wait_seconds)."""
        async def _op() -> str:
            args = [CARGO_BIN, "test", "--manifest-path", "rust/Cargo.toml"]
            if package_test_filter:
                args.append(package_test_filter)
            args.extend(["--", "--test-threads=1"])
            job = _start_cmd_job(
                tool="run_cargo_test",
                lock_key="cargo",
                args=args,
                cwd=repo_root,
                timeout=300,
                include_msvc=True,
            )
            return await job_manager.wait_and_format(job, wait_seconds=wait_seconds)

        return await _audited(
            "run_cargo_test",
            {"filter": package_test_filter, "wait_seconds": wait_seconds},
            _op(),
        )

    @mcp.tool(annotations=MUTATING_LOCAL)
    async def run_cargo_fmt(check_only: bool = False, wait_seconds: int = 15) -> str:
        """Run `cargo fmt --manifest-path rust/Cargo.toml` (with `--check` when check_only=True)."""
        async def _op() -> str:
            args = [CARGO_BIN, "fmt", "--manifest-path", "rust/Cargo.toml"]
            if check_only:
                args.append("--check")
            job = _start_cmd_job(
                tool="run_cargo_fmt",
                lock_key="cargo",
                args=args,
                cwd=repo_root,
                timeout=120,
            )
            return await job_manager.wait_and_format(job, wait_seconds=wait_seconds)

        return await _audited(
            "run_cargo_fmt",
            {"check_only": check_only, "wait_seconds": wait_seconds},
            _op(),
        )

    @mcp.tool(annotations=READ_ONLY_CHECK)
    async def run_cargo_clippy(wait_seconds: int = 15) -> str:
        """Run `cargo clippy --manifest-path rust/Cargo.toml --all-targets -- -D warnings` (non-blocking if >wait_seconds)."""
        async def _op() -> str:
            args = [
                CARGO_BIN,
                "clippy",
                "--manifest-path",
                "rust/Cargo.toml",
                "--all-targets",
                "--",
                "-D",
                "warnings",
            ]
            job = _start_cmd_job(
                tool="run_cargo_clippy",
                lock_key="cargo",
                args=args,
                cwd=repo_root,
                timeout=300,
                include_msvc=True,
            )
            return await job_manager.wait_and_format(job, wait_seconds=wait_seconds)

        return await _audited("run_cargo_clippy", {"wait_seconds": wait_seconds}, _op())

    @mcp.tool(annotations=READ_ONLY_CHECK)
    async def run_web_lint(wait_seconds: int = 15) -> str:
        """Run React 19 SPA linter (`npm --prefix web run lint`)."""
        async def _op() -> str:
            job = _start_cmd_job(
                tool="run_web_lint",
                lock_key="web",
                args=[NPM_BIN, "--prefix", "web", "run", "lint"],
                cwd=repo_root,
                timeout=120,
            )
            return await job_manager.wait_and_format(job, wait_seconds=wait_seconds)

        return await _audited("run_web_lint", {"wait_seconds": wait_seconds}, _op())

    @mcp.tool(annotations=READ_ONLY_CHECK)
    async def run_web_typecheck(wait_seconds: int = 15) -> str:
        """Run React 19 SPA TypeScript check (`npm --prefix web run typecheck`)."""
        async def _op() -> str:
            job = _start_cmd_job(
                tool="run_web_typecheck",
                lock_key="web",
                args=[NPM_BIN, "--prefix", "web", "run", "typecheck"],
                cwd=repo_root,
                timeout=120,
            )
            return await job_manager.wait_and_format(job, wait_seconds=wait_seconds)

        return await _audited("run_web_typecheck", {"wait_seconds": wait_seconds}, _op())

    @mcp.tool(annotations=READ_ONLY_CHECK)
    async def run_web_test(test_filter: str = "", wait_seconds: int = 15) -> str:
        """Run React 19 SPA Vitest unit tests (`npm --prefix web run test`, non-blocking if >wait_seconds)."""
        async def _op() -> str:
            args = [NPM_BIN, "--prefix", "web", "run", "test"]
            if test_filter:
                args.extend(["--", test_filter])
            job = _start_cmd_job(
                tool="run_web_test",
                lock_key="web",
                args=args,
                cwd=repo_root,
                timeout=180,
            )
            return await job_manager.wait_and_format(job, wait_seconds=wait_seconds)

        return await _audited("run_web_test", {"test_filter": test_filter, "wait_seconds": wait_seconds}, _op())

    @mcp.tool(annotations=MUTATING_LOCAL)
    async def run_web_build(wait_seconds: int = 15) -> str:
        """Build React 19 SPA production bundle (`npm --prefix web run build`, non-blocking if >wait_seconds)."""
        async def _op() -> str:
            job = _start_cmd_job(
                tool="run_web_build",
                lock_key="web",
                args=[NPM_BIN, "--prefix", "web", "run", "build"],
                cwd=repo_root,
                timeout=180,
            )
            return await job_manager.wait_and_format(job, wait_seconds=wait_seconds)

        return await _audited("run_web_build", {"wait_seconds": wait_seconds}, _op())

    @mcp.tool(annotations=MUTATING_LOCAL)
    async def run_android_build(
        release_mode: bool = False,
        channel: str = "developer",
        version: str = "",
        version_code: int | None = None,
        notes: str = "",
        dry_run: bool = False,
        timeout_seconds: int = 900,
        wait_seconds: int = 15,
    ) -> str:
        """Build Android APK via `flutter build apk --debug` or `scripts/release_android.py` (non-blocking if >wait_seconds; timeout_seconds clamped 60..3600)."""
        async def _op() -> str:
            clamped_timeout = max(60, min(int(timeout_seconds), 3600))
            if not release_mode:
                args = [FLUTTER_BIN, "build", "apk", "--debug"]
                cwd = repo_root / "flutter_client"
            else:
                clean_channel = channel.strip().lower()
                if clean_channel not in {"developer", "production"}:
                    raise ValueError("channel must be one of: developer, production.")
                clean_version = version.strip()
                if not clean_version or "\x00" in clean_version or clean_version.startswith("-"):
                    raise ValueError("version is required for release_mode and must be a safe version string.")
                if version_code is not None and int(version_code) <= 0:
                    raise ValueError("version_code must be a positive integer when provided.")
                args = [
                    sys.executable,
                    "scripts/release_android.py",
                    "--channel",
                    clean_channel,
                    "--version",
                    clean_version,
                    "--flutter",
                    FLUTTER_BIN,
                ]
                if version_code is not None:
                    args.extend(["--version-code", str(int(version_code))])
                if notes.strip():
                    args.extend(["--notes", notes.strip()])
                if dry_run:
                    args.append("--dry-run")
                cwd = repo_root

            job = _start_cmd_job(
                tool="run_android_build",
                lock_key="flutter",
                args=args,
                cwd=cwd,
                timeout=clamped_timeout,
            )
            return await job_manager.wait_and_format(job, wait_seconds=wait_seconds)

        return await _audited(
            "run_android_build",
            {
                "release_mode": release_mode,
                "channel": channel,
                "version": version,
                "version_code": version_code,
                "dry_run": dry_run,
                "timeout_seconds": timeout_seconds,
                "wait_seconds": wait_seconds,
            },
            _op(),
        )

    @mcp.tool(annotations=MUTATING_LOCAL)
    async def run_dart_format(
        paths: list[str] | None = None,
        check_only: bool = False,
        wait_seconds: int = 15,
    ) -> str:
        """Run `dart format` inside `flutter_client/` (with `--output=none --set-exit-if-changed` when check_only=True)."""
        async def _op() -> str:
            args = [DART_BIN, "format"]
            if check_only:
                args.extend(["--output=none", "--set-exit-if-changed"])
            target_paths = paths if paths else ["lib", "test"]
            flutter_root = (repo_root / "flutter_client").resolve()
            for raw_path in target_paths:
                cleaned = raw_path.strip()
                if (
                    not cleaned
                    or cleaned.startswith("-")
                    or "\x00" in cleaned
                    or any(ch in cleaned for ch in ("\n", "\r"))
                ):
                    raise ValueError(
                        "Invalid path in paths: must be a safe relative path inside flutter_client/."
                    )
                normalized = cleaned.replace("\\", "/").removeprefix("flutter_client/")
                resolved = (flutter_root / normalized).resolve()
                try:
                    resolved.relative_to(flutter_root)
                except ValueError as exc:
                    raise PermissionError("dart format path escapes flutter_client/ directory.") from exc
                args.append(normalized)

            job = _start_cmd_job(
                tool="run_dart_format",
                lock_key="flutter",
                args=args,
                cwd=repo_root / "flutter_client",
                timeout=120,
            )
            return await job_manager.wait_and_format(job, wait_seconds=wait_seconds)

        return await _audited(
            "run_dart_format",
            {"paths": paths, "check_only": check_only, "wait_seconds": wait_seconds},
            _op(),
        )

    @mcp.tool(annotations=READ_ONLY_CHECK)
    async def run_flutter_analyze(no_pub: bool = False, wait_seconds: int = 15) -> str:
        """Run `flutter analyze` inside `flutter_client/` (non-blocking if >wait_seconds)."""
        async def _op() -> str:
            args = [FLUTTER_BIN, "analyze"]
            if no_pub:
                args.append("--no-pub")
            job = _start_cmd_job(
                tool="run_flutter_analyze",
                lock_key="flutter",
                args=args,
                cwd=repo_root / "flutter_client",
                timeout=180,
            )
            return await job_manager.wait_and_format(job, wait_seconds=wait_seconds)

        return await _audited("run_flutter_analyze", {"no_pub": no_pub, "wait_seconds": wait_seconds}, _op())

    @mcp.tool(annotations=READ_ONLY_CHECK)
    async def run_flutter_test(
        test_path: str = "",
        name_filter: str = "",
        no_pub: bool = False,
        timeout_seconds: int = 300,
        wait_seconds: int = 15,
    ) -> str:
        """Run `flutter test` inside `flutter_client/` (non-blocking if >wait_seconds; timeout_seconds clamped 60..3600)."""
        async def _op() -> str:
            clamped_timeout = max(60, min(int(timeout_seconds), 3600))
            args = [FLUTTER_BIN, "test"]
            if no_pub:
                args.append("--no-pub")

            cleaned_name = name_filter.strip()
            if cleaned_name:
                if (
                    cleaned_name.startswith("-")
                    or "\x00" in cleaned_name
                    or any(ch in cleaned_name for ch in ("\n", "\r"))
                ):
                    raise ValueError(
                        "Invalid name_filter: must not start with '-' or contain null/newline characters."
                    )
                args.extend(["--name", cleaned_name])

            cleaned_path = test_path.strip()
            if cleaned_path:
                if (
                    cleaned_path.startswith("-")
                    or "\x00" in cleaned_path
                    or any(ch in cleaned_path for ch in ("\n", "\r"))
                ):
                    raise ValueError(
                        "Invalid test_path: must be a relative path inside flutter_client/ without leading '-'."
                    )
                normalized = cleaned_path.replace("\\", "/").removeprefix("flutter_client/")
                flutter_root = (repo_root / "flutter_client").resolve()
                resolved = (flutter_root / normalized).resolve()
                try:
                    resolved.relative_to(flutter_root)
                except ValueError as exc:
                    raise PermissionError("test_path escapes flutter_client/ directory.") from exc
                args.append(normalized)

            job = _start_cmd_job(
                tool="run_flutter_test",
                lock_key="flutter",
                args=args,
                cwd=repo_root / "flutter_client",
                timeout=clamped_timeout,
            )
            return await job_manager.wait_and_format(job, wait_seconds=wait_seconds)

        return await _audited(
            "run_flutter_test",
            {
                "test_path": test_path,
                "name_filter": name_filter,
                "no_pub": no_pub,
                "timeout_seconds": timeout_seconds,
                "wait_seconds": wait_seconds,
            },
            _op(),
        )

    @mcp.tool(annotations=READ_ONLY_LOCAL)
    async def inspect_toolchain(include_msvc: bool = True, refresh: bool = False) -> str:
        """Inspect resolved build/media tool paths (ffmpeg, ffprobe, mkvextract, MSVC, Windows SDK) without exposing secrets."""
        async def _op() -> str:
            global _MSVC_ENV_PROBED, _MSVC_ENV_CACHE, _MEDIA_TOOLS_PROBED, _MEDIA_TOOLS_CACHE
            if refresh:
                _MSVC_ENV_PROBED = False
                _MSVC_ENV_CACHE = {}
                _MEDIA_TOOLS_PROBED = False
                _MEDIA_TOOLS_CACHE = {}

            env = await asyncio.to_thread(_build_subprocess_env, include_msvc=include_msvc)
            eff_path = _get_env_ci(env, "PATH", "")
            probe_names = [
                "cargo",
                "rustc",
                "git",
                "node",
                "npm",
                "flutter",
                "gh",
                "docker",
                "aws",
                "ffmpeg",
                "ffprobe",
                "mkvextract",
            ]
            if os.name == "nt":
                probe_names.insert(2, "link.exe")

            binaries = {name: shutil.which(name, path=eff_path) for name in probe_names}
            report: dict[str, Any] = {
                "os": os.name,
                "python_executable": sys.executable,
                "repo_root": str(repo_root),
                "binaries": binaries,
                "media_tools_discovered": _discover_media_tools(),
                "effective_path_count": len([p for p in eff_path.split(os.pathsep) if p]),
            }
            if os.name == "nt":
                report["user_registry_path_dirs"] = _read_windows_user_path_dirs()
                if include_msvc:
                    lib_val = _get_env_ci(env, "LIB", "")
                    vcvars = _find_vcvars64()
                    report["msvc"] = {
                        "vcvars64": str(vcvars) if vcvars else None,
                        "windows_kits_roots": [str(p) for p in _find_windows_kits_roots()],
                        "windowssdkdir": _get_env_ci(env, "WINDOWSSDKDIR", "") or None,
                        "lib_has_kernel32": _lib_has_kernel32(lib_val),
                        "lib_dirs": [p for p in lib_val.split(os.pathsep) if p],
                    }
            return json.dumps(report, indent=2)

        return await _audited("inspect_toolchain", {"include_msvc": include_msvc, "refresh": refresh}, _op())

    @mcp.tool(annotations=READ_ONLY_CHECK)
    async def run_mcp_tests(test_filter: str = "", wait_seconds: int = 15) -> str:
        """Run the MCP repo-server pytest suite (`tools/mcp-repo-server/tests`, non-blocking if >wait_seconds)."""
        async def _op() -> str:
            cleaned_filter = test_filter.strip()
            if cleaned_filter and (
                cleaned_filter.startswith("-")
                or any(ch in cleaned_filter for ch in (";", "&", "|", "`", "$", "\n", "\r"))
            ):
                raise ValueError(
                    "Invalid test_filter: must be a pytest -k expression without leading '-' or shell operators."
                )
            args = [sys.executable, "-m", "pytest", str(SERVER_DIR / "tests"), "-v"]
            if cleaned_filter:
                args.extend(["-k", cleaned_filter])
            job = _start_cmd_job(
                tool="run_mcp_tests",
                lock_key="mcp_tests",
                args=args,
                cwd=SERVER_DIR,
                timeout=120,
                include_msvc=False,
            )
            return await job_manager.wait_and_format(job, wait_seconds=wait_seconds)

        return await _audited("run_mcp_tests", {"test_filter": test_filter, "wait_seconds": wait_seconds}, _op())

    @mcp.tool(annotations=MUTATING_REMOTE)
    async def trigger_ecr_release(ref: str = "main", aws_region: str = "", ecr_repository: str = "") -> str:
        """Dispatch GitHub Actions `.github/workflows/ecr-release.yml` via `gh` CLI (OIDC build & push to ECR)."""
        async def _op() -> str:
            args = [GH_BIN, "workflow", "run", "ecr-release.yml", "--ref", ref]
            if aws_region:
                args.extend(["-f", f"aws_region={aws_region}"])
            if ecr_repository:
                args.extend(["-f", f"ecr_repository={ecr_repository}"])
            res = await run_command_args(args, cwd=repo_root, timeout=60, env=_build_subprocess_env())
            return _format_cmd_result(res)

        return await _audited(
            "trigger_ecr_release",
            {"ref": ref, "aws_region": aws_region, "ecr_repository": ecr_repository},
            _op(),
        )

    @mcp.tool(annotations=READ_ONLY_REMOTE)
    async def gh_auth_status(hostname: str = "github.com") -> str:
        """Check authenticated GitHub CLI status (`gh auth status`) using the server's `gh` environment."""
        async def _op() -> str:
            args = [GH_BIN, "auth", "status"]
            if hostname.strip():
                args.extend(["--hostname", hostname.strip()])
            res = await run_command_args(args, cwd=repo_root, timeout=30, env=_build_subprocess_env())
            return _format_cmd_result(res)

        return await _audited("gh_auth_status", {"hostname": hostname}, _op())

    @mcp.tool(annotations=READ_ONLY_REMOTE)
    async def gh_pr_list(
        state: str = "open",
        base: str = "",
        head: str = "",
        limit: int = 20,
    ) -> str:
        """List pull requests in the repository via `gh pr list`."""
        async def _op() -> str:
            clean_state = state.strip().lower()
            if clean_state not in {"open", "closed", "merged", "all"}:
                raise ValueError("state must be one of: open, closed, merged, all.")
            clamped_limit = max(1, min(int(limit), 100))
            args = [
                GH_BIN,
                "pr",
                "list",
                "--state",
                clean_state,
                "--limit",
                str(clamped_limit),
                "--json",
                "number,title,state,headRefName,baseRefName,url,isDraft",
            ]
            if base.strip():
                args.extend(["--base", base.strip()])
            if head.strip():
                args.extend(["--head", head.strip()])
            res = await run_command_args(args, cwd=repo_root, timeout=45, env=_build_subprocess_env())
            return _format_cmd_result(res)

        return await _audited(
            "gh_pr_list",
            {"state": state, "base": base, "head": head, "limit": limit},
            _op(),
        )

    @mcp.tool(annotations=MUTATING_REMOTE)
    async def gh_pr_create(
        title: str,
        body: str = "",
        base: str = "main",
        head: str = "",
        draft: bool = False,
    ) -> str:
        """Create a GitHub pull request via `gh pr create`."""
        async def _op() -> str:
            clean_title = title.strip()
            if not clean_title:
                raise ValueError("PR title is required.")
            head_branch = head.strip() or (await _current_git_branch(repo_root)).strip()
            if not head_branch or head_branch == "HEAD":
                raise ValueError("Head branch could not be determined; pass `head` explicitly.")
            args = [
                GH_BIN,
                "pr",
                "create",
                "--base",
                base.strip() or "main",
                "--head",
                head_branch,
                "--title",
                clean_title,
                "--body",
                body,
            ]
            if draft:
                args.append("--draft")
            res = await run_command_args(args, cwd=repo_root, timeout=60, env=_build_subprocess_env())
            return _format_cmd_result(res)

        return await _audited(
            "gh_pr_create",
            {"title": title, "base": base, "head": head, "draft": draft},
            _op(),
        )

    @mcp.tool(annotations=MUTATING_REMOTE)
    async def gh_run(args: list[str], timeout: int = 90) -> str:
        """Run an explicit argument list against `gh` CLI (no shell; blocks interactive `auth login` and destructive `repo delete`)."""
        async def _op() -> str:
            if not args or not all(isinstance(a, str) and a.strip() for a in args):
                raise ValueError("args must be a non-empty list of non-empty string arguments.")
            lowered = [a.strip().lower() for a in args]
            if lowered[:2] == ["auth", "login"]:
                raise PermissionError("Interactive `gh auth login` is not supported over MCP; authenticate on the host first.")
            if lowered[:2] == ["repo", "delete"]:
                raise PermissionError("`gh repo delete` is blocked by MCP server policy.")
            clamped_timeout = max(5, min(int(timeout), 300))
            res = await run_command_args(
                [GH_BIN, *[a.strip() for a in args]],
                cwd=repo_root,
                timeout=clamped_timeout,
                env=_build_subprocess_env(),
            )
            return _format_cmd_result(res)

        return await _audited("gh_run", {"args": args, "timeout": timeout}, _op())

    @mcp.tool(annotations=MUTATING_REMOTE)
    async def build_and_push_ecr(
        aws_region: str = "ap-southeast-2",
        ecr_repository: str = "media-server-pilot",
        aws_profile: str = "ahms-aws-project",
        update_ssm: bool = False,
        ssm_param_name: str = "/media-server-pilot/IMAGE_REF",
        wait_seconds: int = 15,
    ) -> str:
        """Build linux/amd64 container, verify image contract (10001:10001 & no secrets), and push sha-<short> to AWS ECR."""
        async def _op() -> str:
            env = _build_subprocess_env()

            async def _runner(job: JobRecord) -> tuple[str, int | None, bool]:
                def _step_proc(p: asyncio.subprocess.Process | None) -> None:
                    job.active_proc = p

                job.progress_lines.append("1/7 Resolving git SHA...")
                sha_res = await run_command_args(
                    ["git", "rev-parse", "--short=7", "HEAD"],
                    cwd=repo_root,
                    timeout=15,
                    env=env,
                    on_proc=_step_proc,
                )
                if sha_res["returncode"] != 0:
                    return "Failed to resolve git SHA:\n" + _format_cmd_result(sha_res), sha_res["returncode"], bool(sha_res.get("timed_out"))
                image_tag = f"sha-{sha_res['stdout'].strip()}"
                local_tag = f"media-server-api:{image_tag}"

                job.progress_lines.append(f"2/7 Building {local_tag} (linux/amd64)...")
                build_res = await run_command_args(
                    ["docker", "build", "--platform", "linux/amd64", "--target", "runtime", "-t", local_tag, "."],
                    cwd=repo_root,
                    timeout=900,
                    env=env,
                    on_proc=_step_proc,
                    stdout_chunks=job.stdout_chunks,
                    stderr_chunks=job.stderr_chunks,
                )
                if build_res["returncode"] != 0:
                    return "Docker build failed:\n" + _format_cmd_result(build_res), build_res["returncode"], bool(build_res.get("timed_out"))

                job.progress_lines.append("3/7 Verifying image contract (10001:10001 & secret hygiene)...")
                inspect_res = await run_command_args(
                    ["docker", "image", "inspect", "-f", "{{.Config.User}}||{{json .Config.Env}}", local_tag],
                    cwd=repo_root,
                    timeout=30,
                    env=env,
                    on_proc=_step_proc,
                )
                if inspect_res["returncode"] != 0:
                    return "Docker inspect failed:\n" + _format_cmd_result(inspect_res), inspect_res["returncode"], bool(inspect_res.get("timed_out"))

                user_part, env_json = inspect_res["stdout"].strip().split("||", 1)
                if user_part != "10001:10001":
                    raise RuntimeError(f"Image contract violation: expected User 10001:10001, got {user_part}")
                forbidden = [
                    "MEDIA_SERVER_SECRET",
                    "MEDIA_SERVER_DATABASE_URL",
                    "GOOGLE_CLIENT_SECRET",
                    "TMDB_API_TOKEN",
                    "AWS_SECRET_ACCESS_KEY",
                ]
                for key in forbidden:
                    if key in env_json:
                        raise RuntimeError(f"Secret hygiene violation: {key} found in image Env")

                job.progress_lines.append("4/7 Authenticating with AWS STS & ECR...")
                acct_res = await run_command_args(
                    [AWS_BIN, "sts", "get-caller-identity", "--profile", aws_profile, "--query", "Account", "--output", "text"],
                    cwd=repo_root,
                    timeout=30,
                    env=env,
                    on_proc=_step_proc,
                )
                if acct_res["returncode"] != 0:
                    return "AWS auth failed (run `aws login` first):\n" + _format_cmd_result(acct_res), acct_res["returncode"], bool(acct_res.get("timed_out"))
                account_id = acct_res["stdout"].strip()
                registry = f"{account_id}.dkr.ecr.{aws_region}.amazonaws.com"
                remote_tag = f"{registry}/{ecr_repository}:{image_tag}"

                pw_res = await run_command_args(
                    [AWS_BIN, "ecr", "get-login-password", "--region", aws_region, "--profile", aws_profile],
                    cwd=repo_root,
                    timeout=30,
                    env=env,
                    on_proc=_step_proc,
                )
                if pw_res["returncode"] != 0:
                    return "ECR login password failed:\n" + _format_cmd_result(pw_res), pw_res["returncode"], bool(pw_res.get("timed_out"))
                ecr_password = pw_res["stdout"].strip()

                login_res = await run_command_args(
                    ["docker", "login", "--username", "AWS", "--password-stdin", registry],
                    cwd=repo_root,
                    timeout=30,
                    stdin_data=ecr_password + "\n",
                    redact_secrets=[ecr_password],
                    env=env,
                    on_proc=_step_proc,
                )
                if login_res["returncode"] != 0:
                    return "Docker ECR login failed:\n" + _format_cmd_result(login_res), login_res["returncode"], bool(login_res.get("timed_out"))

                job.progress_lines.append(f"5/7 Tagging {remote_tag}...")
                tag_res = await run_command_args(
                    ["docker", "tag", local_tag, remote_tag],
                    cwd=repo_root,
                    timeout=15,
                    env=env,
                    on_proc=_step_proc,
                )
                if tag_res["returncode"] != 0:
                    return "Docker tag failed:\n" + _format_cmd_result(tag_res), tag_res["returncode"], bool(tag_res.get("timed_out"))

                job.progress_lines.append(f"6/7 Pushing {remote_tag}...")
                push_res = await run_command_args(
                    ["docker", "push", remote_tag],
                    cwd=repo_root,
                    timeout=600,
                    redact_secrets=[ecr_password],
                    env=env,
                    on_proc=_step_proc,
                    stdout_chunks=job.stdout_chunks,
                    stderr_chunks=job.stderr_chunks,
                )
                if push_res["returncode"] != 0:
                    return "Docker push failed:\n" + _format_cmd_result(push_res), push_res["returncode"], bool(push_res.get("timed_out"))

                summary = f"Pushed immutable image: {remote_tag}"
                if update_ssm:
                    job.progress_lines.append(f"7/7 Updating SSM {ssm_param_name}...")
                    ssm_res = await run_command_args(
                        [
                            AWS_BIN, "ssm", "put-parameter",
                            "--profile", aws_profile,
                            "--region", aws_region,
                            "--name", ssm_param_name,
                            "--type", "String",
                            "--overwrite",
                            "--value", remote_tag,
                        ],
                        cwd=repo_root,
                        timeout=30,
                        env=env,
                        on_proc=_step_proc,
                    )
                    summary += "\nSSM update:\n" + _format_cmd_result(ssm_res)
                    if ssm_res["returncode"] != 0:
                        return summary, ssm_res["returncode"], bool(ssm_res.get("timed_out"))
                return summary, 0, False

            job = job_manager.start_job(tool="build_and_push_ecr", lock_key="docker", runner_coro=_runner)
            return await job_manager.wait_and_format(job, wait_seconds=wait_seconds)

        return await _audited(
            "build_and_push_ecr",
            {"aws_region": aws_region, "ecr_repository": ecr_repository, "update_ssm": update_ssm},
            _op(),
        )

    @mcp.tool(annotations=READ_ONLY_REMOTE)
    async def aws_ec2_status(
        instance_ids: list[str] | None = None,
        project_tag: str = "media-server-pilot",
        aws_region: str = "ap-southeast-2",
        aws_profile: str = "ahms-aws-mcp",
    ) -> str:
        """Inspect AWS EC2 instance states, IPs, lifecycle, and SSM agent ping status."""
        async def _op() -> str:
            clean_region, clean_profile = _validate_aws_profile_and_region(aws_region, aws_profile)
            clean_ids: list[str] = []
            if instance_ids:
                clean_ids = [_validate_ec2_instance_id(iid) for iid in instance_ids]

            clean_tag = project_tag.strip()
            if clean_tag and (clean_tag.startswith("-") or not _AWS_PROJECT_TAG_RE.match(clean_tag)):
                raise ValueError(f"Invalid project_tag: {project_tag!r}")

            ec2_args = [
                AWS_BIN,
                "ec2",
                "describe-instances",
                "--region",
                clean_region,
                "--profile",
                clean_profile,
                "--output",
                "json",
            ]
            if clean_ids:
                ec2_args.extend(["--instance-ids", *clean_ids])
            elif clean_tag:
                ec2_args.extend(["--filters", f"Name=tag:Name,Values={clean_tag}-*"])

            ssm_args = [
                AWS_BIN,
                "ssm",
                "describe-instance-information",
                "--region",
                clean_region,
                "--profile",
                clean_profile,
                "--output",
                "json",
            ]

            env = await asyncio.to_thread(_build_subprocess_env)
            ec2_res, ssm_res = await asyncio.gather(
                run_command_args(ec2_args, cwd=repo_root, timeout=30, env=env),
                run_command_args(ssm_args, cwd=repo_root, timeout=30, env=env),
            )
            if ec2_res["returncode"] != 0:
                return _format_aws_cli_error("AWS EC2 describe-instances failed", ec2_res, clean_profile)

            ssm_by_id: dict[str, dict[str, Any]] = {}
            if ssm_res["returncode"] == 0 and ssm_res["stdout"].strip():
                with contextlib.suppress(json.JSONDecodeError):
                    ssm_data = json.loads(ssm_res["stdout"])
                    for info in ssm_data.get("InstanceInformationList", []):
                        iid = info.get("InstanceId")
                        if isinstance(iid, str) and iid:
                            ssm_by_id[iid] = info

            ec2_data = json.loads(ec2_res["stdout"] or "{}")
            instances: list[dict[str, Any]] = []
            for reservation in ec2_data.get("Reservations", []):
                for inst in reservation.get("Instances", []):
                    iid = str(inst.get("InstanceId", ""))
                    tags = {
                        t.get("Key"): t.get("Value")
                        for t in inst.get("Tags", [])
                        if isinstance(t, dict) and t.get("Key")
                    }
                    ssm_info = ssm_by_id.get(iid)
                    instances.append(
                        {
                            "instance_id": iid,
                            "name": tags.get("Name", ""),
                            "state": (inst.get("State") or {}).get("Name", "unknown"),
                            "instance_type": inst.get("InstanceType", ""),
                            "lifecycle": inst.get("InstanceLifecycle") or "on-demand",
                            "availability_zone": (inst.get("Placement") or {}).get("AvailabilityZone", ""),
                            "public_ip": inst.get("PublicIpAddress"),
                            "private_ip": inst.get("PrivateIpAddress"),
                            "launch_time": inst.get("LaunchTime"),
                            "ssm_status": ssm_info.get("PingStatus", "NotRegistered") if ssm_info else "NotRegistered",
                            "ssm_agent_version": ssm_info.get("AgentVersion") if ssm_info else None,
                        }
                    )

            instances.sort(key=lambda item: (item["name"], item["instance_id"]))
            report = {
                "region": clean_region,
                "profile": clean_profile,
                "count": len(instances),
                "instances": instances,
            }
            return json.dumps(report, indent=2)

        return await _audited(
            "aws_ec2_status",
            {
                "instance_ids": instance_ids or [],
                "project_tag": project_tag,
                "aws_region": aws_region,
                "aws_profile": aws_profile,
            },
            _op(),
        )

    @mcp.tool(annotations=MUTATING_REMOTE)
    async def aws_ec2_start(
        instance_ids: list[str],
        aws_region: str = "ap-southeast-2",
        aws_profile: str = "ahms-aws-mcp",
    ) -> str:
        """Start one or more stopped AWS EC2 instances (`ec2:StartInstances`)."""
        async def _op() -> str:
            clean_region, clean_profile = _validate_aws_profile_and_region(aws_region, aws_profile)
            clean_ids = _validate_ec2_instance_ids(instance_ids)

            args = [
                AWS_BIN,
                "ec2",
                "start-instances",
                "--region",
                clean_region,
                "--profile",
                clean_profile,
                "--instance-ids",
                *clean_ids,
                "--output",
                "json",
            ]
            env = await asyncio.to_thread(_build_subprocess_env)
            res = await run_command_args(args, cwd=repo_root, timeout=30, env=env)
            if res["returncode"] != 0:
                return _format_aws_cli_error("AWS EC2 start-instances failed", res, clean_profile)

            data = json.loads(res["stdout"] or "{}")
            transitions = [
                {
                    "instance_id": str(item.get("InstanceId", "")),
                    "previous_state": (item.get("PreviousState") or {}).get("Name", "unknown"),
                    "current_state": (item.get("CurrentState") or {}).get("Name", "unknown"),
                }
                for item in data.get("StartingInstances", [])
            ]
            transitions.sort(key=lambda item: item["instance_id"])
            report = {
                "action": "start",
                "region": clean_region,
                "profile": clean_profile,
                "count": len(transitions),
                "instances": transitions,
            }
            return json.dumps(report, indent=2)

        return await _audited(
            "aws_ec2_start",
            {
                "instance_ids": instance_ids,
                "aws_region": aws_region,
                "aws_profile": aws_profile,
            },
            _op(),
        )

    @mcp.tool(annotations=MUTATING_REMOTE)
    async def aws_ec2_stop(
        instance_ids: list[str],
        force: bool = False,
        aws_region: str = "ap-southeast-2",
        aws_profile: str = "ahms-aws-mcp",
    ) -> str:
        """Stop one or more running AWS EC2 instances (`ec2:StopInstances`)."""
        async def _op() -> str:
            clean_region, clean_profile = _validate_aws_profile_and_region(aws_region, aws_profile)
            clean_ids = _validate_ec2_instance_ids(instance_ids)

            args = [
                AWS_BIN,
                "ec2",
                "stop-instances",
                "--region",
                clean_region,
                "--profile",
                clean_profile,
                "--instance-ids",
                *clean_ids,
                "--output",
                "json",
            ]
            if force:
                args.append("--force")

            env = await asyncio.to_thread(_build_subprocess_env)
            res = await run_command_args(args, cwd=repo_root, timeout=30, env=env)
            if res["returncode"] != 0:
                return _format_aws_cli_error("AWS EC2 stop-instances failed", res, clean_profile)

            data = json.loads(res["stdout"] or "{}")
            transitions = [
                {
                    "instance_id": str(item.get("InstanceId", "")),
                    "previous_state": (item.get("PreviousState") or {}).get("Name", "unknown"),
                    "current_state": (item.get("CurrentState") or {}).get("Name", "unknown"),
                }
                for item in data.get("StoppingInstances", [])
            ]
            transitions.sort(key=lambda item: item["instance_id"])
            report = {
                "action": "stop",
                "region": clean_region,
                "profile": clean_profile,
                "count": len(transitions),
                "instances": transitions,
            }
            return json.dumps(report, indent=2)

        return await _audited(
            "aws_ec2_stop",
            {
                "instance_ids": instance_ids,
                "force": force,
                "aws_region": aws_region,
                "aws_profile": aws_profile,
            },
            _op(),
        )

    @mcp.tool(annotations=MUTATING_REMOTE)
    async def aws_ssm_run(
        instance_id: str,
        commands: list[str],
        comment: str = "MCP remote command",
        working_directory: str = "/opt/media-server",
        timeout_seconds: int = 120,
        wait_seconds: int = 15,
        aws_region: str = "ap-southeast-2",
        aws_profile: str = "ahms-aws-mcp",
    ) -> str:
        """Execute shell commands on an SSM-managed EC2 instance via AWS-RunShellScript (non-blocking if >wait_seconds)."""
        async def _op() -> str:
            clean_id = _validate_ec2_instance_id(instance_id)
            clean_region, clean_profile = _validate_aws_profile_and_region(aws_region, aws_profile)
            if not commands or not isinstance(commands, list):
                raise ValueError("commands must be a non-empty list of shell command strings.")
            if len(commands) > 50:
                raise ValueError("commands cannot exceed 50 entries per invocation.")
            clean_commands: list[str] = []
            for cmd in commands:
                if not isinstance(cmd, str) or not cmd.strip() or "\x00" in cmd:
                    raise ValueError("Each entry in commands must be a non-empty string without null bytes.")
                clean_commands.append(cmd)

            clean_workdir = working_directory.strip()
            if "\x00" in clean_workdir:
                raise ValueError("working_directory cannot contain null bytes.")

            exec_timeout = max(30, min(int(timeout_seconds), 900))
            clean_comment = " ".join(comment.split())[:100] or "MCP remote command"

            ssm_params: dict[str, list[str]] = {
                "commands": clean_commands,
                "executionTimeout": [str(exec_timeout)],
            }
            if clean_workdir:
                ssm_params["workingDirectory"] = [clean_workdir]

            env = await asyncio.to_thread(_build_subprocess_env)

            async def _cancel_ssm_command(command_id: str) -> None:
                with contextlib.suppress(Exception):
                    await run_command_args(
                        [
                            AWS_BIN,
                            "ssm",
                            "cancel-command",
                            "--region",
                            clean_region,
                            "--profile",
                            clean_profile,
                            "--command-id",
                            command_id,
                            "--instance-ids",
                            clean_id,
                        ],
                        cwd=repo_root,
                        timeout=15,
                        env=env,
                    )

            async def _runner(job: JobRecord) -> tuple[str, int | None, bool]:
                def _step_proc(p: asyncio.subprocess.Process | None) -> None:
                    job.active_proc = p

                job.progress_lines.append(f"Dispatching AWS-RunShellScript to {clean_id}...")
                send_res = await run_command_args(
                    [
                        AWS_BIN,
                        "ssm",
                        "send-command",
                        "--region",
                        clean_region,
                        "--profile",
                        clean_profile,
                        "--instance-ids",
                        clean_id,
                        "--document-name",
                        "AWS-RunShellScript",
                        "--comment",
                        clean_comment,
                        "--timeout-seconds",
                        str(exec_timeout),
                        "--parameters",
                        json.dumps(ssm_params),
                        "--output",
                        "json",
                    ],
                    cwd=repo_root,
                    timeout=30,
                    env=env,
                    on_proc=_step_proc,
                )
                if send_res["returncode"] != 0:
                    return (
                        _format_aws_cli_error("AWS SSM send-command failed", send_res, clean_profile),
                        send_res["returncode"],
                        bool(send_res.get("timed_out")),
                    )

                send_data = json.loads(send_res["stdout"] or "{}")
                command_id = str((send_data.get("Command") or {}).get("CommandId", "")).strip()
                if not command_id:
                    return "AWS SSM send-command returned no CommandId.", 1, False

                job.progress_lines.append(f"SSM command_id={command_id} dispatched; polling invocation...")
                deadline = time.monotonic() + exec_timeout + 15
                attempts = 0

                while time.monotonic() < deadline:
                    if job.cancel_requested:
                        await _cancel_ssm_command(command_id)
                        return f"command_id: {command_id}\ninstance_id: {clean_id}\nssm_status: Cancelled", -1, False

                    attempts += 1
                    inv_res = await run_command_args(
                        [
                            AWS_BIN,
                            "ssm",
                            "get-command-invocation",
                            "--region",
                            clean_region,
                            "--profile",
                            clean_profile,
                            "--command-id",
                            command_id,
                            "--instance-id",
                            clean_id,
                            "--output",
                            "json",
                        ],
                        cwd=repo_root,
                        timeout=30,
                        env=env,
                        on_proc=_step_proc,
                    )
                    if inv_res["returncode"] != 0:
                        if "InvocationDoesNotExist" in inv_res["stderr"] and attempts <= 6:
                            await asyncio.sleep(0.5)
                            continue
                        return (
                            _format_aws_cli_error(
                                f"AWS SSM get-command-invocation failed (command_id={command_id})",
                                inv_res,
                                clean_profile,
                            ),
                            inv_res["returncode"],
                            bool(inv_res.get("timed_out")),
                        )

                    inv_data = json.loads(inv_res["stdout"] or "{}")
                    ssm_status = str(inv_data.get("Status", "Unknown"))
                    if ssm_status in _SSM_TERMINAL_STATUSES:
                        status_details = redact_text(str(inv_data.get("StatusDetails", ""))).strip()
                        raw_rc = inv_data.get("ResponseCode", -1)
                        response_code = int(raw_rc) if isinstance(raw_rc, int) else -1
                        remote_stdout = redact_text(str(inv_data.get("StandardOutputContent", "")))
                        remote_stderr = redact_text(str(inv_data.get("StandardErrorContent", "")))

                        lines = [
                            f"command_id: {command_id}",
                            f"instance_id: {clean_id}",
                            f"ssm_status: {ssm_status}",
                        ]
                        if status_details:
                            lines.append(f"status_details: {status_details}")
                        lines.append(f"response_code: {response_code}")
                        if remote_stdout.strip():
                            lines.append(f"stdout:\n{remote_stdout.rstrip()}")
                        if remote_stderr.strip():
                            lines.append(f"stderr:\n{remote_stderr.rstrip()}")

                        ok = ssm_status == "Success" and response_code == 0
                        job_rc = 0 if ok else (response_code if response_code != 0 else 1)
                        return "\n".join(lines), job_rc, ssm_status == "TimedOut"

                    await asyncio.sleep(min(2.0, 0.5 + attempts * 0.25))

                await _cancel_ssm_command(command_id)
                return (
                    (
                        f"command_id: {command_id}\ninstance_id: {clean_id}\nssm_status: TimedOut\n"
                        f"stderr:\nTimed out waiting {exec_timeout}s for SSM command completion."
                    ),
                    -1,
                    True,
                )

            job = job_manager.start_job(tool="aws_ssm_run", lock_key=f"ssm:{clean_id}", runner_coro=_runner)
            return await job_manager.wait_and_format(job, wait_seconds=wait_seconds)

        return await _audited(
            "aws_ssm_run",
            {
                "instance_id": instance_id,
                "command_count": len(commands) if isinstance(commands, list) else 0,
                "comment": comment,
                "working_directory": working_directory,
                "aws_region": aws_region,
            },
            _op(),
        )

    @mcp.tool(annotations=READ_ONLY_REMOTE)
    async def aws_ssm_param_get(
        name: str = "/media-server-pilot/IMAGE_REF",
        with_decryption: bool = False,
        aws_region: str = "ap-southeast-2",
        aws_profile: str = "ahms-aws-mcp",
    ) -> str:
        """Read a `/media-server-pilot/*` SSM parameter (never reads `/media-server-pilot/POSTGRES_PASSWORD` or `MEDIA_SERVER_SECRET`)."""
        async def _op() -> str:
            clean_region, clean_profile = _validate_aws_profile_and_region(aws_region, aws_profile)
            clean_name = name.strip()
            if not clean_name.startswith("/media-server-pilot/") or clean_name.endswith("/"):
                raise ValueError("SSM parameter name must be under /media-server-pilot/ (e.g. /media-server-pilot/IMAGE_REF).")
            if clean_name.endswith(("POSTGRES_PASSWORD", "MEDIA_SERVER_SECRET")):
                raise PermissionError(f"Reading secret SSM parameter {clean_name} is blocked.")

            args = [
                AWS_BIN,
                "ssm",
                "get-parameter",
                "--region",
                clean_region,
                "--profile",
                clean_profile,
                "--name",
                clean_name,
                "--output",
                "json",
            ]
            if with_decryption:
                args.append("--with-decryption")

            res = await run_command_args(args, cwd=repo_root, timeout=30, env=await asyncio.to_thread(_build_subprocess_env))
            if res["returncode"] != 0:
                return _format_aws_cli_error("AWS SSM get-parameter failed", res, clean_profile)

            data = json.loads(res["stdout"] or "{}")
            param = data.get("Parameter") or {}
            report = {
                "name": param.get("Name", clean_name),
                "type": param.get("Type", ""),
                "version": param.get("Version", 0),
                "value": redact_text(str(param.get("Value", ""))),
                "region": clean_region,
                "profile": clean_profile,
            }
            return json.dumps(report, indent=2)

        return await _audited(
            "aws_ssm_param_get",
            {"name": name, "with_decryption": with_decryption, "aws_region": aws_region, "aws_profile": aws_profile},
            _op(),
        )

    @mcp.tool(annotations=MUTATING_REMOTE)
    async def aws_ssm_param_set(
        value: str,
        name: str = "/media-server-pilot/IMAGE_REF",
        aws_region: str = "ap-southeast-2",
        aws_profile: str = "ahms-aws-mcp",
    ) -> str:
        """Update a non-secret `/media-server-pilot/*` SSM parameter (such as `/media-server-pilot/IMAGE_REF`)."""
        async def _op() -> str:
            clean_region, clean_profile = _validate_aws_profile_and_region(aws_region, aws_profile)
            clean_name = name.strip()
            if not clean_name.startswith("/media-server-pilot/") or clean_name.endswith("/"):
                raise ValueError("SSM parameter name must be under /media-server-pilot/ (e.g. /media-server-pilot/IMAGE_REF).")
            if clean_name.endswith(("POSTGRES_PASSWORD", "MEDIA_SERVER_SECRET")):
                raise PermissionError(f"Overwriting secret SSM parameter {clean_name} is blocked.")
            clean_val = value.strip()
            if not clean_val or "\x00" in clean_val or "\n" in clean_val or "\r" in clean_val:
                raise ValueError("value must be a non-empty single-line string without null bytes.")

            args = [
                AWS_BIN,
                "ssm",
                "put-parameter",
                "--region",
                clean_region,
                "--profile",
                clean_profile,
                "--name",
                clean_name,
                "--type",
                "String",
                "--overwrite",
                "--value",
                clean_val,
                "--output",
                "json",
            ]
            res = await run_command_args(args, cwd=repo_root, timeout=30, env=await asyncio.to_thread(_build_subprocess_env))
            if res["returncode"] != 0:
                return _format_aws_cli_error("AWS SSM put-parameter failed", res, clean_profile)

            data = json.loads(res["stdout"] or "{}")
            report = {
                "name": clean_name,
                "value": redact_text(clean_val),
                "version": data.get("Version", 0),
                "tier": data.get("Tier", "Standard"),
                "region": clean_region,
                "profile": clean_profile,
            }
            return json.dumps(report, indent=2)

        return await _audited(
            "aws_ssm_param_set",
            {"name": name, "aws_region": aws_region, "aws_profile": aws_profile},
            _op(),
        )

    return mcp


def create_app() -> Any:
    """Create the Starlette ASGI app exposing Streamable HTTP `/mcp` and `/healthz`."""
    load_env_file(SERVER_DIR / ".env")
    bearer_token = os.environ.get("MCP_BEARER_TOKEN", "")
    jwt_signing_key = os.environ.get("MCP_JWT_SIGNING_KEY", "")
    jwks_url = os.environ.get("MCP_OAUTH_JWKS_URL", "")
    issuer_url = os.environ.get("MCP_OAUTH_ISSUER", "https://mcp.anisparvez.in")
    audience = os.environ.get("MCP_OAUTH_AUDIENCE", "")
    allowed_emails = {
        e.strip() for e in os.environ.get("MCP_ALLOWED_EMAILS", "").split(",") if e.strip()
    }
    resource_url = os.environ.get("MCP_RESOURCE_URL", "https://mcp.anisparvez.in/mcp")
    allowed_hosts = [
        h.strip()
        for h in os.environ.get(
            "MCP_ALLOWED_HOSTS",
            "mcp.anisparvez.in,127.0.0.1:8787,localhost:8787,testserver",
        ).split(",")
        if h.strip()
    ]

    if not bearer_token and not jwks_url and not jwt_signing_key:
        raise RuntimeError(
            "Refusing to start unauthenticated MCP server: set MCP_BEARER_TOKEN, MCP_JWT_SIGNING_KEY, or MCP_OAUTH_JWKS_URL."
        )

    mcp = build_mcp_server(
        repo_root=REPO_ROOT,
        bearer_token=bearer_token,
        jwt_signing_key=jwt_signing_key,
        jwks_url=jwks_url,
        issuer_url=issuer_url,
        audience=audience,
        allowed_emails=allowed_emails,
        resource_url=resource_url,
    )

    app = mcp.streamable_http_app(
        streamable_http_path="/mcp",
        stateless_http=True,
        json_response=True,
        transport_security=TransportSecuritySettings(
            enable_dns_rebinding_protection=True,
            allowed_hosts=allowed_hosts,
        ),
    )

    oauth_srv = build_oauth_from_env(resource_url, audit=AuditLogger(SERVER_DIR / "logs" / "audit.jsonl"))
    if oauth_srv is not None:
        app.add_route("/.well-known/oauth-authorization-server", oauth_srv.metadata_endpoint, methods=["GET"])
        app.add_route("/oauth/authorize", oauth_srv.authorize_get, methods=["GET"])
        app.add_route("/oauth/authorize", oauth_srv.authorize_post, methods=["POST"])
        app.add_route("/oauth/token", oauth_srv.token_endpoint, methods=["POST"])

    async def healthz(_request: Request) -> JSONResponse:
        return JSONResponse({"status": "ok", "repo": str(REPO_ROOT)})

    app.add_route("/healthz", healthz, methods=["GET"])
    return app


if __name__ == "__main__":
    load_env_file(SERVER_DIR / ".env")
    host = os.environ.get("MCP_HOST", "127.0.0.1")
    port = int(os.environ.get("MCP_PORT", "8787"))
    uvicorn.run(create_app(), host=host, port=port, log_level="info")
