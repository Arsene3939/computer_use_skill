# kitchen_run.ps1 - HSR 4.7 "歡鬧廚房" driver: event hub -> start shift -> kitchen_bot.py -> result -> story -> hub, repeated.
# Usage: .\kitchen_run.ps1 [-Stages 3] [-Berry 2] [-MaxRetry 2]
# Stops (exit 4) when the next shift has a special-customer tutorial (needs a human/agent look),
# 8 = Claude 5h usage >= 95% (usage_guard.ps1), when the hub offers 「進入劇情」 instead of 「開始營業」 (exit 5), or on repeated failure (exit 6). 9 = ABORTED_BY_USER.
param([int]$Stages = 3, [int]$Berry = 2, [int]$MaxRetry = 2, [switch]$Coop)
# Co-op stages (4-2 / 4-3: too hard solo): without -Coop the driver stops (exit 10) so the agent can ask the user
# to play along; with -Coop it sets the daemon user lock to 100 ms and restores the config default on exit.
$ErrorActionPreference = 'Stop'
$root = Resolve-Path (Join-Path $PSScriptRoot '..\..')
$cu = Join-Path $root 'run_in_session1.ps1'
$py = Join-Path $root '.venv\Scripts\python.exe'
$bot = Join-Path $PSScriptRoot 'kitchen_bot.py'
$story = Join-Path $PSScriptRoot 'hsr_story.ps1'

function Invoke-Cu([string[]]$steps) {
    $o = & $cu -Batch @steps 2>&1 | Out-String
    if ($o -match 'ABORTED_BY_USER') { Write-Output 'ABORTED_BY_USER'; exit 9 }
    return $o
}
function Test-Usage {
    $g = & (Join-Path $root 'usage_guard.ps1') -Limit 95
    if ($LASTEXITCODE -eq 3) { Write-Output "USAGE_LIMIT $g"; exit 8 }
}
function Invoke-Shift {
    Test-Usage
    for ($k = 0; $k -lt 6; $k++) {   # chapter 4+: friend-visit intro dialog before the shift starts
        $t = Invoke-Cu @("ocr -Rect '300,150,1400,450'")
        if ($t -match '揭秘|教學|說明') {   # recipe/tutorial card: page right, then 關閉
            Invoke-Cu @('click -X 1840 -Y 510', 'wait -Ms 800', 'click -X 1840 -Y 510', 'wait -Ms 800', 'click -X 1840 -Y 510', 'wait -Ms 800', 'click -X 960 -Y 888', 'wait -Ms 2000') | Out-Null
            continue
        }
        if ($t -notmatch '[\u4e00-\u9fff]{4,}') { break }
        Invoke-Cu @('click -X 960 -Y 250', 'wait -Ms 1500') | Out-Null
    }
    $extra = @(); if ($script:NeedRestock) { $extra += '--restock' }
    $o = & $py $bot --berry $script:Berry --max-sec 170 @extra 2>&1 | Out-String
    if ($LASTEXITCODE -eq 9) { Write-Output 'ABORTED_BY_USER'; exit 9 }
    Start-Sleep -Seconds 2
    $r = Invoke-Cu @("ocr -Rect '500,60,920,700'")
    $score = ([regex]::Match($r, '"(\d+/\d+)"')).Groups[1].Value
    if ($r -match '挑戰成功') { return "OK $score" }
    if ($r -match '挑戰失敗|挑戦') { return "FAIL $score" }
    return "UNKNOWN $score"
}

function Get-DefaultLockMs {
    foreach ($f in @((Join-Path $root 'local\config.json'), (Join-Path $root 'config.json'))) {
        if (Test-Path $f) { $c = Get-Content -Raw -Encoding UTF8 $f | ConvertFrom-Json; if ($null -ne $c.preempt.lock_duration_ms) { return [int]$c.preempt.lock_duration_ms } }
    }
    return 1500
}
$lockSet = $false
function Set-CoopLock([bool]$on) {
    $ms = if ($on) { 100 } else { Get-DefaultLockMs }
    Invoke-Cu @("__preempt_config -Ms $ms") | Out-Null
    $script:lockSet = $on
    Write-Output "user lock -> $ms ms"
}
# --- shop upgrades: buy everything affordable in priority order (upgrade page opened from the hub) ---
$script:NeedRestock = $false
$Upgrades = @(   # name, label click point on the 店鋪升級 page
    @('垃圾糕', 1700, 726), @('草莓', 1500, 970), @('藍莓', 1700, 970), @('冰淇淋機', 160, 970), @('插牌', 1220, 970),
    @('鯛魚燒', 290, 738), @('餐盤', 730, 970), @('油豆腐', 1420, 726), @('冰淇淋盤', 420, 970))
