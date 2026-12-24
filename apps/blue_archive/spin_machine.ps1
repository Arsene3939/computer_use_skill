# spin_machine.ps1 - Spend all event tokens on a Blue Archive PC event gacha machine (e.g. カードデル) by
# clicking one fixed point (回す) with random delays. The same point also dismisses the result overlay.
# Open the machine page first, then:
#   powershell -ExecutionPolicy Bypass -File .\apps\blue_archive\spin_machine.ps1 -Window "BlueArchive" -Display 1
#
# Exit codes:
#   0  = tokens read back as 0
#   1  = -MaxClicks / -MaxSec reached, tokens left (NOT finished)
#   2  = safety stop: purchase / AP dialog, or Pyroxene count dropped
#   4  = not on the machine page (or window missing / not on -Display)
#   5  = token count did not drop for -StallClicks clicks
#   6  = other error
#   9  = ABORTED_BY_USER
#   11 = DAEMON_OUTDATED

param(
    [string]$Window = 'BlueArchive',
    [string]$Display = '1',
    [string]$AgentId = 'ba_spin',
    [string]$PageText = 'カードデル',   # page title, top-left
    [double]$RelX = 0.734,              # 回す button, relative to the window
    [double]$RelY = 0.826,
    [int]$MinDelayMs = 300,             # random wait after each click
    [int]$MaxDelayMs = 700,
    [int]$CheckEvery = 4,               # OCR every N clicks (every click once 3 tokens or fewer remain)
    [int]$StallClicks = 40,             # one draw takes about 5-8 clicks
    [int]$MaxClicks = 2000,
    [int]$MaxSec = 1800
)

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.Encoding]::UTF8
$root = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$cu = Join-Path $root 'run_in_session1.ps1'
. (Join-Path $PSScriptRoot '..\_common.ps1')
$leaseCfg = Get-CULeaseConfig $root
$leased = $false
$t0 = Get-Date
$clicks = 0; $tokens = $null; $startTokens = $null; $startGems = $null
$winEsc = $Window -replace "'", "''"

function Log([string]$msg) {
    [Console]::WriteLine(('[{0,4}s] {1}' -f [int]((Get-Date) - $t0).TotalSeconds, $msg))
}

function Finish([int]$code, [string]$msg) {
    $shot = "screenshots\ba_spin_end.jpg"
    try { $null = Invoke-CUBatch $cu @("screenshot -NoGrid -Scale 0.5 -Jpeg -Out $shot") $root 0 $Display $AgentId } catch {
        if ($_.Exception.Message -like '*ABORTED_BY_USER*') { throw }
    }
    Log "$msg | tokens $startTokens -> $tokens, clicks=$clicks, exit=$code, $shot"
    exit $code
}

# Run steps, then read the screen. Values are $null when hidden (the result card covers the token counter).
function Read-Screen([string[]]$steps = @()) {
    $o = Invoke-CUBatch $cu ($steps + @('windows', 'screen_size', 'ocr')) $root 0 $Display $AgentId
    if ($o -match '(?m)^ERROR:.*') { throw $Matches[0] }
    $s = [pscustomobject]@{ Ok = $false; Why = ''; X = 0; Y = 0; All = ''; Tokens = $null; Gems = $null; Reward = $false }

    $w = [regex]::Match($o, "(?m)^[* ] $([regex]::Escape($Window))\s+\S+\s+(?:normal|maximized)\s+\((-?\d+),(-?\d+)\)-\((-?\d+),(-?\d+)\)")
    if (-not $w.Success) { $s.Why = "window '$Window' not found or minimized"; return $s }
    $l, $t, $r, $b = 1..4 | ForEach-Object { [int]$w.Groups[$_].Value }
    $width = $r - $l; $height = $b - $t
    $s.X = [int]($l + $RelX * $width); $s.Y = [int]($t + $RelY * $height)
    $d = [regex]::Match($o, "display\s+$Display\s+[^:]+:\s*\((-?\d+),(-?\d+)\)-\((-?\d+),(-?\d+)\)")
    if ($d.Success) {   # never let 'activate' drag the game over from another monitor
        $dl, $dt, $dr, $db = 1..4 | ForEach-Object { [int]$d.Groups[$_].Value }
        if ($s.X -lt $dl -or $s.X -ge $dr -or $s.Y -lt $dt -or $s.Y -ge $db) { $s.Why = "window is not on display $Display"; return $s }
    }

    $texts = @(); $title = $false
    foreach ($m in [regex]::Matches($o, '"(.*)" @ \((-?\d+),(-?\d+)\)')) {
        $text = $m.Groups[1].Value
        $rx = ([int]$m.Groups[2].Value - $l) / $width; $ry = ([int]$m.Groups[3].Value - $t) / $height
        if ($rx -lt 0 -or $rx -gt 1 -or $ry -lt 0 -or $ry -gt 1) { continue }
        $texts += $text
        if ($ry -lt 0.07 -and $rx -lt 0.3 -and $text -match [regex]::Escape($PageText)) { $title = $true }
        if ($ry -lt 0.07 -and $rx -gt 0.70 -and $rx -lt 0.82 -and $text -match '^[\d,]+$') { $s.Gems = [int]($text -replace ',') }
        if ($rx -gt 0.56 -and $rx -lt 0.66 -and $ry -gt 0.25 -and $ry -lt 0.31 -and $text -match '^\d{1,5}$') { $s.Tokens = [int]$text }
        if ($text -match '報酬獲得') { $s.Reward = $true }
    }
    $s.All = $texts -join ' | '
    $s.Ok = $title
    if (-not $title) { $s.Why = "page title '$PageText' not visible" }
    return $s
}

