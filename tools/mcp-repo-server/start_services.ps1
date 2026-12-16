# Start MediaServerMCP and MediaServerCloudflared services
$ErrorActionPreference = "Stop"
Start-Service MediaServerMCP, MediaServerCloudflared
Get-Service MediaServerMCP, MediaServerCloudflared | Select-Object Name, Status, StartType
