# Claude Code statusLine command.
# Caches subscription rate-limit usage (5h / weekly) to state\usage.json so agents can read it
# (task_timer.ps1), and prints a short status line.
# settings.json: "statusLine": {"type":"command","command":"powershell -NoProfile -ExecutionPolicy Bypass -File <repo-path>/statusline_usage.ps1 -Mirror <extra-state-dir>"}
# -Mirror: extra state dirs (comma/semicolon separated) that also get a copy of usage.json
# Only runs in the interactive terminal UI; `claude -p` / SDK sessions are covered by claude_usage.ps1.
# rate_limits is only sent for claude.ai Pro/Max subscribers, after the first API response of a session.
param([string]$Mirror)
$ErrorActionPreference = 'SilentlyContinue'
[Console]::InputEncoding = [Text.Encoding]::UTF8
$j = [Console]::In.ReadToEnd() | ConvertFrom-Json
$rl = $j.rate_limits

if ($rl -and ($rl.five_hour -or $rl.seven_day)) {
    $dir = Join-Path $PSScriptRoot 'state'
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory $dir | Out-Null }
    $o = [ordered]@{ ts = (Get-Date).ToString('o'); five_hour = $rl.five_hour; seven_day = $rl.seven_day }
    $tmp = Join-Path $dir ("usage.{0}.tmp" -f $PID)
    $o | ConvertTo-Json -Depth 5 -Compress | Set-Content -Encoding UTF8 $tmp
    Move-Item -Force $tmp (Join-Path $dir 'usage.json')
    if (Test-Path $tmp) { Remove-Item -Force $tmp }
    foreach ($m in ($Mirror -split '[,;]' | Where-Object { $_ })) {
        if (Test-Path $m) { Copy-Item -Force (Join-Path $dir 'usage.json') (Join-Path $m 'usage.json') }
    }
}

function Format-Pct($w) { if ($w -and $null -ne $w.used_percentage) { '{0:0}%' -f [double]$w.used_percentage } else { '-' } }
$model = if ($j.model.display_name) { $j.model.display_name } else { 'Claude' }
Write-Output ("{0} | 5h {1} | wk {2}" -f $model, (Format-Pct $rl.five_hour), (Format-Pct $rl.seven_day))
