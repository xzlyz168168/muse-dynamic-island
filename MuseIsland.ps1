# Muse 灵动岛 · Windows 桌面消息提示 v2.4（多平台 bot 统一通知中心，支持免下载更新 + GitHub 消息通道）
# 更新方式：Muse 直接把新文件写到本目录，岛检测到文件变化后自动重启；或在 config.json 填 updateUrl 走网上自动更新。
# 顶部居中、始终置顶的黑色胶囊：平时是小岛，有消息时先探头再弹簧展开，几秒后自动收起。
# 本地接口：POST http://127.0.0.1:18765/notify
#   JSON 字段都可选，认多种写法：title/event、body/text/message/content、source/platform、color、icon、url/link、priority(urgent/normal/low)
#   source 写 grokbot / alma / orca / muse / codex / minimax / 微博 / 期指 / 豆瓣 会自动配色配图标。
# 云端 bot（如 Grokbot）够不着本地端口：走 ntfy 中继，在 config.json 里填 ntfyTopic 后岛会定时拉取。
# 右键岛身：演示消息 / 最近消息 / 暂停 / 声音 / 开机自启 / 停留时长 / 回到顶部居中 / 退出。

$Version = '2.4'
$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
if (-not $ScriptDir) { $ScriptDir = (Get-Location).Path }
try { Add-Content -Path (Join-Path $ScriptDir 'island.log') -Value ("{0} start v{1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Version) -Encoding UTF8 } catch {}
trap { try { Add-Content -Path (Join-Path $ScriptDir 'island.log') -Value ("{0} ERROR {1}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $_) -Encoding UTF8 } catch {}; break }
$Port = 18765
$CollapseSeconds = 6
$script:PlaySound = $false
$NtfyTopic = ''
$NtfyServer = 'https://ntfy.sh'
$UpdateUrl = ''
$MessageUrl = ''
$configPath = Join-Path $ScriptDir 'config.json'
if (Test-Path $configPath) {
    try {
        $cfg = Get-Content $configPath -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($cfg.port) { $Port = [int]$cfg.port }
        if ($cfg.collapseSeconds) { $CollapseSeconds = [int]$cfg.collapseSeconds }
        if ($null -ne $cfg.sound) { $script:PlaySound = [bool]$cfg.sound }
        if ($cfg.ntfyTopic) { $NtfyTopic = [string]$cfg.ntfyTopic }
        if ($cfg.ntfyServer) { $NtfyServer = [string]$cfg.ntfyServer }
        if ($cfg.updateUrl) { $UpdateUrl = [string]$cfg.updateUrl }
        if ($cfg.messageUrl) { $MessageUrl = [string]$cfg.messageUrl }
    } catch {}
}

if (-not $MessageUrl -and $UpdateUrl -like '*/version.json') {
    $MessageUrl = $UpdateUrl -replace '/version\.json$', '/messages.json'
}

# 单实例：重复启动时只提醒已运行的岛，不叠第二个
$script:MutexCreated = $false
$script:Mutex = New-Object System.Threading.Mutex($true, 'MuseIslandSingleInstance', [ref]$script:MutexCreated)
if (-not $script:MutexCreated) {
    try {
        $body = @{ title = '灵动岛已在运行'; body = '不用重复启动，岛就在屏幕顶部。'; source = 'Muse' } | ConvertTo-Json
        Invoke-RestMethod -Uri "http://127.0.0.1:$Port/notify" -Method Post -Body $body -ContentType 'application/json; charset=utf-8' -TimeoutSec 2 | Out-Null
    } catch {}
    return
}

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase

# ---------- 本地消息队列（后台线程写入，界面线程读取） ----------
$script:Inbox = [System.Collections.ArrayList]::Synchronized((New-Object System.Collections.ArrayList))

$listenerScript = {
    param($inbox, $port)
    $tcp = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, $port)
    $started = $false
    foreach ($i in 1..24) {
        try { $tcp.Start(); $started = $true; break } catch { Start-Sleep -Milliseconds 500 }
    }
    if (-not $started) { return }
    while ($true) {
        try {
            $client = $tcp.AcceptTcpClient()
            $stream = $client.GetStream()
            $reader = New-Object System.IO.StreamReader($stream, [System.Text.Encoding]::UTF8)
            $contentLength = 0
            $line = $reader.ReadLine()
            while ($line -and $line.Length -gt 0) {
                if ($line -match '^(?i)Content-Length:\s*(\d+)') { $contentLength = [int]$Matches[1] }
                $line = $reader.ReadLine()
            }
            $body = ''
            if ($contentLength -gt 0) {
                $buf = New-Object char[] $contentLength
                $read = 0
                while ($read -lt $contentLength) {
                    $n = $reader.Read($buf, $read, $contentLength - $read)
                    if ($n -le 0) { break }
                    $read += $n
                }
                $body = -join $buf[0..($read - 1)]
            }
            if ($body) {
                $presets = @{
                    'grokbot' = @('#111827', 'G'); 'grok' = @('#111827', 'G')
                    'alma'    = @('#8b5cf6', 'A'); 'orca' = @('#0ea5e9', 'O')
                    'muse'    = @('#0a6cff', 'M'); 'codex' = @('#10a37f', 'C')
                    'minimax' = @('#ec4899', 'Mi')
                }
                try {
                    $j = $body | ConvertFrom-Json
                    $src = [string]($j.source, $j.platform, $j.app, $j.from | Where-Object { $_ } | Select-Object -First 1)
                    $ttl = [string]($j.title, $j.event, $j.type | Where-Object { $_ } | Select-Object -First 1)
                    $txt = [string]($j.body, $j.text, $j.message, $j.content, $j.summary | Where-Object { $_ } | Select-Object -First 1)
                    if (-not $ttl) { $ttl = '新消息' }
                    $color = [string]$j.color; $icon = [string]$j.icon
                    $key = $src.ToLower()
                    foreach ($k in $presets.Keys) {
                        if ($key -like "*$k*") {
                            if (-not $color) { $color = $presets[$k][0] }
                            if (-not $icon) { $icon = $presets[$k][1] }
                        }
                    }
                    if ($src -like '*微博*') { if (-not $color) { $color = '#f59e0b' }; if (-not $icon) { $icon = '微' } }
                    if ($src -like '*期指*' -or $src -like '*投研*') { if (-not $color) { $color = '#ef4444' }; if (-not $icon) { $icon = '指' } }
                    if ($src -like '*豆瓣*') { if (-not $color) { $color = '#22c55e' }; if (-not $icon) { $icon = '豆' } }
                    [void]$inbox.Add(@{
                        title    = $ttl
                        body     = $txt
                        source   = $src
                        color    = $color
                        icon     = $icon
                        url      = [string]($j.url, $j.link | Where-Object { $_ } | Select-Object -First 1)
                        priority = [string]($j.priority, $j.level | Where-Object { $_ } | Select-Object -First 1)
                    })
                } catch {
                    [void]$inbox.Add(@{ title = '新消息'; body = $body; source = ''; color = ''; icon = ''; url = ''; priority = '' })
                }
            }
            $resp = [System.Text.Encoding]::UTF8.GetBytes("HTTP/1.1 200 OK`r`nContent-Type: application/json`r`nContent-Length: 11`r`nConnection: close`r`n`r`n{`"ok`":true}")
            $stream.Write($resp, 0, $resp.Length)
            $client.Close()
        } catch {
            Start-Sleep -Milliseconds 200
        }
    }
}
$runspace = [runspacefactory]::CreateRunspace()
$runspace.Open()
$ps = [powershell]::Create()
$ps.Runspace = $runspace
[void]$ps.AddScript($listenerScript).AddArgument($script:Inbox).AddArgument($Port)
[void]$ps.BeginInvoke()

# ---------- 云端中继（ntfy）：Grokbot 等云端 bot 把消息发到中继话题，岛定时拉取 ----------
if ($NtfyTopic) {
    $relayScript = {
        param($inbox, $server, $topic)
        $lastId = ''
        $since = '2m'
        while ($true) {
            try {
                $url = "$server/$topic/json?poll=1&since=$since"
                $wc = New-Object System.Net.WebClient
                $wc.Encoding = [System.Text.Encoding]::UTF8
                $raw = $wc.DownloadString($url)
                foreach ($line in ($raw -split "`n")) {
                    if (-not $line.Trim()) { continue }
                    try {
                        $n = $line | ConvertFrom-Json
                        if ($n.event -ne 'message') { continue }
                        if ($n.id) { $lastId = [string]$n.id; $since = $lastId }
                        $msg = [string]$n.message
                        $added = $false
                        try {
                            $j = $msg | ConvertFrom-Json
                            if ($j.title -or $j.body -or $j.text) {
                                $src = [string]($j.source, $j.platform | Where-Object { $_ } | Select-Object -First 1)
                                if (-not $src) { $src = 'Grokbot' }
                                [void]$inbox.Add(@{
                                    title = [string]($j.title, '新消息' | Where-Object { $_ } | Select-Object -First 1)
                                    body = [string]($j.body, $j.text, $j.message | Where-Object { $_ } | Select-Object -First 1)
                                    source = $src; color = [string]$j.color; icon = [string]$j.icon
                                    url = [string]($j.url, $j.link | Where-Object { $_ } | Select-Object -First 1)
                                    priority = [string]$j.priority
                                })
                                $added = $true
                            }
                        } catch {}
                        if (-not $added) {
                            $ttl = [string]$n.title
                            if (-not $ttl) { $ttl = 'Grokbot 新消息' }
                            [void]$inbox.Add(@{ title = $ttl; body = $msg; source = 'Grokbot'; color = '#111827'; icon = 'G'; url = ''; priority = '' })
                        }
                    } catch {}
                }
            } catch {}
            Start-Sleep -Seconds 5
        }
    }
    $runspace2 = [runspacefactory]::CreateRunspace()
    $runspace2.Open()
    $ps2 = [powershell]::Create()
    $ps2.Runspace = $runspace2
    [void]$ps2.AddScript($relayScript).AddArgument($script:Inbox).AddArgument($NtfyServer).AddArgument($NtfyTopic)
    [void]$ps2.BeginInvoke()
}

# ---------- 网上自动更新（可选）：config.json 填 updateUrl 指向 version.json ----------
# version.json 格式：{"version":"2.3","files":[{"path":"MuseIsland.ps1","url":"https://raw.githubusercontent.com/.../MuseIsland.ps1"}]}
# 发现新版后自动下载解压覆盖本目录（保留 config.json），文件监视会触发岛自动重启。
if ($UpdateUrl -like 'https://*') {
    $updateScript = {
        param($inbox, $updateUrl, $currentVersion, $scriptDir)
        while ($true) {
            try {
                $wc = New-Object System.Net.WebClient
                $wc.Encoding = [System.Text.Encoding]::UTF8
                $meta = $wc.DownloadString($updateUrl) | ConvertFrom-Json
                if ($meta.version -and ([version]$meta.version -gt [version]$currentVersion)) {
                    if ($meta.files) {
                        foreach ($f in $meta.files) {
                            if ($f.url -like 'https://*' -and $f.path -notlike '*..*') {
                                $dest = Join-Path $scriptDir ([string]$f.path)
                                $destDir = Split-Path -Parent $dest
                                if (-not (Test-Path $destDir)) { New-Item -ItemType Directory -Path $destDir -Force | Out-Null }
                                $wc.DownloadFile([string]$f.url, $dest)
                            }
                        }
                    } elseif ($meta.zipUrl -like 'https://*') {
                        $tmpZip = Join-Path $env:TEMP 'muse-island-update.zip'
                        $tmpDir = Join-Path $env:TEMP 'muse-island-update'
                        $wc.DownloadFile([string]$meta.zipUrl, $tmpZip)
                        if (Test-Path $tmpDir) { Remove-Item $tmpDir -Recurse -Force }
                        Expand-Archive -Path $tmpZip -DestinationPath $tmpDir -Force
                        $srcDir = $tmpDir
                        $inner = Get-ChildItem $tmpDir -Directory | Select-Object -First 1
                        if ($inner -and -not (Test-Path (Join-Path $tmpDir 'MuseIsland.ps1'))) { $srcDir = $inner.FullName }
                        Get-ChildItem $srcDir -Recurse -File | ForEach-Object {
                            $rel = $_.FullName.Substring($srcDir.Length).TrimStart('\')
                            if ($rel -ne 'config.json') {
                                $dest = Join-Path $scriptDir $rel
                                $destDir = Split-Path -Parent $dest
                                if (-not (Test-Path $destDir)) { New-Item -ItemType Directory -Path $destDir -Force | Out-Null }
                                Copy-Item $_.FullName $dest -Force
                            }
                        }
                    }
                    [void]$inbox.Add(@{ title = '灵动岛已更新'; body = "已自动升级到 v$($meta.version)，正在重启。"; source = 'Muse'; color = ''; icon = ''; url = ''; priority = 'normal' })
                    return
                }
            } catch {}
            Start-Sleep -Seconds 21600
        }
    }
    $runspace3 = [runspacefactory]::CreateRunspace()
    $runspace3.Open()
    $ps3 = [powershell]::Create()
    $ps3.Runspace = $runspace3
    [void]$ps3.AddScript($updateScript).AddArgument($script:Inbox).AddArgument($UpdateUrl).AddArgument($Version).AddArgument($ScriptDir)
    [void]$ps3.BeginInvoke()
}

# ---------- GitHub 消息通道：轮询仓库 messages.json，Muse 把要推的内容写进仓库 ----------
# messages.json 格式：{"messages":[{"id":"唯一id","title":"...","body":"...","source":"Muse","url":"...","priority":"normal"}]}
if ($MessageUrl -like 'https://*') {
    $msgScript = {
        param($inbox, $messageUrl, $scriptDir)
        $seenPath = Join-Path $scriptDir '.island-seen.txt'
        $seen = @{}
        $firstRun = $true
        if (Test-Path $seenPath) {
            $firstRun = $false
            foreach ($line in (Get-Content $seenPath -Encoding UTF8)) { if ($line) { $seen[$line] = $true } }
        }
        while ($true) {
            try {
                $wc = New-Object System.Net.WebClient
                $wc.Encoding = [System.Text.Encoding]::UTF8
                $wc.Headers.Add('Cache-Control', 'no-cache')
                $sep = '?'
                if ($messageUrl -like '*?*') { $sep = '&' }
                $raw = $wc.DownloadString($messageUrl + $sep + 't=' + [DateTimeOffset]::UtcNow.ToUnixTimeSeconds())
                $data = $raw | ConvertFrom-Json
                $list = @()
                if ($data.messages) { $list = @($data.messages) } elseif ($data.id) { $list = @($data) }
                $fresh = @()
                foreach ($m in $list) {
                    $id = [string]$m.id
                    if ($id -and -not $seen.ContainsKey($id)) { $fresh += $m }
                }
                if ($firstRun -and $fresh.Count -gt 1) { $fresh = @($fresh[-1]) }
                foreach ($m in $fresh) {
                    [void]$inbox.Add(@{
                        title = [string]$m.title; body = [string]$m.body
                        source = [string]$m.source; color = [string]$m.color; icon = [string]$m.icon
                        url = [string]$m.url; priority = [string]$m.priority
                    })
                }
                foreach ($m in $list) {
                    $id = [string]$m.id
                    if ($id -and -not $seen.ContainsKey($id)) {
                        $seen[$id] = $true
                        Add-Content -Path $seenPath -Value $id -Encoding UTF8
                    }
                }
                $firstRun = $false
            } catch {}
            Start-Sleep -Seconds 20
        }
    }
    $runspace4 = [runspacefactory]::CreateRunspace()
    $runspace4.Open()
    $ps4 = [powershell]::Create()
    $ps4.Runspace = $runspace4
    [void]$ps4.AddScript($msgScript).AddArgument($script:Inbox).AddArgument($MessageUrl).AddArgument($ScriptDir)
    [void]$ps4.BeginInvoke()
}

# ---------- 界面 ----------
$bc = New-Object System.Windows.Media.BrushConverter
function Brush([string]$hex) { return $bc.ConvertFromString($hex) }

# Muse logo（蓝色手写 m，透明底，放在脚本同目录 muse-logo.png）
$script:LogoSource = $null
$logoPath = Join-Path $ScriptDir 'muse-logo.png'
if (Test-Path $logoPath) {
    try {
        $bmp = New-Object System.Windows.Media.Imaging.BitmapImage
        $bmp.BeginInit()
        $bmp.UriSource = New-Object System.Uri($logoPath)
        $bmp.CacheOption = 'OnLoad'
        $bmp.EndInit()
        $script:LogoSource = $bmp
    } catch {}
}

$window = New-Object System.Windows.Window
$window.Width = 480
$window.Height = 290
$window.WindowStyle = 'None'
$window.AllowsTransparency = $true
$window.Background = [System.Windows.Media.Brushes]::Transparent
$window.Topmost = $true
$window.ShowInTaskbar = $false
$window.ResizeMode = 'NoResize'
$window.WindowStartupLocation = 'Manual'
$window.Title = 'Muse 灵动岛'

function Move-ToTopCenter {
    $sw = [System.Windows.SystemParameters]::PrimaryScreenWidth
    $window.Left = ($sw - $window.Width) / 2
    $window.Top = 0
}
Move-ToTopCenter

$island = New-Object System.Windows.Controls.Border
$island.Width = 220
$island.Height = 44
$island.CornerRadius = New-Object System.Windows.CornerRadius(24)
$island.Background = Brush '#F2000000'
$island.BorderBrush = Brush '#33FFFFFF'
$island.BorderThickness = New-Object System.Windows.Thickness(1)
$island.HorizontalAlignment = 'Center'
$island.VerticalAlignment = 'Top'
$island.Margin = New-Object System.Windows.Thickness(0, 8, 0, 0)
$island.Cursor = [System.Windows.Input.Cursors]::Hand
$shadow = New-Object System.Windows.Media.Effects.DropShadowEffect
$shadow.BlurRadius = 24
$shadow.ShadowDepth = 4
$shadow.Opacity = 0.45
$island.Effect = $shadow

$root = New-Object System.Windows.Controls.Grid
$root.Children.Add($island) | Out-Null
$window.Content = $root

$inner = New-Object System.Windows.Controls.Grid
$island.Child = $inner

# 平时状态：绿点 + Muse + 未读数 + 时间
$idle = New-Object System.Windows.Controls.StackPanel
$idle.Orientation = 'Horizontal'
$idle.HorizontalAlignment = 'Center'
$idle.VerticalAlignment = 'Center'
$dot = New-Object System.Windows.Shapes.Ellipse
$dot.Width = 8; $dot.Height = 8
$dot.Fill = Brush '#4ade80'
$dot.Margin = New-Object System.Windows.Thickness(0, 0, 8, 0)
$dot.VerticalAlignment = 'Center'
if ($script:LogoSource) {
    $idleLogo = New-Object System.Windows.Controls.Image
    $idleLogo.Source = $script:LogoSource
    $idleLogo.Width = 25
    $idleLogo.Height = 18
    $idleLogo.Stretch = 'Uniform'
    $idleLogo.Margin = New-Object System.Windows.Thickness(0, 0, 7, 0)
    $idleLogo.VerticalAlignment = 'Center'
    $idle.Children.Add($idleLogo) | Out-Null
} else {
    $idle.Children.Add($dot) | Out-Null
}
$name = New-Object System.Windows.Controls.TextBlock
$name.Text = 'Muse'
$name.Foreground = Brush '#FFFFFF'
$name.FontSize = 13
$name.FontWeight = 'SemiBold'
$name.FontFamily = New-Object System.Windows.Media.FontFamily('Microsoft YaHei UI')
$name.VerticalAlignment = 'Center'
$idle.Children.Add($name) | Out-Null
$badge = New-Object System.Windows.Controls.Border
$badge.Background = Brush '#ff453a'
$badge.CornerRadius = New-Object System.Windows.CornerRadius(9)
$badge.Margin = New-Object System.Windows.Thickness(8, 0, 0, 0)
$badge.Padding = New-Object System.Windows.Thickness(6, 0, 6, 1)
$badge.VerticalAlignment = 'Center'
$badge.Visibility = 'Collapsed'
$badgeText = New-Object System.Windows.Controls.TextBlock
$badgeText.Text = '0'
$badgeText.Foreground = Brush '#FFFFFF'
$badgeText.FontSize = 11
$badgeText.FontWeight = 'Bold'
$badge.Child = $badgeText
$idle.Children.Add($badge) | Out-Null
$clock = New-Object System.Windows.Controls.TextBlock
$clock.Foreground = Brush '#a1a1aa'
$clock.FontSize = 12
$clock.Margin = New-Object System.Windows.Thickness(10, 0, 0, 0)
$clock.VerticalAlignment = 'Center'
$idle.Children.Add($clock) | Out-Null
$inner.Children.Add($idle) | Out-Null

# 消息状态：彩色圆图标 + 标题 + 正文 + 来源
$msgPanel = New-Object System.Windows.Controls.Grid
$msgPanel.Margin = New-Object System.Windows.Thickness(16, 10, 14, 10)
$msgPanel.Visibility = 'Collapsed'
$col1 = New-Object System.Windows.Controls.ColumnDefinition; $col1.Width = New-Object System.Windows.GridLength(44)
$col2 = New-Object System.Windows.Controls.ColumnDefinition; $col2.Width = New-Object System.Windows.GridLength(1, 'Star')
$col3 = New-Object System.Windows.Controls.ColumnDefinition; $col3.Width = New-Object System.Windows.GridLength(24)
$msgPanel.ColumnDefinitions.Add($col1); $msgPanel.ColumnDefinitions.Add($col2); $msgPanel.ColumnDefinitions.Add($col3)

$iconCircle = New-Object System.Windows.Controls.Border
$iconCircle.Width = 30; $iconCircle.Height = 30
$iconCircle.CornerRadius = New-Object System.Windows.CornerRadius(15)
$iconCircle.Background = Brush '#6366f1'
$iconCircle.VerticalAlignment = 'Top'
$iconText = New-Object System.Windows.Controls.TextBlock
$iconText.Text = 'M'
$iconText.Foreground = Brush '#FFFFFF'
$iconText.FontSize = 13
$iconText.FontWeight = 'Bold'
$iconText.HorizontalAlignment = 'Center'
$iconText.VerticalAlignment = 'Center'
$iconGrid = New-Object System.Windows.Controls.Grid
$iconGrid.Children.Add($iconText) | Out-Null
$iconImage = New-Object System.Windows.Controls.Image
if ($script:LogoSource) { $iconImage.Source = $script:LogoSource }
$iconImage.Width = 20
$iconImage.Height = 14
$iconImage.Stretch = 'Uniform'
$iconImage.HorizontalAlignment = 'Center'
$iconImage.VerticalAlignment = 'Center'
$iconImage.Visibility = 'Collapsed'
$iconGrid.Children.Add($iconImage) | Out-Null
$iconCircle.Child = $iconGrid
[System.Windows.Controls.Grid]::SetColumn($iconCircle, 0)
$msgPanel.Children.Add($iconCircle) | Out-Null

$textStack = New-Object System.Windows.Controls.StackPanel
$titleText = New-Object System.Windows.Controls.TextBlock
$titleText.Foreground = Brush '#FFFFFF'
$titleText.FontSize = 13
$titleText.FontWeight = 'SemiBold'
$titleText.FontFamily = New-Object System.Windows.Media.FontFamily('Microsoft YaHei UI')
$titleText.TextTrimming = 'CharacterEllipsis'
$textStack.Children.Add($titleText) | Out-Null
$bodyText = New-Object System.Windows.Controls.TextBlock
$bodyText.Foreground = Brush '#c7c7cc'
$bodyText.FontSize = 12
$bodyText.FontFamily = New-Object System.Windows.Media.FontFamily('Microsoft YaHei UI')
$bodyText.TextWrapping = 'Wrap'
$bodyText.MaxHeight = 36
$bodyText.Margin = New-Object System.Windows.Thickness(0, 3, 0, 0)
$textStack.Children.Add($bodyText) | Out-Null
$srcText = New-Object System.Windows.Controls.TextBlock
$srcText.Foreground = Brush '#8e8e93'
$srcText.FontSize = 10.5
$srcText.Margin = New-Object System.Windows.Thickness(0, 5, 0, 0)
$textStack.Children.Add($srcText) | Out-Null
[System.Windows.Controls.Grid]::SetColumn($textStack, 1)
$msgPanel.Children.Add($textStack) | Out-Null

$closeBtn = New-Object System.Windows.Controls.Button
$closeBtn.Content = [char]0x2715
$closeBtn.Width = 22; $closeBtn.Height = 22
$closeBtn.FontSize = 10
$closeBtn.Foreground = Brush '#d1d1d6'
$closeBtn.Background = Brush '#2c2c2e'
$closeBtn.BorderThickness = New-Object System.Windows.Thickness(0)
$closeBtn.VerticalAlignment = 'Top'
$closeBtn.Cursor = [System.Windows.Input.Cursors]::Hand
$btnStack = New-Object System.Windows.Controls.StackPanel
$btnStack.Children.Add($closeBtn) | Out-Null
$openBtn = New-Object System.Windows.Controls.Button
$openBtn.Content = [char]0x2197
$openBtn.Width = 22; $openBtn.Height = 22
$openBtn.FontSize = 11
$openBtn.Foreground = Brush '#FFFFFF'
$openBtn.Background = Brush '#3a3a3c'
$openBtn.BorderThickness = New-Object System.Windows.Thickness(0)
$openBtn.Margin = New-Object System.Windows.Thickness(0, 6, 0, 0)
$openBtn.Cursor = [System.Windows.Input.Cursors]::Hand
$openBtn.Visibility = 'Collapsed'
$openBtn.ToolTip = '打开链接'
$btnStack.Children.Add($openBtn) | Out-Null
[System.Windows.Controls.Grid]::SetColumn($btnStack, 2)
$msgPanel.Children.Add($btnStack) | Out-Null
$inner.Children.Add($msgPanel) | Out-Null

# 倒计时进度条（展开时底部一条，随停留时间缩短）
$progress = New-Object System.Windows.Controls.Border
$progress.Height = 3
$progress.Width = 0
$progress.CornerRadius = New-Object System.Windows.CornerRadius(2)
$progress.Background = Brush '#6366f1'
$progress.HorizontalAlignment = 'Left'
$progress.VerticalAlignment = 'Bottom'
$progress.Margin = New-Object System.Windows.Thickness(20, 0, 0, 5)
$progress.Visibility = 'Collapsed'
$inner.Children.Add($progress) | Out-Null

# 最近消息面板（右键菜单打开）
$historyPanel = New-Object System.Windows.Controls.StackPanel
$historyPanel.Margin = New-Object System.Windows.Thickness(18, 14, 18, 12)
$historyPanel.Visibility = 'Collapsed'
$inner.Children.Add($historyPanel) | Out-Null

# ---------- 状态与动画 ----------
$script:Showing = $false
$script:Paused = $false
$script:Unread = 0
$script:LastMessage = $null
$script:CurrentUrl = ''
$script:History = New-Object System.Collections.ArrayList
$script:LastShownKey = ''
$script:LastShownAt = [DateTime]::MinValue
$script:CollapseSecs = $CollapseSeconds

function Update-Badge {
    $n = $script:Unread + $script:Inbox.Count
    $badgeText.Text = [string]$n
    if ($n -gt 0) { $badge.Visibility = 'Visible' } else { $badge.Visibility = 'Collapsed' }
}

function Animate-Island([double]$w, [double]$h) {
    $ease = New-Object System.Windows.Media.Animation.BackEase
    $ease.Amplitude = 0.35
    $ease.EasingMode = 'EaseOut'
    $dur = New-Object System.Windows.Duration([TimeSpan]::FromMilliseconds(550))
    $aw = New-Object System.Windows.Media.Animation.DoubleAnimation
    $aw.From = $island.Width; $aw.To = $w; $aw.Duration = $dur; $aw.EasingFunction = $ease
    $ah = New-Object System.Windows.Media.Animation.DoubleAnimation
    $ah.From = $island.Height; $ah.To = $h; $ah.Duration = $dur; $ah.EasingFunction = $ease
    $island.BeginAnimation([System.Windows.Controls.Border]::WidthProperty, $aw)
    $island.BeginAnimation([System.Windows.Controls.Border]::HeightProperty, $ah)
    $island.Width = $w; $island.Height = $h
}

$collapseTimer = New-Object System.Windows.Threading.DispatcherTimer
$collapseTimer.Interval = [TimeSpan]::FromSeconds($CollapseSeconds)

$expandTimer = New-Object System.Windows.Threading.DispatcherTimer
$expandTimer.Interval = [TimeSpan]::FromMilliseconds(650)
$expandTimer.Add_Tick({
    $expandTimer.Stop()
    if ($script:Showing) { Animate-Island 400 124 }
})

function Collapse-Island([bool]$countUnread) {
    $collapseTimer.Stop()
    $expandTimer.Stop()
    if (-not $script:Showing) { return }
    $script:Showing = $false
    if ($countUnread) { $script:Unread++ }
    $progress.Visibility = 'Collapsed'
    $island.BorderBrush = Brush '#33FFFFFF'
    Animate-Island 220 44
    $swap = New-Object System.Windows.Threading.DispatcherTimer
    $swap.Interval = [TimeSpan]::FromMilliseconds(280)
    $swap.Add_Tick({
        $swap.Stop()
        $msgPanel.Visibility = 'Collapsed'
        $historyPanel.Visibility = 'Collapsed'
        $idle.Visibility = 'Visible'
        Update-Badge
    }.GetNewClosure())
    $swap.Start()
    Update-Badge
}
$collapseTimer.Add_Tick({ Collapse-Island $true })

function Show-Message($m) {
    $script:LastMessage = $m
    $script:Showing = $true
    # 来源预设兜底（中继消息也适用）
    $color = [string]$m.color; $icon = [string]$m.icon
    $srcKey = ([string]$m.source).ToLower()
    if (-not $color -and $srcKey -like '*grok*') { $color = '#111827'; if (-not $icon) { $icon = 'G' } }
    if (-not $color -and $srcKey -like '*alma*') { $color = '#8b5cf6'; if (-not $icon) { $icon = 'A' } }
    if (-not $color -and $srcKey -like '*orca*') { $color = '#0ea5e9'; if (-not $icon) { $icon = 'O' } }
    $isMuse = ($srcKey -like '*muse*') -or (-not $srcKey)
    if ($isMuse -and -not $color) { $color = '#0a6cff' }
    if (-not $color) { $color = '#6366f1' }
    try { $progress.Background = Brush $color } catch {}
    if ($isMuse -and $script:LogoSource) {
        # Muse 的消息：白底圆 + 官方蓝色 m logo，一眼认出是 Muse
        $iconCircle.Background = Brush '#FFFFFF'
        $iconText.Visibility = 'Collapsed'
        $iconImage.Visibility = 'Visible'
    } else {
        try { $iconCircle.Background = Brush $color } catch {}
        $iconImage.Visibility = 'Collapsed'
        $iconText.Visibility = 'Visible'
        if ($icon) { $iconText.Text = $icon.Substring(0, 1) } else { $iconText.Text = 'M' }
    }
    $titleText.Text = $m.title
    $bodyText.Text = $m.body
    $srcLabel = $m.source
    if (-not $srcLabel) { $srcLabel = 'Muse' }
    if ($script:Inbox.Count -gt 0) { $srcLabel = "$srcLabel · 还有 $($script:Inbox.Count) 条排队" }
    $srcText.Text = $srcLabel
    $script:CurrentUrl = [string]$m.url
    if ($script:CurrentUrl) { $openBtn.Visibility = 'Visible' } else { $openBtn.Visibility = 'Collapsed' }
    [void]$script:History.Insert(0, @{ time = (Get-Date).ToString('HH:mm'); title = [string]$m.title; source = [string]$m.source })
    while ($script:History.Count -gt 20) { $script:History.RemoveAt($script:History.Count - 1) }
    $idle.Visibility = 'Collapsed'
    $historyPanel.Visibility = 'Collapsed'
    $msgPanel.Visibility = 'Visible'
    # 优先级：urgent 停留翻倍 + 红边，low 只探头不展开
    $secs = $script:CollapseSecs
    $prio = ([string]$m.priority).ToLower()
    if ($prio -eq 'urgent' -or $prio -eq 'high') {
        $secs = $script:CollapseSecs * 2
        $island.BorderBrush = Brush '#ff453a'
    } else {
        $island.BorderBrush = Brush '#33FFFFFF'
    }
    if ($prio -eq 'low') {
        $secs = 3
        Animate-Island 360 64
    } else {
        Animate-Island 360 64
        $expandTimer.Stop(); $expandTimer.Start()
    }
    # 倒计时进度条
    $progress.Visibility = 'Visible'
    $pa = New-Object System.Windows.Media.Animation.DoubleAnimation
    $pa.From = 360; $pa.To = 0
    $pa.Duration = New-Object System.Windows.Duration([TimeSpan]::FromSeconds($secs))
    $progress.BeginAnimation([System.Windows.Controls.Border]::WidthProperty, $pa)
    if ($script:PlaySound) { [System.Media.SystemSounds]::Asterisk.Play() }
    $collapseTimer.Stop()
    $collapseTimer.Interval = [TimeSpan]::FromSeconds($secs)
    $collapseTimer.Start()
}

function Show-History {
    $script:Showing = $true
    $script:Unread = 0
    $historyPanel.Children.Clear()
    $head = New-Object System.Windows.Controls.TextBlock
    $head.Text = '最近消息'
    $head.Foreground = Brush '#FFFFFF'
    $head.FontSize = 14
    $head.FontWeight = 'SemiBold'
    $head.FontFamily = New-Object System.Windows.Media.FontFamily('Microsoft YaHei UI')
    $head.Margin = New-Object System.Windows.Thickness(0, 0, 0, 8)
    $historyPanel.Children.Add($head) | Out-Null
    if ($script:History.Count -eq 0) {
        $empty = New-Object System.Windows.Controls.TextBlock
        $empty.Text = '还没有消息'
        $empty.Foreground = Brush '#8e8e93'
        $empty.FontSize = 12.5
        $historyPanel.Children.Add($empty) | Out-Null
    } else {
        $shown = 0
        foreach ($h in $script:History) {
            if ($shown -ge 6) { break }
            $row = New-Object System.Windows.Controls.TextBlock
            $row.Text = "$($h.time)  $($h.title)"
            $row.Foreground = Brush '#e5e5ea'
            $row.FontSize = 12.5
            $row.FontFamily = New-Object System.Windows.Media.FontFamily('Microsoft YaHei UI')
            $row.TextTrimming = 'CharacterEllipsis'
            $row.Margin = New-Object System.Windows.Thickness(0, 0, 0, 6)
            $historyPanel.Children.Add($row) | Out-Null
            $shown++
        }
    }
    $idle.Visibility = 'Collapsed'
    $msgPanel.Visibility = 'Collapsed'
    $progress.Visibility = 'Collapsed'
    $historyPanel.Visibility = 'Visible'
    Animate-Island 400 220
    $collapseTimer.Stop()
    $collapseTimer.Interval = [TimeSpan]::FromSeconds(10)
    $collapseTimer.Start()
}

# ---------- 免下载更新：文件被 Muse 直推覆盖后，岛自动重启加载新版 ----------
$script:WatchedFiles = @('MuseIsland.ps1', 'muse-logo.png', 'config.json')
$script:FileStamps = @{}
foreach ($f in $script:WatchedFiles) {
    $fp = Join-Path $ScriptDir $f
    if (Test-Path $fp) { $script:FileStamps[$f] = (Get-Item $fp).LastWriteTimeUtc }
}
$script:Restarting = $false
$watchTimer = New-Object System.Windows.Threading.DispatcherTimer
$watchTimer.Interval = [TimeSpan]::FromSeconds(2)
$watchTimer.Add_Tick({
    if ($script:Restarting) { return }
    foreach ($f in $script:WatchedFiles) {
        $fp = Join-Path $ScriptDir $f
        if (-not (Test-Path $fp)) { continue }
        $stamp = (Get-Item $fp).LastWriteTimeUtc
        if ($script:FileStamps.ContainsKey($f) -and $stamp -gt $script:FileStamps[$f].AddSeconds(1)) {
            $script:Restarting = $true
            Show-Message @{ title = '检测到更新'; body = '新文件已就位，灵动岛正在自动重启加载新版……'; source = 'Muse'; color = ''; icon = ''; url = ''; priority = 'low' }
            $restartTimer = New-Object System.Windows.Threading.DispatcherTimer
            $restartTimer.Interval = [TimeSpan]::FromMilliseconds(5000)
            $restartTimer.Add_Tick({
                $restartTimer.Stop()
                $scriptPath = Join-Path $ScriptDir 'MuseIsland.ps1'
                try { $script:Mutex.ReleaseMutex() } catch {}
                try { $script:Mutex.Dispose() } catch {}
                Start-Process powershell.exe -WindowStyle Hidden -ArgumentList "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$scriptPath`""
                $window.Close()
            }.GetNewClosure())
            $restartTimer.Start()
            return
        }
        $script:FileStamps[$f] = $stamp
    }
})
$watchTimer.Start()

# 轮询本地队列
$pollTimer = New-Object System.Windows.Threading.DispatcherTimer
$pollTimer.Interval = [TimeSpan]::FromMilliseconds(400)
$pollTimer.Add_Tick({
    if (-not $script:Paused -and -not $script:Showing -and $script:Inbox.Count -gt 0) {
        $m = $script:Inbox[0]
        $script:Inbox.RemoveAt(0)
        $key = "$($m.title)|$($m.body)"
        $isDup = ($key -eq $script:LastShownKey) -and (((Get-Date) - $script:LastShownAt).TotalSeconds -lt 10)
        if (-not $isDup) {
            $script:LastShownKey = $key
            $script:LastShownAt = Get-Date
            Show-Message $m
        }
    }
    Update-Badge
})
$pollTimer.Start()

# 时钟
function Update-Clock { $clock.Text = (Get-Date).ToString('HH:mm') }
Update-Clock
$clockTimer = New-Object System.Windows.Threading.DispatcherTimer
$clockTimer.Interval = [TimeSpan]::FromSeconds(10)
$clockTimer.Add_Tick({ Update-Clock })
$clockTimer.Start()

# ---------- 交互 ----------
$closeBtn.Add_Click({ Collapse-Island $false })
$openBtn.Add_Click({
    if ($script:CurrentUrl) { Start-Process $script:CurrentUrl }
})
$island.Add_MouseLeftButtonUp({
    if ($script:Showing) {
        Collapse-Island $true
    } elseif ($script:LastMessage) {
        $script:Unread = 0
        Show-Message $script:LastMessage
    }
})
$island.Add_MouseEnter({ if ($script:Showing) { $collapseTimer.Stop() } })
$island.Add_MouseLeave({
    if ($script:Showing) {
        $collapseTimer.Interval = [TimeSpan]::FromSeconds(3)
        $collapseTimer.Start()
    }
})

$demoWeibo   = @{ title = '邓育平 发了新帖'; body = '盘中更新：权重护盘，中小盘继续承压，午后看量能能不能跟上……'; source = '微博关注推送 · 刚刚'; color = '#f59e0b'; icon = '微' }
$demoFutures = @{ title = '期指提醒 · IF 主力'; body = 'IF 贴水快速收窄，增仓明显，留意方向选择。数据仅供复盘参考。'; source = '投研专家 · 刚刚'; color = '#ef4444'; icon = '指' }
$demoMuse    = @{ title = 'Muse 有新消息'; body = '自我进化调查跑完了，新建 1 张候选卡，等你决定采用还是放弃。'; source = 'Muse · 刚刚'; color = ''; icon = 'M' }
$demoGrok    = @{ title = 'Grokbot 任务完成'; body = '例行巡检跑完了，没有异常，详细结果在 bot 对话里。'; source = 'Grokbot · 刚刚'; color = ''; icon = '' }
$demoAlma    = @{ title = 'Alma 有 agent 等你确认'; body = 'Codex 会话请求批准一条命令，点开 Alma 处理。'; source = 'Alma · 刚刚'; color = ''; icon = '' }
$demoOrca    = @{ title = 'Orca bot 已提交 PR'; body = '修复任务完成，测试通过，PR 已创建等你 review。'; source = 'Orca · 刚刚'; color = ''; icon = '' }

$menu = New-Object System.Windows.Controls.ContextMenu
function Add-MenuItem([string]$text, $action) {
    $item = New-Object System.Windows.Controls.MenuItem
    $item.Header = $text
    $item.Add_Click($action)
    $menu.Items.Add($item) | Out-Null
    return $item
}
Add-MenuItem '演示：微博新帖' { [void]$script:Inbox.Add($demoWeibo) } | Out-Null
Add-MenuItem '演示：期指提醒' { [void]$script:Inbox.Add($demoFutures) } | Out-Null
Add-MenuItem '演示：Muse 消息' { [void]$script:Inbox.Add($demoMuse) } | Out-Null
Add-MenuItem '演示：Grokbot' { [void]$script:Inbox.Add($demoGrok) } | Out-Null
Add-MenuItem '演示：Alma' { [void]$script:Inbox.Add($demoAlma) } | Out-Null
Add-MenuItem '演示：Orca' { [void]$script:Inbox.Add($demoOrca) } | Out-Null
$menu.Items.Add((New-Object System.Windows.Controls.Separator)) | Out-Null
Add-MenuItem '最近消息' { Show-History } | Out-Null
$pauseItem = Add-MenuItem '暂停弹出' {
    $script:Paused = -not $script:Paused
    if ($script:Paused) { $pauseItem.Header = '恢复弹出' } else { $pauseItem.Header = '暂停弹出' }
}
$soundItem = Add-MenuItem '提示音：关' {
    $script:PlaySound = -not $script:PlaySound
    if ($script:PlaySound) { $soundItem.Header = '提示音：开' } else { $soundItem.Header = '提示音：关' }
}
if ($script:PlaySound) { $soundItem.Header = '提示音：开' }
$startupLnk = Join-Path ([Environment]::GetFolderPath('Startup')) 'MuseIsland.lnk'
$autoItem = Add-MenuItem '开机自启：关' {
    if (Test-Path $startupLnk) {
        Remove-Item $startupLnk -Force
        $autoItem.Header = '开机自启：关'
    } else {
        $shell = New-Object -ComObject WScript.Shell
        $lnk = $shell.CreateShortcut($startupLnk)
        $lnk.TargetPath = 'powershell.exe'
        $lnk.Arguments = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$ScriptDir\MuseIsland.ps1`""
        $lnk.WorkingDirectory = $ScriptDir
        $lnk.Save()
        $autoItem.Header = '开机自启：开'
    }
}
if (Test-Path $startupLnk) { $autoItem.Header = '开机自启：开' }
$durItem = New-Object System.Windows.Controls.MenuItem
$durItem.Header = '停留时长'
foreach ($s in 4, 6, 10) {
    $sub = New-Object System.Windows.Controls.MenuItem
    $sub.Header = "$s 秒"
    $sub.Tag = $s
    $sub.Add_Click({ param($sender, $e) $script:CollapseSecs = [int]$sender.Tag })
    $durItem.Items.Add($sub) | Out-Null
}
$menu.Items.Add($durItem) | Out-Null
Add-MenuItem '回到顶部居中' { Move-ToTopCenter } | Out-Null
$verItem = New-Object System.Windows.Controls.MenuItem
$verItem.Header = "版本 v$Version（支持免下载更新）"
$verItem.IsEnabled = $false
$menu.Items.Add($verItem) | Out-Null
Add-MenuItem '退出灵动岛' { $window.Close() } | Out-Null
$island.ContextMenu = $menu

# 启动欢迎消息，确认岛活着
$welcome = New-Object System.Windows.Threading.DispatcherTimer
$welcome.Interval = [TimeSpan]::FromMilliseconds(800)
$welcome.Add_Tick({
    $welcome.Stop()
    Show-Message @{ title = "灵动岛 v$Version 已启动"; body = '右键岛身可演示 Grokbot / Alma / Orca 消息，还有最近消息、开机自启等选项。'; source = "Muse · v$Version"; color = ''; icon = 'M' }
})
$welcome.Start()

$window.ShowDialog() | Out-Null
