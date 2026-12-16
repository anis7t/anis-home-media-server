"""Security, path-jailing, Git guardrail, auth, and audit logging for the MCP repo server."""

from __future__ import annotations

import hmac
import json
import os
import re
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

import jwt
from mcp.server.auth.provider import AccessToken, TokenVerifier

SECRET_EXACT_NAMES = {
    ".env",
    ".pgpass",
    "terraform.tfvars",
    "caddyfile",
}

SECRET_SUFFIXES = (
    ".pem",
    ".key",
    ".jks",
    ".keystore",
)

SECRET_PREFIXES = (
    ".env.",
    "secrets/",
    "tools/mcp-repo-server/logs/",
)


def is_secret_path(rel_posix: str) -> bool:
    """Return True if a repo-relative POSIX path refers to a restricted secret file."""
    lower = rel_posix.lower()
    while lower.startswith("./"):
        lower = lower[2:]
    parts = lower.split("/")
    name = parts[-1] if parts else ""

    if name in SECRET_EXACT_NAMES or name.startswith(".env."):
        return True
    if name.endswith(SECRET_SUFFIXES):
        return True
    if any(lower == p.rstrip("/") or lower.startswith(p) for p in SECRET_PREFIXES):
        return True
    if lower == ".git/config" or lower.endswith("/.git/config"):
        return True
    if "/secrets/" in f"/{lower}/":
        return True
    return False


def resolve_repo_path(repo_root: Path, rel_path: str, *, allow_dir: bool = False) -> Path:
    """Resolve a user-supplied path inside repo_root, rejecting traversal and secret paths."""
    if not rel_path or "\x00" in rel_path:
        raise PermissionError("Invalid empty or null-byte path.")

    root = repo_root.resolve()
    candidate = Path(rel_path)
    if candidate.is_absolute():
        resolved = candidate.resolve()
    else:
        resolved = (root / candidate).resolve()

    try:
        rel = resolved.relative_to(root)
    except ValueError as exc:
        raise PermissionError(f"Path escapes repository root: {rel_path}") from exc

    rel_posix = rel.as_posix()
    if rel_posix == "." and not allow_dir:
        raise PermissionError("Repository root cannot be opened as a file.")
    if is_secret_path(rel_posix):
        raise PermissionError(f"Access to restricted secret path is denied: {rel_posix}")

    return resolved


def is_protected_main_push(
    remote_branch: str | None,
    current_branch: str,
    *,
    force: bool = False,
) -> bool:
    """Return True if a push would force-update main/master."""
    if not force:
        return False
    target = (remote_branch or current_branch).strip()
    if ":" in target:
        target = target.split(":", 1)[1]
    target = target.lstrip("+").removeprefix("refs/heads/")
    return target in {"main", "master"}


def is_protected_main_reset(current_branch: str, mode: str) -> bool:
    """Return True if a hard reset is attempted while on main/master."""
    return mode.strip().lower() == "hard" and current_branch.strip() in {"main", "master"}


class AuditLogger:
    """Append-only JSONL audit logger for MCP tool invocations."""

    def __init__(self, log_path: Path) -> None:
        self.log_path = log_path
        self.log_path.parent.mkdir(parents=True, exist_ok=True)

    def record(
        self,
        *,
        caller: str,
        tool: str,
        args: dict[str, Any],
        ok: bool,
        duration_ms: float | None = None,
        error: str | None = None,
    ) -> None:
        entry: dict[str, Any] = {
            "ts": datetime.now(timezone.utc).isoformat(),
            "caller": caller,
            "tool": tool,
            "args": args,
            "ok": ok,
            "error": error,
        }
        if duration_ms is not None:
            entry["duration_ms"] = round(duration_ms, 2)
        with self.log_path.open("a", encoding="utf-8") as fh:
            fh.write(json.dumps(entry, ensure_ascii=False) + "\n")


