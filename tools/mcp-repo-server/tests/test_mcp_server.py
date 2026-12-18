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

from security import (
    is_protected_main_push,
    is_protected_main_reset,
    is_secret_path,
    redact_text,
    resolve_repo_path,
)
from server import create_app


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
    raw = (
        f"token ghp_1234567890abcdef and {fine_grained} "
        "and aws AKIAIOSFODNN7EXAMPLE / ASIAIOSFODNN7EXAMPLE and secret my_super_secret_pw"
    )
    masked = redact_text(raw, ["my_super_secret_pw"])
    assert "ghp_1234567890abcdef" not in masked
    assert fine_grained not in masked
    assert "AKIAIOSFODNN7EXAMPLE" not in masked
    assert "ASIAIOSFODNN7EXAMPLE" not in masked
    assert "my_super_secret_pw" not in masked
    assert masked.count("***REDACTED_GH_TOKEN***") == 2
    assert masked.count("***REDACTED_AWS_KEY***") == 2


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
        for expected in (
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
            "run_flutter_analyze",
            "run_flutter_test",
            "run_mcp_tests",
            "inspect_toolchain",
            "get_job_status",
            "list_jobs",
            "cancel_job",
            "trigger_ecr_release",
            "build_and_push_ecr",
            "aws_ec2_status",
            "aws_ec2_start",
            "aws_ec2_stop",
            "aws_ssm_run",
        ):
            assert expected in tools_by_name

        # Verify ToolAnnotations on read-only vs mutating tools
        assert tools_by_name["read_file"]["annotations"]["readOnlyHint"] is True
        assert tools_by_name["read_file"]["annotations"]["destructiveHint"] is False
        assert tools_by_name["git_status"]["annotations"]["readOnlyHint"] is True
        assert tools_by_name["run_cargo_test"]["annotations"]["readOnlyHint"] is True
        assert tools_by_name["run_flutter_test"]["annotations"]["readOnlyHint"] is True
        assert tools_by_name["run_flutter_test"]["annotations"]["destructiveHint"] is False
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
        assert tools_by_name["aws_ec2_status"]["annotations"]["readOnlyHint"] is True
        assert tools_by_name["aws_ec2_status"]["annotations"]["destructiveHint"] is False
        assert tools_by_name["aws_ec2_start"]["annotations"]["readOnlyHint"] is False
        assert tools_by_name["aws_ec2_start"]["annotations"]["destructiveHint"] is True
        assert tools_by_name["aws_ec2_stop"]["annotations"]["readOnlyHint"] is False
        assert tools_by_name["aws_ec2_stop"]["annotations"]["destructiveHint"] is True
        assert tools_by_name["aws_ssm_run"]["annotations"]["readOnlyHint"] is False
        assert tools_by_name["aws_ssm_run"]["annotations"]["destructiveHint"] is True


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


