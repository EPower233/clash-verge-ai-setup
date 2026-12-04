<#
  Setup-ClashAI.ps1 —— 按《Clash Verge 分流方案复现指南》一键配置：安全连接 AI、合理分流、安全连接代理。

  前提：已安装 Clash Verge Rev，并在「订阅」页导入了至少一个订阅。
  用法（在脚本所在文件夹打开管理员 PowerShell）：
    powershell -ExecutionPolicy Bypass -File .\Setup-ClashAI.ps1              交互式配置：启动时逐项选择
    powershell -ExecutionPolicy Bypass -File .\Setup-ClashAI.ps1 -UpdateNodes Clash Verge 更新订阅后，原地刷新「组合配置」里的内联节点（不需要管理员）
    powershell -ExecutionPolicy Bypass -File .\Setup-ClashAI.ps1 -DryRun      只生成并检查配置、预览各层节点，不改任何东西（不需要管理员）
    powershell -ExecutionPolicy Bypass -File .\Setup-ClashAI.ps1 -Verify      配好之后跑一遍验证清单（不需要管理员）
  本文件必须保存为带 BOM 的 UTF-8，否则 Windows PowerShell 5.1 会把中文读乱。
  每个选项也可以用参数直接给出，给了就不再问，例如：
    -Subscriptions 'all' -AiKeywords ';GPT' -TimeZone 'Singapore Standard Time' -AdBlock off -DualExit no -RestartClash -Yes

  其他参数：
    -RestartClash  由脚本退出 Clash Verge，改完再自动重新打开（不加就要你自己从托盘图标退出）
    -SkipSystem    只改 Clash，不动时区、对时和网卡
    -ClashDir      Clash Verge 配置目录不在默认位置时（例如便携版）用它指定

  双出口（-DualExit）：all = 开 TUN 时一切经 Clash 从「Clash 出口」出去，关 TUN 时一切走「默认出口」；
  split = 直连流量走「默认出口」，代理流量（所有节点）走「Clash 出口」。两个出口各是哪块网卡由你选。

  会改什么：Clash Verge 的 config.yaml / verge.yaml / profiles.yaml / 全局扩展覆写配置，新增「组合配置」与「安全直连」，
  系统时区与自动对时，并关闭物理网卡的 IPv6（防 IPv6 流量绕过 Clash 导致卡顿和泄露）；选了双出口时再改两块网卡的跃点数。
  改之前全部备份到 Clash Verge 配置目录下的 setup-backup-时间 目录。
  不会做：禁用任何网卡、改订阅链接、替你选 AI 节点。
#>
[CmdletBinding()]
param(
    [switch]$Verify,
    [switch]$UpdateNodes,
    [switch]$DryRun,
    [string]$Subscriptions,
    [string]$AiKeywords,
    [string]$TimeZone,
    [ValidateSet('off', 'on')][string]$AdBlock,
    [ValidateSet('no', 'all', 'split', 'yes')][string]$DualExit,   # yes 是旧写法，等于 all
    [Alias('WiredAdapter')][string]$DefaultAdapter,              # 默认出口：关 TUN 时一切走它；split 时直连也走它
    [Alias('WifiAdapter')][string]$ClashAdapter,                 # Clash 出口：all 时开 TUN 一切走它；split 时只有节点连接走它
    [Alias('HotspotGateway')][string]$LanDns,                    # 双出口时，局域网域名用的 DNS
    [string]$ClashDir,       # Clash Verge 配置目录不在默认位置时（例如便携版）用它指定
    [switch]$RestartClash,   # 由脚本退出 Clash Verge，改完再自动打开
    [switch]$SkipSystem,     # 只改 Clash，不动时区、对时和网卡
    [switch]$Yes
)

$ErrorActionPreference = 'Stop'
$OldOutputEncoding = [Console]::OutputEncoding
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch {}
$Utf8 = New-Object System.Text.UTF8Encoding($false)
$VergeDir = if ($ClashDir) { $ClashDir } else { Join-Path $env:APPDATA 'io.github.clash-verge-rev.clash-verge-rev' }
$ProfileName = '组合配置'
$ProfileMarker = '# 组合配置'
$SafeDirectName = '安全直连'
$SafeDirectMarker = '# 安全直连'
$script:ReopenClash = $false
$script:ClashExe = $null

# 默认筛选规则（三端与文档里的模板一致）
$RegionAI   = '新加坡|狮城|台湾|日本|韩国|美国|加拿大|英国|德国|法国|荷兰|澳大利亚|Singapore|Taiwan|Japan|Korea|United States|USA|Canada|United Kingdom|Germany|France|Netherlands|Australia'
$BlockAI    = '香港|澳门|中国|俄罗斯|伊朗|朝鲜|Hong Kong|HongKong|Macau|China|Russia'
$InfoFilter = '剩余|到期|套餐|官网|客服|邮箱|重置|过期|支持AI|Traffic|Expire|Reset'

$TimeZones = @(
    @{ Label = '新加坡'; Id = 'Singapore Standard Time' },
    @{ Label = '台北'; Id = 'Taipei Standard Time' },
    @{ Label = '东京'; Id = 'Tokyo Standard Time' },
    @{ Label = '首尔'; Id = 'Korea Standard Time' },
    @{ Label = '美国西部'; Id = 'Pacific Standard Time' },
    @{ Label = '美国东部'; Id = 'Eastern Standard Time' },
    @{ Label = '伦敦'; Id = 'GMT Standard Time' },
    @{ Label = '不改时区'; Id = 'skip' }
)

function Say([string]$m, [string]$c = 'Gray') { Write-Host $m -ForegroundColor $c }
function Ask([string]$prompt, [string]$default) {
    $a = Read-Host $(if ($default) { "$prompt [$default]" } else { $prompt })
    if ([string]::IsNullOrWhiteSpace($a)) { return $default }
    return $a.Trim()
}
# 问到输入合法为止：几个选项之一（y / n 当作 yes / no）
function Ask-Choice([string]$prompt, [string[]]$choices, [string]$default) {
    while ($true) {
        $a = (Ask $prompt $default).ToLower()
        if ($a -eq 'y') { $a = 'yes' } elseif ($a -eq 'n') { $a = 'no' }
        if ($choices -contains $a) { return $a }
        Say ("  请输入 {0}" -f ($choices -join ' / ')) 'Yellow'
    }
}
# 问到输入合法为止：1 到 count 的序号，返回下标
function Ask-Index([string]$prompt, [int]$count, [string]$default) {
    while ($true) {
        $n = 0
        if ([int]::TryParse((Ask $prompt $default), [ref]$n) -and $n -ge 1 -and $n -le $count) { return $n - 1 }
        Say "  请输入 1 到 $count 之间的序号" 'Yellow'
    }
}
function Test-Regex([string]$re) { try { [void][regex]::new($re); return $true } catch { return $false } }
function Pause-End { if (-not $Yes) { [void](Read-Host '按回车关闭') } }
function Test-Admin {
    $p = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
    return $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}
function YQ([string]$s) { return "'" + $s.Replace("'", "''") + "'" }
function EscRe([string]$s) { return [regex]::Replace($s, '([\\^$.|?*+()\[\]{}])', '\$1') }
function Read-Text([string]$p) { return [System.IO.File]::ReadAllText($p, [System.Text.Encoding]::UTF8) }
function Write-Text([string]$p, [string]$t) { [System.IO.File]::WriteAllText($p, $t.Replace("`r`n", "`n"), $Utf8) }

# ───────────── Clash Verge 进程与本地控制接口 ─────────────
function Find-ClashExe {
    $p = Get-Process -Name 'clash-verge' -ErrorAction SilentlyContinue | Where-Object { $_.Path } | Select-Object -First 1
    if ($p) { return $p.Path }
    foreach ($cand in "$env:ProgramFiles\Clash Verge\clash-verge.exe", "$env:LOCALAPPDATA\Programs\Clash Verge\clash-verge.exe") {
        if (Test-Path -LiteralPath $cand) { return $cand }
    }
    return $null
}

function Stop-ClashVerge {
    $script:ClashExe = Find-ClashExe
    Stop-Process -Name 'clash-verge' -Force -ErrorAction SilentlyContinue
    for ($w = 0; $w -lt 20; $w++) {
        if (-not (Get-Process -Name 'clash-verge' -ErrorAction SilentlyContinue)) {
            if (-not (Get-Process -Name 'clash-verge-service' -ErrorAction SilentlyContinue)) {
                Stop-Process -Name 'verge-mihomo' -Force -ErrorAction SilentlyContinue
            }
            return $true
        }
        Start-Sleep -Milliseconds 500
    }
    return $false
}

function Invoke-ReopenClash {
    if (-not $script:ReopenClash) { return }
    $script:ReopenClash = $false
    $exe = if ($script:ClashExe) { $script:ClashExe } else { Find-ClashExe }
    if ($exe -and (Test-Path -LiteralPath $exe)) {
        try {
            Start-Process -FilePath $exe -WorkingDirectory (Split-Path -LiteralPath $exe -Parent) | Out-Null
            Say '已重新打开 Clash Verge。' 'Green'
            return
        } catch {}
    }
    Say '没能重新打开 Clash Verge，请手动打开它。' 'Yellow'
}

function Invoke-MihomoPipeGet([string]$pipeName, [string]$path, [string]$authHeader) {
    $client = New-Object System.IO.Pipes.NamedPipeClientStream('.', $pipeName, [System.IO.Pipes.PipeDirection]::InOut)
    try {
        $client.Connect(800)
        $req = [System.Text.Encoding]::ASCII.GetBytes("GET $path HTTP/1.0`r`nHost: localhost`r`n${authHeader}`r`n")
        $client.Write($req, 0, $req.Length)
        $client.Flush()
        $sr = New-Object System.IO.StreamReader($client, [System.Text.Encoding]::UTF8)
        $resp = $sr.ReadToEnd()
        if ($resp -match '^HTTP/1\.[01] 200\b') {
            $parts = $resp -split "`r`n`r`n", 2
            if ($parts.Count -eq 2) { return $parts[1] }
        }
    } catch {} finally {
        $client.Dispose()
    }
    return $null
}

