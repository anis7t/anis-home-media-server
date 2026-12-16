# Restart MediaServerMCP and MediaServerCloudflared services
$ErrorActionPreference = "Stop"
Restart-Service MediaServerMCP, MediaServerCloudflared -Force
Get-Service MediaServerMCP, MediaServerCloudflared | Select-Object Name, Status, StartType
