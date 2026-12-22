# Session Handoff — Amazon Bedrock & OpenCode Desktop Setup

**Date:** 2026-12-22 12:49 IST  
**Agent:** Antigravity (Gemini)  
**Repository:** `E:\MediaServer` (`anis7t/media-server`)

---

## 1. Summary

Set up **OpenCode Desktop (`2.6.6`)** + shared OpenCode config on **Amazon Bedrock (`ap-south-2`)** so agentic coding continues smoothly as Antigravity credits wind down. Verified all agents, `aws-mcp`, all 27 AWS skills, repo `permissions`, and live Bedrock inference + tool calling end-to-end.

---

## 2. Current Environment & Versions

| Component | Version / Path | Status |
| :--- | :--- | :--- |
| **OpenCode Desktop** | `2.6.6` (`C:\Users\anis7\AppData\Local\Programs\ai.opencode.desktop`) | Installed via `winget` (`Anomaly.OpenCode.Desktop`), hash verified |
| **OpenCode CLI** | `2.0.11` (`C:\Users\anis7\AppData\Roaming\npm\opencode.ps1`) | **Outdated** vs Desktop `2.6.6` (`winget` has `Anomaly.OpenCode` `2.6.5`) — upgrade pending |
| **VS Code Extension** | `sst-dev.opencode` | Installed; shares `~/.config/opencode/opencode.json` |
| **AWS CLI** | `2.43.3` | Configured with `aws login` (`login_session`) profiles |
| **`uvx`** | `C:\Users\anis7\AppData\Local\hermes\bin\uvx.exe` | Available on `PATH` (used by `aws-mcp`, `serena`, `postgres`) |
| **Config (global)** | `C:\Users\anis7\.config\opencode\opencode.json` | Updated to clean OpenCode v2 schema |
| **Launcher helper** | `C:\Users\anis7\.config\opencode\start-bedrock.ps1` | AST syntax verified; checks/refreshes `aws login` and launches CLI |
| **Global backups** | `opencode.json.bak-20261222-120742`, `opencode.json.bak-20261222-123420` | Kept in `C:\Users\anis7\.config\opencode\` (never commit) |

*(Note: `C:\Users\anis7\.config\opencode\service.json` contains a machine-local secret — never read, print, or commit it.)*

---

## 3. Bedrock Models & Agent Routing

- **AWS Account / Region:** Management account `312288544284`, Region `ap-south-2` (Hyderabad), AWS CLI `profile: "default"` (native `aws login` session — zero static IAM keys stored).
- **Active model across `default` and all 4 agents:** **`amazon-bedrock/kimi-k3.1`** (`in.moonshotai.kimi-k3.1`)
  - Pricing: **\$4.40 / \$22.00** per 1M input/output tokens; **\$0.22** cache read / **\$5.50** cache write.
  - **`limit.output: 32768`** cap explicitly set (prevents Bedrock quota over-reservation against Kimi's 1M advertised output limit, which caused transient `503 Too many requests` throttling).
  - Live verified: OpenCode default-model `/api/experimental/generate` → `{"data":{"text":"OK"}}` (`2290 ms`), and Bedrock Converse `tool_use` verified.
- **Agents configured globally (`C:\Users\anis7\.config\opencode\opencode.json`):**
  - `build` (`primary`, default) → `amazon-bedrock/kimi-k3.1`
  - `plan` (`primary`) → `amazon-bedrock/kimi-k3.1`
  - `explore` (`subagent`) → `amazon-bedrock/kimi-k3.1`
  - `reviewer` (`subagent`, `edit` denied) → `amazon-bedrock/kimi-k3.1`
- **Why Anthropic models are parked (do NOT switch back unless billing changes):**
  - The Anthropic first-time use-case form (`put-use-case-for-model-access`) was submitted and propagated in `ap-south-2`.
  - However, all 3 Anthropic models (`global.anthropic.claude-haiku-4-5-20251001-v1:0`, `global.anthropic.claude-sonnet-4-6`, `global.anthropic.claude-opus-4-6-v1`) currently fail with **`AccessDeniedException: INVALID_PAYMENT_INSTRUMENT`** (AWS Marketplace subscription cannot complete on `312288544284`).
  - The user explicitly chose **`kimi-k3.1`** and will **not** change billing. The Claude model aliases remain defined in `providers.amazon-bedrock.models` only in case billing is ever updated later.

---

## 4. AWS MCP, Session Recovery & Skills

- **`aws-mcp` bug fixed:** Previously sat outside `mcp.servers` in `C:\Users\anis7\.config\opencode\opencode.json` (causing `opencode mcp list` to miss it). Now placed properly inside `mcp.servers` with:
  ```json
  "AWS_MCP_PROXY_PROFILES": "ahms-aws-project,default"
  ```
  - `default` → account `312288544284` (`ap-south-2`, Bedrock inference).
  - `ahms-aws-project` → account `025579956958` (`ap-southeast-2`, AWS staging pilot infra).
  - Both verified signed in via `aws sts get-caller-identity` during this session.
- **How to restore AWS / `aws-mcp` sessions when they expire (uses temporary `aws login` tokens):**
  1. Check both profiles:
     ```powershell
     aws sts get-caller-identity --profile default
     aws sts get-caller-identity --profile ahms-aws-project
     ```
  2. Re-authenticate whichever profile expired (opens browser):
     ```powershell
     aws login --profile default
     aws login --profile ahms-aws-project
     ```
     *(If browser reuses the wrong account session, sign out of AWS in the browser or use an incognito window before logging in to the other profile.)*
  3. Re-verify `aws sts get-caller-identity` for both profiles, then reconnect/restart the `aws-mcp` server in OpenCode (or restart OpenCode Desktop / run `opencode service restart`) so the MCP proxy picks up the refreshed cached tokens.
  4. For Bedrock-only CLI launch with automatic session checking, run:
     ```powershell
     powershell -ExecutionPolicy Bypass -File "$env:USERPROFILE\.config\opencode\start-bedrock.ps1"
     ```
- **AWS Skills:** All **27 AWS CLI skills** in `C:\Users\anis7\.agents\skills\` (including `amazon-bedrock`, `aws-containers`, `aws-billing-and-cost-management`, `aws-iam`, `signing-in-to-aws`, etc.) are auto-discovered live by OpenCode (`/api/skill` reported `TOTAL=32 | AWS=27`). No duplicate install needed.

---

## 5. Repository Changes Made This Session

- **`opencode.json` (+10 / −16):** Converted `$.permissions` from skipped v1 nested-object format to valid OpenCode v2 flat `Permission.Ruleset` array. Diagnostic warnings dropped to **`0`**, restoring safeguards for `nssm`, `cloudflared`, `adb`, `taskkill`, `D:\Flicks/**`, and `E:/MediaServer/media.db`.
- **`AGENTS.md` (+20):** Added **`### 0.4 Subagent Routing, Prompt-Cache Hygiene & Token Discipline`** synced to `amazon-bedrock/kimi-k3.1` (prompt-cache rules, subagent delegation, compact `cargo check --manifest-path rust/Cargo.toml --message-format=short` / `cargo clippy ... --message-format=short`).
- **Pre-existing uncommitted files left untouched (do NOT revert/commit blindly):**
  - `flutter_client/linux/flutter/generated_plugin_registrant.{cc,h}`
  - `flutter_client/linux/flutter/generated_plugins.cmake`
  - `flutter_client/macos/Flutter/GeneratedPluginRegistrant.swift`
  - `flutter_client/windows/flutter/generated_plugin_registrant.{cc,h}`
  - `flutter_client/windows/flutter/generated_plugins.cmake`
  - `infra/aws-pilot/main.tf`
  - `infra/aws-pilot/variables.tf`

---

## 6. Pending Follow-Ups for Next Agent (OpenCode Desktop)

1. **Readiness audit:** Verify all configured MCPs (`aws-mcp`, `chrome-devtools`, `serena`, `postgres`, `context7`, `cloudflare-api`, `mobile`), LSPs (`rust-analyzer`, `typescript`, `dart`, `pyright`), skills (`TOTAL=32 | AWS=27` + repo skills), and repo understanding (`AGENTS.md`, `docs/PROJECT_STATUS.md`, `rust/`, `web/`, `flutter_client/`, `infra/aws-pilot/`).
2. **Upgrade OpenCode CLI** (`2.0.11` → latest matching Desktop `2.6.x`) via `opencode upgrade` or `winget upgrade Anomaly.OpenCode` *(ask user approval first per `AGENTS.md` §0.1; note Desktop uses its own bundled app binary).*
3. **Persist AWS MCP session-recovery steps in `AGENTS.md` §0.4:** Add the exact `aws sts get-caller-identity` check, `aws login --profile default` / `aws login --profile ahms-aws-project` recovery, wrong-account browser warning, and `aws-mcp` reconnect instruction into `AGENTS.md` §0.4 so future sessions never forget.
4. **Optional note:** Confirm whether `opencode.json` (`$.permissions`) and `AGENTS.md` (§0.4) should be committed on a feature branch / PR (remember CI & branch protection on `main`!).

---

## 7. Rollback

- Restore global config: copy `C:\Users\anis7\.config\opencode\opencode.json.bak-20261222-123420` over `C:\Users\anis7\.config\opencode\opencode.json`.
- Revert repo edits from this session: `git checkout -- AGENTS.md opencode.json`.
- Uninstall OpenCode Desktop if ever needed: `winget uninstall Anomaly.OpenCode.Desktop`.