class StaticOrJwtTokenVerifier(TokenVerifier):
    """Verify Bearer tokens via static secret or OAuth 2.0 JWT (JWKS)."""

    def __init__(
        self,
        *,
        bearer_token: str | None = None,
        jwt_signing_key: str | None = None,
        jwks_url: str | None = None,
        issuer: str | None = None,
        audience: str | None = None,
        allowed_emails: set[str] | None = None,
        resource_url: str | None = None,
        audit: AuditLogger | None = None,
    ) -> None:
        self.bearer_token = (bearer_token or "").strip()
        self.jwt_signing_key = (jwt_signing_key or "").strip()
        self.jwks_url = (jwks_url or "").strip()
        self.issuer = (issuer or "").strip() or None
        self.audience = (audience or "").strip() or None
        self.allowed_emails = {e.lower() for e in (allowed_emails or set()) if e.strip()}
        self.resource_url = resource_url
        self.audit = audit
        self._jwks_client = jwt.PyJWKClient(self.jwks_url) if self.jwks_url else None

    def _audit_auth_fail(self, reason: str) -> None:
        if self.audit is not None:
            self.audit.record(caller="unauthenticated", tool="auth_verify", args={}, ok=False, error=reason)

    async def verify_token(self, token: str) -> AccessToken | None:
        raw = token.strip()
        if not raw:
            self._audit_auth_fail("empty_token")
            return None

        if self.bearer_token and hmac.compare_digest(raw, self.bearer_token):
            return AccessToken(
                token=raw,
                client_id="owner-bearer",
                scopes=["repo:admin", "build:run", "ecr:deploy"],
                resource=self.resource_url,
            )

        if self.jwt_signing_key:
            try:
                claims = jwt.decode(
                    raw,
                    self.jwt_signing_key,
                    algorithms=["HS256"],
                    audience=self.resource_url,
                    issuer=self.issuer,
                    options={"verify_aud": self.resource_url is not None, "verify_iss": self.issuer is not None},
                )
                if claims.get("typ") == "refresh":
                    self._audit_auth_fail("refresh_token_rejected_on_mcp")
                    return None
                return AccessToken(
                    token=raw,
                    client_id=str(claims.get("sub", "owner-oauth")),
                    scopes=str(claims.get("scope", "repo:admin")).split(),
                    expires_at=int(claims["exp"]) if "exp" in claims else None,
                    resource=self.resource_url,
                )
            except jwt.PyJWTError as exc:
                self._audit_auth_fail(f"jwt_error:{type(exc).__name__}")
                if self._jwks_client is None:
                    return None

        if self._jwks_client is not None:
            try:
                signing_key = self._jwks_client.get_signing_key_from_jwt(raw)
                claims = jwt.decode(
                    raw,
                    signing_key.key,
                    algorithms=["RS256", "ES256"],
                    audience=self.audience,
                    issuer=self.issuer,
                    options={"verify_aud": self.audience is not None},
                )
            except jwt.PyJWTError:
                self._audit_auth_fail("jwks_jwt_error")
                return None

            email = str(claims.get("email", "")).lower()
            sub = str(claims.get("sub", "oauth-user"))
            if self.allowed_emails and email not in self.allowed_emails:
                self._audit_auth_fail("email_not_allowed")
                return None

            return AccessToken(
                token=raw,
                client_id=email or sub,
                scopes=["repo:admin", "build:run", "ecr:deploy"],
                expires_at=int(claims["exp"]) if "exp" in claims else None,
                resource=self.resource_url,
            )

        self._audit_auth_fail("invalid_token")
        return None


def redact_text(text: str, secrets_to_mask: list[str] | None = None) -> str:
    """Mask known secrets and common token patterns in subprocess output."""
    masked = text
    for secret in secrets_to_mask or []:
        if secret and len(secret) >= 6:
            masked = masked.replace(secret, "***REDACTED***")
    masked = re.sub(r"(gh[pousr]_[A-Za-z0-9_]{10,})", "***REDACTED_GH_TOKEN***", masked)
    masked = re.sub(r"(github_pat_[A-Za-z0-9_]{20,})", "***REDACTED_GH_TOKEN***", masked)
    masked = re.sub(r"(AKIA[0-9A-Z]{16})", "***REDACTED_AWS_KEY***", masked)
    return masked


def load_env_file(env_path: Path) -> None:
    """Load key=value pairs from a local .env file without overriding existing env vars."""
    if not env_path.is_file():
        return
    for line in env_path.read_text(encoding="utf-8").splitlines():
        stripped = line.strip()
        if not stripped or stripped.startswith("#") or "=" not in stripped:
            continue
        key, value = stripped.split("=", 1)
        os.environ.setdefault(key.strip(), value.strip().strip('"').strip("'"))