def test_aws_ec2_status_mocked_and_validation_guards(monkeypatch: pytest.MonkeyPatch) -> None:
    import json
    from typing import Any

    import server as srv

    monkeypatch.setenv("MCP_BEARER_TOKEN", "aws-test-token-12345")
    monkeypatch.setenv("MCP_ALLOWED_HOSTS", "testserver,127.0.0.1:8787")
    monkeypatch.setattr(srv, "AWS_BIN", "/usr/local/bin/aws")

    recorded_calls: list[list[str]] = []
    ec2_fail_mode = False

    async def _fake_run_command_args(args: list[str], **kwargs: Any) -> dict[str, Any]:
        recorded_calls.append(list(args))
        if args[:3] == ["/usr/local/bin/aws", "ec2", "describe-instances"]:
            if ec2_fail_mode:
                return {
                    "returncode": 254,
                    "timed_out": False,
                    "stdout": "",
                    "stderr": "Error loading login session: Token has expired",
                }
            payload = {
                "Reservations": [
                    {
                        "Instances": [
                            {
                                "InstanceId": "i-00258295781e33382",
                                "InstanceType": "c7i.8xlarge",
                                "InstanceLifecycle": "spot",
                                "State": {"Name": "stopped"},
                                "Placement": {"AvailabilityZone": "ap-southeast-2a"},
                                "PrivateIpAddress": "10.42.1.25",
                                "Tags": [{"Key": "Name", "Value": "media-server-pilot-worker"}],
                            },
                            {
                                "InstanceId": "i-07d48c296711f6d44",
                                "InstanceType": "t3.small",
                                "State": {"Name": "running"},
                                "Placement": {"AvailabilityZone": "ap-southeast-2a"},
                                "PublicIpAddress": "13.210.44.10",
                                "PrivateIpAddress": "10.42.1.10",
                                "LaunchTime": "2026-12-14T08:00:00+00:00",
                                "Tags": [{"Key": "Name", "Value": "media-server-pilot-host"}],
                            },
                        ]
                    }
                ]
            }
            return {"returncode": 0, "timed_out": False, "stdout": json.dumps(payload), "stderr": ""}

        if args[:3] == ["/usr/local/bin/aws", "ssm", "describe-instance-information"]:
            ssm_payload = {
                "InstanceInformationList": [
                    {
                        "InstanceId": "i-07d48c296711f6d44",
                        "PingStatus": "Online",
                        "AgentVersion": "3.3.1345.0",
                    },
                    {
                        "InstanceId": "i-00258295781e33382",
                        "PingStatus": "ConnectionLost",
                        "AgentVersion": "3.3.1345.0",
                    },
                ]
            }
            return {"returncode": 0, "timed_out": False, "stdout": json.dumps(ssm_payload), "stderr": ""}

        raise AssertionError(f"Unexpected command invocation: {args}")

    monkeypatch.setattr(srv, "run_command_args", _fake_run_command_args)

    app = create_app()
    headers = {
        "Authorization": "Bearer aws-test-token-12345",
        "Accept": "application/json, text/event-stream",
    }
    with TestClient(app) as client:
        # 1. Default tag-filtered query merges EC2 + SSM status and sorts by Name
        res = client.post(
            "/mcp",
            json={
                "jsonrpc": "2.0",
                "id": 20,
                "method": "tools/call",
                "params": {"name": "aws_ec2_status", "arguments": {}},
            },
            headers=headers,
        )
        assert res.status_code == 200
        payload = res.json()["result"]
        assert payload.get("isError") is not True
        report = json.loads(payload["content"][0]["text"])
        assert report["region"] == "ap-southeast-2"
        assert report["profile"] == "ahms-aws-mcp"
        assert report["count"] == 2
        assert [i["name"] for i in report["instances"]] == [
            "media-server-pilot-host",
            "media-server-pilot-worker",
        ]
        host, worker = report["instances"]
        assert host["instance_id"] == "i-07d48c296711f6d44"
        assert host["lifecycle"] == "on-demand"
        assert host["public_ip"] == "13.210.44.10"
        assert host["ssm_status"] == "Online"
        assert worker["instance_id"] == "i-00258295781e33382"
        assert worker["lifecycle"] == "spot"
        assert worker["state"] == "stopped"
        assert worker["ssm_status"] == "ConnectionLost"

        ec2_call = next(c for c in recorded_calls if c[1:3] == ["ec2", "describe-instances"])
        assert "Name=tag:Name,Values=media-server-pilot-*" in ec2_call

        # 2. Explicit instance_ids uses --instance-ids instead of tag filter
        recorded_calls.clear()
        res_ids = client.post(
            "/mcp",
            json={
                "jsonrpc": "2.0",
                "id": 21,
                "method": "tools/call",
                "params": {
                    "name": "aws_ec2_status",
                    "arguments": {"instance_ids": ["i-07d48c296711f6d44"]},
                },
            },
            headers=headers,
        )
        assert res_ids.status_code == 200
        ec2_id_call = next(c for c in recorded_calls if c[1:3] == ["ec2", "describe-instances"])
        assert "--instance-ids" in ec2_id_call
        assert "i-07d48c296711f6d44" in ec2_id_call
        assert "--filters" not in ec2_id_call

        # 3. Expired AWS login session surfaces actionable aws login hint
        ec2_fail_mode = True
        exp_res = client.post(
            "/mcp",
            json={
                "jsonrpc": "2.0",
                "id": 22,
                "method": "tools/call",
                "params": {"name": "aws_ec2_status", "arguments": {}},
            },
            headers=headers,
        )
        assert exp_res.status_code == 200
        exp_text = exp_res.json()["result"]["content"][0]["text"]
        assert "AWS EC2 describe-instances failed" in exp_text
        assert "aws login --profile ahms-aws-project" in exp_text

        # 4. Input validation guards reject malformed instance IDs, regions, profiles, and tags
        for bad_args in (
            {"instance_ids": ["not-an-instance-id"]},
            {"aws_region": "ap-southeast-2; rm -rf /"},
            {"aws_profile": "--bad-profile"},
            {"project_tag": "--bad-tag"},
        ):
            bad_res = client.post(
                "/mcp",
                json={
                    "jsonrpc": "2.0",
                    "id": 23,
                    "method": "tools/call",
                    "params": {"name": "aws_ec2_status", "arguments": bad_args},
                },
                headers=headers,
            )
            assert bad_res.status_code == 200
            assert bad_res.json()["result"].get("isError") is True