function Assert-Safe($s) {
    if ($s.All -match '購入|購買|AP回復|回復AP|AP.?不足|青輝石|チャージ') { Finish 2 "SAFETY STOP: dialog on screen: $($s.All)" }
    if ($null -ne $s.Gems -and $null -ne $startGems -and $s.Gems -lt $startGems) {
        $again = Read-Screen @('wait -Ms 500')
        if ($null -eq $again.Gems -or $again.Gems -lt $startGems) { Finish 2 "SAFETY STOP: Pyroxene $startGems -> $($again.Gems)" }
    }
}

try {
    $null = Enter-CUScriptSession -RunnerPath $cu -AgentId $AgentId -Display $Display -RepoRoot $root -TtlSec $leaseCfg.TtlSec
    $leased = $true

    $s = Read-Screen
    Assert-Safe $s
    if (-not $s.Ok) { Finish 4 "NOT READY: $($s.Why)" }
    $startGems = $s.Gems
    if ($null -eq $startGems) { Finish 4 'NOT READY: cannot read the Pyroxene count' }
    $s2 = Read-Screen @('wait -Ms 300')
    if ($null -ne $s.Tokens -and $s.Tokens -eq $s2.Tokens) { $tokens = $startTokens = $s.Tokens }
    Log "start: tokens=$(if ($null -eq $tokens) { 'hidden' } else { $tokens }) pyroxene=$startGems click=($($s.X),$($s.Y))"

    $sinceDrop = 0
    while ($tokens -ne 0) {
        if ($clicks -ge $MaxClicks) { Finish 1 'LIMIT: MaxClicks reached, NOT finished' }
        if (((Get-Date) - $t0).TotalSeconds -ge $MaxSec) { Finish 1 'LIMIT: MaxSec reached, NOT finished' }
        Renew-CUScriptSession -RunnerPath $cu -AgentId $AgentId -Display $Display -TtlSec $leaseCfg.TtlSec -MinIntervalSec $leaseCfg.RenewIntervalSec

        $n = if ($null -eq $tokens -or $tokens -le 3) { 1 } else { $CheckEvery }
        $n = [Math]::Min($n, $MaxClicks - $clicks)
        $steps = @("activate -Text '$winEsc'")
        for ($i = 0; $i -lt $n; $i++) {
            $steps += "click -X $($s.X) -Y $($s.Y)"
            $steps += "wait -Ms $(Get-Random -Minimum $MinDelayMs -Maximum ($MaxDelayMs + 1))"
        }
        $s = Read-Screen $steps
        $clicks += $n; $sinceDrop += $n
        Assert-Safe $s
        for ($k = 0; -not $s.Ok -and $k -lt 2; $k++) { $s = Read-Screen @('wait -Ms 1000'); Assert-Safe $s }
        if (-not $s.Ok) { Finish 4 "LEFT PAGE: $($s.Why): $($s.All)" }

        # A half-covered counter can lose digits (110 -> 11), so only accept a drop the clicks could have caused.
        $v = $s.Tokens
        if ($null -ne $v -and $null -eq $tokens) { $tokens = $startTokens = $v; $sinceDrop = 0; Log "tokens=$v" }
        elseif ($null -ne $v -and $v -lt $tokens -and ($tokens - $v) -le [Math]::Ceiling($sinceDrop / 3) + 1) {
            $tokens = $v; $sinceDrop = 0
            Log "tokens=$v clicks=$clicks pyroxene=$($s.Gems)"
        }
        if ($sinceDrop -ge $StallClicks) { Finish 5 "STALL: no token drop in $sinceDrop clicks: $($s.All)" }
    }

    # Last draw is still playing: wait for its result overlay, close it, and check the final state.
    if ($clicks -gt 0) {
        $s = Read-Screen @('wait -Ms 5000')
        Assert-Safe $s
        if ($s.Reward) {
            $null = Invoke-CUBatch $cu @('screenshot -NoGrid -Scale 0.5 -Jpeg -Out screenshots\ba_spin_last.jpg') $root 0 $Display $AgentId
            $s = Read-Screen @("activate -Text '$winEsc'", "click -X $($s.X) -Y $($s.Y)", 'wait -Ms 1500')
            Assert-Safe $s
        }
    }
    if (-not $s.Ok) { Finish 4 "LEFT PAGE after the last draw: $($s.Why): $($s.All)" }
    if ($null -ne $s.Tokens -and $s.Tokens -ne 0) { Finish 5 "Final read shows $($s.Tokens) tokens, expected 0" }
    Finish 0 "DONE: pyroxene $startGems -> $($s.Gems)"
} catch {
    $e = $_.Exception.Message
    if ($e -like '*ABORTED_BY_USER*') { Log "ABORTED_BY_USER | tokens $startTokens -> $tokens, clicks=$clicks"; exit 9 }
    if ($e -like '*DAEMON_OUTDATED*') { [Console]::WriteLine($e); exit 11 }
    Log "ERROR: $e | tokens $startTokens -> $tokens, clicks=$clicks"
    exit 6
} finally {
    if ($leased) { Exit-CUScriptSession -RunnerPath $cu -AgentId $AgentId -Display $Display }
}
