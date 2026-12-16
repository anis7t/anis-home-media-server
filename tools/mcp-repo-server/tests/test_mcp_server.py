"""Unit and Streamable HTTP integration tests for tools/mcp-repo-server."""

from __future__ import annotations

import os
import sys
from pathlib import Path

import pytest
from starlette.testclient import TestClient

SERVER_DIR = Path(__file__).resolve().parent.parent
if str(SERVER_DIR) not in sys.path:
    sys.path.insert(0, str(SERVER_DIR))

from security import (  # noqa: E402
    is_protected_main_push,
    is_protected_main_reset,
    is_secret_path,
    redact_text,
    resolve_repo_path,
)
from server import create_app  # noqa: E402


def test_secret_path_detection() -> None:
    assert is_secret_path(".env")
    assert is_secret_path(".env.docker")
    assert is_secret_path("secrets/cf-private.pem")
    assert is_secret_path("infra/aws-pilot/terraform.tfvars")
    assert is_secret_path(".git/config")
    assert is_secret_path("foo/bar.key")
    assert not is_secret_path("rust/src/main.rs")
    assert not is_secret_path("infra/aws-pilot/main.tf")


def test_resolve_repo_path_blocks_traversal_and_secrets(tmp_path: Path) -> None:
    (tmp_path / "rust").mkdir()
    (tmp_path / "rust" / "lib.rs").write_text("// ok", encoding="utf-8")
    (tmp_path / ".env").write_text("SECRET=1", encoding="utf-8")

    ok = resolve_repo_path(tmp_path, "rust/lib.rs")
    assert ok == (tmp_path / "rust" / "lib.rs").resolve()

    with pytest.raises(PermissionError):
        resolve_repo_path(tmp_path, "../outside.txt")

    with pytest.raises(PermissionError):
        resolve_repo_path(tmp_path, ".env")


def test_main_branch_protections() -> None:
    assert is_protected_main_push(None, "main", force=True)
    assert is_protected_main_push("main", "feature/foo", force=True)
    assert is_protected_main_push("refs/heads/main", "feature/foo", force=True)
    assert not is_protected_main_push("feature/foo", "feature/foo", force=True)
    assert not is_protected_main_push("main", "main", force=False)

    assert is_protected_main_reset("main", "hard")
    assert not is_protected_main_reset("main", "soft")
    assert not is_protected_main_reset("feature/foo", "hard")


def test_redact_text() -> None:
    fine_grained = "github_pat_11ABCDEF0123456789_abcdefghijklmnop"
    raw = f"token ghp_1234567890abcdef and {fine_grained} and secret my_super_secret_pw"
    masked = redact_text(raw, ["my_super_secret_pw"])
    assert "ghp_1234567890abcdef" not in masked
    assert fine_grained not in masked
    assert "my_super_secret_pw" not in masked
    assert masked.count("***REDACTED_GH_TOKEN***") == 2


def test_git_command_args_injects_gh_credential_helper(monkeypatch: pytest.MonkeyPatch) -> None:
    import server as srv

    monkeypatch.setattr(srv, "GH_BIN", r"C:\Program Files\GitHub CLI\gh.exe")

    no_tok = srv._git_command_args(["push", "-u", "origin", "feat/x"], env={})
    assert no_tok == ["git", "push", "-u", "origin", "feat/x"]

    with_tok = srv._git_command_args(
        ["push", "-u", "origin", "feat/x"],
        env={"GH_TOKEN": "github_pat_11ABCDEF0123456789_abcdefghijklmnop"},
    )
    assert with_tok == [
        "git",
        "-c",
        "credential.https://github.com.helper=",
        "-c",
        "credential.https://github.com.helper=!'C:/Program Files/GitHub CLI/gh.exe' auth git-credential",
        "push",
        "-u",
        "origin",
        "feat/x",
    ]


