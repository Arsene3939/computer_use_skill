# Task phase timer + subscription usage delta, for the end-of-task report (see SKILL.md).
#   task_timer.ps1 -Start "daily routine"   # new run (snapshots usage)
#   task_timer.ps1 -Phase "login"           # start a phase (ends the previous one)
#   task_timer.ps1 -End                     # finish, print report (phases, total, 5h/week usage delta)
#   task_timer.ps1 -Report                  # print report without ending
# Usage numbers come from state\usage.json, written by statusline_usage.ps1 (Claude Code statusLine).
# Without it (other agents, API-key auth) usage shows as N/A.
param([string]$Start, [string]$Phase, [switch]$End, [switch]$Report)
$ErrorActionPreference = 'Stop'
$stateDir = Join-Path $PSScriptRoot 'state'
$file = Join-Path $stateDir 'task_timer.json'
$usageFile = Join-Path $stateDir 'usage.json'
if (-not (Test-Path $stateDir)) { New-Item -ItemType Directory $stateDir | Out-Null }

function Get-Usage {
    if (Test-Path $usageFile) { try { return Get-Content -Raw -Encoding UTF8 $usageFile | ConvertFrom-Json } catch {} }
    return $null
}
function Save-Run($r) { $r | ConvertTo-Json -Depth 8 | Set-Content -Encoding UTF8 $file }
function Load-Run {
    if (-not (Test-Path $file)) { throw "no task run; start one with -Start <name>" }
    Get-Content -Raw -Encoding UTF8 $file | ConvertFrom-Json
}
function Format-Dur([TimeSpan]$t) {
    if ($t.TotalHours -ge 1) { '{0}h{1:00}m{2:00}s' -f [int][Math]::Floor($t.TotalHours), $t.Minutes, $t.Seconds }
    elseif ($t.TotalMinutes -ge 1) { '{0}m{1:00}s' -f $t.Minutes, $t.Seconds }
    else { '{0}s' -f $t.Seconds }
}
function Format-Window($label, $a, $b) {
    $pa = if ($a -and $null -ne $a.used_percentage) { [double]$a.used_percentage } else { $null }
    $pb = if ($b -and $null -ne $b.used_percentage) { [double]$b.used_percentage } else { $null }
    if ($null -eq $pa -and $null -eq $pb) { return ('{0,-5} N/A' -f $label) }
    $sa = if ($null -ne $pa) { '{0:0}%' -f $pa } else { '?' }
    $sb = if ($null -ne $pb) { '{0:0}%' -f $pb } else { '?' }
    $delta = ''
    if ($null -ne $pa -and $null -ne $pb) {
        if ($a.resets_at -and $b.resets_at -and $a.resets_at -ne $b.resets_at) { $delta = '(window reset during task)' }
        else { $delta = '({0:+0;-0;0} pts)' -f ($pb - $pa) }
    }
    $reset = ''
    if ($b -and $b.resets_at) { $reset = 'resets ' + ([DateTimeOffset]::FromUnixTimeSeconds([long]$b.resets_at).ToLocalTime().ToString('MM-dd HH:mm')) }
    '{0,-5} {1,4} -> {2,4} {3} {4}' -f $label, $sa, $sb, $delta, $reset
}
function Show-Report($r) {
    $endT = if ($r.end) { [DateTime]$r.end } else { Get-Date }
    $u1 = if ($r.end_usage) { $r.end_usage } else { Get-Usage }
    "Task: $($r.task)   total $(Format-Dur ($endT - [DateTime]$r.start))$(if (-not $r.end) { ' (running)' })"
    $ph = @($r.phases)
    for ($i = 0; $i -lt $ph.Count; $i++) {
        $pe = if ($i + 1 -lt $ph.Count) { [DateTime]$ph[$i + 1].start } else { $endT }
        '  {0,-28} {1,9}' -f $ph[$i].name, (Format-Dur ($pe - [DateTime]$ph[$i].start))
    }
    'Usage (start -> end):'
    '  ' + (Format-Window '5h' $r.start_usage.five_hour $u1.five_hour)
    '  ' + (Format-Window 'week' $r.start_usage.seven_day $u1.seven_day)
    if ($u1 -and $u1.ts) { '  (usage snapshot at {0:HH:mm:ss}; reflects the statusline''s last refresh)' -f [DateTime]$u1.ts }
}

if ($Start) {
    $r = [ordered]@{ task = $Start; start = (Get-Date).ToString('o'); start_usage = (Get-Usage); phases = @(); end = $null; end_usage = $null }
    Save-Run $r
    "started '$Start' at $((Get-Date).ToString('HH:mm:ss'))"
}
elseif ($Phase) {
    $r = Load-Run
    $r.phases = @($r.phases) + [pscustomobject]@{ name = $Phase; start = (Get-Date).ToString('o') }
    Save-Run $r
    "phase '$Phase' at $((Get-Date).ToString('HH:mm:ss'))"
}
elseif ($End) {
    $r = Load-Run
    if (-not $r.end) { $r.end = (Get-Date).ToString('o'); $r.end_usage = Get-Usage; Save-Run $r }
    Show-Report $r
}
elseif ($Report) { Show-Report (Load-Run) }
else { 'usage: task_timer.ps1 -Start <task> | -Phase <name> | -End | -Report' }
