# Session Handoff — OpenCode CLI 2.6.6 Parity & MCP Remediation

**Date:** 2026-12-22 13:37 IST  
**Agent:** OpenCode (`build`, `amazon-bedrock/kimi-k3.1`)  
**Repository:** `E:\MediaServer` (`anis7t/anis-home-media-server`)

---

## 1. Summary

Completed the two follow-ups from the prior Bedrock/Desktop setup handoff and then remediated the three failing OpenCode MCP integrations.

1. Upgraded the npm-installed OpenCode CLI from `2.0.11` to `2.6.6` to match OpenCode Desktop.
2. Added the AWS / `aws-mcp` session-recovery procedure to `AGENTS.md` §0.4.
3. Fixed `aws-mcp`, `serena`, and `cloudflare-api`; restored `postgres` after the 2.6.6 protocol probe exposed the same handshake mismatch.

---

## 2. OpenCode CLI Upgrade

- Command: `opencode upgrade 2.6.6 --method npm` (kept the existing npm installation method; winget was not used).
- Verified:
  - `opencode --version` → `opencode v2.6.6`
  - `npm list --global @opencode/cli --depth=0` → `@opencode/cli@2.6.6`
  - `opencode api get /api/info` → running Desktop service reports version `2.6.6`
  - Shims at `C:\Users\anis7\AppData\Roaming\npm\opencode.ps1` / `opencode.cmd`.

---

## 3. MCP Remediation

| Server | Root cause | Fix | Location |
| :--- | :--- | :--- | :--- |
| `aws-mcp` | `AWS_MCP_PROXY_PROFILES` used a comma (`ahms-aws-project,default`); the proxy splits profiles on whitespace, so it looked up a single nonexistent profile. | Changed to `"ahms-aws-project default"`. Also added `"protocol": "2026-07-28"` once the protocol probe surfaced. | Global `C:\Users\anis7\.config\opencode\opencode.json` |
| `serena` | Server serves MCP `2026-07-28`; OpenCode 2.6.6 reported `the initialize handshake is not accepted`. | Added `"protocol": "2026-07-28"`. | Repo `opencode.json` |
| `postgres` | Same `2026-07-28` handshake mismatch after the config reload. | Added `"protocol": "2026-07-28"`. | Repo `opencode.json` |
| `cloudflare-api` | Remote MCP required OAuth. | Ran `opencode mcp auth cloudflare-api` and completed browser authorization with read-only scopes `user:read`, `account:read`, `offline_access`. | OAuth token stored by OpenCode (machine-local; not committed) |

> **Note:** The `aws-mcp` environment and protocol fixes live in the machine-local global config and are **not** part of the repository commit.

---

## 4. Verification

- `opencode mcp list` → all seven servers **connected**: `aws-mcp`, `chrome-devtools`, `cloudflare-api`, `context7`, `mobile`, `postgres`, `serena`.
- **AWS MCP:** read-only `sts:GetCallerIdentity` through `aws-mcp` succeeded for profile `default` → account `312288544284`.
- **Serena:** `initial_instructions` and `get_current_config` succeeded; `MediaServer` project active with its language backend ready.
- **PostgreSQL:** read-only `list_tables` (`public` schema) succeeded against `media_server`; no writes performed.
- **Cloudflare:** read-only `user_memberships_list` succeeded.
- Both `opencode.json` files parse as valid JSON; `git diff --check` passed.

---

## 5. Repository Changes

- **`AGENTS.md`:** §0.4 now includes agent routing/prompt-cache guidance (from the prior session) plus the AWS / `aws-mcp` session-recovery procedure (both profiles, account/region mapping, targeted `aws login`, wrong-account browser recovery, MCP reconnect, Bedrock launcher).
- **`opencode.json`:** `permissions` converted to the OpenCode v2 flat array (prior session) and `"protocol": "2026-07-28"` added to `serena` and `postgres`.
- **`docs/PROJECT_STATUS.md`:** dated entry for this session.
- **`Handoffs/`:** this handoff and the prior `2026-12-22_12-49_antigravity_bedrock-opencode-desktop-setup.md`.

### Pre-existing uncommitted files intentionally left untouched

- `flutter_client/linux/flutter/generated_plugin_registrant.{cc,h}`
- `flutter_client/linux/flutter/generated_plugins.cmake`
- `flutter_client/macos/Flutter/GeneratedPluginRegistrant.swift`
- `flutter_client/windows/flutter/generated_plugin_registrant.{cc,h}`
- `flutter_client/windows/flutter/generated_plugins.cmake`
- `infra/aws-pilot/main.tf`
- `infra/aws-pilot/variables.tf`

---

## 6. Rollback

- Repository: revert the merge commit / PR on `main`.
- Global config: change `AWS_MCP_PROXY_PROFILES` back to `ahms-aws-project,default` and remove the `aws-mcp` `protocol` key (prior backups `opencode.json.bak-20261222-120742` / `-123420` exist in `~/.config/opencode/`).
- Cloudflare OAuth: `opencode mcp logout cloudflare-api`.

No services were restarted, no credentials were changed, and no AWS, Cloudflare, or database resources were modified.
