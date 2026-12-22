# kitchen_run.ps1 - HSR 4.7 "歡鬧廚房" driver: event hub -> start shift -> kitchen_bot.py -> result -> story -> hub, repeated.
# Usage: .\kitchen_run.ps1 [-Stages 3] [-Berry 2] [-MaxRetry 2] [-Coop] [-Display primary] [-AgentId hsr_kitchen]
# Params:
#   -Stages   : number of shifts to run (default 3)
#   -Berry    : berry clicks per parfait before max upgrade (default 2)
#   -MaxRetry : retries per failed shift (default 2)
#   -Coop     : allow 4-2 / 4-3 co-op mode (sets daemon user lock to 100 ms, restored in finally;
#               if killed abnormally bypassing finally, run: run_in_session1.ps1 -Batch "__reload_config")
#   -Display  : target monitor for Display Lease & commands (default primary)
#   -AgentId  : agent identifier for Display Lease & snapshots (default hsr_kitchen)
# Exit codes:
#   0  = done
#   3  = DAEMON_OUTDATED (run_in_session1.ps1 -Daemon restart)
#   4  = special-customer tutorial (needs a human/agent look)
#   5  = hub offers 「進入劇情」 / no 「開始營業」 / story loop
#   6  = repeated shift failure (MaxRetry exhausted)
#   7  = post-shift story did not return to event hub
#   8  = 5h usage quota reached limit (usage_guard.ps1, default 95%)
#   9  = ABORTED_BY_USER
#   10 = co-op stage reached (4-2 / 4-3) without -Coop
#   11 = DISPLAY_LEASE_DENIED / lease conflict during shift
param(
    [int]$Stages = 3,
    [int]$Berry = 2,
    [int]$MaxRetry = 2,
    [switch]$Coop,
    [string]$Display = 'primary',
    [string]$AgentId = 'hsr_kitchen'
)
$ErrorActionPreference = 'Stop'
$root = Resolve-Path (Join-Path $PSScriptRoot '..\..')
$cu = Join-Path $root 'run_in_session1.ps1'
$py = Join-Path $root '.venv\Scripts\python.exe'
$bot = Join-Path $PSScriptRoot 'kitchen_bot.py'
$story = Join-Path $PSScriptRoot 'hsr_story.ps1'
. (Join-Path $PSScriptRoot '..\_common.ps1')

$leaseCfg = Get-CULeaseConfig $root
$leaseAcquired = $false

function Invoke-Cu([string[]]$steps) {
    if (Test-CUAborted $root) { Write-Output 'ABORTED_BY_USER'; exit 9 }
    $o = & $cu -AgentId $AgentId -Display $Display -Batch @steps 2>&1 | Out-String
    $ec = $LASTEXITCODE
    if ($o -match 'ABORTED_BY_USER' -or $ec -eq 2 -or (Test-CUAborted $root)) {
        Write-Output 'ABORTED_BY_USER'
        exit 9
    }
    if ($o -match 'DAEMON_OUTDATED' -or $ec -eq 3) {
        Write-Output $o.Trim()
        exit 3
    }
    return $o
}
function Get-HsrWindowTitle {
    $w = Invoke-Cu @('windows')
    if ($w -match '崩壞:星穹鐵道') { return '崩壞:星穹鐵道' }
    if ($w -match 'Star Rail') { return 'Star Rail' }
    return ''
}
function Test-Usage {
    $g = & (Join-Path $root 'usage_guard.ps1') -Limit 95
    if ($LASTEXITCODE -eq 3) { Write-Output "USAGE_LIMIT $g"; exit 8 }
    if ($LASTEXITCODE -eq 2) { Write-Host "USAGE_UNKNOWN (95% cap not enforced) $g" }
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
    $extra = @(if ($script:NeedRestock) { '--restock' } else { '--no-restock' })
    $o = & $py $bot --berry $script:Berry --max-sec 170 --agent-id $AgentId --display $Display @extra 2>&1 | Out-String
    if ($LASTEXITCODE -eq 9) { Write-Output 'ABORTED_BY_USER'; exit 9 }
    if ($LASTEXITCODE -eq 3) { Write-Output ($o.Trim()); exit 3 }
    if ($LASTEXITCODE -eq 11) { Write-Output ($o.Trim()); exit 11 }
    Start-Sleep -Seconds 2
    $r = Invoke-Cu @("ocr -Rect '500,60,920,700'")
    $score = ([regex]::Match($r, '"(\d+/\d+)"')).Groups[1].Value
    if ($r -match '挑戰成功') { return "OK $score" }
    if ($r -match '挑戰失敗|挑戦') { return "FAIL $score" }
    return "UNKNOWN $score"
}