function Get-Coins { $c = Invoke-Cu @("ocr -Rect '1600,40,200,50'"); $m = [regex]::Match($c, '"(\d+)"'); if ($m.Success) { [int]$m.Groups[1].Value } else { 0 } }
function Get-Tokens([string]$o) {
    [regex]::Matches($o, '"([^"]+)" @ \((\d+),(\d+)\)') | ForEach-Object { [pscustomobject]@{ T = $_.Groups[1].Value; X = [int]$_.Groups[2].Value; Y = [int]$_.Groups[3].Value } }
}
function Invoke-Upgrades {
    # one OCR of the 店鋪升級 page: label prices sit at y>650; coins top-right. Only affordable items are clicked.
    Invoke-Cu @('click -X 1270 -Y 760', 'wait -Ms 2500') | Out-Null
    $bought = 0
    for ($pass = 0; $pass -lt 8; $pass++) {
        $tk = Get-Tokens (Invoke-Cu @("ocr -Rect '0,0,1920,1080'"))
        $coinTok = $tk | Where-Object { $_.Y -lt 110 -and $_.X -gt 1550 -and $_.T -match '^\d+$' } | Select-Object -First 1
        $coins = if ($coinTok) { [int]$coinTok.T } else { 0 }
        $prices = $tk | Where-Object { $_.Y -gt 650 -and $_.T -match '^\d{3,6}$' -and [int]$_.T -le $coins } | Sort-Object { [int]$_.T }
        $rest = $tk | Where-Object { $_.X -gt 1550 -and $_.Y -gt 680 -and $_.Y -lt 770 -and $_.T -match 'Lv\.?(\d)' } | Select-Object -First 1
        if ($rest -and $rest.T -match 'Lv\.?(\d)') { $script:NeedRestock = ([int]$Matches[1] -lt 2) }
        $berryMax = @($tk | Where-Object { $_.Y -gt 940 -and $_.X -gt 1400 -and $_.T -match '已滿級' }).Count -ge 1
        $script:Berry = if ($berryMax) { 1 } else { 2 }
        if (-not $prices) { break }
        $pz = $prices | Select-Object -First 1
        $p = Invoke-Cu @("click -X $($pz.X) -Y $($pz.Y)", 'wait -Ms 1300', "ocr -Rect '540,130,840,460'")
        $name = ([regex]::Match($p, '"([^"]+)" @')).Groups[1].Value
        if ($p -match '升級"') {
            Invoke-Cu @('click -X 1010 -Y 535', 'wait -Ms 2500') | Out-Null
            Write-Output "  upgrade: $name ($($pz.T))"; $bought++
            if ($name -match '垃圾糕') { $script:NeedRestock = $false }
        }
        Invoke-Cu @('key -Keys escape', 'wait -Ms 900') | Out-Null
        if ((Invoke-Cu @("ocr -Rect '1600,40,200,50'")) -notmatch '"\d+"') { Invoke-Cu @('click -X 1270 -Y 760', 'wait -Ms 2500') | Out-Null }
    }
    Write-Output "  upgrades bought: $bought | coins left: $coins | berry clicks: $script:Berry | manual restock: $script:NeedRestock"
    Invoke-Cu @('key -Keys escape', 'wait -Ms 2000') | Out-Null   # back to hub
}
$script:Berry = $Berry
$storyRuns = 0
try {
for ($i = 1; $i -le $Stages; $i++) {
    $h = Invoke-Cu @("ocr -Rect '1180,160,740,700'")
    $goals = (([regex]::Matches($h, '"([^"]+)" @')) | ForEach-Object { $_.Groups[1].Value }) -join ' '
    Write-Output "hub: $goals"
    $ug = [regex]::Match($h, '完成店鋪升級"[^\n]*\n[^"]*"(\d+)/(\d+)"')
    $ugTodo = $ug.Success -and [int]$ug.Groups[1].Value -lt [int]$ug.Groups[2].Value
    if ($ugTodo -or ($h -match '開始營業' -and ($i -eq 1 -or $h -match '"!" @ \(1[34]\d\d,6\d\d\)'))) {   # upgrade goal open / red dot
        Invoke-Upgrades
        $h = Invoke-Cu @("ocr -Rect '1180,160,740,700'")
    }
    if ($h -match '進入劇情') {   # chapter goals done -> play the chapter story, then back to hub
        Write-Output 'hub: entering chapter story'
        Invoke-Cu @('click -X 1620 -Y 760', 'wait -Ms 3000') | Out-Null
        & $story -MaxSec 400 | Out-Null
        $code = $LASTEXITCODE
        if ($code -eq 9) { exit 9 }
        if ($code -eq 2) { Write-Output 'STORY_LED_TO_KITCHEN_TUTORIAL'; exit 4 }
        if ($code -ne 3) { Write-Output "chapter story ended with code $code (not hub)"; exit 5 }
        if (++$storyRuns -gt 3) { Write-Output "STORY_LOOP"; exit 5 }
        $i--; continue
    }
    $ch = [regex]::Match($h, '第(\d+)話'); $pr = [regex]::Match($h, '(\d+)/(\d+)')
    $coopStage = $ch.Success -and [int]$ch.Groups[1].Value -eq 4 -and $pr.Success -and [int]$pr.Groups[1].Value -ge 1
    if ($coopStage -and -not $Coop) { Write-Output 'COOP_STAGE: 4-2/4-3 need the user to play along (rerun with -Coop)'; exit 10 }
    if ($coopStage -and -not $lockSet) { Set-CoopLock $true }
    if ($h -notmatch '開始營業') {   # maybe already on the stage-select screen
        $s = Invoke-Cu @("ocr -Rect '400,100,1100,700'")
        if ($s -notmatch '目標營業額') { Write-Output 'HUB_NO_START_BUTTON (event finished or unexpected screen)'; exit 5 }
    }
    else { $s = Invoke-Cu @('click -X 1620 -Y 760', 'wait -Ms 2500', "ocr -Rect '400,100,1100,700'") }
    if ($s -match '直接經營') {   # "目前仍有可升級的裝置" prompt: tick don't-ask-again, then start anyway
        $s = Invoke-Cu @("click_text -Text '本階段不再提示'", 'wait -Ms 500', "click_text -Text '直接經營'", 'wait -Ms 2500', "ocr -Rect '400,100,1100,700'")
    }
    $sel = (([regex]::Matches($s, '"([^"]+)" @')) | ForEach-Object { $_.Groups[1].Value }) -join ' '
    Write-Output "stage select: $sel"
    Invoke-Cu @('click -X 964 -Y 924', 'wait -Ms 2500') | Out-Null
    $res = Invoke-Shift
    $retry = 0
    while ($res -notlike 'OK*' -and $retry -lt $MaxRetry) {
        Write-Output "  shift: $res -> retry"
        Invoke-Cu @('click -X 1168 -Y 972', 'wait -Ms 2500') | Out-Null
        $res = Invoke-Shift; $retry++
    }
    Write-Output "  shift: $res"
    if ($res -notlike 'OK*') { exit 6 }
    Invoke-Cu @('click -X 960 -Y 975', 'wait -Ms 3000') | Out-Null
    & $story -MaxSec 150 | Out-Null
    $code = $LASTEXITCODE
    if ($code -eq 9) { exit 9 }
    if ($code -ne 3) { Write-Output "story ended with code $code (not hub)"; exit 7 }
}
Write-Output 'DONE'
} finally {
    if ($lockSet) { Set-CoopLock $false }
}
exit 0