def test_aws_ssm_run_mocked_polling_redaction_and_guards(monkeypatch: pytest.MonkeyPatch) -> None:
    import asyncio
    import json
    from typing import Any

    import server as srv

    monkeypatch.setenv("MCP_BEARER_TOKEN", "aws-ssm-token-12345")
    monkeypatch.setenv("MCP_ALLOWED_HOSTS", "testserver,127.0.0.1:8787")
    monkeypatch.setattr(srv, "AWS_BIN", "/usr/local/bin/aws")

    orig_sleep = asyncio.sleep

    async def _fast_sleep(_seconds: float) -> None:
        await orig_sleep(0)

    monkeypatch.setattr(srv.asyncio, "sleep", _fast_sleep)

    poll_count = 0
    remote_mode = "success"
    captured_send_args: list[str] = []

    async def _fake_run_command_args(args: list[str], **kwargs: Any) -> dict[str, Any]:
        nonlocal poll_count
        if args[:3] == ["/usr/local/bin/aws", "ssm", "send-command"]:
            captured_send_args[:] = list(args)
            return {
                "returncode": 0,
                "timed_out": False,
                "stdout": json.dumps({"Command": {"CommandId": "cmd-abcdef12-3456"}}),
                "stderr": "",
            }

        if args[:3] == ["/usr/local/bin/aws", "ssm", "get-command-invocation"]:
            poll_count += 1
            if remote_mode == "success":
                if poll_count == 1:
                    return {
                        "returncode": 254,
                        "timed_out": False,
                        "stdout": "",
                        "stderr": "An error occurred (InvocationDoesNotExist) when calling GetCommandInvocation",
                    }
                if poll_count == 2:
                    return {
                        "returncode": 0,
                        "timed_out": False,
                        "stdout": json.dumps({"Status": "InProgress", "StatusDetails": "InProgress"}),
                        "stderr": "",
                    }
                return {
                    "returncode": 0,
                    "timed_out": False,
                    "stdout": json.dumps(
                        {
                            "Status": "Success",
                            "StatusDetails": "Success",
                            "ResponseCode": 0,
                            "StandardOutputContent": "api-healthy\nKEY=ASIAIOSFODNN7EXAMPLE\n",
                            "StandardErrorContent": "",
                        }
                    ),
                    "stderr": "",
                }
            if remote_mode == "agent_fail":
                return {
                    "returncode": 0,
                    "timed_out": False,
                    "stdout": json.dumps(
                        {
                            "Status": "Failed",
                            "StatusDetails": "Undeliverable",
                            "ResponseCode": -1,
                            "StandardOutputContent": "",
                            "StandardErrorContent": "",
                        }
                    ),
                    "stderr": "",
                }
            return {
                "returncode": 0,
                "timed_out": False,
                "stdout": json.dumps(
                    {
                        "Status": "Failed",
                        "StatusDetails": "Failed",
                        "ResponseCode": 127,
                        "StandardOutputContent": "",
                        "StandardErrorContent": "docker: command not found",
                    }
                ),
                "stderr": "",
            }

        raise AssertionError(f"Unexpected command invocation: {args}")

    monkeypatch.setattr(srv, "run_command_args", _fake_run_command_args)

    app = create_app()
    headers = {
        "Authorization": "Bearer aws-ssm-token-12345",
        "Accept": "application/json, text/event-stream",
    }
    with TestClient(app) as client:
        # 1. Happy path: retries InvocationDoesNotExist, polls InProgress -> Success, redacts ASIA key
        res = client.post(
            "/mcp",
            json={
                "jsonrpc": "2.0",
                "id": 30,
                "method": "tools/call",
                "params": {
                    "name": "aws_ssm_run",
                    "arguments": {
                        "instance_id": "i-07d48c296711f6d44",
                        "commands": ["docker compose -f compose.yaml ps"],
                        "working_directory": "/opt/media-server",
                        "wait_seconds": 5,
                    },
                },
            },
            headers=headers,
        )
        assert res.status_code == 200
        payload = res.json()["result"]
        assert payload.get("isError") is not True
        out_text = payload["content"][0]["text"]
        assert "status: completed" in out_text
        assert "command_id: cmd-abcdef12-3456" in out_text
        assert "ssm_status: Success" in out_text
        assert "status_details: Success" in out_text
        assert "response_code: 0" in out_text
        assert "api-healthy" in out_text
        assert "ASIAIOSFODNN7EXAMPLE" not in out_text
        assert "***REDACTED_AWS_KEY***" in out_text
        assert poll_count == 3

        assert captured_send_args[captured_send_args.index("--profile") + 1] == "ahms-aws-mcp"
        params_idx = captured_send_args.index("--parameters") + 1
        sent_params = json.loads(captured_send_args[params_idx])
        assert sent_params["commands"] == ["docker compose -f compose.yaml ps"]
        assert sent_params["workingDirectory"] == ["/opt/media-server"]

        # 2. Failed remote shell exit surfaces status: failed, status_details, and stderr
        remote_mode = "shell_fail"
        fail_res = client.post(
            "/mcp",
            json={
                "jsonrpc": "2.0",
                "id": 31,
                "method": "tools/call",
                "params": {
                    "name": "aws_ssm_run",
                    "arguments": {
                        "instance_id": "i-07d48c296711f6d44",
                        "commands": ["docker ps"],
                        "wait_seconds": 5,
                    },
                },
            },
            headers=headers,
        )
        assert fail_res.status_code == 200
        fail_text = fail_res.json()["result"]["content"][0]["text"]
        assert "status: failed" in fail_text
        assert "ssm_status: Failed" in fail_text
        assert "status_details: Failed" in fail_text
        assert "response_code: 127" in fail_text
        assert "docker: command not found" in fail_text

        # 3. Agent-level SSM failure with empty stdout/stderr surfaces StatusDetails
        remote_mode = "agent_fail"
        agent_fail_res = client.post(
            "/mcp",
            json={
                "jsonrpc": "2.0",
                "id": 32,
                "method": "tools/call",
                "params": {
                    "name": "aws_ssm_run",
                    "arguments": {
                        "instance_id": "i-07d48c296711f6d44",
                        "commands": ["echo hello"],
                        "wait_seconds": 5,
                    },
                },
            },
            headers=headers,
        )
        assert agent_fail_res.status_code == 200
        agent_fail_text = agent_fail_res.json()["result"]["content"][0]["text"]
        assert "status: failed" in agent_fail_text
        assert "ssm_status: Failed" in agent_fail_text
        assert "status_details: Undeliverable" in agent_fail_text
        assert "response_code: -1" in agent_fail_text

        # 4. Input validation guards reject invalid instance_id, empty commands, >50 commands, and null bytes
        for bad_args in (
            {"instance_id": "bad-id", "commands": ["uptime"]},
            {"instance_id": "i-07d48c296711f6d44", "commands": []},
            {"instance_id": "i-07d48c296711f6d44", "commands": ["echo ok\x00"]},
            {"instance_id": "i-07d48c296711f6d44", "commands": ["echo ok"] * 51},
            {"instance_id": "i-07d48c296711f6d44", "commands": ["uptime"], "working_directory": "/opt\x00"},
        ):
            bad_res = client.post(
                "/mcp",
                json={
                    "jsonrpc": "2.0",
                    "id": 32,
                    "method": "tools/call",
                    "params": {"name": "aws_ssm_run", "arguments": bad_args},
                },
                headers=headers,
            )
            assert bad_res.status_code == 200
            assert bad_res.json()["result"].get("isError") is True


