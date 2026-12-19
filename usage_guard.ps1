# usage_guard.ps1 - check subscription usage (5h window) against a limit.
# Source: state\usage.json, written by statusline_usage.ps1 on every Claude Code statusline refresh
# (or by agy_usage.ps1 for Antigravity).
# Usage: .\usage_guard.ps1 [-Limit 95] [-Quiet]
# Exit codes: 0 under limit | 3 at/over limit | 2 no data or invalid JSON
param([double]$Limit = 95, [switch]$Quiet)
$f = Join-Path $PSScriptRoot 'state\usage.json'
if (-not (Test-Path -LiteralPath $f)) {
    if (-not $Quiet) { 'usage: no data (statusline_usage.ps1 not configured?)' }
    exit 2
}
try {
    $u = Get-Content -LiteralPath $f -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($null -eq $u -or $null -eq $u.five_hour -or $null -eq $u.five_hour.used_percentage -or $null -eq $u.five_hour.resets_at -or [string]::IsNullOrWhiteSpace([string]$u.ts)) {
        if (-not $Quiet) { 'usage: invalid snapshot (missing required five_hour/ts fields)' }
        exit 2
    }
    $p = [double]$u.five_hour.used_percentage
    $now = [DateTimeOffset]::Now
    $age = [int]($now - [DateTimeOffset]::Parse([string]$u.ts)).TotalSeconds
    $reset = [DateTimeOffset]::FromUnixTimeSeconds([long]$u.five_hour.resets_at).ToLocalTime()
} catch {
    if (-not $Quiet) { "usage: failed to parse snapshot ($($_.Exception.Message))" }
    exit 2
}
if ($reset -lt $now) { $p = 0 }   # window already rolled over since the snapshot
if (-not $Quiet) {
    $weekText = if ($null -ne $u.seven_day -and $null -ne $u.seven_day.used_percentage) {
        '{0:0}%' -f [double]$u.seven_day.used_percentage
    } else {
        'N/A'
    }
    '5h {0:0}% (limit {1}%) | week {2} | snapshot age {3}s | 5h resets {4:HH:mm}' -f $p, $Limit, $weekText, $age, $reset
}
if ($p -ge $Limit) { exit 3 } else { exit 0 }