function Get-MihomoGroupNow([string]$group) {
    $cfgFile = Join-Path $VergeDir 'config.yaml'
    if (-not (Test-Path -LiteralPath $cfgFile)) { return '' }
    $cfgText = Read-Text $cfgFile
    $secret = if ($cfgText -match '(?m)^secret:\s*(.*)$') { $Matches[1].Trim().Trim("'").Trim('"') } else { '' }
    $cfgPipe = if ($cfgText -match '(?m)^external-controller-pipe:\s*(.*)$') { $Matches[1].Trim().Trim("'").Trim('"') } else { '' }
    $tcpCtrl = if ($cfgText -match '(?m)^external-controller:\s*(.*)$') { $Matches[1].Trim().Trim("'").Trim('"') } else { '' }

    $allPipes = try { @([System.IO.Directory]::GetFiles('\\.\pipe\') | Where-Object { $_ -match '\\verge-mihomo' } | ForEach-Object { $_ -replace '^\\\\\.\\pipe\\', '' }) } catch { @() }
    $cands = New-Object System.Collections.Generic.List[string]
    if ($cfgPipe) {
        $rawPipe = $cfgPipe -replace '^\\\\\.\\pipe\\', ''
        if ($rawPipe -match '-(?<h>[0-9a-f]{16,})$') {
            $suffix = '-' + $Matches.h
            foreach ($p in $allPipes) { if ($p.EndsWith($suffix) -and -not $cands.Contains($p)) { $cands.Add($p) } }
        }
        if ($allPipes -contains $rawPipe -and -not $cands.Contains($rawPipe)) { $cands.Add($rawPipe) }
    }
    if (-not $ClashDir) {
        foreach ($p in $allPipes) { if (-not $cands.Contains($p)) { $cands.Add($p) } }
    }

    $encPath = '/proxies/' + [uri]::EscapeDataString($group)
    $body = $null
    foreach ($pn in $cands) {
        if ($secret) { $body = Invoke-MihomoPipeGet $pn $encPath "Authorization: Bearer $secret`r`n" }
        if (-not $body) { $body = Invoke-MihomoPipeGet $pn $encPath '' }
        if ($body) { break }
    }
    if (-not $body -and $tcpCtrl -and -not $ClashDir) {
        $ca = @('-sf', '-m', '2')
        if ($secret) { $ca += @('-H', "Authorization: Bearer $secret") }
        $raw = (curl.exe @ca "http://$tcpCtrl$encPath" 2>$null) -join "`n"
        if ($raw) { $body = $raw }
    }
    if ($body) {
        try { return [string](($body | ConvertFrom-Json).now) } catch {}
    }
    return ''
}

# 订阅列表：Clash Verge 的 profiles.yaml 里 type: remote 的条目
function Get-Subscriptions {
    $items = @(); $cur = $null
    foreach ($l in [System.IO.File]::ReadAllLines((Join-Path $VergeDir 'profiles.yaml'), [System.Text.Encoding]::UTF8)) {
        if ($l -match '^- uid:\s*(\S+)') { if ($cur) { $items += [pscustomobject]$cur }; $cur = @{ Uid = $Matches[1]; Type = ''; Name = ''; File = '' } }
        elseif ($cur -and $l -match '^  (type|name|file):\s*(.*)$') { $cur[(Get-Culture).TextInfo.ToTitleCase($Matches[1])] = $Matches[2].Trim().Trim("'").Trim('"') }
    }
    if ($cur) { $items += [pscustomobject]$cur }
    return $items
}

# 订阅文件里的节点名（只用来预览；真正的筛选由内核做，所以这里同样区分大小写）
# 认得两种常见写法：- {name: …, …} 和 - name: …（列表项可以顶格，name 也可以不是第一个键）
function Get-NodeNames([string]$file) {
    $path = Join-Path $VergeDir "profiles\$file"; $names = @()
    if (-not $file -or -not (Test-Path -LiteralPath $path)) { return $names }
    $lines = [System.IO.File]::ReadAllLines($path, [System.Text.Encoding]::UTF8)
    $start = -1; for ($i = 0; $i -lt $lines.Count; $i++) { if ($lines[$i] -match '^proxies:\s*(#.*)?$') { $start = $i; break } }
    if ($start -lt 0) { return $names }
    $ind = -1
    for ($i = $start + 1; $i -lt $lines.Count -and $lines[$i] -notmatch '^[^\s#-]'; $i++) {
        $l = $lines[$i]
        if ($l -match '^(\s*)-\s*(.*)$') {
            if ($ind -lt 0) { $ind = $Matches[1].Length }
            if ($Matches[1].Length -ne $ind) { continue }
            $rest = $Matches[2]
            if ($rest -match '^\{\s*name:\s*("[^"]*"|''[^'']*''|[^,}]+)') { $names += $Matches[1].Trim().Trim("'").Trim('"') }
            elseif ($rest -match '^name:\s*(.+)$') { $names += $Matches[1].Trim().Trim("'").Trim('"') }
        } elseif ($ind -ge 0 -and $l -match ('^ {' + ($ind + 2) + '}name:\s*(.+)$')) { $names += $Matches[1].Trim().Trim("'").Trim('"') }
    }
    return $names | Where-Object { $_ -cnotmatch $InfoFilter }
}

# 提取订阅文件里 proxies: 下的原始节点块并缩进到 payload: 下（使用 type: inline 彻底绕开 CVR 2.5.10+ 服务沙盒 SAFE_PATHS 限制）
function Get-ProxiesPayload([string]$file) {
    $path = Join-Path $VergeDir "profiles\$file"
    if (-not $file -or -not (Test-Path -LiteralPath $path)) { return '' }
    $lines = [System.IO.File]::ReadAllLines($path, [System.Text.Encoding]::UTF8)
    $start = -1; for ($i = 0; $i -lt $lines.Count; $i++) { if ($lines[$i] -match '^proxies:\s*(#.*)?$') { $start = $i; break } }
    if ($start -lt 0) { return '' }
    $out = New-Object System.Collections.Generic.List[string]
    for ($i = $start + 1; $i -lt $lines.Count -and $lines[$i] -notmatch '^[^\s#-]'; $i++) {
        $l = $lines[$i]
        if ([string]::IsNullOrWhiteSpace($l) -or $l -match '^\s*#') { continue }
        $out.Add('      ' + $l)
    }
    return ($out -join "`n")
}

# 原地刷新已有「组合配置」中的内联订阅节点（不需要管理员，也不用重答问题）
function Invoke-UpdateNodes {
    $existing = Get-Subscriptions | Where-Object { $_.Type -eq 'local' -and $_.File -and (Test-Path "$VergeDir\profiles\$($_.File)") -and ((Read-Text "$VergeDir\profiles\$($_.File)").StartsWith($ProfileMarker)) } | Select-Object -First 1
    if (-not $existing) { throw '还没有生成过「组合配置」：请先完整运行一次脚本。' }
    $profPath = Join-Path $VergeDir "profiles\$($existing.File)"
    $outLines = New-Object System.Collections.Generic.List[string]
    $curSrc = ''
    $inPayload = $false
    $count = 0
    foreach ($raw in [System.IO.File]::ReadAllLines($profPath, [System.Text.Encoding]::UTF8)) {
        $l = $raw.TrimEnd("`r")
        if ($inPayload) {
            if ($l.StartsWith('      ')) { continue }
            $inPayload = $false
        }
        if ($l -match '^    # setup-clash-ai source-file:\s*(\S+)$') {
            $curSrc = $Matches[1]
            $outLines.Add($l)
        } elseif ($curSrc -and $l -eq '    payload:') {
            $pl = Get-ProxiesPayload $curSrc
            if (-not $pl) { throw "订阅文件 $curSrc 不存在或没有节点：请先在 Clash Verge 订阅页更新订阅；若已删除或重新导入过订阅（底层文件名已变），请不带 -UpdateNodes 重新运行一次脚本。" }
            $outLines.Add('    payload:')
            $outLines.Add($pl)
            $curSrc = ''
            $inPayload = $true
            $count++
        } else {
            if (-not $l.StartsWith('    ')) { $curSrc = '' }
            $outLines.Add($l)
        }
    }
    if ($count -eq 0) { throw '当前「组合配置」还是旧版 type: file 格式，请完整重新运行一次脚本升级到内联格式。' }
    $updated = ($outLines -join "`n") + "`n"
    $mihomo = @("$env:ProgramFiles\Clash Verge\verge-mihomo.exe", "$env:LOCALAPPDATA\Programs\Clash Verge\verge-mihomo.exe") | Where-Object { Test-Path $_ } | Select-Object -First 1
    $checkFile = Join-Path $env:TEMP 'Combined-Profile.update-check.yaml'
    Write-Text $checkFile $updated
    if ($mihomo) {
        $out = & $mihomo -t -d $VergeDir -f $checkFile 2>&1 | Out-String
        if ($out -notmatch 'test is successful') { Remove-Item $checkFile -ErrorAction SilentlyContinue; throw "刷新节点后内核检查未通过，未改动原文件：`n$out" }
    }
    Remove-Item $checkFile -ErrorAction SilentlyContinue
    Write-Text $profPath $updated
    Say "已从 $count 个订阅文件同步最新节点到「组合配置」（$($existing.File)）。在 Clash Verge「订阅」页点一下重新激活即可生效。" 'Green'
}

# 双出口的设置记在全局扩展覆写配置的一行注释里；旧版本只写了 interface-name，那就是 all
function Get-DualExitState {
    $merge = Join-Path $VergeDir 'profiles\Merge.yaml'
    if (-not (Test-Path $merge)) { return $null }
    $t = Read-Text $merge
    if ($t -match '(?m)^# setup-clash-ai dual-exit: mode=(all|split); clash=([^;\r\n]+); default=([^;\r\n]*)\r?$') {
        return [pscustomobject]@{ Mode = $Matches[1]; Clash = $Matches[2].Trim(); Default = $Matches[3].Trim() }
    }
    if ($t -match '(?m)^interface-name:\s*(.+?)\s*$') { return [pscustomobject]@{ Mode = 'all'; Clash = $Matches[1]; Default = '' } }
    return $null
}

# split 双出口：分别下载 1 MB，看是哪块网卡在收（会经 Clash 出口用掉约 1 MB 流量）
function Test-SplitExit([string]$clashIf, [string]$defaultIf) {
    $cases = @(
        @{ Kind = 'proxy'; What = "代理流量走 Clash 出口（$clashIf）"; Url = 'https://speed.cloudflare.com/__down?bytes=1048576'; Range = ''; Want = $clashIf; Other = $defaultIf },
        @{ Kind = 'direct'; What = "直连流量走默认出口（$defaultIf）"; Url = 'https://mirrors.aliyun.com/ubuntu/ls-lR.gz'; Range = '0-1048575'; Want = $defaultIf; Other = $clashIf }
    )
    foreach ($c in $cases) {
        $wantNic = Get-NetAdapter -Name $c.Want -ErrorAction SilentlyContinue
        $w0 = if ($wantNic) { (Get-NetAdapterStatistics -Name $c.Want).ReceivedBytes } else { 0 }
        $o0 = (Get-NetAdapterStatistics -Name $c.Other).ReceivedBytes
        $ca = @('-s', '-o', 'NUL', '-m', '30', '-w', '%{size_download}'); if ($c.Range) { $ca += @('-r', $c.Range) }
        [int64]$got = 0; [void][int64]::TryParse([string](curl.exe @ca $c.Url), [ref]$got)
        $w = if ($wantNic) { (Get-NetAdapterStatistics -Name $c.Want).ReceivedBytes - $w0 } else { 0 }
        $o = (Get-NetAdapterStatistics -Name $c.Other).ReceivedBytes - $o0
        $detail = "{0} 收到 {1:N0} KB，{2} 收到 {3:N0} KB" -f $c.Want, ($w / 1KB), $c.Other, ($o / 1KB)
        if ($got -lt 512KB) { Mark '跳过' $c.What ("下载没成功（只下到 {0:N0} KB）" -f ($got / 1KB)) }
        elseif ($w -ge $got * 0.9 -and $o -lt $got * 0.5) { Mark '通过' $c.What $detail }
        elseif ($c.Kind -eq 'direct' -and $o -ge $got * 0.9) {
            if (-not $wantNic -or $wantNic.Status -ne 'Up') {
                Mark '通过' "默认出口（$defaultIf）未连接已自动切备用" "$detail（已正常改走 $clashIf）"
            } else {
                $defIp = (Get-NetIPAddress -InterfaceAlias $defaultIf -AddressFamily IPv4 -ErrorAction SilentlyContinue | Select-Object -First 1).IPAddress
                $probe = if ($defIp) { curl.exe --interface $defIp -s -o NUL -m 4 -w '%{http_code}' 'https://223.5.5.5/resolve?name=qq.com&type=A' } else { '' }
                if ($probe -ne '200') { Mark '通过' "默认出口（$defaultIf）断外网已自动切备用" "$detail（当前不通外网，已正常改走 $clashIf）" }
                else { Mark '失败' $c.What $detail }
            }
        }
        else { Mark '失败' $c.What $detail }
    }
}

# ───────────── 验证模式 ─────────────
function Invoke-Verify {
    $script:ok = 0; $script:bad = 0
    function Mark([string]$state, [string]$what, [string]$detail) {
        $color = @{ '通过' = 'Green'; '失败' = 'Red'; '跳过' = 'Yellow'; '提醒' = 'Yellow'; '信息' = 'Cyan' }[$state]
        Write-Host ("[{0}] {1}  {2}" -f $state, $what, $detail) -ForegroundColor $color
        if ($state -eq '通过') { $script:ok++ } elseif ($state -eq '失败') { $script:bad++ }
    }
    function Check-ChromiumBrowser([string]$name, [string]$statePath, [string]$scheme) {
        if (-not (Test-Path -LiteralPath $statePath)) { return }
        try {
            $j = Get-Content -LiteralPath $statePath -Raw -Encoding UTF8 | ConvertFrom-Json
            $labs = if ($j.browser -and $j.browser.enabled_labs_experiments) { @($j.browser.enabled_labs_experiments) } else { @() }
            if ($labs -contains 'enable-quic@2') { Mark '通过' "$name 已关 HTTP/3（QUIC）" 'enable-quic = Disabled' }
            else { Mark '提醒' "$name 还没关 HTTP/3（QUIC）" "TUN 会静默丢弃 UDP 443，不关会导致切任何节点都卡：打开 ${scheme}://flags/#enable-quic 设为 Disabled 并重启浏览器" }
            $doh = if ($j.dns_over_https -and $j.dns_over_https.mode) { [string]$j.dns_over_https.mode } else { 'automatic' }
            if ($doh -eq 'off') { Mark '通过' "$name 已关安全 DNS（DoH）" 'dns_over_https = off' }
            else { Mark '提醒' "$name 还没关安全 DNS（DoH）" "当前模式为 $doh，会绕过 Clash 的 Fake-IP：到浏览器设置关闭「使用安全 DNS」" }
        } catch {}
    }
    function Check-GeckoBrowser([string]$name, [string[]]$roots) {
        $prefsFile = @(foreach ($r in $roots) { if (Test-Path -LiteralPath $r) { Get-ChildItem -LiteralPath $r -Directory -ErrorAction SilentlyContinue | ForEach-Object { Join-Path $_.FullName 'prefs.js' } | Where-Object { Test-Path -LiteralPath $_ } | ForEach-Object { Get-Item -LiteralPath $_ } } }) | Sort-Object LastWriteTime -Descending | Select-Object -First 1
        if (-not $prefsFile) { return }
        $p = Read-Text $prefsFile.FullName
        $extPath = Join-Path $prefsFile.DirectoryName 'extension-settings.json'
        $ext = if (Test-Path -LiteralPath $extPath) { Read-Text $extPath } else { '' }
        if ($p -match '(?m)^user_pref\("network\.http\.http3\.enable",\s*false\);') { Mark '通过' "$name 已关 HTTP/3（QUIC）" 'network.http.http3.enable = false' }
        else { Mark '提醒' "$name 还没关 HTTP/3（QUIC）" 'TUN 会静默丢弃 UDP 443，不关会导致网页卡顿：about:config 把 network.http.http3.enable 设为 false' }
        if ($p -match '(?m)^user_pref\("network\.trr\.mode",\s*5\);') { Mark '通过' "$name 已关安全 DNS（DoH）" 'network.trr.mode = 5' }
        else { Mark '提醒' "$name 未显式关闭安全 DNS（DoH）" '建议到设置 → 隐私与安全 →「基于 HTTPS 的 DNS」选「关闭」（或 about:config 设 network.trr.mode = 5）' }
        $rtcOff = ($p -match '(?m)^user_pref\("media\.peerconnection\.enabled",\s*false\);') -or ($ext -match '"network\.peerConnectionEnabled"[\s\S]*?"value":\s*false')
        if ($ext -match 'jid0-oFxt2GoakYukFl7Yp42Kq@jetpack' -and -not $rtcOff) {
            Mark '提醒' "$name 装有 WebRTC Control（TUN 下会失效）" 'TUN 无系统代理下它会回退放行 UDP 暴露国内 STUN 真实 IP：请卸载它，改设 media.peerconnection.enabled = false 或装 Disable WebRTC'
        } elseif ($rtcOff) {
            Mark '通过' "$name 已关闭 WebRTC" 'media.peerconnection.enabled = false'
        } elseif ($p -match '(?m)^user_pref\("media\.peerconnection\.ice\.default_address_only",\s*true\);' -and $p -match '(?m)^user_pref\("media\.peerconnection\.ice\.no_host",\s*true\);') {
            Mark '通过' "$name 已限制 WebRTC 网卡暴露" 'default_address_only + no_host（注意国内 STUN 仍可能走直连，高风控场景建议关 media.peerconnection.enabled）'
        } else {
            Mark '提醒' "$name 未关闭 WebRTC" '分流模式下网页可借国内 STUN 直连套出真实公网 IP：建议 about:config 设 media.peerconnection.enabled = false 或装 Disable WebRTC'
        }
    }
    function Check-ClockSkew($traceObj) {
        [double]$cfTs = 0
        if ($traceObj -and $traceObj.ts -and [double]::TryParse($traceObj.ts, [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$cfTs)) {
            $skew = [Math]::Abs([DateTimeOffset]::UtcNow.ToUnixTimeSeconds() - [int64]$cfTs)
            if ($skew -gt 60) { Mark '失败' '系统时间准确' "本机与标准时间相差 $skew 秒，会导致加密 DNS（DoH）和代理节点握手失败，请检查系统自动对时" }
            else { Mark '通过' '系统时间准确' "误差 $skew 秒" }
        }
    }
    function Trace([string]$u) { $t = curl.exe -s -m 15 $u; if ($t) { $h = @{}; foreach ($l in ($t -split "`n")) { if ($l -match '^(ip|loc|ts)=(.*)$') { $h[$Matches[1]] = $Matches[2].Trim() } }; return $h }; return $null }
    $dev = Select-String -LiteralPath (Join-Path $VergeDir 'config.yaml') -Pattern '^  device:\s*(\S+)' | Select-Object -First 1
    $tunName = if ($dev) { $dev.Matches[0].Groups[1].Value } else { 'Mihomo' }
    $tun = Get-NetAdapter -Name $tunName -ErrorAction SilentlyContinue
    $tunOn = $tun -and $tun.Status -eq 'Up'
    $de = Get-DualExitState
    $defIf = $null
    if ($de) { $defIf = if ($de.Default) { $de.Default } else { (Get-NetAdapter -Physical -ErrorAction SilentlyContinue | Where-Object { $_.Status -eq 'Up' -and $_.Name -ne $de.Clash } | Select-Object -First 1).Name } }
    $dualText = if (-not $de) { '否' } elseif ($de.Mode -eq 'all') { "all（开 TUN 时一切走 $($de.Clash)，关 TUN 走 $defIf）" } else { "split（代理走 $($de.Clash)，直连走 $defIf）" }
    $curMatch = Select-String -LiteralPath (Join-Path $VergeDir 'profiles.yaml') -Pattern '^current:\s*(\S+)' | Select-Object -First 1
    $curUid = if ($curMatch) { $curMatch.Matches[0].Groups[1].Value } else { '' }
    $curSub = if ($curUid) { Get-Subscriptions | Where-Object { $_.Uid -eq $curUid } | Select-Object -First 1 } else { $null }
    $curText = if ($curSub -and $curSub.File -and (Test-Path "$VergeDir\profiles\$($curSub.File)")) { Read-Text "$VergeDir\profiles\$($curSub.File)" } else { '' }
    $isCombined = $curText.StartsWith($ProfileMarker)
    $isSafeDirect = $curText.StartsWith($SafeDirectMarker)
    Say ''
    Say ("TUN：{0}；当前配置：{1}；双出口：{2}" -f $(if ($tunOn) { '开' } else { '关' }), $(if ($curSub -and $curSub.Name) { $curSub.Name } elseif ($curUid) { $curUid } else { '未知' }), $dualText) 'Cyan'
    if (-not $isCombined -and -not $isSafeDirect) {
        Mark '失败' '当前启用的配置' ("当前是「{0}」，不是「组合配置」或「安全直连」，分流与防泄露规则未生效：请到订阅页启用「组合配置」" -f $(if ($curSub -and $curSub.Name) { $curSub.Name } else { $curUid }))
    }
    if (-not $isSafeDirect) {
        $aiNow = Get-MihomoGroupNow 'AI'
        if (-not $aiNow) { Mark '跳过' 'AI 组选的节点' '读不到：Clash 没在运行，或者当前配置不是「组合配置」' }
        elseif ($aiNow -eq 'REJECT') { Mark '失败' 'AI 组选的节点' 'AI 组还停在「拒绝」：到 Clash Verge 的代理页给 AI 组选一个节点' }
        else { Mark '信息' 'AI 组选的节点' $aiNow }
        $otherNow = Get-MihomoGroupNow '其他'
        if ($otherNow) { Mark '信息' '「其他」组选的节点' $otherNow }
    }
    if ($tunOn) {
        if ($isSafeDirect) {
            if (-not (Trace 'https://claude.ai/cdn-cgi/trace')) { Mark '通过' '安全直连已拦截 AI（claude.ai）' '连接已拒绝，未用真实 IP 发出' }
            else { Mark '失败' '安全直连未拦住 AI' '拿到响应：请确认首页处于「规则」模式，不要切到「直连」模式' }
            if (-not (curl.exe -sI -m 8 https://withpersona.com/)) { Mark '通过' '安全直连已拦截 KYC（withpersona.com）' '连接已拒绝，未用真实 IP 发出' }
            else { Mark '失败' '安全直连未拦住 KYC' '拿到响应：请确认首页处于「规则」模式，不要切到「直连」模式' }
            if (-not (curl.exe -sI -m 8 https://www.google.com/generate_204)) { Mark '通过' '安全直连已拦截 Google' '连接已拒绝，未用真实 IP 发出' }
            else { Mark '失败' '安全直连未拦住 Google' '拿到响应：请确认首页处于「规则」模式，不要切到「直连」模式' }
            $d = curl.exe -s -m 12 https://myip.ipip.net
            if ($d) { Mark '通过' '其余网站与国内必应正常直连' ($d.Trim()) } else { Mark '失败' '其余网站正常直连' '没有响应' }
        } else {
            $watchAll = $de -and $de.Mode -eq 'all' -and $defIf
            $before = if ($watchAll) { (Get-NetAdapterStatistics -Name $defIf).SentBytes } else { 0 }
            $c = Trace 'https://claude.ai/cdn-cgi/trace'
            if (-not $c) { Mark '失败' 'Claude 走 AI 节点' '没有响应：AI 组是不是还停在「拒绝」？' }
            elseif ($c.loc -in 'CN', 'HK', 'MO', 'RU', 'IR', 'KP') { Mark '失败' 'Claude 走 AI 节点' "出口 $($c.ip) 在 $($c.loc)，这个地区不支持 AI" }
            else { Mark '通过' 'Claude 走 AI 节点' "出口 $($c.ip)，地区 $($c.loc)" }
            $cfChal = Trace 'https://challenges.cloudflare.com/cdn-cgi/trace'
            if (-not $cfChal) { Mark '失败' 'Cloudflare 验证码走 AI 节点' '没有响应：AI 组是不是还停在「拒绝」？' }
            elseif ($cfChal.loc -in 'CN', 'HK', 'MO', 'RU', 'IR', 'KP') { Mark '失败' 'Cloudflare 验证码走 AI 节点' "出口 $($cfChal.ip) 在 $($cfChal.loc)，未走支持 AI 的节点" }
            else { Mark '通过' 'Cloudflare 验证码走 AI 节点' "出口 $($cfChal.ip)，地区 $($cfChal.loc)" }
            # Google 全系（包括 Gemini、AI Studio、YouTube、登录等）全部走 AI 层
            $yt = (curl.exe -s -m 15 -A 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) Chrome/130 Safari/537.36' -H 'Accept-Language: en-US' https://www.youtube.com/) -join ''
            $gl = [regex]::Match($yt, '"GL":"([A-Z]{2})"').Groups[1].Value
            if (-not $gl) { Mark '跳过' 'Google 认定的地区' '没取到（YouTube 没有响应）' }
            elseif ($gl -in 'CN', 'HK', 'MO') { Mark '失败' 'Google 认定的地区' "Google 认为你在 $gl，Gemini 等 Google AI 可能用不了：给 AI 组换一个未被 Google 送中的节点" }
            else { Mark '通过' 'Google 认定的地区' "$gl（Google 全系均走 AI 层）" }
            $o = Trace 'https://www.cloudflare.com/cdn-cgi/trace'
            if ($o) { Mark '信息' '其他网站的出口' "$($o.ip)，地区 $($o.loc)（应是「其他」层所选节点）"; Check-ClockSkew $o } else { Mark '失败' '其他网站的出口' '没有响应' }
            $d = curl.exe -s -m 12 https://myip.ipip.net
            if ($d) { Mark '信息' '国内网站直连' ($d.Trim()) } else { Mark '失败' '国内网站直连' '没有响应' }
            $a = Resolve-DnsName claude.ai -Type A -Server 223.5.5.5 -DnsOnly -QuickTimeout -ErrorAction SilentlyContinue | Where-Object Type -eq 'A' | Select-Object -First 1
            if ($a -and $a.IPAddress -like '198.18.*') { Mark '通过' 'DNS 被 Clash 接管' "外部 DNS 查询拿到假 IP $($a.IPAddress)" } else { Mark '失败' 'DNS 被 Clash 接管' "拿到的是 $($a.IPAddress)" }
            $w = Resolve-DnsName whoami.ds.akahelp.net -Type TXT -DnsOnly -ErrorAction SilentlyContinue | Where-Object Type -eq 'TXT' | ForEach-Object { $_.Strings -join ' ' }
            if ($w) { Mark '信息' 'Clash 自己的境外查询出口' (($w | Where-Object { $_ -match '^ecs' }) -join ' ') } else { Mark '跳过' 'Clash 自己的境外查询出口' '查询没有返回' }
            if ($watchAll) {
                $sent = (Get-NetAdapterStatistics -Name $defIf).SentBytes - $before
                if ($sent -lt 64KB) { Mark '通过' "默认出口（$defIf）基本不发数据" ("测试期间只发出 {0:N1} KB" -f ($sent / 1KB)) } else { Mark '失败' "默认出口（$defIf）基本不发数据" ("测试期间发出 {0:N1} KB" -f ($sent / 1KB)) }
            }
            if ($de -and $de.Mode -eq 'split' -and $defIf) { Test-SplitExit $de.Clash $defIf }
        }
    } else {
        Mark '跳过' 'Claude / DNS 相关检查' 'TUN 关着时这些请求会直连出去，所以不测；打开 TUN 后再运行一次 -Verify'
        $o = Trace 'https://www.cloudflare.com/cdn-cgi/trace'
        if ($o) { Mark '信息' 'TUN 关时的出口' "$($o.ip)，地区 $($o.loc)（应是本地网络）"; Check-ClockSkew $o }
        if ($de) {
            $r = Find-NetRoute -RemoteIPAddress 1.1.1.1 -ErrorAction SilentlyContinue | Where-Object DestinationPrefix | Select-Object -First 1
            $good = $r -and $(if ($defIf) { $r.InterfaceAlias -eq $defIf } else { $r.InterfaceAlias -ne $de.Clash })
            if ($good) { Mark '通过' "TUN 关时走默认出口（$defIf）" "系统选 $($r.InterfaceAlias)" } else { Mark '失败' "TUN 关时走默认出口（$defIf）" "系统选 $($r.InterfaceAlias)" }
        }
    }
    # 组合配置只走 IPv4：物理网卡上有公网 IPv6 时，IPv6 流量和网页的 WebRTC 可能绕过 Clash
    $phys = @(Get-NetAdapter -Physical -ErrorAction SilentlyContinue | ForEach-Object Name)
    $v6 = @(Get-NetIPAddress -AddressFamily IPv6 -ErrorAction SilentlyContinue | Where-Object { $_.IPAddress -match '^[23]' -and $phys -contains $_.InterfaceAlias })
    if ($v6.Count) { Mark '失败' '没有绕过 Clash 的 IPv6' ("{0} 有公网 IPv6，IPv6 流量可能绕过 Clash。关掉它：Disable-NetAdapterBinding -Name '{0}' -ComponentID ms_tcpip6" -f $v6[0].InterfaceAlias) }
    else { Mark '通过' '没有绕过 Clash 的 IPv6' '物理网卡上都没有公网 IPv6' }
    $u = @(Get-NetUDPEndpoint -LocalPort 1053 -ErrorAction SilentlyContinue)
    if ($u.Count -eq 0) { Mark '跳过' 'DNS 只监听本机' 'Clash 没在运行' }
    elseif (@($u | Where-Object { $_.LocalAddress -ne '127.0.0.1' }).Count -eq 0) { Mark '通过' 'DNS 只监听本机' '只有 127.0.0.1:1053' }
    else { Mark '失败' 'DNS 只监听本机' (($u | ForEach-Object LocalAddress) -join ', ') }
    if (Test-Path (Join-Path $VergeDir 'config.yaml')) {
        $cfgText = Read-Text (Join-Path $VergeDir 'config.yaml')
        if ($cfgText -match '(?m)^mode:\s*(\S+)') {
            $mVal = $Matches[1].Trim("'").Trim('"')
            if ($mVal -eq 'direct') { Mark '失败' 'Clash 运行模式' '当前处于「直连（direct）」模式，所有分流与防泄露规则均被跳过！请切回「规则（rule）」模式' }
            elseif ($mVal -eq 'global') { Mark '提醒' 'Clash 运行模式' '当前处于「全局（global）」模式，国内网站也会走代理；日常建议保持「规则（rule）」模式' }
            else { Mark '通过' 'Clash 运行模式' "$mVal（规则模式）" }
        }
        if ($cfgText -match '(?m)^  stack:\s*(\S+)' -and $Matches[1] -notin 'system', 'gvisor', 'mixed') {
            Mark '失败' 'TUN 协议栈合法' "当前是 $($Matches[1])（非法值，会导致 TUN 启动失败），请改为 mixed 或 gvisor"
        }
        if ($cfgText -match 'tcp://any:53') {
            Mark '通过' 'TUN DNS 劫持含 TCP 53' 'any:53 + tcp://any:53'
        } else {
            Mark '提醒' 'TUN DNS 劫持缺 TCP 53' 'config.yaml 缺少 tcp://any:53，重新运行脚本可补上'
        }
        if ($de -and $de.Mode -eq 'all') {
            if ($cfgText -match '(?m)^  auto-detect-interface:\s*false\b') {
                Mark '通过' '双出口 all 已关闭自动探测出口' 'auto-detect-interface = false'
            } else {
                Mark '失败' '双出口 all 已关闭自动探测出口' 'all 模式下 auto-detect-interface 需要为 false，请到 TUN 设置关闭「自动选择流量出口接口」'
            }
        }
    }
    if (Test-Path (Join-Path $VergeDir 'verge.yaml')) {
        $vText = Read-Text (Join-Path $VergeDir 'verge.yaml')
        if ($vText -match '(?m)^enable_dns_settings:\s*true\b') {
            Mark '失败' 'Clash Verge DNS 覆写已关闭' 'enable_dns_settings 为 true，会覆盖整套防泄露 DNS 分流！请关掉「DNS 覆写」或重新运行脚本'
        }
        if ($vText -match '(?m)^enable_system_proxy:\s*true\b') {
            Mark '提醒' 'Clash Verge 系统代理开关' '当前开着系统代理，纯 TUN 模式下建议关闭系统代理'
        }
    }
    if ($de -and $defIf) {
        $mDef = (Get-NetIPInterface -InterfaceAlias $defIf -AddressFamily IPv4 -ErrorAction SilentlyContinue).InterfaceMetric
        $mClash = (Get-NetIPInterface -InterfaceAlias $de.Clash -AddressFamily IPv4 -ErrorAction SilentlyContinue).InterfaceMetric
        if ($null -ne $mDef -and $null -ne $mClash -and $mDef -ge $mClash) {
            Mark '提醒' '双出口网卡跃点数顺序' "$defIf（$mDef）不小于 $($de.Clash)（$mClash），关 TUN 时可能走错出口，重新运行脚本可修复"
        }
    }
    $ieProxy = Get-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings' -ErrorAction SilentlyContinue
    if ($ieProxy -and $ieProxy.ProxyEnable -eq 1) {
        Mark '提醒' 'Windows 系统代理残留' "系统代理仍开着（$($ieProxy.ProxyServer)），纯 TUN 模式下建议到系统代理设置里关掉，防残留旧端口断网"
    }
    $envProxies = @(foreach ($ev in 'HTTP_PROXY', 'HTTPS_PROXY', 'ALL_PROXY') { $v = [Environment]::GetEnvironmentVariable($ev); if ($v) { "$ev=$v" } })
    if ($envProxies.Count) {
        Mark '提醒' '环境变量代理残留' ("检测到 {0}，纯 TUN 模式下可能导致命令行或客户端连不上旧端口" -f ($envProxies -join '；'))
    }
    Check-ChromiumBrowser 'Chrome' "$env:LOCALAPPDATA\Google\Chrome\User Data\Local State" 'chrome'
    Check-ChromiumBrowser 'Edge' "$env:LOCALAPPDATA\Microsoft\Edge\User Data\Local State" 'edge'
    Check-ChromiumBrowser 'Brave' "$env:LOCALAPPDATA\BraveSoftware\Brave-Browser\User Data\Local State" 'brave'
    Check-GeckoBrowser 'Firefox' @("$env:APPDATA\Mozilla\Firefox\Profiles")
    Check-GeckoBrowser 'Zen Browser' @("$env:APPDATA\zen\Profiles")
    Say ''
    Say "通过 $script:ok 项，失败 $script:bad 项。失效保护需要手动测：AI 组临时选「拒绝」，claude.ai 应该打不开。" $(if ($script:bad) { 'Red' } else { 'Green' })
    return ($script:bad -eq 0)
}

# ───────────── 共享配置片段与模板（由 build.sh 从 src/yaml/ 单一信源注入） ─────────────
$SharedRulesAndDns = @{
    AiCore = @'
  ai-core:
    type: inline
    behavior: classical
    payload:
      # Google 全系核心域名与 .google 专属顶级域（配合下方 GEOSITE / GEOIP 策略全量进 AI 组）
      - DOMAIN-SUFFIX,google
      - DOMAIN-SUFFIX,google.com
      - DOMAIN-SUFFIX,googleapis.com
      - DOMAIN-SUFFIX,googleusercontent.com
      - DOMAIN-SUFFIX,gstatic.com
      - DOMAIN-SUFFIX,youtube.com
      - DOMAIN-SUFFIX,youtu.be
      - DOMAIN-SUFFIX,ytimg.com
      - DOMAIN-SUFFIX,googlevideo.com
      - DOMAIN-SUFFIX,ggpht.com
      - DOMAIN-SUFFIX,gvt1.com
      - DOMAIN-SUFFIX,gvt2.com
      - DOMAIN-SUFFIX,1e100.net
      - DOMAIN-SUFFIX,recaptcha.net
      - DOMAIN-SUFFIX,gmail.com
      - DOMAIN-SUFFIX,g.co
      - DOMAIN-SUFFIX,goo.gl
      - DOMAIN-SUFFIX,deepmind.com
      # Claude / Anthropic
      - DOMAIN-SUFFIX,anthropic.com
      - DOMAIN-SUFFIX,anthropic.io
      - DOMAIN-SUFFIX,anthropic.team
      - DOMAIN-SUFFIX,claude.ai
      - DOMAIN-SUFFIX,claude.com
      - DOMAIN-SUFFIX,clau.de
      - DOMAIN-SUFFIX,claude.codes
      - DOMAIN-SUFFIX,claude.app
      - DOMAIN-SUFFIX,claude.dev
      - DOMAIN-SUFFIX,claude.new
      - DOMAIN-SUFFIX,claude.site
      - DOMAIN-SUFFIX,claudeacademy.com
      - DOMAIN-SUFFIX,chatbotclaude.com
      - DOMAIN-SUFFIX,claudepages.dev
      - DOMAIN-SUFFIX,claudestudio.com
      - DOMAIN-SUFFIX,claudemcpclient.com
      - DOMAIN-SUFFIX,claudemcpcontent.com
      - DOMAIN-SUFFIX,claudeusercontent.com
      - DOMAIN,servd-anthropic-website.b-cdn.net
      - DOMAIN,anthropic.com.cdn.cloudflare.net
      - DOMAIN,anthropic.auth0.com
      - DOMAIN,anthropic-com.ghost.io
      # AI 身份与资格核验（KYC：Claude / OpenAI 用的 Persona、Gemini 等用的 SheerID，以及常见海外证件核验）
      - DOMAIN-SUFFIX,withpersona.com
      - DOMAIN-SUFFIX,withpersona-cdn.com
      - DOMAIN-SUFFIX,persona.com
      - DOMAIN-SUFFIX,personacdn.com
      - DOMAIN-SUFFIX,persona-cdn.com
      - DOMAIN-SUFFIX,sheerid.com
      - DOMAIN-SUFFIX,onfido.com
      - DOMAIN-SUFFIX,veriff.com
      - DOMAIN-SUFFIX,veriff.me
      - DOMAIN-SUFFIX,jumio.com
      # 上游 AI 列表没收的 AI 服务与必应 Copilot 接口
      - DOMAIN-SUFFIX,character.ai
      - DOMAIN-SUFFIX,characterai.io
      - DOMAIN-SUFFIX,suno.com
      - DOMAIN-SUFFIX,suno.ai
      - DOMAIN,sydney.bing.com
      - DOMAIN,edgeservices.bing.com
      # 你自己要加进 AI 层的域名写在这里（DNS 也会自动跟着走 AI 层，切「安全直连」时也会自动封死）
'@
    AiExclude = @'
  ai-exclude:
    type: inline
    behavior: domain
    payload:
      # 上游 AI 列表里收得太宽的：LivePerson（很多网站的客服插件）、Envato（素材站全站）
      - '+.liveperson.net'
      - '+.lpsnmedia.net'
      - '+.envato.com'
      - '+.envato-static.com'
      - '+.envatousercontent.com'
      - '+.themeforest.net'
      # 模型权重与插件仓库（动辄数 GB 且不锁账号地区）：送去「其他」层免得烧掉高倍率 AI 节点流量，「安全直连」下也不封死
      - '+.huggingface.co'
      - '+.hf.co'
      - '+.hf.space'
      - '+.ollama.com'
      - '+.comfy.org'
      - '+.comfyci.org'
      - '+.comfyregistry.org'
'@
    FakeIpFilter = @'
  fake-ip-filter:
    # 只放必须拿到真实地址的域名；某个程序在 TUN 下出问题时，再把它的域名加到这里。
    # 局域网和保留域名：这些名字本来就不该出局域网
    - '*.lan'
    - '*.local'
    - '*.localdomain'
    - '*.home.arpa'
    - '*.localhost'
    - '*.test'
    - '*.example'
    - '*.invalid'
    # 对时：对时程序会缓存地址，拿到假 IP 容易对时失败
    - '+.pool.ntp.org'
    - 'time.*.com'
    - 'time.*.gov'
    - 'time.*.edu.cn'
    - 'time.apple.com'
    - 'time.*.apple.com'
    - 'time1.*.com'
    - 'time2.*.com'
    - 'time3.*.com'
    - 'time4.*.com'
    - 'time5.*.com'
    - 'time6.*.com'
    - 'time7.*.com'
    - 'ntp.*.com'
    - 'ntp1.*.com'
    - 'ntp2.*.com'
    - 'ntp3.*.com'
    - 'ntp4.*.com'
    - 'ntp5.*.com'
    - 'ntp6.*.com'
    - 'ntp7.*.com'
    - '*.time.edu.cn'
    - '*.ntp.org.cn'
    - 'time1.cloud.tencent.com'
    # Windows / macOS / Linux / Firefox 联网与认证门户检测：拿到假 IP 会让系统误判「无 Internet」（物理网卡绑定探测不通 198.18.x.x）或反复弹认证页
    - '*.msftconnecttest.com'
    - '*.msftncsi.com'
    - 'captive.apple.com'
    - 'nmcheck.gnome.org'
    - 'networkcheck.kde.org'
    - 'connectivity-check.ubuntu.com'
    - 'fedoraproject.org'
    - 'ping.archlinux.org'
    - 'conncheck.opensuse.org'
    - 'detectportal.firefox.com'
    # STUN：网页通话、P2P 穿透要用真实地址
    - 'stun.*.*'
    - 'stun.*.*.*'
    # QQ 快捷登录：必须解析到 127.0.0.1
    - 'localhost.ptlogin2.qq.com'
'@
    Sniffer = @'
sniffer:
  enable: true
  force-dns-mapping: true
  parse-pure-ip: true
  override-destination: true
  sniff:
    HTTP:
      ports: [80, '8080-8880']
    TLS:
      ports: [443, 8443, 9443]
    QUIC:
      ports: [443, 8443]
  skip-domain:
    - +.apple.co
    - Mijia Cloud
    - dlg.io.mi.com
    - +.oray.com
    - +.sunlogin.net
    - +.push.apple.com
'@
}

$Template = @'
# 组合配置（由 Setup-ClashAI.ps1 生成）：订阅只当节点来源；三层 DNS / AI / 其他 各选各的节点。
# 端口和 TUN 由 Clash Verge 的基础设置提供，这里不写。

mode: rule
ipv6: false
unified-delay: true
profile:
  store-selected: true
  store-fake-ip: true

{{SPLIT_PROXIES}}proxy-providers:
{{PROVIDERS}}
proxy-groups:
  # AI 层：第一项是「拒绝」，没选过或选中的节点消失时直接断开，不会悄悄换出口。
  # 只列支持 AI 的地区的节点；机场注明了哪些节点能用 AI 时，按机场的说明改 filter。
  - name: AI
    type: select
    proxies: [REJECT]
    use: {{USE}}
    filter: {{AI_FILTER}}
    exclude-filter: {{AI_EXCLUDE}}
  # 其他层：其余所有需要代理的流量。
  - name: 其他
    type: select
    use: {{USE}}
  # DNS 层：Clash 自己查境外域名时从这里出去。默认跟「其他」层走同一个节点，也可以单独选一个；没有直连选项。
  - name: DNS
    type: select
    proxies: [其他]
    use: {{USE}}
  # 广告开关：PASS = 关闭（继续往下匹配），REJECT = 开启。
  - name: 广告拦截
    type: select
    proxies: {{AD_PROXIES}}
  # 全局模式（Clash Verge 首页切到「全局」）用这个组：默认跟「其他」层走，选 AI 就一切走 AI 节点。
  - name: GLOBAL
    type: select
    proxies: [其他, AI]
    use: {{USE}}
{{SPLIT_GROUP}}
rule-providers:
  # AI 本体与海外专属身份核验（KYC）：挂代理时走 AI 保证同出口 IP；切「安全直连」时直接 REJECT 防泄露。
{{SHARED_AI_CORE}}
  # 通用验证码、Apple 登录、Stripe 支付与前端遥测：挂代理时跟着 AI 走（保证过盾/绑卡与 AI 页面同一出口 IP）；切「安全直连」时放行直连不误伤日常网站。
  ai-auth:
    type: inline
    behavior: classical
    payload:
      - DOMAIN-SUFFIX,challenges.cloudflare.com
      - DOMAIN-SUFFIX,hcaptcha.com
      - DOMAIN-SUFFIX,arkoselabs.com
      - DOMAIN-SUFFIX,funcaptcha.com
      - DOMAIN,appleid.apple.com
      - DOMAIN,idmsa.apple.com
      - DOMAIN,appleid.cdn-apple.com
      - DOMAIN-SUFFIX,stripe.com
      - DOMAIN-SUFFIX,stripe.network
      - DOMAIN-SUFFIX,stripecdn.com
      - DOMAIN-SUFFIX,sentry.io
      - DOMAIN-SUFFIX,statsigapi.net
      - DOMAIN,api.statsig.com
      - DOMAIN-SUFFIX,featuregates.org
      - DOMAIN-SUFFIX,prodregistryv2.org
      - DOMAIN-SUFFIX,beyondwickedmapping.org
      - DOMAIN,browser-intake-us5-datadoghq.com
      - DOMAIN-KEYWORD,datadog
      - DOMAIN-KEYWORD,sift
      - DOMAIN-SUFFIX,intercom.io
      - DOMAIN-SUFFIX,intercomcdn.com
      - DOMAIN-SUFFIX,segment.io
      - DOMAIN-SUFFIX,segment.com
      - DOMAIN,cdn.usefathom.com
{{SHARED_AI_EXCLUDE}}
  ai-list:
    type: http
    behavior: domain
    format: yaml
    url: 'https://raw.githubusercontent.com/MetaCubeX/meta-rules-dat/meta/geo/geosite/category-ai-!cn.yaml'
    path: ./ruleset/meta-ai-noncn.yaml
    interval: 86400
    proxy: 其他
  loyal-private:
    type: http
    behavior: domain
    format: yaml
    url: 'https://raw.githubusercontent.com/Loyalsoldier/clash-rules/release/private.txt'
    path: ./ruleset/loyal-private.yaml
    interval: 86400
    proxy: 其他
  loyal-reject:
    type: http
    behavior: domain
    format: yaml
    url: 'https://raw.githubusercontent.com/Loyalsoldier/clash-rules/release/reject.txt'
    path: ./ruleset/loyal-reject.yaml
    interval: 86400
    proxy: 其他
  loyal-proxy:
    type: http
    behavior: domain
    format: yaml
    url: 'https://raw.githubusercontent.com/Loyalsoldier/clash-rules/release/proxy.txt'
    path: ./ruleset/loyal-proxy.yaml
    interval: 86400
    proxy: 其他
  loyal-direct:
    type: http
    behavior: domain
    format: yaml
    url: 'https://raw.githubusercontent.com/Loyalsoldier/clash-rules/release/direct.txt'
    path: ./ruleset/loyal-direct.yaml
    interval: 86400
    proxy: 其他
  loyal-lancidr:
    type: http
    behavior: ipcidr
    format: yaml
    url: 'https://raw.githubusercontent.com/Loyalsoldier/clash-rules/release/lancidr.txt'
    path: ./ruleset/loyal-lancidr.yaml
    interval: 86400
    proxy: 其他
  loyal-cncidr:
    type: http
    behavior: ipcidr
    format: yaml
    url: 'https://raw.githubusercontent.com/Loyalsoldier/clash-rules/release/cncidr.txt'
    path: ./ruleset/loyal-cncidr.yaml
    interval: 86400
    proxy: 其他
  loyal-telegramcidr:
    type: http
    behavior: ipcidr
    format: yaml
    url: 'https://raw.githubusercontent.com/Loyalsoldier/clash-rules/release/telegramcidr.txt'
    path: ./ruleset/loyal-telegramcidr.yaml
    interval: 86400
    proxy: 其他

rules:
  # 境外与高风控服务（Cloudflare 验证 / Google 全系 / AI / KYC / 必应 / 代理列表）禁掉 HTTP/3（QUIC），强制改用普通 HTTPS（配合下方 QUIC 嗅探，走国内 IP 的 Google QUIC 也会被拦下）；国内直连应用正常放行 QUIC。
  # 注意：TUN 对 UDP 的 REJECT 不会回 ICMP 拒绝包，浏览器访问境外网站前仍建议顺手关掉 QUIC，避免首包等待回退。
  - AND,((NETWORK,UDP),(DST-PORT,443),(OR,((DOMAIN-SUFFIX,challenges.cloudflare.com),(GEOSITE,google),(GEOSITE,youtube),(GEOSITE,google-cn),(GEOSITE,googlefcm),(GEOSITE,google-gemini),(GEOSITE,google-deepmind),(GEOIP,google,no-resolve),(RULE-SET,ai-core),(RULE-SET,ai-auth),(GEOSITE,anthropic),(RULE-SET,ai-list),(GEOSITE,category-ai-!cn),(IP-CIDR,160.79.104.0/21,no-resolve),(IP-CIDR6,2607:6bc0::/32,no-resolve),(IP-ASN,399358,no-resolve),(DOMAIN-SUFFIX,bing.com),(RULE-SET,loyal-proxy)))),REJECT
  # Cloudflare Turnstile 验证码与 Google 所有策略全部走 AI 组：包括 Gemini、AI Studio、Antigravity、YouTube 和 Google 登录，
  # 保证过盾验证、Google 账号 Cookie 与所有 AI 服务始终从同一个支持 AI 的出口出去（同时防止上游把国内可达的 Google 域名放进直连暴露真实 IP）。
  - DOMAIN-SUFFIX,challenges.cloudflare.com,AI
  - GEOSITE,google,AI
  - GEOSITE,youtube,AI
  - GEOSITE,google-cn,AI
  - GEOSITE,googlefcm,AI
  - GEOSITE,google-gemini,AI
  - GEOSITE,google-deepmind,AI
  # AI 层：自己写的 AI + KYC 清单与配套验证清单最先匹配，不依赖上游。
  - RULE-SET,ai-core,AI
  - RULE-SET,ai-auth,AI
  - GEOSITE,anthropic,AI
  # 上游 AI 列表里收得太宽的项与模型仓库送去「其他」，其余进 AI 层（带内置 geosite 离线兜底，防首次启动规则集未下好时漏出）。
  - RULE-SET,ai-exclude,其他
  - RULE-SET,ai-list,AI
  - GEOSITE,category-ai-!cn,AI
  # Google 与 Anthropic 的 IP 段兜底：不经域名直连 IP 或域名规则失效时的最后一道防线。
  - GEOIP,google,AI,no-resolve
  - IP-CIDR,160.79.104.0/21,AI,no-resolve
  - IP-CIDR6,2607:6bc0::/32,AI,no-resolve
  - IP-ASN,399358,AI,no-resolve
  # 通用规则：Loyalsoldier（带内置 private 离线兜底）。
  - RULE-SET,loyal-private,{{DIRECT_TARGET}}
  - GEOSITE,private,{{DIRECT_TARGET}}
  - RULE-SET,loyal-reject,广告拦截
  # 挂代理时必应整个走「其他」，稳定使用国际版搜索，避免被国内 CDN 跳回特供版。
  - DOMAIN-SUFFIX,bing.com,其他
  - RULE-SET,loyal-proxy,其他
  - RULE-SET,loyal-direct,{{DIRECT_TARGET}}
  - RULE-SET,loyal-lancidr,{{DIRECT_TARGET}},no-resolve
  - GEOIP,private,{{DIRECT_TARGET}},no-resolve
  - RULE-SET,loyal-telegramcidr,其他,no-resolve
  - RULE-SET,loyal-cncidr,{{DIRECT_TARGET}}
  # 其余未命中直连规则的未知境外 QUIC 一律拒绝，改走普通 HTTPS 进「其他」层。
  - AND,((NETWORK,UDP),(DST-PORT,443)),REJECT
  - MATCH,其他

dns:
  enable: true
  listen: 127.0.0.1:1053
  ipv6: false
  enhanced-mode: fake-ip
  fake-ip-range: 198.18.0.1/16
{{SHARED_FAKE_IP_FILTER}}
  # 只用来解析下面 DoH 地址里的域名（这里写的全是 IP，基本用不到）。
  default-nameserver: [223.5.5.5, 119.29.29.29]
  # 固定例外：代理节点自身的地址，直连国内加密 DNS（阿里 + 腾讯）。
  proxy-server-nameserver: {{PROXY_DNS}}
  # 直连网站的解析也按下面的 DNS 规则表走。
  direct-nameserver: {{DIRECT_DNS}}
  direct-nameserver-follow-policy: true
  # DNS 规则表第 4 条：其余所有域名，经 DNS 层节点查境外 DoH。
  nameserver: ['https://1.1.1.1/dns-query#DNS', 'https://8.8.8.8/dns-query#DNS']
  # DNS 规则表（从上往下匹配）
  nameserver-policy:
    'rule-set:ai-exclude': ['https://1.1.1.1/dns-query#DNS', 'https://8.8.8.8/dns-query#DNS']
    # 1. Cloudflare 验证码、Google 全系、AI 本体、KYC、配套登录验证 → AI 层节点
    '+.challenges.cloudflare.com': ['https://1.1.1.1/dns-query#AI', 'https://8.8.8.8/dns-query#AI']
    'geosite:google': ['https://1.1.1.1/dns-query#AI', 'https://8.8.8.8/dns-query#AI']
    'geosite:youtube': ['https://1.1.1.1/dns-query#AI', 'https://8.8.8.8/dns-query#AI']
    'geosite:google-cn': ['https://1.1.1.1/dns-query#AI', 'https://8.8.8.8/dns-query#AI']
    'geosite:googlefcm': ['https://1.1.1.1/dns-query#AI', 'https://8.8.8.8/dns-query#AI']
    'geosite:google-gemini': ['https://1.1.1.1/dns-query#AI', 'https://8.8.8.8/dns-query#AI']
    'geosite:google-deepmind': ['https://1.1.1.1/dns-query#AI', 'https://8.8.8.8/dns-query#AI']
    'rule-set:ai-core': ['https://1.1.1.1/dns-query#AI', 'https://8.8.8.8/dns-query#AI']
    'rule-set:ai-auth': ['https://1.1.1.1/dns-query#AI', 'https://8.8.8.8/dns-query#AI']
    'geosite:anthropic': ['https://1.1.1.1/dns-query#AI', 'https://8.8.8.8/dns-query#AI']
    'rule-set:ai-list': ['https://1.1.1.1/dns-query#AI', 'https://8.8.8.8/dns-query#AI']
    'geosite:category-ai-!cn': ['https://1.1.1.1/dns-query#AI', 'https://8.8.8.8/dns-query#AI']
    # 2. 局域网、私有域名 → 系统或局域网 DNS（带国内加密 DNS 兜底，避免 macOS TUN 下 system 解析器空列表报错）
    'rule-set:loyal-private': [{{PRIVATE_DNS}}]
    'geosite:private': [{{PRIVATE_DNS}}]
    # 3. 国内域名 → 国内加密 DNS 直连
    'rule-set:loyal-direct': {{DIRECT_DNS}}

{{SHARED_SNIFFER}}
'@

$SafeTemplate = @'
# 安全直连（由 Setup-ClashAI.ps1 生成）：不使用代理节点（例如离开校园网、热点关闭或不想耗代理流量时用），必须保持「规则」模式并开着 TUN。
# 高风控服务（AI 本体、海外 KYC、Google 全系、Copilot 接口）在 DNS 与连接两层直接 REJECT；普通必应搜索与验证码/Apple ID 正常直连。
# 注意：不要切到 Clash Verge 首页的「直连（Direct）」模式——Mihomo 的 Direct 模式会跳过所有规则，拦不住任何请求。

mode: rule
ipv6: false
unified-delay: true
profile:
  store-selected: true
  store-fake-ip: true

{{SAFE_PROXIES}}proxy-groups:
{{SAFE_GROUP}}  # 广告开关：PASS = 关闭（继续往下匹配），REJECT = 开启。
  - name: 广告拦截
    type: select
    proxies: {{AD_PROXIES}}
  # 万一误切到「全局」模式时的兜底，日常请保持在「规则」模式。
  - name: GLOBAL
    type: select
    proxies: [{{SAFE_TARGET}}, REJECT]

rule-providers:
{{SHARED_AI_CORE}}
{{SHARED_AI_EXCLUDE}}
  ai-list:
    type: http
    behavior: domain
    format: yaml
    url: 'https://cdn.jsdelivr.net/gh/MetaCubeX/meta-rules-dat@meta/geo/geosite/category-ai-!cn.yaml'
    path: ./ruleset/meta-ai-noncn.yaml
    interval: 86400{{SAFE_RULE_PROXY}}
  loyal-private:
    type: http
    behavior: domain
    format: yaml
    url: 'https://cdn.jsdelivr.net/gh/Loyalsoldier/clash-rules@release/private.txt'
    path: ./ruleset/loyal-private.yaml
    interval: 86400{{SAFE_RULE_PROXY}}
  loyal-reject:
    type: http
    behavior: domain
    format: yaml
    url: 'https://cdn.jsdelivr.net/gh/Loyalsoldier/clash-rules@release/reject.txt'
    path: ./ruleset/loyal-reject.yaml
    interval: 86400{{SAFE_RULE_PROXY}}
  loyal-lancidr:
    type: http
    behavior: ipcidr
    format: yaml
    url: 'https://cdn.jsdelivr.net/gh/Loyalsoldier/clash-rules@release/lancidr.txt'
    path: ./ruleset/loyal-lancidr.yaml
    interval: 86400{{SAFE_RULE_PROXY}}

rules:
  # 高风控项一律 REJECT（含 TCP 与经 QUIC 嗅探识别的 UDP 443）：防止不挂代理时浏览器后台请求带着 Cookie 用真实 IP 连上 Google / AI / KYC；国内直连应用的 QUIC 正常放行。
  - GEOSITE,google,REJECT
  - GEOSITE,youtube,REJECT
  - GEOSITE,google-cn,REJECT
  - GEOSITE,googlefcm,REJECT
  - GEOSITE,google-gemini,REJECT
  - GEOSITE,google-deepmind,REJECT
  - RULE-SET,ai-core,REJECT
  - GEOSITE,anthropic,REJECT
  - RULE-SET,ai-exclude,{{SAFE_TARGET}}
  - RULE-SET,ai-list,REJECT
  - GEOSITE,category-ai-!cn,REJECT
  - GEOIP,google,REJECT,no-resolve
  - IP-CIDR,160.79.104.0/21,REJECT,no-resolve
  - IP-CIDR6,2607:6bc0::/32,REJECT,no-resolve
  - IP-ASN,399358,REJECT,no-resolve
  # 局域网、广告拦截与其余全部直连（含普通 cn.bing.com 搜索、Cloudflare 验证码、Apple ID 等；带内置 private 离线兜底）
  - RULE-SET,loyal-private,{{SAFE_TARGET}}
  - GEOSITE,private,{{SAFE_TARGET}}
  - RULE-SET,loyal-reject,广告拦截
  - RULE-SET,loyal-lancidr,{{SAFE_TARGET}},no-resolve
  - GEOIP,private,{{SAFE_TARGET}},no-resolve
  - MATCH,{{SAFE_TARGET}}

dns:
  enable: true
  listen: 127.0.0.1:1053
  ipv6: false
  enhanced-mode: fake-ip
  fake-ip-range: 198.18.0.1/16
{{SHARED_FAKE_IP_FILTER}}
  default-nameserver: [223.5.5.5, 119.29.29.29]
  direct-nameserver: {{SAFE_DNS}}
  direct-nameserver-follow-policy: true
  nameserver: {{SAFE_DNS}}
  nameserver-policy:
    'rule-set:ai-exclude': {{SAFE_DNS}}
    # 高风控域名在 DNS 层也直接拒绝解析，杜绝任何上游 DNS 泄露
    'geosite:google': 'rcode://refused'
    'geosite:youtube': 'rcode://refused'
    'geosite:google-cn': 'rcode://refused'
    'geosite:googlefcm': 'rcode://refused'
    'geosite:google-gemini': 'rcode://refused'
    'geosite:google-deepmind': 'rcode://refused'
    'rule-set:ai-core': 'rcode://refused'
    'geosite:anthropic': 'rcode://refused'
    'rule-set:ai-list': 'rcode://refused'
    'geosite:category-ai-!cn': 'rcode://refused'
    'rule-set:loyal-private': [{{SAFE_PRIVATE_DNS}}]
    'geosite:private': [{{SAFE_PRIVATE_DNS}}]

{{SHARED_SNIFFER}}
'@

$RuleSets = @(
    @{ File = 'meta-ai-noncn.yaml'; Raw = 'https://raw.githubusercontent.com/MetaCubeX/meta-rules-dat/meta/geo/geosite/category-ai-!cn.yaml'; Cdn = 'https://cdn.jsdelivr.net/gh/MetaCubeX/meta-rules-dat@meta/geo/geosite/category-ai-!cn.yaml' }
)
foreach ($n in 'private', 'reject', 'proxy', 'direct', 'lancidr', 'cncidr', 'telegramcidr') {
    $RuleSets += @{ File = "loyal-$n.yaml"; Raw = "https://raw.githubusercontent.com/Loyalsoldier/clash-rules/release/$n.txt"; Cdn = "https://cdn.jsdelivr.net/gh/Loyalsoldier/clash-rules@release/$n.txt" }
}

# ───────────── 主流程 ─────────────
try {
    if (-not (Test-Path (Join-Path $VergeDir 'profiles.yaml'))) {
        throw "找不到 Clash Verge 的配置目录 $VergeDir。请先安装 Clash Verge Rev 并至少打开一次；用别的管理员账户运行也会这样。"
    }
    if ($Verify) { $vOk = Invoke-Verify; Pause-End; if (-not $vOk) { exit 1 }; return }
    if ($UpdateNodes) { Invoke-UpdateNodes; Pause-End; return }
    if (-not $DryRun -and -not $SkipSystem -and -not (Test-Admin)) { throw '请用管理员 PowerShell 运行（改时区、对时、网卡设置需要管理员）；只想预览就加 -DryRun。' }

    Say '=== Clash Verge 分流配置：安全连接 AI、合理分流、安全连接代理 ===' 'Cyan'
    if ($DryRun) { Say '（演练模式：只生成并检查配置，不改任何东西）' 'Yellow' }

    # 1. 选订阅
    $subs = @(Get-Subscriptions | Where-Object { $_.Type -eq 'remote' })
    if ($subs.Count -eq 0) { throw '订阅页里还没有订阅：先在 Clash Verge 的「订阅」页导入至少一个订阅链接。' }
    Say ''
    Say '已导入的订阅：'
    for ($i = 0; $i -lt $subs.Count; $i++) { Say ("  {0}. {1}（{2} 个节点）" -f ($i + 1), $subs[$i].Name, @(Get-NodeNames $subs[$i].File).Count) }
    while ($true) {
        if (-not $Subscriptions) { $Subscriptions = Ask '要用哪些订阅？输入序号，用逗号分开；同一订阅的多个副本只选一个' 'all' }
        $chosen = @(); $unknown = @()
        if ($Subscriptions -eq 'all') { $chosen = $subs }
        else {
            foreach ($tok in ($Subscriptions -split '[,，]')) {
                $t = $tok.Trim(); $n = 0; if (-not $t) { continue }
                if ([int]::TryParse($t, [ref]$n)) { if ($n -ge 1 -and $n -le $subs.Count) { $chosen += $subs[$n - 1] } else { $unknown += $t } }
                else { $m = @($subs | Where-Object { $_.Name -eq $t }); if ($m.Count) { $chosen += $m } else { $unknown += $t } }
            }
        }
        $uniq = @(); foreach ($c in $chosen) { if (-not @($uniq | Where-Object { $_.Uid -eq $c.Uid }).Count) { $uniq += $c } }
        $chosen = $uniq
        if ($unknown.Count -eq 0 -and $chosen.Count -gt 0) { break }
        $msg = if ($unknown.Count) { "没有这些订阅：$($unknown -join '、')" } else { '没有选中任何订阅。' }
        if ($PSBoundParameters.ContainsKey('Subscriptions')) { throw $msg }
        Say "  $msg" 'Yellow'; $Subscriptions = ''
    }
    # 节点来源的名字（也是节点名前缀）不能重名：重名的加序号
    $keys = @{}
    foreach ($s in $chosen) {
        $k = if ($s.Name -and $s.Name -ne 'null') { $s.Name } else { $s.Uid }
        $base = $k; $j = 2
        while ($keys.ContainsKey($k)) { $k = "$base $j"; $j++ }
        $keys[$k] = $true
        $s | Add-Member -NotePropertyName Key -NotePropertyValue $k -Force
    }

    # 2. 每个订阅里怎么认出能用 AI 的节点
    Say ''
    Say 'AI 层只放能用 AI 的节点。机场注明了哪些节点能用 AI（比如名字带 GPT，或只有某几个地区）时，输入关键词，多个用 | 隔开；直接回车 = 按支持 AI 的地区筛。'
    $kwList = @()
    if ($PSBoundParameters.ContainsKey('AiKeywords')) { $kwList = @([string]$AiKeywords -split ';') }
    $aiParts = @(); $preview = @()
    for ($i = 0; $i -lt $chosen.Count; $i++) {
        $s = $chosen[$i]
        while ($true) {
            $kw = if ($PSBoundParameters.ContainsKey('AiKeywords')) { if ($i -lt $kwList.Count) { $kwList[$i].Trim() } else { '' } } else { Ask "订阅「$($s.Name)」的 AI 节点关键词（区分大小写）" '' }
            if (Test-Regex $kw) { break }
            if ($PSBoundParameters.ContainsKey('AiKeywords')) { throw "AI 节点关键词「$kw」不是有效的正则表达式。" }
            Say "  「$kw」不是有效的正则表达式，请重新输入" 'Yellow'
        }
        $pattern = if ($kw) { $kw } else { $RegionAI }
        $aiParts += '^' + (EscRe "[$($s.Key)] ") + '.*(' + $pattern + ')'
        $nodes = @(Get-NodeNames $s.File | Where-Object { $_ -cmatch $pattern -and $_ -cnotmatch $BlockAI })
        $preview += [pscustomobject]@{ Sub = $s.Name; Count = $nodes.Count; Nodes = $nodes }
    }
    foreach ($p in $preview) {
        if ($p.Count -eq 0) { Say ("  ！订阅「{0}」没有节点能进 AI 层，检查关键词" -f $p.Sub) 'Yellow' }
        else { Say ("  「{0}」能进 AI 层的 {1} 个节点：{2}" -f $p.Sub, $p.Count, ($p.Nodes -join '、')) }
    }
    if (@($preview | Where-Object { $_.Count -gt 0 }).Count -eq 0) { throw 'AI 层一个节点都没有，请换关键词重新运行。' }

    # 3. 时区
    if (-not $TimeZone) {
        Say ''
        Say '时区要和 AI 节点所在地一致（网站会看到系统时区）：'
        for ($i = 0; $i -lt $TimeZones.Count; $i++) { Say ("  {0}. {1}" -f ($i + 1), $TimeZones[$i].Label) }
        $TimeZone = $TimeZones[(Ask-Index '选哪个？' $TimeZones.Count '1')].Id
    }
    if ($TimeZone -ne 'skip' -and -not @(Get-TimeZone -ListAvailable | Where-Object { $_.Id -eq $TimeZone }).Count) { throw "没有这个时区：$TimeZone（用 Get-TimeZone -ListAvailable 查 Id，或填 skip）" }

    # 4. 广告拦截默认开不开
    if (-not $AdBlock) { $AdBlock = Ask-Choice '广告拦截默认开吗？on / off' @('on', 'off') 'off' }

    # 5. 双出口
    if ($DualExit -eq 'yes') { $DualExit = 'all' }
    if (-not $DualExit) {
        Say ''
        Say '双出口：电脑同时连着两个网络（比如网线和手机热点）时，可以让流量分开走。只有一个网络就选 no。'
        Say '  split  直连流量走「默认出口」，代理流量（所有节点）走「Clash 出口」，默认出口断网自动切备用（校园网+手机热点省流量首选）'
        Say '  all    开 TUN 时一切经 Clash 从「Clash 出口」出去，关 TUN 时一切走「默认出口」（严格隔离内网首选）'
        $DualExit = Ask-Choice '用哪种？no / all / split' @('no', 'all', 'split', 'yes') 'no'
        if ($DualExit -eq 'yes') { $DualExit = 'all' }
    }
    if ($DualExit -ne 'no') {
        $nics = @(Get-NetAdapter -Physical | Sort-Object Name)
        if (-not $DefaultAdapter -or -not $ClashAdapter) {
            if ($nics.Count -lt 2) { throw "双出口需要两块物理网卡，这台电脑只找到 $($nics.Count) 块。" }
            Say '物理网卡：'
            for ($i = 0; $i -lt $nics.Count; $i++) { Say ("  {0}. {1}（{2}，{3}）" -f ($i + 1), $nics[$i].Name, $nics[$i].InterfaceDescription, $nics[$i].Status) }
            $media = @($nics | ForEach-Object { [string]$_.PhysicalMediaType })
            $defWired = [Array]::IndexOf($media, '802.3') + 1; if ($defWired -lt 1) { $defWired = 1 }
            $defWifi = [Array]::IndexOf($media, 'Native 802.11') + 1; if ($defWifi -lt 1) { $defWifi = 2 }
            if ($defWifi -eq $defWired) { $defWifi = if ($defWired -eq 1) { 2 } else { 1 } }
            $defRole = if ($DualExit -eq 'all') { '关 TUN 时一切走它' } else { '直连流量和关 TUN 时都走它' }
            $clashRole = if ($DualExit -eq 'all') { '开 TUN 时一切走它' } else { '代理流量（所有节点）走它' }
            if (-not $DefaultAdapter) { $DefaultAdapter = $nics[(Ask-Index "哪块网卡做「默认出口」（$defRole）？" $nics.Count "$defWired")].Name }
            if (-not $ClashAdapter) { $ClashAdapter = $nics[(Ask-Index "哪块网卡做「Clash 出口」（$clashRole）？" $nics.Count "$defWifi")].Name }
        }
        if (-not (Get-NetAdapter -Name $DefaultAdapter -ErrorAction SilentlyContinue) -or -not (Get-NetAdapter -Name $ClashAdapter -ErrorAction SilentlyContinue)) { throw "找不到网卡「$DefaultAdapter」或「$ClashAdapter」。" }
        if ($DefaultAdapter -eq $ClashAdapter) { throw '默认出口和 Clash 出口不能是同一块网卡。' }
        $lanIf = if ($DualExit -eq 'all') { $ClashAdapter } else { $DefaultAdapter }
        if (-not $LanDns) {
            $found = @(Get-DnsClientServerAddress -InterfaceAlias $lanIf -AddressFamily IPv4 -ErrorAction SilentlyContinue | ForEach-Object ServerAddresses) | Select-Object -First 1
            if (-not $found) { $found = (Get-NetIPConfiguration -InterfaceAlias $lanIf -ErrorAction SilentlyContinue).IPv4DefaultGateway.NextHop | Select-Object -First 1 }
            $LanDns = if ($found) { Ask "局域网域名用的 DNS（从「$lanIf」读到的，回车确认）" $found } else { Ask "没读到「$lanIf」的 DNS。运行 ipconfig /all，把「$lanIf」那一项的「DNS 服务器」填在这里" '' }
        }
        if ($LanDns -notmatch '^(\d{1,3}\.){3}\d{1,3}$') { throw "局域网 DNS「$LanDns」不是 IPv4 地址。" }
    }

    # 汇总
    Say ''
    Say '=== 将要做的事 ===' 'Cyan'
    Say ("  订阅：{0}" -f (($chosen | ForEach-Object Name) -join '、'))
    $dualText = switch ($DualExit) {
        'all' { "all（开 TUN 时一切走 $ClashAdapter，关 TUN 走 $DefaultAdapter；局域网 DNS $LanDns）" }
        'split' { "split（直连走 $DefaultAdapter，代理走 $ClashAdapter；局域网 DNS $LanDns）" }
        default { '否' }
    }
    Say ("  时区：{0}；广告拦截默认：{1}；双出口：{2}" -f $TimeZone, $AdBlock, $dualText)
    if ($SkipSystem) { Say '  系统设置：按 -SkipSystem 不动' }
    else { Say '  系统设置：设时区与对时，并关闭物理网卡的 IPv6（防绕过 Clash 泄露与超时卡顿）' }
    if (-not $DryRun -and -not $Yes) {
        Say '  执行时需要先退出 Clash Verge；退出期间 TUN 会断开，所有流量（包括 AI）都会直连。' 'Yellow'
        if ((Ask-Choice '确认开始？y / n' @('yes', 'no') 'y') -ne 'yes') { Say '已取消，什么都没改。'; Pause-End; return }
    }

    # 生成组合配置（使用 type: inline 内联订阅节点，兼容 CVR 2.5.10+ 服务沙盒且 0ms 离线加载）
    $prov = ''
    $bind = if ($DualExit -eq 'split') { "      interface-name: $(YQ $ClashAdapter)`n" } else { '' }
    foreach ($s in $chosen) {
        $payload = Get-ProxiesPayload $s.File
        if (-not $payload) { throw "订阅「$($s.Name)」（$($s.File)）里没有读到任何节点：请先在 Clash Verge 订阅页更新一次该订阅。" }
        $prov += "  $(YQ $s.Key):`n    type: inline`n    # setup-clash-ai source-file: $($s.File)`n    exclude-filter: $(YQ $InfoFilter)`n    exclude-type: 'direct'`n    override:`n      additional-prefix: $(YQ "[$($s.Key)] ")`n${bind}    payload:`n$payload`n"
    }
    $use = '[' + (($chosen | ForEach-Object { YQ $_.Key }) -join ', ') + ']'
    $adProxies = if ($AdBlock -eq 'on') { '[REJECT, PASS]' } else { '[PASS, REJECT]' }
    if ($DualExit -eq 'split') {
        $splitProxies = "# 双出口 split：显式双网卡直连出口，供「直连」fallback 组使用。`nproxies:`n  - name: 直连-默认`n    type: direct`n    interface-name: $(YQ $DefaultAdapter)`n  - name: 直连-备用`n    type: direct`n    interface-name: $(YQ $ClashAdapter)`n`n"
        $splitGroup = "  # 直连层：优先走默认出口，拔线或断外网后 15 秒内自动切到备用网卡，恢复后自动切回。`n  - name: 直连`n    type: fallback`n    lazy: false`n    proxies: [直连-默认, 直连-备用]`n    url: 'https://223.5.5.5/resolve?name=qq.com&type=A'`n    expected-status: 200`n    interval: 15`n"
        $directTarget = '直连'
        $proxyDns = "['https://223.5.5.5/dns-query#直连-备用', 'https://1.12.12.12/dns-query#直连-备用']"
        $directDns = "['https://223.5.5.5/dns-query#直连', 'https://1.12.12.12/dns-query#直连']"
        $privateDns = "$(YQ "$LanDns#直连"), 'https://223.5.5.5/dns-query#直连', 'https://1.12.12.12/dns-query#直连'"
    } elseif ($DualExit -eq 'all') {
        $splitProxies = ''
        $splitGroup = ''
        $directTarget = 'DIRECT'
        $proxyDns = "['https://223.5.5.5/dns-query', 'https://1.12.12.12/dns-query']"
        $directDns = "['https://223.5.5.5/dns-query', 'https://1.12.12.12/dns-query']"
        $privateDns = "$(YQ $LanDns), 'https://223.5.5.5/dns-query', 'https://1.12.12.12/dns-query'"
    } else {
        $splitProxies = ''
        $splitGroup = ''
        $directTarget = 'DIRECT'
        $proxyDns = "['https://223.5.5.5/dns-query', 'https://1.12.12.12/dns-query']"
        $directDns = "['https://223.5.5.5/dns-query', 'https://1.12.12.12/dns-query']"
        $privateDns = "'system', 'https://223.5.5.5/dns-query', 'https://1.12.12.12/dns-query'"
    }
    function Expand-Shared([string]$t) {
        return $t.Replace('{{SHARED_AI_CORE}}', $SharedRulesAndDns.AiCore.TrimEnd()).Replace('{{SHARED_AI_EXCLUDE}}', $SharedRulesAndDns.AiExclude.TrimEnd()).Replace('{{SHARED_FAKE_IP_FILTER}}', $SharedRulesAndDns.FakeIpFilter.TrimEnd()).Replace('{{SHARED_SNIFFER}}', $SharedRulesAndDns.Sniffer.TrimEnd())
    }
    $profileText = (Expand-Shared $Template).Replace('{{SPLIT_PROXIES}}', $splitProxies).Replace('{{PROVIDERS}}', $prov).Replace('{{USE}}', $use).Replace('{{AI_FILTER}}', (YQ ($aiParts -join '|'))).Replace('{{AI_EXCLUDE}}', (YQ $BlockAI)).Replace('{{AD_PROXIES}}', $adProxies).Replace('{{SPLIT_GROUP}}', $splitGroup).Replace('{{DIRECT_TARGET}}', $directTarget).Replace('{{PROXY_DNS}}', $proxyDns).Replace('{{DIRECT_DNS}}', $directDns).Replace('{{PRIVATE_DNS}}', $privateDns) + "`n"

    # 生成「安全直连」配置（封死 AI / KYC / Google / Copilot，放行普通必应搜索与验证码/Apple ID，其余全部直连）
    if ($DualExit -ne 'no') {
        $safeProxies = "# 双出口下显式绑定两块网卡的直连出口：无论插着默认出口还是只连着 Clash 出口（例如离开校园网只用普通 Wi-Fi），「直连」组都会自动选能通的那块。`nproxies:`n  - name: 直连-默认`n    type: direct`n    interface-name: $(YQ $DefaultAdapter)`n  - name: 直连-备用`n    type: direct`n    interface-name: $(YQ $ClashAdapter)`n`n"
        $safeGroup = "  - name: 直连`n    type: fallback`n    lazy: false`n    proxies: [直连-默认, 直连-备用]`n    url: 'https://223.5.5.5/resolve?name=qq.com&type=A'`n    expected-status: 200`n    interval: 15`n"
        $safeTarget = '直连'
        $safeRuleProxy = "`n    proxy: 直连"
        $safeDns = "['https://223.5.5.5/dns-query#直连', 'https://1.12.12.12/dns-query#直连']"
        $safePrivateDns = "$(YQ "$LanDns#直连"), 'https://223.5.5.5/dns-query#直连', 'https://1.12.12.12/dns-query#直连'"
    } else {
        $safeProxies = ''
        $safeGroup = ''
        $safeTarget = 'DIRECT'
        $safeRuleProxy = ''
        $safeDns = "['https://223.5.5.5/dns-query', 'https://1.12.12.12/dns-query']"
        $safePrivateDns = "'system', 'https://223.5.5.5/dns-query', 'https://1.12.12.12/dns-query'"
    }
    $safeProfileText = (Expand-Shared $SafeTemplate).Replace('{{SAFE_PROXIES}}', $safeProxies).Replace('{{SAFE_GROUP}}', $safeGroup).Replace('{{AD_PROXIES}}', $adProxies).Replace('{{SAFE_TARGET}}', $safeTarget).Replace('{{SAFE_RULE_PROXY}}', $safeRuleProxy).Replace('{{SAFE_DNS}}', $safeDns).Replace('{{SAFE_PRIVATE_DNS}}', $safePrivateDns) + "`n"

    # 用内核检查生成的两份配置
    $mihomo = @("$env:ProgramFiles\Clash Verge\verge-mihomo.exe", "$env:LOCALAPPDATA\Programs\Clash Verge\verge-mihomo.exe") | Where-Object { Test-Path $_ } | Select-Object -First 1
    $checkFile = Join-Path $env:TEMP 'Combined-Profile.check.yaml'
    $safeCheckFile = Join-Path $env:TEMP 'Safe-Direct.check.yaml'
    Write-Text $checkFile $profileText
    Write-Text $safeCheckFile $safeProfileText
    if ($mihomo) {
        foreach ($cf in $checkFile, $safeCheckFile) {
            $out = & $mihomo -t -d $VergeDir -f $cf 2>&1 | Out-String
            if ($out -notmatch 'test is successful') {
                Remove-Item $checkFile, $safeCheckFile -ErrorAction SilentlyContinue
                throw "内核检查没通过（$(Split-Path $cf -Leaf)），什么都没改：`n$out"
            }
        }
        Say '内核检查通过（组合配置 + 安全直连）。' 'Green'
    } else { Say '没找到 verge-mihomo.exe，跳过内核检查。' 'Yellow' }

    if ($DryRun) {
        $preview = Join-Path $env:TEMP 'Combined-Profile.preview.yaml'
        $safePreview = Join-Path $env:TEMP 'Safe-Direct.preview.yaml'
        Move-Item $checkFile $preview -Force
        Move-Item $safeCheckFile $safePreview -Force
        Say "演练结束，生成的配置在 $preview 和 $safePreview，什么都没改。" 'Green'
        Pause-End; return
    }
    Remove-Item $checkFile, $safeCheckFile -ErrorAction SilentlyContinue

    # 退出 Clash Verge 前先确认 config.yaml 的格式脚本认得，免得白关一次 Clash Verge
    if ((Read-Text "$VergeDir\config.yaml") -match '(?m)^tun:[ \t]*\{[ \t]*[^}\s]') { throw 'config.yaml 里的 tun 是单行写法，脚本没法安全修改：先在 Clash Verge 的 TUN 设置里改一项再改回来（让它重新保存），然后重新运行。什么都没改。' }

    # 预放规则缓存（趁 Clash Verge 还开着、现有代理可用时先下载；缺哪个下哪个，下不到就等 Clash 启动后自己经代理下）
    New-Item -ItemType Directory -Force -Path "$VergeDir\ruleset" | Out-Null
    foreach ($r in $RuleSets) {
        $dest = "$VergeDir\ruleset\$($r.File)"
        if ((Test-Path $dest) -and (Get-Item $dest).Length -gt 0) { continue }
        Say "  下载规则集 $($r.File)…"
        foreach ($u in $r.Raw, $r.Cdn) {
            $code = curl.exe -s -L --connect-timeout 5 -m 25 -o $dest -w '%{http_code}' $u
            if ($code -eq '200' -and (Test-Path $dest) -and (Get-Item $dest).Length -gt 0) { break }
            Remove-Item $dest -ErrorAction SilentlyContinue
        }
        if ((Test-Path $dest) -and (Get-Item $dest).Length -gt 0) { Say '    已下载' } else { Say '    没下到，Clash 启动后会自己经代理下载' 'Yellow' }
    }

    # 退出（或等待退出）Clash Verge（指定了别的配置目录时，改的不是正在运行的那份，不用等）
    if (-not $ClashDir -and (Get-Process -Name 'clash-verge' -ErrorAction SilentlyContinue)) {
        if ($RestartClash) {
            Say '正在退出 Clash Verge…'
            if (-not (Stop-ClashVerge)) { throw '退不出 Clash Verge：请从托盘图标手动退出后重新运行。什么都没改。' }
            $script:ReopenClash = $true
        } else {
            while (Get-Process -Name 'clash-verge' -ErrorAction SilentlyContinue) {
                if ($Yes) { throw 'Clash Verge 还在运行：请先从托盘图标退出它，或者加 -RestartClash 让脚本来退出。什么都没改。' }
                $ans = Ask '请从托盘图标退出 Clash Verge 然后按回车（输入 q 回车 = 让脚本来退出，改完再帮你打开）' ''
                if ($ans.ToLower() -eq 'q') {
                    if (-not (Stop-ClashVerge)) { throw '退不出 Clash Verge：请从托盘图标手动退出后重新运行。什么都没改。' }
                    $script:ReopenClash = $true
                }
            }
        }
    }

    # 备份：放在 Clash Verge 配置目录里（profiles.yaml 含订阅链接，留在原来的位置，不散到别处）
    $backup = Join-Path $VergeDir ('setup-backup-' + (Get-Date -Format 'yyyyMMdd-HHmmss'))
    New-Item -ItemType Directory -Force -Path $backup, "$backup\profiles" | Out-Null
    foreach ($f in 'config.yaml', 'verge.yaml', 'profiles.yaml') { if (Test-Path "$VergeDir\$f") { Copy-Item "$VergeDir\$f" $backup } }
    if (Test-Path "$VergeDir\profiles\Merge.yaml") { Copy-Item "$VergeDir\profiles\Merge.yaml" "$backup\profiles" }
    Get-NetIPInterface | Select-Object InterfaceAlias, AddressFamily, AutomaticMetric, InterfaceMetric | ConvertTo-Json | Set-Content "$backup\network-metrics.json" -Encoding UTF8
    Get-NetAdapterBinding -ComponentID ms_tcpip6 | Select-Object Name, Enabled | ConvertTo-Json | Set-Content "$backup\ipv6-bindings.json" -Encoding UTF8
    Say "已备份到 $backup" 'Green'

    # 系统：时区与对时
    if ($SkipSystem) { Say '按 -SkipSystem 跳过时区、对时和网卡设置' 'Yellow' }
    if (-not $SkipSystem -and $TimeZone -ne 'skip') { Set-TimeZone -Id $TimeZone; Say "时区已设为 $TimeZone" }
    if (-not $SkipSystem) { try {
        Set-Service w32time -StartupType Automatic; Start-Service w32time -ErrorAction SilentlyContinue
        w32tm /config /manualpeerlist:"ntp.aliyun.com,0x8 time.windows.com,0x8" /syncfromflags:manual /update | Out-Null
        w32tm /resync | Out-Null
        Say '已开启自动对时（阿里云、微软 NTP）'
    } catch { Say "自动对时没设好：$($_.Exception.Message)" 'Yellow' } }

    # 系统：关闭物理网卡的 IPv6（组合配置 ipv6: false，TUN 不接管 ::/0，留着 IPv6 会绕过 Clash）
    if (-not $SkipSystem) {
        $v6Targets = @(Get-NetAdapter -Physical -ErrorAction SilentlyContinue | ForEach-Object Name)
        if ($DualExit -ne 'no' -and $ClashAdapter -and ($v6Targets -notcontains $ClashAdapter)) { $v6Targets += $ClashAdapter }
        $v6Closed = @()
        foreach ($nic in $v6Targets) {
            $b = Get-NetAdapterBinding -Name $nic -ComponentID ms_tcpip6 -ErrorAction SilentlyContinue
            if ($b -and $b.Enabled) {
                try {
                    Disable-NetAdapterBinding -Name $nic -ComponentID ms_tcpip6 -Confirm:$false
                    $v6Closed += $nic
                } catch { Say "没关掉 $nic 的 IPv6：$($_.Exception.Message)" 'Yellow' }
            }
        }
        if ($v6Closed.Count) { Say ("已关闭物理网卡 IPv6：{0}" -f ($v6Closed -join '、')) }
        else { Say '物理网卡的 IPv6 已经关闭' }
    }

    # 系统：双出口
    if ($DualExit -ne 'no' -and -not $SkipSystem) {
        foreach ($fam in 'IPv4', 'IPv6') {
            Set-NetIPInterface -InterfaceAlias $DefaultAdapter -AddressFamily $fam -AutomaticMetric Disabled -InterfaceMetric 1 -ErrorAction SilentlyContinue
            Set-NetIPInterface -InterfaceAlias $ClashAdapter -AddressFamily $fam -AutomaticMetric Disabled -InterfaceMetric 500 -ErrorAction SilentlyContinue
        }
        Say "双出口：跃点数 $DefaultAdapter=1、$ClashAdapter=500"
    }

    # Clash Verge 基础设置：config.yaml
    $cfgPath = "$VergeDir\config.yaml"
    $cfg = [System.Collections.Generic.List[string]]([System.IO.File]::ReadAllLines($cfgPath, [System.Text.Encoding]::UTF8))
    function Set-TopKey([System.Collections.Generic.List[string]]$l, [string]$k, [string]$v) {
        for ($i = 0; $i -lt $l.Count; $i++) { if ($l[$i] -match "^${k}:") { $l[$i] = "${k}: $v"; return } }
        $l.Add("${k}: $v")
    }
    function Set-TunKey([System.Collections.Generic.List[string]]$l, [string]$k, [string]$v) {
        $t = $l.IndexOf('tun:')
        if ($t -lt 0) { $t = $l.IndexOf('tun: {}'); if ($t -ge 0) { $l[$t] = 'tun:' } }
        if ($t -lt 0) { $l.Add('tun:'); $t = $l.Count - 1 }
        for ($i = $t + 1; $i -lt $l.Count -and $l[$i] -match '^\s'; $i++) { if ($l[$i] -match "^  ${k}:") { $l[$i] = "  ${k}: $v"; return } }
        $l.Insert($t + 1, "  ${k}: $v")
    }
    function Set-TunList([System.Collections.Generic.List[string]]$l, [string]$k, [string[]]$vals) {
        $t = $l.IndexOf('tun:')
        if ($t -lt 0) { $t = $l.IndexOf('tun: {}'); if ($t -ge 0) { $l[$t] = 'tun:' } }
        if ($t -lt 0) { $l.Add('tun:'); $t = $l.Count - 1 }
        $items = @("  ${k}:") + @($vals | ForEach-Object { "  - $_" })
        for ($i = $t + 1; $i -lt $l.Count -and $l[$i] -match '^\s'; $i++) {
            if ($l[$i] -match "^  ${k}:") {
                $end = $i + 1
                while ($end -lt $l.Count -and $l[$end] -match '^\s+-\s') { $end++ }
                $l.RemoveRange($i, $end - $i)
                $l.InsertRange($i, [string[]]$items)
                return
            }
        }
        $l.InsertRange($t + 1, [string[]]$items)
    }
    Set-TopKey $cfg 'mode' 'rule'
    Set-TopKey $cfg 'ipv6' 'false'
    if (($cfg -join "`n") -match '(?m)^  stack:\s*(\S+)' -and $Matches[1] -notin 'system', 'gvisor', 'mixed') { Set-TunKey $cfg 'stack' 'gvisor' }
    Set-TunKey $cfg 'auto-route' 'true'
    Set-TunKey $cfg 'strict-route' 'true'
    Set-TunList $cfg 'dns-hijack' @('any:53', 'tcp://any:53')
    Set-TunKey $cfg 'auto-detect-interface' $(if ($DualExit -eq 'all') { 'false' } else { 'true' })
    Write-Text $cfgPath (($cfg -join "`n") + "`n")

    # verge.yaml：关 DNS 覆写、关系统代理
    $vPath = "$VergeDir\verge.yaml"
    $v = [System.Collections.Generic.List[string]]([System.IO.File]::ReadAllLines($vPath, [System.Text.Encoding]::UTF8))
    Set-TopKey $v 'enable_dns_settings' 'false'
    Set-TopKey $v 'enable_system_proxy' 'false'
    Write-Text $vPath (($v -join "`n") + "`n")

    # 全局扩展覆写配置：整个文件会被替换，原来有别的内容时提醒一下
    $mergePath = "$VergeDir\profiles\Merge.yaml"
    if ((Test-Path $mergePath) -and @((Read-Text $mergePath) -split "`n" | Where-Object { $_ -match '\S' -and $_ -notmatch '^\s*#' -and $_ -notmatch '^(profile:|  store-selected:|  store-fake-ip:|interface-name:)' }).Count) {
        Say "注意：原来的全局扩展覆写配置里有别的内容，已备份到 $backup\profiles，需要的话手动合并回去。" 'Yellow'
    }
    $merge = "# 由 Setup-ClashAI.ps1 生成（原文件已备份）`nprofile:`n  store-selected: true`n  store-fake-ip: true`n"
    if ($DualExit -ne 'no') { $merge += "# 双出口的设置（-Verify 读这一行，别改）`n# setup-clash-ai dual-exit: mode=$DualExit; clash=$ClashAdapter; default=$DefaultAdapter`n" }
    if ($DualExit -eq 'all') { $merge += "# 双出口 all：Clash 的所有出站都从这块网卡出去`ninterface-name: $ClashAdapter`n" }
    Write-Text "$VergeDir\profiles\Merge.yaml" $merge
    $gs = "$VergeDir\profiles\Script.js"
    if ((Test-Path $gs) -and ((Read-Text $gs) -notmatch '^\s*//[^\n]*\n\s*function main\(config, profileName\) \{\s*return config;\s*\}\s*$')) {
        Say '注意：全局扩展脚本（profiles\Script.js）不是默认内容，它可能改写规则或 DNS，请检查。' 'Yellow'
    }

    # 组合配置与安全直连：已有就原地更新，没有就新建，并将「组合配置」设为当前配置
    $pPath = "$VergeDir\profiles.yaml"
    $plines = [System.Collections.Generic.List[string]]([System.IO.File]::ReadAllLines($pPath, [System.Text.Encoding]::UTF8))
    $chars = 'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789'.ToCharArray()
    $allSubs = @(Get-Subscriptions)
    $existing = $allSubs | Where-Object { $_.Type -eq 'local' -and $_.File -and (Test-Path "$VergeDir\profiles\$($_.File)") -and ((Read-Text "$VergeDir\profiles\$($_.File)").StartsWith($ProfileMarker)) } | Select-Object -First 1
    if ($existing) {
        $uid = $existing.Uid; $file = $existing.File
        Copy-Item "$VergeDir\profiles\$file" "$backup\profiles" -Force
        Say "更新已有的组合配置（$file）"
    } else {
        $uid = 'L' + (-join (1..11 | ForEach-Object { $chars | Get-Random }))
        $file = "$uid.yaml"
        $item = @("- uid: $uid", '  type: local', "  name: $ProfileName", "  file: $file", '  desc: 由 Setup-ClashAI.ps1 生成', "  updated: $([DateTimeOffset]::UtcNow.ToUnixTimeSeconds())")
        $itemsAt = $plines.IndexOf('items:')
        if ($itemsAt -lt 0) { $plines.Add('items:'); $itemsAt = $plines.Count - 1 }
        $insertAt = $plines.Count
        for ($i = $itemsAt + 1; $i -lt $plines.Count; $i++) { if ($plines[$i] -match '^[A-Za-z_]+:') { $insertAt = $i; break } }
        $plines.InsertRange($insertAt, [string[]]$item)
        Say "新建组合配置（$file）"
    }
    Write-Text "$VergeDir\profiles\$file" $profileText

    $existingSafe = $allSubs | Where-Object { $_.Type -eq 'local' -and $_.File -and (Test-Path "$VergeDir\profiles\$($_.File)") -and ((Read-Text "$VergeDir\profiles\$($_.File)").StartsWith($SafeDirectMarker)) } | Select-Object -First 1
    if ($existingSafe) {
        $safeUid = $existingSafe.Uid; $safeFile = $existingSafe.File
        Copy-Item "$VergeDir\profiles\$safeFile" "$backup\profiles" -Force
        Say "更新已有的安全直连配置（$safeFile）"
    } else {
        do { $safeUid = 'L' + (-join (1..11 | ForEach-Object { $chars | Get-Random })) } while ($safeUid -eq $uid)
        $safeFile = "$safeUid.yaml"
        $safeItem = @("- uid: $safeUid", '  type: local', "  name: $SafeDirectName", "  file: $safeFile", '  desc: 纯直连且封死 AI / KYC / Google（保持规则模式与 TUN 开启）', "  updated: $([DateTimeOffset]::UtcNow.ToUnixTimeSeconds())")
        $itemsAt = $plines.IndexOf('items:')
        if ($itemsAt -lt 0) { $plines.Add('items:'); $itemsAt = $plines.Count - 1 }
        $insertAt = $plines.Count
        for ($i = $itemsAt + 1; $i -lt $plines.Count; $i++) { if ($plines[$i] -match '^[A-Za-z_]+:') { $insertAt = $i; break } }
        $plines.InsertRange($insertAt, [string[]]$safeItem)
        Say "新建安全直连配置（$safeFile）"
    }
    Write-Text "$VergeDir\profiles\$safeFile" $safeProfileText

    $cur = -1; for ($i = 0; $i -lt $plines.Count; $i++) { if ($plines[$i] -match '^current:') { $cur = $i; break } }
    if ($cur -ge 0) { $plines[$cur] = "current: $uid" } else { $plines.Insert(0, "current: $uid") }
    Write-Text $pPath (($plines -join "`n") + "`n")

    if ($script:ReopenClash) {
        Invoke-ReopenClash
        if (Get-Process -Name 'clash-verge' -ErrorAction SilentlyContinue) {
            Say '  等 Clash Verge 加载组合配置…'
            for ($w = 0; $w -lt 30; $w++) {
                if (Get-MihomoGroupNow 'AI') { break }
                Start-Sleep -Seconds 1
            }
        }
    }

    $tunDev = Select-String -LiteralPath $cfgPath -Pattern '^  device:\s*(\S+)' | Select-Object -First 1
    $tunAdapterName = if ($tunDev) { $tunDev.Matches[0].Groups[1].Value } else { 'Mihomo' }
    $tunNow = Get-NetAdapter -Name $tunAdapterName -ErrorAction SilentlyContinue

    Say ''
    Say '=== 配置完成，接下来请手动做三件事 ===' 'Green'
    if (-not $ClashDir -and (Get-MihomoGroupNow 'AI')) { Say '  1. Clash Verge 已经在用「组合配置」。' }
    elseif (-not $ClashDir -and (Get-Process -Name 'clash-verge' -ErrorAction SilentlyContinue)) { Say '  1. Clash Verge 在运行：到「订阅」页确认「组合配置」是当前配置（没有的话点一下它）。' }
    else { Say '  1. 打开 Clash Verge（会自动启用「组合配置」）。' }
    Say '  2. 马上到「代理」页，在 AI 组里选一个节点（AI 组默认是「拒绝」，不选的话 AI 与 Google 全系都连不上）。'
    Say '     「其他」组选日常代理节点即可（Google / Gemini 与 Cloudflare 验证码已归入 AI 组，「其他」组选低倍率或香港节点也不影响 AI）。'
    if (-not $ClashDir -and $tunNow -and $tunNow.Status -eq 'Up') { Say '  3. 确认首页的「虚拟网卡模式」（TUN）开着（现在是开的）。' }
    else { Say '  3. 回首页打开「虚拟网卡模式」（TUN；第一次会要求安装服务）。' }
    Say '     不使用代理时，在托盘或「订阅」页点一下「安全直连」（保持「规则」模式与 TUN 开启，勿切首页的「直连」模式），即可直连上网并封死 AI / KYC / Google 防泄露。'
    Say '     日后在 Clash Verge 更新了机场订阅时，运行  powershell -ExecutionPolicy Bypass -File .\Setup-ClashAI.ps1 -UpdateNodes  即可同步新节点。'
    Say "  然后运行  powershell -ExecutionPolicy Bypass -File .\Setup-ClashAI.ps1 -Verify  检查。"
    Say "  浏览器也要关掉 HTTP/3（chrome://flags/#enable-quic → Disabled）和安全 DNS，不然会出现切任何节点都卡或绕过分流。" 'Yellow'
    Say "  恢复原样：退出 Clash Verge，把 $backup 里的文件拷回 $VergeDir（网卡原来的跃点数和 IPv6 设置记在同目录的两个 json 里；恢复 IPv6 用 Enable-NetAdapterBinding -Name '网卡名' -ComponentID ms_tcpip6）。"
    Pause-End
} catch {
    Invoke-ReopenClash
    Say ''
    Say "出错：$($_.Exception.Message)" 'Red'
    Say ("位置：第 {0} 行  {1}" -f $_.InvocationInfo.ScriptLineNumber, $_.InvocationInfo.Line.Trim()) 'DarkGray'
    Pause-End
    exit 1
} finally {
    Invoke-ReopenClash
    try { [Console]::OutputEncoding = $OldOutputEncoding } catch {}
}