function Get-DefaultLockMs {
    $loader = Join-Path $root 'cu_config.ps1'
    if (Test-Path -LiteralPath $loader) {
        try {
            . $loader
            $c = Get-CUConfig $root
            if ($null -ne $c -and $null -ne $c.preempt -and $null -ne $c.preempt.lock_duration_ms) {
                return [int]$c.preempt.lock_duration_ms
            }
        } catch {}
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
$script:NeedRestock = $true
function Get-Tokens([string]$o) {
    [regex]::Matches($o, '"([^"]+)" @ \((\d+),(\d+)\)') | ForEach-Object { [pscustomobject]@{ T = $_.Groups[1].Value; X = [int]$_.Groups[2].Value; Y = [int]$_.Groups[3].Value } }
}
function Invoke-Upgrades {
    # one OCR of the 店鋪升級 page: label prices sit at y>650; coins top-right. Only affordable items are clicked.
    $openOut = Invoke-Cu @('click -X 1270 -Y 760', 'wait -Ms 2500')
    if ($openOut -match '(?m)^ERROR:') {
        Write-Warning "Invoke-Upgrades: failed to open upgrade page: $($openOut.Trim())"
        return
    }
    $bought = 0
    for ($pass = 0; $pass -lt 8; $pass++) {
        $ocrOut = Invoke-Cu @("ocr -Rect '0,0,1920,1080'")
        if ($ocrOut -match '(?m)^ERROR:') {
            Write-Warning "Invoke-Upgrades: OCR error, aborting upgrades: $($ocrOut.Trim())"
            break
        }
        $tk = Get-Tokens $ocrOut
        $coinTok = $tk | Where-Object { $_.Y -lt 110 -and $_.X -gt 1550 -and $_.T -match '^\d+$' } | Select-Object -First 1
        $coins = if ($coinTok) { [int]$coinTok.T } else { 0 }
        $prices = $tk | Where-Object { $_.Y -gt 650 -and $_.T -match '^\d{3,6}$' -and [int]$_.T -le $coins } | Sort-Object { [int]$_.T }
        $rest = $tk | Where-Object { $_.X -gt 1550 -and $_.Y -gt 680 -and $_.Y -lt 770 -and $_.T -match 'Lv\.?(\d)' } | Select-Object -First 1
        if ($rest -and $rest.T -match 'Lv\.?(\d)') { $script:NeedRestock = ([int]$Matches[1] -lt 3) }
        $berryMax = @($tk | Where-Object { $_.Y -gt 940 -and $_.X -gt 1400 -and $_.T -match '已滿級' }).Count -ge 1
        $script:Berry = if ($berryMax) { 1 } else { 2 }
        if (-not $prices) { break }
        $pz = $prices | Select-Object -First 1
        $p = Invoke-Cu @("click -X $($pz.X) -Y $($pz.Y)", 'wait -Ms 1300', "ocr -Rect '540,130,840,460'")
        if ($p -match '(?m)^ERROR:') {
            Write-Warning "Invoke-Upgrades: item click/OCR error: $($p.Trim())"
            break
        }
        $name = ([regex]::Match($p, '"([^"]+)" @')).Groups[1].Value
        if ($p -match '升級"') {
            $buyOut = Invoke-Cu @('click -X 1010 -Y 535', 'wait -Ms 2500')
            if ($buyOut -match '(?m)^ERROR:') {
                Write-Warning "Invoke-Upgrades: confirm click error: $($buyOut.Trim())"
                break
            }
            Write-Output "  upgrade: $name ($($pz.T))"; $bought++
        }
        $escOut = Invoke-Cu @('key -Keys escape', 'wait -Ms 900')
        if ($escOut -match '(?m)^ERROR:') {
            Write-Warning "Invoke-Upgrades: escape error: $($escOut.Trim())"
            break
        }
        $chkOut = Invoke-Cu @("ocr -Rect '1600,40,200,50'")
        if ($chkOut -match '(?m)^ERROR:') {
            Write-Warning "Invoke-Upgrades: upgrade-page OCR error: $($chkOut.Trim())"
            break
        }
        if ($chkOut -notmatch '"\d+"') {
            $reopenOut = Invoke-Cu @('click -X 1270 -Y 760', 'wait -Ms 2500')
            if ($reopenOut -match '(?m)^ERROR:') {
                Write-Warning "Invoke-Upgrades: reopen upgrade page error: $($reopenOut.Trim())"
                break
            }
        }
    }
    Write-Output "  upgrades bought: $bought | coins left: $coins | berry clicks: $script:Berry | manual restock: $script:NeedRestock"
    $exitOut = Invoke-Cu @('key -Keys escape', 'wait -Ms 2000')   # back to hub
    if ($exitOut -match '(?m)^ERROR:') {
        Write-Warning "Invoke-Upgrades: exit escape error: $($exitOut.Trim())"
    }
}
$script:Berry = $Berry
$storyRuns = 0
try {
    $winTitle = Get-HsrWindowTitle
    $leaseAcquired = Enter-CUScriptSession -RunnerPath $cu -AgentId $AgentId -Display $Display -WindowQuery $winTitle -RepoRoot $root -TtlSec $leaseCfg.TtlSec

    for ($i = 1; $i -le $Stages; $i++) {
        Renew-CUScriptSession -RunnerPath $cu -AgentId $AgentId -Display $Display -TtlSec $leaseCfg.TtlSec -MinIntervalSec $leaseCfg.RenewIntervalSec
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
            & $story -MaxSec 400 -Display $Display -AgentId $AgentId -NoLease | Out-Null
            $code = $LASTEXITCODE
            if ($code -eq 9) { exit 9 }
            if ($code -eq 11) { Write-Output 'ERROR: DAEMON_OUTDATED'; exit 3 }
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
        & $story -MaxSec 150 -Display $Display -AgentId $AgentId -NoLease | Out-Null
        $code = $LASTEXITCODE
        if ($code -eq 9) { exit 9 }
        if ($code -eq 11) { Write-Output 'ERROR: DAEMON_OUTDATED'; exit 3 }
        if ($code -ne 3) { Write-Output "story ended with code $code (not hub)"; exit 7 }
    }
    Write-Output 'DONE'
} catch {
    if ($_.Exception.Message -like '*ABORTED_BY_USER*') { Write-Output 'ABORTED_BY_USER'; exit 9 }
    if ($_.Exception.Message -like '*DAEMON_OUTDATED*') { Write-Output $_.Exception.Message; exit 3 }
    throw
} finally {
    # Note: if this process is killed abnormally bypassing finally while -Coop is active,
    # run `run_in_session1.ps1 -Batch "__reload_config"` to restore the daemon user lock.
    if ($lockSet) { Set-CoopLock $false }
    if ($leaseAcquired) { Exit-CUScriptSession -RunnerPath $cu -AgentId $AgentId -Display $Display }
}
exit 0