def test_aws_ec2_start_and_stop_mocked_and_guards(monkeypatch: pytest.MonkeyPatch) -> None:
    import json
    from typing import Any

    import server as srv

    monkeypatch.setenv("MCP_BEARER_TOKEN", "aws-ec2-power-token-12345")
    monkeypatch.setenv("MCP_ALLOWED_HOSTS", "testserver,127.0.0.1:8787")
    monkeypatch.setattr(srv, "AWS_BIN", "/usr/local/bin/aws")

    recorded_calls: list[list[str]] = []
    fail_mode = False

    async def _fake_run_command_args(args: list[str], **kwargs: Any) -> dict[str, Any]:
        recorded_calls.append(list(args))
        if fail_mode:
            return {
                "returncode": 254,
                "timed_out": False,
                "stdout": "",
                "stderr": "Error loading login session: Token has expired",
            }

        if args[:3] == ["/usr/local/bin/aws", "ec2", "start-instances"]:
            payload = {
                "StartingInstances": [
                    {
                        "InstanceId": "i-07d48c296711f6d44",
                        "PreviousState": {"Code": 80, "Name": "stopped"},
                        "CurrentState": {"Code": 0, "Name": "pending"},
                    }
                ]
            }
            return {"returncode": 0, "timed_out": False, "stdout": json.dumps(payload), "stderr": ""}

        if args[:3] == ["/usr/local/bin/aws", "ec2", "stop-instances"]:
            payload = {
                "StoppingInstances": [
                    {
                        "InstanceId": "i-07d48c296711f6d44",
                        "PreviousState": {"Code": 16, "Name": "running"},
                        "CurrentState": {"Code": 64, "Name": "stopping"},
                    }
                ]
            }
            return {"returncode": 0, "timed_out": False, "stdout": json.dumps(payload), "stderr": ""}

        raise AssertionError(f"Unexpected command invocation: {args}")

    monkeypatch.setattr(srv, "run_command_args", _fake_run_command_args)

    app = create_app()
    headers = {
        "Authorization": "Bearer aws-ec2-power-token-12345",
        "Accept": "application/json, text/event-stream",
    }
    with TestClient(app) as client:
        # 1. aws_ec2_start deduplicates IDs and parses StartingInstances
        start_res = client.post(
            "/mcp",
            json={
                "jsonrpc": "2.0",
                "id": 40,
                "method": "tools/call",
                "params": {
                    "name": "aws_ec2_start",
                    "arguments": {
                        "instance_ids": ["i-07d48c296711f6d44", "i-07d48c296711f6d44"],
                    },
                },
            },
            headers=headers,
        )
        assert start_res.status_code == 200
        start_payload = start_res.json()["result"]
        assert start_payload.get("isError") is not True
        start_report = json.loads(start_payload["content"][0]["text"])
        assert start_report == {
            "action": "start",
            "region": "ap-southeast-2",
            "profile": "ahms-aws-mcp",
            "count": 1,
            "instances": [
                {
                    "instance_id": "i-07d48c296711f6d44",
                    "previous_state": "stopped",
                    "current_state": "pending",
                }
            ],
        }
        assert recorded_calls[-1] == [
            "/usr/local/bin/aws",
            "ec2",
            "start-instances",
            "--region",
            "ap-southeast-2",
            "--profile",
            "ahms-aws-mcp",
            "--instance-ids",
            "i-07d48c296711f6d44",
            "--output",
            "json",
        ]

        # 2. aws_ec2_stop (default force=False) omits --force and parses StoppingInstances
        stop_res = client.post(
            "/mcp",
            json={
                "jsonrpc": "2.0",
                "id": 41,
                "method": "tools/call",
                "params": {
                    "name": "aws_ec2_stop",
                    "arguments": {
                        "instance_ids": ["i-07d48c296711f6d44"],
                    },
                },
            },
            headers=headers,
        )
        assert stop_res.status_code == 200
        stop_payload = stop_res.json()["result"]
        assert stop_payload.get("isError") is not True
        stop_report = json.loads(stop_payload["content"][0]["text"])
        assert stop_report == {
            "action": "stop",
            "region": "ap-southeast-2",
            "profile": "ahms-aws-mcp",
            "count": 1,
            "instances": [
                {
                    "instance_id": "i-07d48c296711f6d44",
                    "previous_state": "running",
                    "current_state": "stopping",
                }
            ],
        }
        assert "--force" not in recorded_calls[-1]

        # 3. aws_ec2_stop with force=True includes --force
        force_stop_res = client.post(
            "/mcp",
            json={
                "jsonrpc": "2.0",
                "id": 42,
                "method": "tools/call",
                "params": {
                    "name": "aws_ec2_stop",
                    "arguments": {
                        "instance_ids": ["i-07d48c296711f6d44"],
                        "force": True,
                    },
                },
            },
            headers=headers,
        )
        assert force_stop_res.status_code == 200
        assert "--force" in recorded_calls[-1]

        # 4. Expired credentials surface actionable aws login hint
        fail_mode = True
        exp_res = client.post(
            "/mcp",
            json={
                "jsonrpc": "2.0",
                "id": 43,
                "method": "tools/call",
                "params": {
                    "name": "aws_ec2_start",
                    "arguments": {"instance_ids": ["i-07d48c296711f6d44"]},
                },
            },
            headers=headers,
        )
        assert exp_res.status_code == 200
        exp_text = exp_res.json()["result"]["content"][0]["text"]
        assert "AWS EC2 start-instances failed" in exp_text
        assert "aws login --profile ahms-aws-project" in exp_text

        # 5. Validation guards reject empty list, malformed IDs, >20 IDs, and bad region/profile
        for tool_name in ("aws_ec2_start", "aws_ec2_stop"):
            for bad_args in (
                {"instance_ids": []},
                {"instance_ids": ["not-an-instance-id"]},
                {"instance_ids": [f"i-{i:08x}" for i in range(21)]},
                {"instance_ids": ["i-07d48c296711f6d44"], "aws_region": "ap-southeast-2; rm -rf /"},
                {"instance_ids": ["i-07d48c296711f6d44"], "aws_profile": "--bad-profile"},
            ):
                bad_res = client.post(
                    "/mcp",
                    json={
                        "jsonrpc": "2.0",
                        "id": 44,
                        "method": "tools/call",
                        "params": {"name": tool_name, "arguments": bad_args},
                    },
                    headers=headers,
                )
                assert bad_res.status_code == 200
                assert bad_res.json()["result"].get("isError") is True


