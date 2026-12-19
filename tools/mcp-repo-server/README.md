# Self-Hosted Streamable HTTP MCP Server (`e:\MediaServer`)

Exposes `e:\MediaServer` over **Streamable HTTP (`POST /mcp`)** for `gemini.google.com` (**Settings -> Connected Apps -> Custom apps**) and Gemini CLI, with:
- Workspace-jailed file tools (`.env`, `secrets/`, `*.pem`, `terraform.tfvars` blocked)
- Admin Git & GitHub CLI tools (`git_*`, `gh_auth_status`, `gh_pr_list`, `gh_pr_create`, `gh_run` with interactive `auth login` and destructive `repo delete` blocked)
- Build/test & diagnostics tools (`run_cargo_test`, `run_cargo_fmt` with optional `check_only`, `run_cargo_clippy`, `run_web_lint`, `run_web_typecheck`, `run_web_test`, `run_web_build`, `run_android_build` with optional `timeout_seconds` defaulting to `900` and clamped `60..3600`, `run_dart_format` with optional `paths` / `check_only`, `run_flutter_analyze`, `run_flutter_test` with optional `test_path` / `name_filter` / `no_pub` / `timeout_seconds` defaulting to `300` and clamped `60..3600`, `run_mcp_tests`, `inspect_toolchain`) with per-toolchain locks (`WEB_LOCK`, `FLUTTER_LOCK`, etc.) and non-blocking background jobs (`wait_seconds` fast-path + `get_job_status` / `list_jobs` / `cancel_job` polling so Gemini MCP HTTP calls never hit `DEADLINE_EXCEEDED`)
- AWS ECR deploy & EC2/SSM operations tools (`trigger_ecr_release` via GitHub Actions OIDC, `build_and_push_ecr` local Docker + ECR push with live step progress, `aws_ec2_status` for EC2 + SSM agent health, `aws_ec2_start` / `aws_ec2_stop` for EC2 lifecycle control, `aws_ssm_run` for non-blocking `AWS-RunShellScript` commands, and `/media-server-pilot/*`-scoped `aws_ssm_param_get` / `aws_ssm_param_set` with secret parameters blocked). All EC2 and SSM tools default to the least-privilege `ahms-aws-mcp` profile (`MediaServerMcpDeployRole`).
- Bearer / OAuth 2.0 PKCE JWT authentication + JSONL audit log (`logs/audit.jsonl`) + automatic redaction of classic (`gh[pousr]_`) and fine-grained (`github_pat_`) GitHub PATs and AWS keys

## Configuration (`tools/mcp-repo-server/.env`)

```env
MCP_HOST=127.0.0.1
MCP_PORT=8787
MCP_BEARER_TOKEN=<generate-a-long-random-token>
MCP_RESOURCE_URL=https://mcp.anisparvez.in/mcp
MCP_ALLOWED_HOSTS=mcp.anisparvez.in,127.0.0.1:8787,localhost:8787
# Optional: fine-grained PAT (Contents: R/W, Pull requests: R/W) for non-interactive gh_* and git_push/git_fetch
GH_TOKEN=github_pat_...
```

### Non-Interactive Git & GitHub CLI Authentication (`GH_TOKEN`)
- `create_app()` loads `tools/mcp-repo-server/.env` into the process environment via `os.environ.setdefault(...)` and propagates it to all subprocesses (`GIT_TERMINAL_PROMPT=0`).
- All `gh_*` tools (`gh_auth_status`, `gh_pr_list`, `gh_pr_create`, `gh_run`) authenticate directly via `GH_TOKEN`.
- Whenever `GH_TOKEN` (or `GITHUB_TOKEN`) is set, `_run_git()` injects ephemeral `-c credential.https://github.com.helper=` and `-c credential.https://github.com.helper=!<GH_BIN> auth git-credential` arguments per invocation, enabling non-interactive `git_push` and `git_fetch` under the `LocalSystem` NSSM service without modifying the host's `.gitconfig`.
- Active `GH_TOKEN`/`GITHUB_TOKEN` values and `gh[pousr]_` / `github_pat_` token patterns are automatically masked (`***REDACTED_GH_TOKEN***`) in subprocess output.

## Run Locally / Tests / Windows Service

- **NSSM `LocalSystem` Environment Notes:** Ensure `AppEnvironmentExtra` for `MediaServerMCP` includes `ANDROID_HOME=D:\platform-tools-latest-windows` and `ANDROID_SDK_ROOT=D:\platform-tools-latest-windows` (alongside `USERPROFILE`, `HOME`, `PUB_CACHE`, `CARGO_HOME`, `RUSTUP_HOME`, and `AWS_PROFILE`) so `run_android_build` can locate the Android SDK under `LocalSystem`. When updating via `nssm set MediaServerMCP AppEnvironmentExtra`, pass the full list of `KEY=VALUE` pairs (do not prefix keys with `+`).

```powershell
# Install dependencies into a local venv (also run automatically in GitHub Actions CI `python-quality`):
python -m venv tools/mcp-repo-server/.venv
.\tools\mcp-repo-server\.venv\Scripts\pip.exe install -r tools/mcp-repo-server/requirements.txt

.\tools\mcp-repo-server\.venv\Scripts\pytest.exe tools/mcp-repo-server/tests -v
.\tools\mcp-repo-server\.venv\Scripts\python.exe tools/mcp-repo-server/server.py
# After editing .env or server code (elevated PowerShell):
.\tools\mcp-repo-server\restart_services.ps1
```

## Connect in `gemini.google.com`

1. Open `https://gemini.google.com` -> **Settings** -> **Connected Apps** -> **Custom apps**.
2. Add endpoint: `https://mcp.anisparvez.in/mcp` (Streamable HTTP).
3. Provide the Bearer token from `tools/mcp-repo-server/.env`.
