# hsr_story.ps1 - auto-advance / skip HSR story dialogs until back in the overworld.
# Usage: .\hsr_story.ps1 [-MaxSec 300] [-OptionIndex 0] [-OverworldConfirm 2] [-Display primary] [-AgentId hsr_story] [-NoLease]
# Exit codes:
#   0  = overworld reached
#   1  = timeout / stuck (screenshot to judge)
#   2  = kitchen minigame (4.7 event)
#   3  = EVENT_HUB (4.7 event hub)
#   9  = ABORTED_BY_USER
#   11 = DAEMON_OUTDATED (run_in_session1.ps1 -Daemon restart; code 3 is reserved for EVENT_HUB)
param(
    [int]$MaxSec = 300,
    [int]$OptionIndex = 0,
    [int]$OverworldConfirm = 2,
    [string]$Display = 'primary',
    [string]$AgentId = 'hsr_story',
    [switch]$NoLease
)
$ErrorActionPreference = 'Stop'
$root = Resolve-Path (Join-Path $PSScriptRoot '..\..')
$cu = Join-Path $root 'run_in_session1.ps1'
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
        exit 11
    }
    return $o
}
function Get-HsrWindowTitle {
    $w = Invoke-Cu @('windows')
    if ($w -match '崩壞:星穹鐵道') { return '崩壞:星穹鐵道' }
    if ($w -match 'Star Rail') { return 'Star Rail' }
    return ''
}
function Get-Lines([string]$o) {
    $r = @()
    foreach ($m in [regex]::Matches($o, '"(.*)" @ \((\d+),(\d+)\)')) {
        $r += [pscustomobject]@{ T = $m.Groups[1].Value; X = [int]$m.Groups[2].Value; Y = [int]$m.Groups[3].Value }
    }
    return $r
}

try {
    if (-not $NoLease) {
        $winTitle = Get-HsrWindowTitle
        $leaseAcquired = Enter-CUScriptSession -RunnerPath $cu -AgentId $AgentId -Display $Display -WindowQuery $winTitle -RepoRoot $root -TtlSec $leaseCfg.TtlSec
    }

    $t0 = Get-Date; $ow = 0; $n = 0; $lastAct = ''
    while (((Get-Date) - $t0).TotalSeconds -lt $MaxSec) {
        if (-not $NoLease -and $leaseAcquired) {
            Renew-CUScriptSession -RunnerPath $cu -AgentId $AgentId -Display $Display -TtlSec $leaseCfg.TtlSec -MinIntervalSec $leaseCfg.RenewIntervalSec
        }
        $n++
        $L = Get-Lines (Invoke-Cu @('ocr'))
        $all = ($L | ForEach-Object { $_.T }) -join '|'
        $act = ''
        if ($all -match '去「(補貨|製作)」|長按攪拌') { Write-Output "MINIGAME (kitchen) after $n iters"; exit 2 }
        if ($all -match '開店酬勞' -and $all -notmatch '進度提升') { Write-Output "EVENT_HUB after $n iters"; exit 3 }
        if ($all -match '塗抹繪製') {
            $pts = @(); for ($y = 400; $y -le 680; $y += 40) { $pts += "420,$y"; $pts += "1500,$y" }
            Invoke-Cu @("path -Points '$($pts -join ';')'", 'wait -Ms 2000') | Out-Null; $ow = 0; $lastAct = 'smear'; Write-Output 'smear comic'; continue
        }
        if ($all -match '神人評論') {   # review-reply minigame: pick first reply, then 返回
            $back = $L | Where-Object { $_.T -eq '返回' -and $_.Y -gt 800 } | Select-Object -First 1
            if ($back) { Invoke-Cu @("click -X $($back.X) -Y $($back.Y)", 'wait -Ms 2000') | Out-Null; Write-Output 'review: back' }
            else { Invoke-Cu @('click -X 1420 -Y 808', 'wait -Ms 2500') | Out-Null; Write-Output 'review: reply 1' }
            $ow = 0; continue
        }
        $done = $L | Where-Object { $_.T -match '^(完成|繼續)$' -and $_.Y -gt 850 } | Select-Object -First 1
        if ($done) { Invoke-Cu @("click -X $($done.X) -Y $($done.Y)", 'wait -Ms 2000') | Out-Null; $ow = 0; Write-Output "click $($done.T)"; continue }
        if ($all -match '是否跳過') { $act = 'confirm-skip'; Invoke-Cu @('click -X 1168 -Y 672', 'wait -Ms 1200') | Out-Null }
        elseif ($L | Where-Object { $_.T -match '^Enter$' -and $_.X -lt 250 -and $_.Y -gt 900 }) {
            $ow++
            if ($ow -ge $OverworldConfirm) { Write-Output "OVERWORLD after $n iters, $([int]((Get-Date)-$t0).TotalSeconds)s"; exit 0 }
            Invoke-Cu @('wait -Ms 1500') | Out-Null; continue
        }
        elseif ($all -match '(點擊|點選)(空白|任意)|進度提升') { $act = 'blank'; Invoke-Cu @('click -X 960 -Y 1000', 'wait -Ms 1000') | Out-Null }
        else {
            # dialog options: text lines on the right-middle area (not subtitles, not HUD)
            $opts = @($L | Where-Object { $_.X -ge 1150 -and $_.X -le 1700 -and $_.Y -ge 380 -and $_.Y -le 820 -and $_.T.Length -ge 2 } | Sort-Object Y)
            if ($opts.Count -ge 1 -and $opts.Count -le 6) {
                $i = [Math]::Min($OptionIndex, $opts.Count - 1); $o = $opts[$i]
                $act = "option '$($o.T)'"
                Invoke-Cu @("click -X $($o.X) -Y $($o.Y)", 'wait -Ms 1200') | Out-Null
            } else {
                $act = 'skip-btn'
                Invoke-Cu @('click -X 1460 -Y 60', 'wait -Ms 900') | Out-Null
                # if no skip confirm popped up, advance one line
                $c = Invoke-Cu @("ocr -Rect '600,350,720,300'")
                if ($c -match '是否跳過') { Invoke-Cu @('click -X 1168 -Y 672', 'wait -Ms 1200') | Out-Null; $act = 'skip' }
                else { Invoke-Cu @('click -X 960 -Y 900', 'wait -Ms 600') | Out-Null; $act = 'advance' }
            }
        }
        $ow = 0
        if ($act -ne $lastAct) { Write-Output ("[{0,3}s] {1}" -f [int]((Get-Date)-$t0).TotalSeconds, $act) }
        $lastAct = $act
    }
    Write-Output "TIMEOUT after $n iters"
    exit 1
} catch {
    if ($_.Exception.Message -like '*ABORTED_BY_USER*') { Write-Output 'ABORTED_BY_USER'; exit 9 }
    if ($_.Exception.Message -like '*DAEMON_OUTDATED*') { Write-Output $_.Exception.Message; exit 11 }
    throw
} finally {
    if ($leaseAcquired) { Exit-CUScriptSession -RunnerPath $cu -AgentId $AgentId -Display $Display }
}