def test_web_build_android_build_and_ssm_param_helpers(monkeypatch: pytest.MonkeyPatch) -> None:
    import json
    from typing import Any

    import server as srv

    monkeypatch.setenv("MCP_BEARER_TOKEN", "build-ssm-token-12345")
    monkeypatch.setenv("MCP_ALLOWED_HOSTS", "testserver,127.0.0.1:8787")
    monkeypatch.setattr(srv, "NPM_BIN", "/usr/local/bin/npm")
    monkeypatch.setattr(srv, "FLUTTER_BIN", "/usr/local/bin/flutter")
    monkeypatch.setattr(srv, "AWS_BIN", "/usr/local/bin/aws")

    recorded: list[tuple[list[str], str]] = []
    recorded_timeouts: list[int | None] = []

    async def _fake_run_command_args(args: list[str], **kwargs: Any) -> dict[str, Any]:
        recorded.append((list(args), str(kwargs.get("cwd", ""))))
        recorded_timeouts.append(kwargs.get("timeout"))
        if args[1:3] == ["ssm", "get-parameter"]:
            return {
                "returncode": 0,
                "timed_out": False,
                "stdout": json.dumps(
                    {
                        "Parameter": {
                            "Name": "/media-server-pilot/IMAGE_REF",
                            "Type": "String",
                            "Version": 4,
                            "Value": "025579956958.dkr.ecr.ap-southeast-2.amazonaws.com/media-server-pilot:sha-9aa15d4",
                        }
                    }
                ),
                "stderr": "",
            }
        if args[1:3] == ["ssm", "put-parameter"]:
            return {
                "returncode": 0,
                "timed_out": False,
                "stdout": json.dumps({"Version": 5, "Tier": "Standard"}),
                "stderr": "",
            }
        return {"returncode": 0, "timed_out": False, "stdout": "ok\n", "stderr": ""}

    monkeypatch.setattr(srv, "run_command_args", _fake_run_command_args)

    app = create_app()
    headers = {
        "Authorization": "Bearer build-ssm-token-12345",
        "Accept": "application/json, text/event-stream",
    }
    with TestClient(app) as client:
        # 1. run_web_build runs `npm --prefix web run build`
        web_res = client.post(
            "/mcp",
            json={
                "jsonrpc": "2.0",
                "id": 50,
                "method": "tools/call",
                "params": {"name": "run_web_build", "arguments": {"wait_seconds": 5}},
            },
            headers=headers,
        )
        assert web_res.status_code == 200
        assert web_res.json()["result"].get("isError") is not True
        assert recorded[-1][0] == ["/usr/local/bin/npm", "--prefix", "web", "run", "build"]

        # 2. run_android_build debug mode vs release dry-run script and timeout_seconds clamping
        dbg_res = client.post(
            "/mcp",
            json={
                "jsonrpc": "2.0",
                "id": 51,
                "method": "tools/call",
                "params": {"name": "run_android_build", "arguments": {"wait_seconds": 5}},
            },
            headers=headers,
        )
        assert dbg_res.status_code == 200
        assert dbg_res.json()["result"].get("isError") is not True
        assert recorded[-1][0] == ["/usr/local/bin/flutter", "build", "apk", "--debug"]
        assert recorded[-1][1].endswith("flutter_client")
        assert recorded_timeouts[-1] == 900

        rel_res = client.post(
            "/mcp",
            json={
                "jsonrpc": "2.0",
                "id": 52,
                "method": "tools/call",
                "params": {
                    "name": "run_android_build",
                    "arguments": {
                        "release_mode": True,
                        "channel": "developer",
                        "version": "1.0.5-dev.105",
                        "notes": "subtitle sync",
                        "dry_run": True,
                        "timeout_seconds": 1800,
                        "wait_seconds": 5,
                    },
                },
            },
            headers=headers,
        )
        assert rel_res.status_code == 200
        assert rel_res.json()["result"].get("isError") is not True
        assert "scripts/release_android.py" in rel_args if (rel_args := recorded[-1][0]) else False
        assert "--dry-run" in recorded[-1][0]
        assert recorded_timeouts[-1] == 1800

        for raw_timeout, expected_timeout in ((10, 60), (9999, 3600)):
            clamp_res = client.post(
                "/mcp",
                json={
                    "jsonrpc": "2.0",
                    "id": 52,
                    "method": "tools/call",
                    "params": {
                        "name": "run_android_build",
                        "arguments": {"timeout_seconds": raw_timeout, "wait_seconds": 5},
                    },
                },
                headers=headers,
            )
            assert clamp_res.status_code == 200
            assert clamp_res.json()["result"].get("isError") is not True
            assert recorded_timeouts[-1] == expected_timeout

        # Reject invalid release args
        bad_rel = client.post(
            "/mcp",
            json={
                "jsonrpc": "2.0",
                "id": 53,
                "method": "tools/call",
                "params": {
                    "name": "run_android_build",
                    "arguments": {"release_mode": True, "channel": "staging", "version": "1.0.5"},
                },
            },
            headers=headers,
        )
        assert bad_rel.status_code == 200
        assert bad_rel.json()["result"].get("isError") is True

        # 3. aws_ssm_param_get & aws_ssm_param_set scoped to /media-server-pilot/*
        get_res = client.post(
            "/mcp",
            json={
                "jsonrpc": "2.0",
                "id": 54,
                "method": "tools/call",
                "params": {"name": "aws_ssm_param_get", "arguments": {}},
            },
            headers=headers,
        )
        assert get_res.status_code == 200
        assert get_res.json()["result"].get("isError") is not True
        get_report = json.loads(get_res.json()["result"]["content"][0]["text"])
        assert get_report["profile"] == "ahms-aws-mcp"
        assert get_report["version"] == 4

        set_res = client.post(
            "/mcp",
            json={
                "jsonrpc": "2.0",
                "id": 55,
                "method": "tools/call",
                "params": {
                    "name": "aws_ssm_param_set",
                    "arguments": {
                        "value": "025579956958.dkr.ecr.ap-southeast-2.amazonaws.com/media-server-pilot:sha-9aa15d4"
                    },
                },
            },
            headers=headers,
        )
        assert set_res.status_code == 200
        assert set_res.json()["result"].get("isError") is not True
        set_report = json.loads(set_res.json()["result"]["content"][0]["text"])
        assert set_report["profile"] == "ahms-aws-mcp"
        assert set_report["version"] == 5

        # Block secret params and outside namespaces
        for bad_name, tool_name, extra in (
            ("/media-server-pilot/POSTGRES_PASSWORD", "aws_ssm_param_get", {}),
            ("/other/param", "aws_ssm_param_get", {}),
            ("/media-server-pilot/MEDIA_SERVER_SECRET", "aws_ssm_param_set", {"value": "x"}),
        ):
            blocked = client.post(
                "/mcp",
                json={
                    "jsonrpc": "2.0",
                    "id": 56,
                    "method": "tools/call",
                    "params": {
                        "name": tool_name,
                        "arguments": {"name": bad_name, **extra},
                    },
                },
                headers=headers,
            )
            assert blocked.status_code == 200
            assert blocked.json()["result"].get("isError") is True


