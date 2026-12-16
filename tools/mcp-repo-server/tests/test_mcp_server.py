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
    raw = "token ghp_1234567890abcdef and secret my_super_secret_pw"
    masked = redact_text(raw, ["my_super_secret_pw"])
    assert "ghp_1234567890abcdef" not in masked
    assert "my_super_secret_pw" not in masked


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
            "run_cargo_test",
            "run_web_typecheck",
            "run_web_test",
            "trigger_ecr_release",
            "build_and_push_ecr",
        }:
            assert expected in tools_by_name

        # Verify ToolAnnotations on read-only vs mutating tools
        assert tools_by_name["read_file"]["annotations"]["readOnlyHint"] is True
        assert tools_by_name["read_file"]["annotations"]["destructiveHint"] is False
        assert tools_by_name["git_status"]["annotations"]["readOnlyHint"] is True
        assert tools_by_name["run_cargo_test"]["annotations"]["readOnlyHint"] is True
        assert tools_by_name["write_file"]["annotations"]["readOnlyHint"] is False
        assert tools_by_name["write_file"]["annotations"]["destructiveHint"] is True
        assert tools_by_name["git_push"]["annotations"]["readOnlyHint"] is False
        assert tools_by_name["build_and_push_ecr"]["annotations"]["destructiveHint"] is True


def test_per_toolchain_locks_are_independent() -> None:
    import server as srv

    locks = {srv.CARGO_LOCK, srv.WEB_LOCK, srv.FLUTTER_LOCK, srv.DOCKER_LOCK}
    assert len(locks) == 4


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
