# usage_guard.ps1 - check Claude subscription usage (5h window) against a limit.
# Source: state\usage.json, written by statusline_usage.ps1 on every Claude Code statusline refresh
# (i.e. after each model response -> fresh whenever the agent is actually consuming quota).
# Usage: .\usage_guard.ps1 [-Limit 95] [-Quiet]
# Exit codes: 0 under limit | 3 at/over limit | 2 no data
param([double]$Limit = 95, [switch]$Quiet)
$f = Join-Path $PSScriptRoot 'state\usage.json'
if (-not (Test-Path $f)) { if (-not $Quiet) { 'usage: no data (statusline_usage.ps1 not configured?)' }; exit 2 }
$u = Get-Content -Raw -Encoding UTF8 $f | ConvertFrom-Json
$p = [double]$u.five_hour.used_percentage
$now = [DateTimeOffset]::Now
$age = [int]($now - [DateTimeOffset]::Parse($u.ts)).TotalSeconds
$reset = [DateTimeOffset]::FromUnixTimeSeconds([long]$u.five_hour.resets_at).ToLocalTime()
if ($reset -lt $now) { $p = 0 }   # window already rolled over since the snapshot
if (-not $Quiet) {
    '5h {0:0}% (limit {1}%) | week {2:0}% | snapshot age {3}s | 5h resets {4:HH:mm}' -f $p, $Limit, [double]$u.seven_day.used_percentage, $age, $reset
}
if ($p -ge $Limit) { exit 3 } else { exit 0 }
