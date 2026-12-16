# Stop MediaServerMCP and MediaServerCloudflared services
$ErrorActionPreference = "Stop"
Stop-Service MediaServerCloudflared, MediaServerMCP -Force
Get-Service MediaServerMCP, MediaServerCloudflared | Select-Object Name, Status, StartType
