"""Self-hosted Streamable HTTP MCP server for e:\\MediaServer (files, admin Git, builds, ECR)."""

from __future__ import annotations

import asyncio
import json
import os
import shutil
import sys
import time
from pathlib import Path
from typing import Any

import uvicorn
from mcp.server.auth.settings import AuthSettings
from mcp.server.mcpserver import MCPServer
from mcp.server.transport_security import TransportSecuritySettings
from mcp.types import ToolAnnotations
from pydantic import AnyHttpUrl
from starlette.responses import JSONResponse
from starlette.requests import Request

SERVER_DIR = Path(__file__).resolve().parent
if str(SERVER_DIR) not in sys.path:
    sys.path.insert(0, str(SERVER_DIR))

from oauth import build_oauth_from_env  # noqa: E402
from runner import run_command_args  # noqa: E402
from security import (  # noqa: E402
    AuditLogger,
    StaticOrJwtTokenVerifier,
    is_protected_main_push,
    is_protected_main_reset,
    is_secret_path,
    load_env_file,
    resolve_repo_path,
)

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
GH_BIN = _resolve_bin(
    "gh",
    [
        str(p)
        for p in Path(r"C:\Users\anis7\AppData\Local\Microsoft\WinGet\Packages").glob("GitHub.cli_*/**/gh.exe")
    ],
)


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
        res = await run_command_args(["git", *git_args], cwd=repo_root, timeout=timeout)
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
    # Build, Test & AWS ECR Deploy Tools (concurrency-capped)
    # ------------------------------------------------------------------

    @mcp.tool(annotations=READ_ONLY_CHECK)
    async def run_cargo_test(package_test_filter: str = "") -> str:
        """Run `cargo test --manifest-path rust/Cargo.toml -- --test-threads=1`."""
        async def _op() -> str:
            async with CARGO_LOCK:
                args = [CARGO_BIN, "test", "--manifest-path", "rust/Cargo.toml"]
                if package_test_filter:
                    args.append(package_test_filter)
                args.extend(["--", "--test-threads=1"])
                res = await run_command_args(args, cwd=repo_root, timeout=300)
                return _format_cmd_result(res)

        return await _audited("run_cargo_test", {"filter": package_test_filter}, _op())

    @mcp.tool(annotations=READ_ONLY_CHECK)
    async def run_web_typecheck() -> str:
        """Run React 19 SPA TypeScript check (`npm --prefix web run typecheck`)."""
        async def _op() -> str:
            async with WEB_LOCK:
                tc = await run_command_args(["npm.cmd", "--prefix", "web", "run", "typecheck"], cwd=repo_root, timeout=120)
                return _format_cmd_result(tc)

        return await _audited("run_web_typecheck", {}, _op())

    @mcp.tool(annotations=READ_ONLY_CHECK)
    async def run_web_test() -> str:
        """Run React 19 SPA Vitest unit tests (`npm --prefix web run test`)."""
        async def _op() -> str:
            async with WEB_LOCK:
                tst = await run_command_args(["npm.cmd", "--prefix", "web", "run", "test"], cwd=repo_root, timeout=120)
                return _format_cmd_result(tst)

        return await _audited("run_web_test", {}, _op())

    @mcp.tool(annotations=READ_ONLY_CHECK)
    async def run_flutter_analyze() -> str:
        """Run `flutter analyze` inside `flutter_client/`."""
        async def _op() -> str:
            async with FLUTTER_LOCK:
                res = await run_command_args([FLUTTER_BIN, "analyze"], cwd=repo_root / "flutter_client", timeout=180)
                return _format_cmd_result(res)

        return await _audited("run_flutter_analyze", {}, _op())

    @mcp.tool(annotations=MUTATING_REMOTE)
    async def trigger_ecr_release(ref: str = "main", aws_region: str = "", ecr_repository: str = "") -> str:
        """Dispatch GitHub Actions `.github/workflows/ecr-release.yml` via `gh` CLI (OIDC build & push to ECR)."""
        async def _op() -> str:
            args = [GH_BIN, "workflow", "run", "ecr-release.yml", "--ref", ref]
            if aws_region:
                args.extend(["-f", f"aws_region={aws_region}"])
            if ecr_repository:
                args.extend(["-f", f"ecr_repository={ecr_repository}"])
            res = await run_command_args(args, cwd=repo_root, timeout=60)
            return _format_cmd_result(res)

        return await _audited(
            "trigger_ecr_release",
            {"ref": ref, "aws_region": aws_region, "ecr_repository": ecr_repository},
            _op(),
        )

    @mcp.tool(annotations=MUTATING_REMOTE)
    async def build_and_push_ecr(
        aws_region: str = "ap-southeast-2",
        ecr_repository: str = "media-server-pilot",
        aws_profile: str = "ahms-aws-project",
        update_ssm: bool = False,
        ssm_param_name: str = "/media-server-pilot/IMAGE_REF",
    ) -> str:
        """Build linux/amd64 container, verify image contract (10001:10001 & no secrets), and push sha-<short> to AWS ECR."""
        async def _op() -> str:
            async with DOCKER_LOCK:
                sha_res = await run_command_args(["git", "rev-parse", "--short=7", "HEAD"], cwd=repo_root, timeout=15)
                if sha_res["returncode"] != 0:
                    return "Failed to resolve git SHA:\n" + _format_cmd_result(sha_res)
                image_tag = f"sha-{sha_res['stdout'].strip()}"
                local_tag = f"media-server-api:{image_tag}"

                build_res = await run_command_args(
                    ["docker", "build", "--platform", "linux/amd64", "--target", "runtime", "-t", local_tag, "."],
                    cwd=repo_root,
                    timeout=900,
                )
                if build_res["returncode"] != 0:
                    return "Docker build failed:\n" + _format_cmd_result(build_res)

                inspect_res = await run_command_args(
                    ["docker", "image", "inspect", "-f", "{{.Config.User}}||{{json .Config.Env}}", local_tag],
                    cwd=repo_root,
                    timeout=30,
                )
                if inspect_res["returncode"] != 0:
                    return "Docker inspect failed:\n" + _format_cmd_result(inspect_res)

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

                acct_res = await run_command_args(
                    ["aws", "sts", "get-caller-identity", "--profile", aws_profile, "--query", "Account", "--output", "text"],
                    cwd=repo_root,
                    timeout=30,
                )
                if acct_res["returncode"] != 0:
                    return "AWS auth failed (run `aws login` first):\n" + _format_cmd_result(acct_res)
                account_id = acct_res["stdout"].strip()
                registry = f"{account_id}.dkr.ecr.{aws_region}.amazonaws.com"
                remote_tag = f"{registry}/{ecr_repository}:{image_tag}"

                pw_res = await run_command_args(
                    ["aws", "ecr", "get-login-password", "--region", aws_region, "--profile", aws_profile],
                    cwd=repo_root,
                    timeout=30,
                )
                if pw_res["returncode"] != 0:
                    return "ECR login password failed:\n" + _format_cmd_result(pw_res)
                ecr_password = pw_res["stdout"].strip()

                login_res = await run_command_args(
                    ["docker", "login", "--username", "AWS", "--password-stdin", registry],
                    cwd=repo_root,
                    timeout=30,
                    stdin_data=ecr_password + "\n",
                    redact_secrets=[ecr_password],
                )
                if login_res["returncode"] != 0:
                    return "Docker ECR login failed:\n" + _format_cmd_result(login_res)

                tag_res = await run_command_args(["docker", "tag", local_tag, remote_tag], cwd=repo_root, timeout=15)
                if tag_res["returncode"] != 0:
                    return "Docker tag failed:\n" + _format_cmd_result(tag_res)

                push_res = await run_command_args(
                    ["docker", "push", remote_tag],
                    cwd=repo_root,
                    timeout=600,
                    redact_secrets=[ecr_password],
                )
                if push_res["returncode"] != 0:
                    return "Docker push failed:\n" + _format_cmd_result(push_res)

                summary = f"Pushed immutable image: {remote_tag}"
                if update_ssm:
                    ssm_res = await run_command_args(
                        [
                            "aws", "ssm", "put-parameter",
                            "--profile", aws_profile,
                            "--region", aws_region,
                            "--name", ssm_param_name,
                            "--type", "String",
                            "--overwrite",
                            "--value", remote_tag,
                        ],
                        cwd=repo_root,
                        timeout=30,
                    )
                    summary += "\nSSM update:\n" + _format_cmd_result(ssm_res)
                return summary

        return await _audited(
            "build_and_push_ecr",
            {"aws_region": aws_region, "ecr_repository": ecr_repository, "update_ssm": update_ssm},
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