def test_run_flutter_test_args_timeout_and_guards(monkeypatch: pytest.MonkeyPatch) -> None:
    from typing import Any

    import server as srv

    monkeypatch.setenv("MCP_BEARER_TOKEN", "flutter-test-token-12345")
    monkeypatch.setenv("MCP_ALLOWED_HOSTS", "testserver,127.0.0.1:8787")
    monkeypatch.setattr(srv, "FLUTTER_BIN", "/usr/local/bin/flutter")

    recorded: list[tuple[list[str], str, int | None]] = []

    async def _fake_run_command_args(args: list[str], **kwargs: Any) -> dict[str, Any]:
        recorded.append((list(args), str(kwargs.get("cwd", "")), kwargs.get("timeout")))
        return {"returncode": 0, "timed_out": False, "stdout": "All tests passed!\n", "stderr": ""}

    monkeypatch.setattr(srv, "run_command_args", _fake_run_command_args)

    app = create_app()
    headers = {
        "Authorization": "Bearer flutter-test-token-12345",
        "Accept": "application/json, text/event-stream",
    }
    with TestClient(app) as client:
        # 1. Default invocation
        res = client.post(
            "/mcp",
            json={
                "jsonrpc": "2.0",
                "id": 60,
                "method": "tools/call",
                "params": {"name": "run_flutter_test", "arguments": {"wait_seconds": 5}},
            },
            headers=headers,
        )
        assert res.status_code == 200
        assert res.json()["result"].get("isError") is not True
        assert recorded[-1][0] == ["/usr/local/bin/flutter", "test"]
        assert recorded[-1][1].endswith("flutter_client")
        assert recorded[-1][2] == 300

        # 2. Explicit test_path (with flutter_client/ prefix normalization), name_filter, no_pub, timeout_seconds
        res2 = client.post(
            "/mcp",
            json={
                "jsonrpc": "2.0",
                "id": 61,
                "method": "tools/call",
                "params": {
                    "name": "run_flutter_test",
                    "arguments": {
                        "test_path": "flutter_client/test/features/player/player_settings_sheet_test.dart",
                        "name_filter": "didUpdateWidget",
                        "no_pub": True,
                        "timeout_seconds": 600,
                        "wait_seconds": 5,
                    },
                },
            },
            headers=headers,
        )
        assert res2.status_code == 200
        assert res2.json()["result"].get("isError") is not True
        assert recorded[-1][0] == [
            "/usr/local/bin/flutter",
            "test",
            "--no-pub",
            "--name",
            "didUpdateWidget",
            "test/features/player/player_settings_sheet_test.dart",
        ]
        assert recorded[-1][2] == 600

        # 3. timeout_seconds clamping (60..3600)
        for raw_timeout, expected_timeout in ((10, 60), (9999, 3600)):
            clamp_res = client.post(
                "/mcp",
                json={
                    "jsonrpc": "2.0",
                    "id": 62,
                    "method": "tools/call",
                    "params": {
                        "name": "run_flutter_test",
                        "arguments": {"timeout_seconds": raw_timeout, "wait_seconds": 5},
                    },
                },
                headers=headers,
            )
            assert clamp_res.status_code == 200
            assert clamp_res.json()["result"].get("isError") is not True
            assert recorded[-1][2] == expected_timeout

        # 4. Reject traversal and flag injection
        for bad_args in (
            {"test_path": "../rust/Cargo.toml"},
            {"test_path": "--coverage"},
            {"name_filter": "--plain-name"},
        ):
            bad_res = client.post(
                "/mcp",
                json={
                    "jsonrpc": "2.0",
                    "id": 63,
                    "method": "tools/call",
                    "params": {"name": "run_flutter_test", "arguments": bad_args},
                },
                headers=headers,
            )
            assert bad_res.status_code == 200
            assert bad_res.json()["result"].get("isError") is True
