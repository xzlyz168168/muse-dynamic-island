# 通用发消息工具：本机任何 bot / 脚本 / agent 都能用一行命令把消息送进灵动岛
# 例：powershell -File Send-Notify.ps1 -Title "任务完成" -Body "结果摘要" -Source "Alma" -Url "https://..."
param(
    [Parameter(Mandatory = $true)][string]$Title,
    [string]$Body = '',
    [string]$Source = 'Muse',
    [string]$Color = '',
    [string]$Icon = '',
    [string]$Url = '',
    [ValidateSet('urgent', 'normal', 'low')][string]$Priority = 'normal',
    [int]$Port = 18765
)
$payload = @{
    title = $Title; body = $Body; source = $Source
    color = $Color; icon = $Icon; url = $Url; priority = $Priority
} | ConvertTo-Json
Invoke-RestMethod -Uri "http://127.0.0.1:$Port/notify" -Method Post -Body $payload -ContentType 'application/json; charset=utf-8' | Out-Null
