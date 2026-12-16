"""Built-in OAuth 2.0 Authorization Server for Gemini Custom MCP Connector."""

from __future__ import annotations

import base64
import hashlib
import hmac
import html
import os
import secrets
import time
from dataclasses import dataclass
from typing import Any
from urllib.parse import urlencode

import jwt
from starlette.requests import Request
from starlette.responses import HTMLResponse, JSONResponse, RedirectResponse, Response

from security import AuditLogger


@dataclass
class AuthCodeRecord:
    client_id: str
    redirect_uri: str
    scope: str
    code_challenge: str | None
    expires_at: float


class LocalOAuthServer:
    """Minimal OAuth 2.0 Authorization Code (+ PKCE) server for single-owner MCP access."""

    def __init__(
        self,
        *,
        issuer: str,
        resource_url: str,
        client_id: str,
        client_secret: str,
        passcode: str,
        signing_key: str,
        audit: AuditLogger | None = None,
    ) -> None:
        self.issuer = issuer.rstrip("/")
        self.resource_url = resource_url
        self.client_id = client_id
        self.client_secret = client_secret
        self.passcode = passcode
        self.signing_key = signing_key
        self.audit = audit
        self._codes: dict[str, AuthCodeRecord] = {}

    def _audit_oauth(self, event: str, *, ok: bool, error: str | None = None) -> None:
        if self.audit is not None:
            self.audit.record(caller="oauth", tool=event, args={}, ok=ok, error=error)

    def metadata_endpoint(self, _request: Request) -> JSONResponse:
        return JSONResponse(
            {
                "issuer": self.issuer,
                "authorization_endpoint": f"{self.issuer}/oauth/authorize",
                "token_endpoint": f"{self.issuer}/oauth/token",
                "response_types_supported": ["code"],
                "grant_types_supported": ["authorization_code", "refresh_token"],
                "token_endpoint_auth_methods_supported": [
                    "client_secret_post",
                    "client_secret_basic",
                ],
                "code_challenge_methods_supported": ["S256"],
                "scopes_supported": ["repo:admin", "build:run", "ecr:deploy"],
            }
        )

    def _valid_redirect_uri(self, uri: str) -> bool:
        return uri.startswith("https://") or uri.startswith("http://127.0.0.1") or uri.startswith("http://localhost")

    def _render_form(
        self,
        *,
        client_id: str,
        redirect_uri: str,
        state: str,
        scope: str,
        code_challenge: str,
        error: str = "",
    ) -> HTMLResponse:
        err_html = f'<p style="color:#f87171;margin-bottom:12px;">{html.escape(error)}</p>' if error else ""
        body = f"""<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8" />
  <meta name="viewport" content="width=device-width,initial-scale=1" />
  <title>Authorize MediaServer MCP</title>
  <style>
    body {{ font-family: system-ui, sans-serif; background: #0b0f17; color: #e5e7eb; display: grid; place-items: center; min-height: 100vh; margin: 0; }}
    .card {{ background: #111827; border: 1px solid #1f2937; border-radius: 12px; padding: 24px; max-width: 420px; width: 90%; }}
    h1 {{ font-size: 1.15rem; margin: 0 0 8px; }}
    .meta {{ font-size: .85rem; color: #9ca3af; word-break: break-all; margin-bottom: 16px; }}
    input {{ width: 100%; box-sizing: border-box; padding: 10px 12px; border-radius: 8px; border: 1px solid #374151; background: #030712; color: #fff; margin-bottom: 14px; }}
    button {{ width: 100%; padding: 10px 14px; border: 0; border-radius: 8px; background: #2563eb; color: #fff; font-weight: 600; cursor: pointer; }}
  </style>
</head>
<body>
  <div class="card">
    <h1>Authorize MCP Access</h1>
    <div class="meta">
      Client: <strong>{html.escape(client_id)}</strong><br/>
      Redirect: {html.escape(redirect_uri)}<br/>
      Scopes: {html.escape(scope)}
    </div>
    {err_html}
    <form method="post" action="/oauth/authorize">
      <input type="hidden" name="client_id" value="{html.escape(client_id)}" />
      <input type="hidden" name="redirect_uri" value="{html.escape(redirect_uri)}" />
      <input type="hidden" name="state" value="{html.escape(state)}" />
      <input type="hidden" name="scope" value="{html.escape(scope)}" />
      <input type="hidden" name="code_challenge" value="{html.escape(code_challenge)}" />
      <label for="passcode" style="display:block;font-size:.85rem;margin-bottom:6px;">Owner Passcode</label>
      <input id="passcode" name="passcode" type="password" autocomplete="current-password" required autofocus />
      <button type="submit">Approve &amp; Connect</button>
    </form>
  </div>
</body>
</html>"""
        return HTMLResponse(body, status_code=400 if error else 200)

    async def authorize_get(self, request: Request) -> Response:
        q = request.query_params
        client_id = q.get("client_id", "")
        redirect_uri = q.get("redirect_uri", "")
        response_type = q.get("response_type", "")
        state = q.get("state", "")
        scope = q.get("scope", "repo:admin build:run ecr:deploy")
        code_challenge = q.get("code_challenge", "")

        if response_type != "code":
            return JSONResponse({"error": "unsupported_response_type"}, status_code=400)
        if not hmac.compare_digest(client_id, self.client_id):
            return JSONResponse({"error": "invalid_client"}, status_code=400)
        if not self._valid_redirect_uri(redirect_uri):
            return JSONResponse({"error": "invalid_redirect_uri"}, status_code=400)

        return self._render_form(
            client_id=client_id,
            redirect_uri=redirect_uri,
            state=state,
            scope=scope,
            code_challenge=code_challenge,
        )

    async def authorize_post(self, request: Request) -> Response:
        form = await request.form()
        client_id = str(form.get("client_id", ""))
        redirect_uri = str(form.get("redirect_uri", ""))
        state = str(form.get("state", ""))
        scope = str(form.get("scope", "repo:admin build:run ecr:deploy"))
        code_challenge = str(form.get("code_challenge", ""))
        passcode = str(form.get("passcode", ""))

        if not hmac.compare_digest(client_id, self.client_id) or not self._valid_redirect_uri(redirect_uri):
            return JSONResponse({"error": "invalid_request"}, status_code=400)

        if not hmac.compare_digest(passcode, self.passcode):
            return self._render_form(
                client_id=client_id,
                redirect_uri=redirect_uri,
                state=state,
                scope=scope,
                code_challenge=code_challenge,
                error="Invalid owner passcode.",
            )

        code = secrets.token_urlsafe(32)
        self._codes[code] = AuthCodeRecord(
            client_id=client_id,
            redirect_uri=redirect_uri,
            scope=scope,
            code_challenge=code_challenge or None,
            expires_at=time.time() + 300,
        )
        params: dict[str, str] = {"code": code}
        if state:
            params["state"] = state
        sep = "&" if "?" in redirect_uri else "?"
        return RedirectResponse(f"{redirect_uri}{sep}{urlencode(params)}", status_code=302)

    def _extract_client_creds(self, request: Request, form: Any) -> tuple[str, str]:
        auth_header = request.headers.get("authorization", "")
        if auth_header.lower().startswith("basic "):
            raw_b64 = auth_header.split(" ", 1)[1].strip()
            try:
                decoded = base64.b64decode(raw_b64).decode("utf-8")
                if ":" in decoded:
                    cid, csec = decoded.split(":", 1)
                    return cid, csec
            except Exception:
                return "", ""
        return str(form.get("client_id", "")), str(form.get("client_secret", ""))

    def _issue_tokens(self, scope: str) -> JSONResponse:
        now = int(time.time())
        access_ttl = 86400
        refresh_ttl = 86400 * 30
        access_payload = {
            "iss": self.issuer,
            "aud": self.resource_url,
            "sub": "owner-oauth",
            "typ": "access",
            "scope": scope,
            "iat": now,
            "exp": now + access_ttl,
        }
        refresh_payload = {
            "iss": self.issuer,
            "aud": self.resource_url,
            "sub": "owner-oauth",
            "typ": "refresh",
            "scope": scope,
            "iat": now,
            "exp": now + refresh_ttl,
            "jti": secrets.token_hex(16),
        }
        access_token = jwt.encode(access_payload, self.signing_key, algorithm="HS256")
        refresh_token = jwt.encode(refresh_payload, self.signing_key, algorithm="HS256")
        self._audit_oauth("oauth_issue_tokens", ok=True)
        return JSONResponse(
            {
                "access_token": access_token,
                "token_type": "Bearer",
                "expires_in": access_ttl,
                "refresh_token": refresh_token,
                "scope": scope,
            }
        )

    async def token_endpoint(self, request: Request) -> JSONResponse:
        form = await request.form()
        cid, csec = self._extract_client_creds(request, form)
        if not (hmac.compare_digest(cid, self.client_id) and hmac.compare_digest(csec, self.client_secret)):
            self._audit_oauth("oauth_token", ok=False, error="invalid_client")
            return JSONResponse({"error": "invalid_client"}, status_code=401)

        grant_type = str(form.get("grant_type", ""))
        if grant_type == "authorization_code":
            code = str(form.get("code", ""))
            redirect_uri = str(form.get("redirect_uri", ""))
            code_verifier = str(form.get("code_verifier", ""))

            rec = self._codes.pop(code, None)
            if rec is None or rec.expires_at < time.time():
                self._audit_oauth("oauth_token", ok=False, error="invalid_or_expired_code")
                return JSONResponse({"error": "invalid_grant"}, status_code=400)
            if not hmac.compare_digest(rec.client_id, cid):
                self._audit_oauth("oauth_token", ok=False, error="client_mismatch")
                return JSONResponse({"error": "invalid_grant"}, status_code=400)
            if redirect_uri and rec.redirect_uri != redirect_uri:
                self._audit_oauth("oauth_token", ok=False, error="redirect_uri_mismatch")
                return JSONResponse({"error": "invalid_grant"}, status_code=400)
            if rec.code_challenge:
                digest = hashlib.sha256(code_verifier.encode("ascii")).digest()
                computed = base64.urlsafe_b64encode(digest).rstrip(b"=").decode("ascii")
                if not hmac.compare_digest(computed, rec.code_challenge):
                    self._audit_oauth("oauth_token", ok=False, error="pkce_mismatch")
                    return JSONResponse({"error": "invalid_grant"}, status_code=400)

            return self._issue_tokens(rec.scope)

        if grant_type == "refresh_token":
            rt = str(form.get("refresh_token", ""))
            try:
                claims = jwt.decode(
                    rt,
                    self.signing_key,
                    algorithms=["HS256"],
                    audience=self.resource_url,
                    issuer=self.issuer,
                )
            except jwt.PyJWTError as exc:
                self._audit_oauth("oauth_refresh", ok=False, error=f"jwt_error:{type(exc).__name__}")
                return JSONResponse({"error": "invalid_grant"}, status_code=400)
            if claims.get("typ") != "refresh":
                self._audit_oauth("oauth_refresh", ok=False, error="wrong_token_typ")
                return JSONResponse({"error": "invalid_grant"}, status_code=400)
            scope = str(claims.get("scope", "repo:admin build:run ecr:deploy"))
            return self._issue_tokens(scope)

        self._audit_oauth("oauth_token", ok=False, error=f"unsupported_grant_type:{grant_type}")
        return JSONResponse({"error": "unsupported_grant_type"}, status_code=400)


def build_oauth_from_env(resource_url: str, *, audit: AuditLogger | None = None) -> LocalOAuthServer | None:
    """Construct LocalOAuthServer if OAuth env vars are configured."""
    cid = os.environ.get("MCP_OAUTH_CLIENT_ID", "").strip()
    csec = os.environ.get("MCP_OAUTH_CLIENT_SECRET", "").strip()
    passcode = os.environ.get("MCP_OAUTH_PASSCODE", "").strip()
    signing_key = os.environ.get("MCP_JWT_SIGNING_KEY", "").strip()
    issuer = os.environ.get("MCP_OAUTH_ISSUER", "https://mcp.anisparvez.in").strip()
    if not (cid and csec and passcode and signing_key):
        return None
    return LocalOAuthServer(
        issuer=issuer,
        resource_url=resource_url,
        client_id=cid,
        client_secret=csec,
        passcode=passcode,
        signing_key=signing_key,
        audit=audit,
    )