def test_streamable_http_auth_and_tools(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setenv("MCP_BEARER_TOKEN", "test-secret-token-12345")
    monkeypatch.setenv("MCP_ALLOWED_HOSTS", "testserver,127.0.0.1:8787")

    app = create_app()
    with TestClient(app) as client:
        # Health check works
        hz = client.get("/healthz")
        assert hz.status_code == 200
        assert hz.json()["status"] == "ok"

        # Unauthenticated MCP call is rejected
        unauth = client.post(
            "/mcp",
            json={"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {}},
            headers={"Accept": "application/json, text/event-stream"},
        )
        assert unauth.status_code == 401

        # Authenticated initialize succeeds
        headers = {
            "Authorization": "Bearer test-secret-token-12345",
            "Accept": "application/json, text/event-stream",
        }
        init_res = client.post(
            "/mcp",
            json={
                "jsonrpc": "2.0",
                "id": 1,
                "method": "initialize",
                "params": {
                    "protocolVersion": "2025-03-26",
                    "capabilities": {},
                    "clientInfo": {"name": "pytest", "version": "1.0"},
                },
            },
            headers=headers,
        )
        assert init_res.status_code == 200
        init_data = init_res.json()
        assert "result" in init_data

        # tools/list returns repo, git, build, and ecr tools
        tools_res = client.post(
            "/mcp",
            json={"jsonrpc": "2.0", "id": 2, "method": "tools/list", "params": {}},
            headers=headers,
        )
        assert tools_res.status_code == 200
        tools_by_name = {t["name"]: t for t in tools_res.json()["result"]["tools"]}
        for expected in {
            "read_file",
            "write_file",
            "edit_file",
            "git_status",
            "git_commit",
            "git_push",
            "gh_auth_status",
            "gh_pr_list",
            "gh_pr_create",
            "gh_run",
            "run_cargo_test",
            "run_web_typecheck",
            "run_web_test",
            "run_mcp_tests",
            "inspect_toolchain",
            "get_job_status",
            "list_jobs",
            "cancel_job",
            "trigger_ecr_release",
            "build_and_push_ecr",
        }:
            assert expected in tools_by_name

        # Verify ToolAnnotations on read-only vs mutating tools
        assert tools_by_name["read_file"]["annotations"]["readOnlyHint"] is True
        assert tools_by_name["read_file"]["annotations"]["destructiveHint"] is False
        assert tools_by_name["git_status"]["annotations"]["readOnlyHint"] is True
        assert tools_by_name["run_cargo_test"]["annotations"]["readOnlyHint"] is True
        assert tools_by_name["run_mcp_tests"]["annotations"]["readOnlyHint"] is True
        assert tools_by_name["run_mcp_tests"]["annotations"]["destructiveHint"] is False
        assert tools_by_name["inspect_toolchain"]["annotations"]["readOnlyHint"] is True
        assert tools_by_name["inspect_toolchain"]["annotations"]["destructiveHint"] is False
        assert tools_by_name["get_job_status"]["annotations"]["readOnlyHint"] is True
        assert tools_by_name["list_jobs"]["annotations"]["readOnlyHint"] is True
        assert tools_by_name["cancel_job"]["annotations"]["destructiveHint"] is True
        assert tools_by_name["write_file"]["annotations"]["readOnlyHint"] is False
        assert tools_by_name["write_file"]["annotations"]["destructiveHint"] is True
        assert tools_by_name["git_push"]["annotations"]["readOnlyHint"] is False
        assert tools_by_name["build_and_push_ecr"]["annotations"]["destructiveHint"] is True


def test_per_toolchain_locks_are_independent() -> None:
    import server as srv

    locks = {srv.CARGO_LOCK, srv.WEB_LOCK, srv.FLUTTER_LOCK, srv.DOCKER_LOCK}
    assert len(locks) == 4


def test_truncate_output_preserves_head_and_tail() -> None:
    from runner import truncate_output

    text = "HEADER\n" + ("x" * 500) + "\nFINAL_TEST_SUMMARY: 242 passed"
    truncated = truncate_output(text, max_chars=120)
    assert truncated.startswith("HEADER")
    assert "FINAL_TEST_SUMMARY: 242 passed" in truncated
    assert "chars omitted" in truncated


def test_msvc_env_parsing_and_case_insensitive_merge(monkeypatch: pytest.MonkeyPatch) -> None:
    import server as srv

    parsed = srv._parse_windows_set_output(
        "=C:=C:\\\n"
        "Path=C:\\VS\\VC\\Tools\\MSVC\\bin\\Hostx64\\x64;C:\\Windows\\System32\n"
        "LIB=C:\\VS\\VC\\lib\\x64;C:\\Kits\\um\\x64\n"
        "UNRELATED=ignored\n"
    )
    assert parsed["PATH"].startswith(r"C:\VS\VC\Tools\MSVC\bin\Hostx64\x64")
    assert parsed["LIB"] == r"C:\VS\VC\lib\x64;C:\Kits\um\x64"
    assert "UNRELATED" not in parsed

    if os.name == "nt":
        monkeypatch.setattr(srv, "_MSVC_ENV_PROBED", True)
        monkeypatch.setattr(srv, "_MSVC_ENV_CACHE", dict(parsed))
        env = srv._build_subprocess_env(include_msvc=True)
        path_keys = [k for k in env if k.lower() == "path"]
        assert path_keys == ["PATH"]
        assert r"C:\VS\VC\Tools\MSVC\bin\Hostx64\x64" in env["PATH"]
        assert env["LIB"] == r"C:\VS\VC\lib\x64;C:\Kits\um\x64"


def test_background_job_manager_non_blocking_and_cancel(tmp_path: Path) -> None:
    import asyncio
    from runner import BackgroundJobManager, run_command_args

    async def _exercise() -> None:
        completed: list[str] = []
        mgr = BackgroundJobManager(on_complete=lambda j: completed.append(f"{j.tool}:{j.status}"))

        # 1. Fast job completes within wait_seconds
        async def _fast(job):
            res = await run_command_args(
                [sys.executable, "-c", "print('hello-fast')"],
                cwd=tmp_path,
                timeout=10,
                on_proc=lambda p: setattr(job, "active_proc", p),
                stdout_chunks=job.stdout_chunks,
                stderr_chunks=job.stderr_chunks,
            )
            return res["stdout"], res["returncode"], bool(res["timed_out"])

        fast_job = mgr.start_job(tool="fast_probe", lock_key="test", runner_coro=_fast)
        fast_out = await mgr.wait_and_format(fast_job, wait_seconds=5)
        assert "status: completed" in fast_out
        assert "hello-fast" in fast_out

        # 2. Slow job returns immediately as running when wait_seconds=0, then cancels cleanly
        async def _slow(job):
            res = await run_command_args(
                [sys.executable, "-c", "import time; print('tick', flush=True); time.sleep(30)"],
                cwd=tmp_path,
                timeout=30,
                on_proc=lambda p: setattr(job, "active_proc", p),
                stdout_chunks=job.stdout_chunks,
                stderr_chunks=job.stderr_chunks,
            )
            return res["stdout"], res["returncode"], bool(res["timed_out"])

        slow_job = mgr.start_job(tool="slow_probe", lock_key="slow", runner_coro=_slow)
        await asyncio.sleep(0.2)
        running_out = await mgr.wait_and_format(slow_job, wait_seconds=0)
        assert "status: running" in running_out
        assert f'get_job_status(job_id="{slow_job.job_id}")' in running_out

        cancel_out = await mgr.cancel_job(slow_job.job_id)
        assert "status: cancelled" in cancel_out
        assert "fast_probe:completed" in completed
        assert "slow_probe:cancelled" in completed

    asyncio.run(_exercise())


def test_oauth_flow_with_pkce(monkeypatch: pytest.MonkeyPatch) -> None:
    import base64
    import hashlib
    from urllib.parse import parse_qs, urlparse

    monkeypatch.setenv("MCP_OAUTH_CLIENT_ID", "gemini-client-1")
    monkeypatch.setenv("MCP_OAUTH_CLIENT_SECRET", "gemini-secret-1")
    monkeypatch.setenv("MCP_OAUTH_PASSCODE", "owner-pass-123")
    monkeypatch.setenv("MCP_JWT_SIGNING_KEY", "jwt-signing-key-32-bytes-minimum!!")
    monkeypatch.setenv("MCP_OAUTH_ISSUER", "http://testserver")
    monkeypatch.setenv("MCP_RESOURCE_URL", "http://testserver/mcp")
    monkeypatch.setenv("MCP_ALLOWED_HOSTS", "testserver")

    app = create_app()
    with TestClient(app) as client:
        meta = client.get("/.well-known/oauth-authorization-server")
        assert meta.status_code == 200
        assert meta.json()["token_endpoint"] == "http://testserver/oauth/token"

        verifier = "test-pkce-verifier-string-1234567890"
        challenge = base64.urlsafe_b64encode(hashlib.sha256(verifier.encode("ascii")).digest()).rstrip(b"=").decode("ascii")

        # GET /oauth/authorize renders form
        auth_page = client.get(
            "/oauth/authorize",
            params={
                "response_type": "code",
                "client_id": "gemini-client-1",
                "redirect_uri": "https://gemini.google.com/oauth-callback",
                "state": "xyz",
                "code_challenge": challenge,
                "code_challenge_method": "S256",
            },
        )
        assert auth_page.status_code == 200

        # POST /oauth/authorize with wrong passcode fails
        bad = client.post(
            "/oauth/authorize",
            data={
                "client_id": "gemini-client-1",
                "redirect_uri": "https://gemini.google.com/oauth-callback",
                "state": "xyz",
                "code_challenge": challenge,
                "passcode": "wrong",
            },
            follow_redirects=False,
        )
        assert bad.status_code == 400

        # POST /oauth/authorize with correct passcode redirects with code
        ok = client.post(
            "/oauth/authorize",
            data={
                "client_id": "gemini-client-1",
                "redirect_uri": "https://gemini.google.com/oauth-callback",
                "state": "xyz",
                "code_challenge": challenge,
                "passcode": "owner-pass-123",
            },
            follow_redirects=False,
        )
        assert ok.status_code == 302
        qs = parse_qs(urlparse(ok.headers["location"]).query)
        code = qs["code"][0]
        assert qs["state"][0] == "xyz"

        # Exchange code for JWT access_token
        tok = client.post(
            "/oauth/token",
            data={
                "grant_type": "authorization_code",
                "code": code,
                "redirect_uri": "https://gemini.google.com/oauth-callback",
                "client_id": "gemini-client-1",
                "client_secret": "gemini-secret-1",
                "code_verifier": verifier,
            },
        )
        assert tok.status_code == 200
        tok_json = tok.json()
        access_token = tok_json["access_token"]
        refresh_token = tok_json["refresh_token"]

        # Refresh token MUST be rejected as a /mcp bearer access token
        bad_mcp = client.post(
            "/mcp",
            json={"jsonrpc": "2.0", "id": 99, "method": "tools/list", "params": {}},
            headers={
                "Authorization": f"Bearer {refresh_token}",
                "Accept": "application/json, text/event-stream",
            },
        )
        assert bad_mcp.status_code == 401

        # Use OAuth access_token to call /mcp tools/list
        tools_res = client.post(
            "/mcp",
            json={"jsonrpc": "2.0", "id": 1, "method": "tools/list", "params": {}},
            headers={
                "Authorization": f"Bearer {access_token}",
                "Accept": "application/json, text/event-stream",
            },
        )
        assert tools_res.status_code == 200
        assert len(tools_res.json()["result"]["tools"]) >= 25

    # Simulate service restart: create a brand-new app instance and refresh the token
    restarted_app = create_app()
    with TestClient(restarted_app) as restarted_client:
        ref_res = restarted_client.post(
            "/oauth/token",
            data={
                "grant_type": "refresh_token",
                "refresh_token": refresh_token,
                "client_id": "gemini-client-1",
                "client_secret": "gemini-secret-1",
            },
        )
        assert ref_res.status_code == 200
        new_access = ref_res.json()["access_token"]
        ok_after_restart = restarted_client.post(
            "/mcp",
            json={"jsonrpc": "2.0", "id": 2, "method": "tools/list", "params": {}},
            headers={
                "Authorization": f"Bearer {new_access}",
                "Accept": "application/json, text/event-stream",
            },
        )
        assert ok_after_restart.status_code == 200


def test_discover_media_tools_and_path_injection(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    import server as srv

    ext = ".exe" if os.name == "nt" else ""
    media_dir = tmp_path / "media-bin"
    media_dir.mkdir()
    fake_ffmpeg = media_dir / f"ffmpeg{ext}"
    fake_ffprobe = media_dir / f"ffprobe{ext}"
    fake_mkvextract = media_dir / f"mkvextract{ext}"
    for p in (fake_ffmpeg, fake_ffprobe, fake_mkvextract):
        p.write_text("stub", encoding="utf-8")

    monkeypatch.setenv("MCP_FFMPEG_BIN", str(fake_ffmpeg))
    monkeypatch.setenv("MCP_FFPROBE_BIN", str(fake_ffprobe))
    monkeypatch.setenv("MCP_MKVEXTRACT_BIN", str(fake_mkvextract))
    monkeypatch.setattr(srv, "_MEDIA_TOOLS_PROBED", False)
    monkeypatch.setattr(srv, "_MEDIA_TOOLS_CACHE", {})

    discovered = srv._discover_media_tools(force_refresh=True)
    assert Path(discovered["ffmpeg"]).resolve() == fake_ffmpeg.resolve()
    assert Path(discovered["ffprobe"]).resolve() == fake_ffprobe.resolve()
    assert Path(discovered["mkvextract"]).resolve() == fake_mkvextract.resolve()

    env = srv._build_subprocess_env(include_msvc=False)
    path_entries = [p.lower() for p in srv._get_env_ci(env, "PATH", "").split(os.pathsep) if p]
    assert str(media_dir.resolve()).lower() in path_entries


def test_inspect_toolchain_and_mcp_test_filter_guard(monkeypatch: pytest.MonkeyPatch) -> None:
    import json

    monkeypatch.setenv("MCP_BEARER_TOKEN", "super-secret-bearer-token-999")
    monkeypatch.setenv("MCP_ALLOWED_HOSTS", "testserver,127.0.0.1:8787")

    app = create_app()
    headers = {
        "Authorization": "Bearer super-secret-bearer-token-999",
        "Accept": "application/json, text/event-stream",
    }
    with TestClient(app) as client:
        # Call inspect_toolchain (include_msvc=False for fast deterministic unit test)
        res = client.post(
            "/mcp",
            json={
                "jsonrpc": "2.0",
                "id": 10,
                "method": "tools/call",
                "params": {
                    "name": "inspect_toolchain",
                    "arguments": {"include_msvc": False, "refresh": False},
                },
            },
            headers=headers,
        )
        assert res.status_code == 200
        payload = res.json()["result"]
        assert payload.get("isError") is not True
        raw_text = payload["content"][0]["text"]
        assert "super-secret-bearer-token-999" not in raw_text
        parsed = json.loads(raw_text)
        assert "binaries" in parsed
        assert "ffmpeg" in parsed["binaries"]
        assert "ffprobe" in parsed["binaries"]
        assert "mkvextract" in parsed["binaries"]
        assert "media_tools_discovered" in parsed

        # Verify run_mcp_tests rejects flag injection in test_filter
        bad = client.post(
            "/mcp",
            json={
                "jsonrpc": "2.0",
                "id": 11,
                "method": "tools/call",
                "params": {
                    "name": "run_mcp_tests",
                    "arguments": {"test_filter": "--version", "wait_seconds": 1},
                },
            },
            headers=headers,
        )
        assert bad.status_code == 200
        bad_payload = bad.json()["result"]
        assert bad_payload.get("isError") is True
        err_text = bad_payload["content"][0]["text"]
        assert "Invalid test_filter" in err_text or "Error executing tool run_mcp_tests" in err_text


def test_gh_tools_annotations_and_policy_guards() -> None:
    import asyncio
    import server as srv

    mcp = srv.build_mcp_server(repo_root=Path("."), bearer_token="tok-1234567890")

    async def _check() -> None:
        tools = {t.name: t for t in await mcp.list_tools()}
        for name in ("gh_auth_status", "gh_pr_list", "gh_pr_create", "gh_run"):
            assert tools[name].annotations is not None
        assert tools["gh_auth_status"].annotations is not None
        assert tools["gh_auth_status"].annotations.read_only_hint is True
        assert tools["gh_pr_list"].annotations is not None
        assert tools["gh_pr_list"].annotations.read_only_hint is True
        assert tools["gh_pr_create"].annotations is not None
        assert tools["gh_pr_create"].annotations.read_only_hint is False
        assert tools["gh_pr_create"].annotations.destructive_hint is True
        assert tools["gh_run"].annotations is not None
        assert tools["gh_run"].annotations.read_only_hint is False
        assert tools["gh_run"].annotations.destructive_hint is True

        for bad_kwargs in (
            {"args": ["auth", "login"]},
            {"args": ["repo", "delete", "anis7t/temp"]},
        ):
            with pytest.raises(Exception) as exc_info:
                await mcp.call_tool("gh_run", bad_kwargs)
            assert isinstance(exc_info.value.__cause__, PermissionError)

        with pytest.raises(Exception) as empty_info:
            await mcp.call_tool("gh_pr_create", {"title": "   "})
        assert isinstance(empty_info.value.__cause__, ValueError)

    asyncio.run(_check())
