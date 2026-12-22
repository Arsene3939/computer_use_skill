# usage_guard.ps1 - check subscription usage (5h window) against a limit.
# Source: state\usage.json (statusline_usage.ps1, claude_usage.ps1 or agy_usage.ps1). A snapshot older
# than -RefreshSec is re-queried live first; one still older than -MaxAgeSec counts as "no data",
# so a stale low number can never pass as "under limit".
# Usage: .\usage_guard.ps1 [-Limit 95] [-Quiet] [-RefreshSec 60] [-MaxAgeSec 300]
# Exit codes: 0 under limit | 3 at/over limit | 2 no data, stale or invalid JSON
param(
    [double]$Limit = 95,
    [switch]$Quiet,
    [int]$RefreshSec = 60,
    [int]$MaxAgeSec = 300,
    [string]$StateDir
)
$dir = if ($StateDir) { $StateDir } else { Join-Path $PSScriptRoot 'state' }
$f = Join-Path $dir 'usage.json'

function Read-Snapshot {
    if (-not (Test-Path -LiteralPath $f)) { return $null }
    try { Get-Content -LiteralPath $f -Raw -Encoding UTF8 | ConvertFrom-Json } catch { $null }
}
function Get-AgeSec($u) {
    try { [int]([DateTimeOffset]::Now - [DateTimeOffset]::Parse([string]$u.ts)).TotalSeconds } catch { [int]::MaxValue }
}

$u = Read-Snapshot
$src = if ($env:CLAUDECODE) { 'claude' }
       elseif ($env:ANTIGRAVITY_AGENT -or $env:ANTIGRAVITY_CONVERSATION_ID -or $env:ANTIGRAVITY_LS_ADDRESS) { 'agy' }
       elseif ($u) { [string]$u.source } else { '' }
# another agent's snapshot says nothing about this agent's plan
$foreign = $u -and $u.source -and $src -and ($u.source -ne $src)
$err = ''
if (($src -eq 'claude' -or $src -eq 'agy') -and (-not $u -or $foreign -or (Get-AgeSec $u) -gt $RefreshSec)) {
    try {
        & (Join-Path $PSScriptRoot "${src}_usage.ps1") -OutFile $f -Quiet | Out-Null
        $u = Read-Snapshot
        $foreign = $false
    } catch { $err = " (live refresh failed: $($_.Exception.Message))" }
}

if (-not $u -or $foreign) {
    if (-not $Quiet) { "usage: no data$err" }
    exit 2
}
if ($null -eq $u.five_hour -or $null -eq $u.five_hour.used_percentage -or [string]::IsNullOrWhiteSpace([string]$u.ts)) {
    if (-not $Quiet) { "usage: invalid snapshot (missing required five_hour/ts fields)$err" }
    exit 2
}
$age = Get-AgeSec $u
if ($age -gt $MaxAgeSec) {
    if (-not $Quiet) { "usage: stale snapshot (age ${age}s > ${MaxAgeSec}s), current usage unknown$err" }
    exit 2
}
$p = [double]$u.five_hour.used_percentage
$resetText = 'N/A'   # no reset time = no active 5h window
if ($u.five_hour.resets_at) {
    $reset = [DateTimeOffset]::FromUnixTimeSeconds([long]$u.five_hour.resets_at).ToLocalTime()
    $resetText = '{0:HH:mm}' -f $reset
    if ($reset -lt [DateTimeOffset]::Now) { $p = 0 }   # window already rolled over since the snapshot
}
if (-not $Quiet) {
    $weekText = if ($null -ne $u.seven_day -and $null -ne $u.seven_day.used_percentage) {
        '{0:0}%' -f [double]$u.seven_day.used_percentage
    } else {
        'N/A'
    }
    '5h {0:0}% (limit {1}%) | week {2} | snapshot age {3}s | 5h resets {4}' -f $p, $Limit, $weekText, $age, $resetText
}
if ($p -ge $Limit) { exit 3 } else { exit 0 }
