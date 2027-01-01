# 给灵动岛发一条测试消息（岛必须先启动）
$body = @{
    title  = '测试消息'
    body   = '这是从本地脚本发进灵动岛的一条消息，说明本地接口通了。'
    source = '本地脚本 · 刚刚'
    color  = '#22c55e'
    icon   = '测'
} | ConvertTo-Json
Invoke-RestMethod -Uri 'http://127.0.0.1:18765/notify' -Method Post -Body $body -ContentType 'application/json; charset=utf-8'
Write-Host '已发送，看屏幕顶部。'
Start-Sleep -Seconds 2
