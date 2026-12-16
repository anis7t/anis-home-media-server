# Self-Hosted Streamable HTTP MCP Server (`e:\MediaServer`)

Exposes `e:\MediaServer` over **Streamable HTTP (`POST /mcp`)** for `gemini.google.com` (**Settings -> Connected Apps -> Custom apps**) and Gemini CLI, with:
- Workspace-jailed file tools (`.env`, `secrets/`, `*.pem`, `terraform.tfvars` blocked)
- Admin Git & GitHub CLI tools (`git_*`, `gh_auth_status`, `gh_pr_list`, `gh_pr_create`, `gh_run` with `auth login` and `repo delete` blocked)
- Build/test tools (`cargo test`, `npm` typecheck/test, `flutter analyze`) with non-blocking background jobs (`wait_seconds` fast-path + `get_job_status` / `list_jobs` / `cancel_job` polling so Gemini MCP HTTP calls never hit `DEADLINE_EXCEEDED`)
- AWS ECR deploy tools (`trigger_ecr_release` via GitHub Actions OIDC, `build_and_push_ecr` local Docker + ECR push with live step progress)
- Bearer / OAuth 2.0 JWT authentication + JSONL audit log (`logs/audit.jsonl`)

## Configuration (`tools/mcp-repo-server/.env`)

```env
MCP_HOST=127.0.0.1
MCP_PORT=8787
MCP_BEARER_TOKEN=<generate-a-long-random-token>
MCP_RESOURCE_URL=https://mcp.anisparvez.in/mcp
MCP_ALLOWED_HOSTS=mcp.anisparvez.in,127.0.0.1:8787,localhost:8787
```

## Run Locally / Tests

```powershell
.\tools\mcp-repo-server\.venv\Scripts\pytest.exe tools/mcp-repo-server/tests -v
.\tools\mcp-repo-server\.venv\Scripts\python.exe tools/mcp-repo-server/server.py
```

## Connect in `gemini.google.com`

1. Open `https://gemini.google.com` -> **Settings** -> **Connected Apps** -> **Custom apps**.
2. Add endpoint: `https://mcp.anisparvez.in/mcp` (Streamable HTTP).
3. Provide the Bearer token from `tools/mcp-repo-server/.env`.
