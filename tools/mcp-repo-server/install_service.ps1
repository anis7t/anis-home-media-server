# Run this script in an elevated (Administrator) PowerShell to install MediaServerMCP and MediaServerCloudflared as Windows services.
$ErrorActionPreference = "Stop"

$nssm = "C:\MediaServer\bin\nssm.exe"
$python = "E:\MediaServer\tools\mcp-repo-server\.venv\Scripts\python.exe"
$server = "E:\MediaServer\tools\mcp-repo-server\server.py"
$logDir = "E:\MediaServer\tools\mcp-repo-server\logs"

New-Item -ItemType Directory -Force -Path $logDir | Out-Null

# 1. MediaServerMCP (Streamable HTTP MCP server on 127.0.0.1:8787)
& $nssm install MediaServerMCP $python $server
& $nssm set MediaServerMCP AppDirectory "E:\MediaServer"
& $nssm set MediaServerMCP AppStdout "$logDir\service-stdout.log"
& $nssm set MediaServerMCP AppStderr "$logDir\service-stderr.log"
& $nssm set MediaServerMCP AppRotateFiles 1
& $nssm set MediaServerMCP AppRotateBytes 10485760
& $nssm set MediaServerMCP AppEnvironmentExtra "USERPROFILE=C:\Users\anis7" "HOME=C:\Users\anis7" "RUSTUP_HOME=C:\Users\anis7\.rustup" "CARGO_HOME=C:\Users\anis7\.cargo" "APPDATA=C:\Users\anis7\AppData\Roaming" "LOCALAPPDATA=C:\Users\anis7\AppData\Local" "PUB_CACHE=C:\Users\anis7\AppData\Local\Pub\Cache" "ANDROID_HOME=D:\platform-tools-latest-windows" "ANDROID_SDK_ROOT=D:\platform-tools-latest-windows" "CI=true" "FLUTTER_SUPPRESS_ANALYTICS=true" "GIT_TERMINAL_PROMPT=0" "AWS_PROFILE=ahms-aws-project"
& $nssm set MediaServerMCP Start SERVICE_AUTO_START
& $nssm start MediaServerMCP

# 2. MediaServerCloudflared (Named Cloudflare Tunnel for mcp.anisparvez.in & media.anisparvez.in)
$cf = "C:\Program Files (x86)\cloudflared\cloudflared.exe"
New-Item -ItemType Directory -Force -Path "C:\Cloudflared" | Out-Null

& $nssm install MediaServerCloudflared $cf "tunnel --config C:\Users\anis7\.cloudflared\config.yml run dccb29d4-1a41-4452-819e-34df85d6338d"
& $nssm set MediaServerCloudflared AppStdout "C:\Cloudflared\service-stdout.log"
& $nssm set MediaServerCloudflared AppStderr "C:\Cloudflared\service-stderr.log"
& $nssm set MediaServerCloudflared AppRotateFiles 1
& $nssm set MediaServerCloudflared AppRotateBytes 10485760
& $nssm set MediaServerCloudflared Start SERVICE_AUTO_START
& $nssm start MediaServerCloudflared

Write-Host "MediaServerMCP and MediaServerCloudflared installed and started."
