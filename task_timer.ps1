# Task phase timer + subscription usage delta, for the end-of-task report (see SKILL.md).
#   task_timer.ps1 -Start "daily routine"   # new run (snapshots usage)
#   task_timer.ps1 -Phase "login"           # start a phase (ends the previous one)
#   task_timer.ps1 -End                     # finish, print report (phases, total, 5h/week usage delta)
#   task_timer.ps1 -Report                  # print report without ending
# Usage sources:
#   - Antigravity CLI (agy): auto-detected via ANTIGRAVITY_* env vars; queries agy_usage.ps1 live on
#     -Start / -End / -Report and writes state\usage.json.
#   - Claude Code: auto-detected via CLAUDECODE; queries claude_usage.ps1 live on -Start / -End / -Report.
#     If that fails, a state\usage.json younger than 5 min is used; anything older is reported as N/A.
#   - Other agents: reads state\usage.json as is.
#   - Use -Source agy|claude|file to override auto-detection, -Group <name> to pin an AGY model group.
param(
    [string]$Start,
    [string]$Phase,
    [switch]$End,
    [switch]$Report,
    [ValidateSet('auto', 'agy', 'claude', 'file')]
    [string]$Source = 'auto',
    [string]$Group,
    [string]$StateDir
)
$ErrorActionPreference = 'Stop'
$stateDir = if ($StateDir) { $StateDir } else { Join-Path $PSScriptRoot 'state' }
$file = Join-Path $stateDir 'task_timer.json'
$usageFile = Join-Path $stateDir 'usage.json'
if (-not (Test-Path -LiteralPath $stateDir)) { New-Item -ItemType Directory -Path $stateDir | Out-Null }

function Test-UseAgy {
    if ($Source -eq 'agy') { return $true }
    if ($Source -ne 'auto') { return $false }
    if ($env:CLAUDECODE) { return $false }
    return [bool]($env:ANTIGRAVITY_AGENT -or $env:ANTIGRAVITY_CONVERSATION_ID -or $env:ANTIGRAVITY_LS_ADDRESS)
}

function Test-UseClaude { $Source -eq 'claude' -or ($Source -eq 'auto' -and [bool]$env:CLAUDECODE) }

function Get-Usage {
    if (Test-UseAgy) {
        $agyScript = Join-Path $PSScriptRoot 'agy_usage.ps1'
        if (-not (Test-Path -LiteralPath $agyScript)) { return $null }
        try {
            $callParams = @{ OutFile = $usageFile; PassThru = $true }
            if ($Group) { $callParams['Group'] = $Group }
            $json = & $agyScript @callParams
            if ($json) { return ($json | ConvertFrom-Json) }
        } catch {
            Write-Warning ("agy_usage failed: {0}" -f $_.Exception.Message)
            return $null
        }
        return $null
    }
    $live = Test-UseClaude
    if ($live) {
        try {
            return (& (Join-Path $PSScriptRoot 'claude_usage.ps1') -OutFile $usageFile -PassThru | ConvertFrom-Json)
        } catch {
            Write-Warning ("claude_usage failed: {0}" -f $_.Exception.Message)
        }
    }
    if (Test-Path -LiteralPath $usageFile) {
        try {
            $u = Get-Content -Raw -Encoding UTF8 -LiteralPath $usageFile | ConvertFrom-Json
            if ($live) {
                # fallback only: never report another agent's plan or an outdated snapshot
                if ($u.PSObject.Properties['source'] -and $u.source -ne 'claude') { return $null }
                if (([DateTimeOffset]::Now - [DateTimeOffset]::Parse([string]$u.ts)).TotalSeconds -gt 300) { return $null }
            }
            return $u
        } catch {}
    }
    return $null
}

function Save-Run($r) {
    $utf8NoBom = New-Object System.Text.UTF8Encoding $false
    [System.IO.File]::WriteAllText($file, ($r | ConvertTo-Json -Depth 8), $utf8NoBom)
}
function Load-Run {
    if (-not (Test-Path -LiteralPath $file)) { throw "no task run; start one with -Start <name>" }
    Get-Content -Raw -Encoding UTF8 -LiteralPath $file | ConvertFrom-Json
}
function Format-Dur([TimeSpan]$t) {
    if ($t.TotalHours -ge 1) { '{0}h{1:00}m{2:00}s' -f [int][Math]::Floor($t.TotalHours), $t.Minutes, $t.Seconds }
    elseif ($t.TotalMinutes -ge 1) { '{0}m{1:00}s' -f $t.Minutes, $t.Seconds }
    else { '{0}s' -f $t.Seconds }
}
function Format-Window($label, $a, $b) {
    $pa = if ($a -and $a.PSObject.Properties['used_percentage'] -and $null -ne $a.used_percentage) { [double]$a.used_percentage } else { $null }
    $pb = if ($b -and $b.PSObject.Properties['used_percentage'] -and $null -ne $b.used_percentage) { [double]$b.used_percentage } else { $null }
    if ($null -eq $pa -and $null -eq $pb) { return ('{0,-5} N/A' -f $label) }
    $sa = if ($null -ne $pa) { '{0:0.##}%' -f $pa } else { '?' }
    $sb = if ($null -ne $pb) { '{0:0.##}%' -f $pb } else { '?' }
    $delta = ''
    if ($null -ne $pa -and $null -ne $pb) {
        $ra = if ($a.PSObject.Properties['resets_at']) { $a.resets_at } else { $null }
        $rb = if ($b.PSObject.Properties['resets_at']) { $b.resets_at } else { $null }
        if ($ra -and $rb -and [Math]::Abs([long]$ra - [long]$rb) -gt 60) {
            $delta = '(window reset during task)'
        } else {
            $d = [Math]::Round($pb - $pa, 2)
            $delta = '({0:+0.##;-0.##;0} pts)' -f $d
        }
    }
    $reset = ''
    if ($b -and $b.PSObject.Properties['resets_at'] -and $b.resets_at) {
        $reset = 'resets ' + ([DateTimeOffset]::FromUnixTimeSeconds([long]$b.resets_at).ToLocalTime().ToString('MM-dd HH:mm'))
    }
    ('{0,-5} {1,6} -> {2,6} {3} {4}' -f $label, $sa, $sb, $delta, $reset).TrimEnd()
}

function Test-BucketChanged($a, $b) {
    if (-not $a -or -not $b) { return $false }
    $pa = if ($a.PSObject.Properties['used_percentage'] -and $null -ne $a.used_percentage) { [double]$a.used_percentage } else { $null }
    $pb = if ($b.PSObject.Properties['used_percentage'] -and $null -ne $b.used_percentage) { [double]$b.used_percentage } else { $null }
    if ($null -ne $pa -and $null -ne $pb -and [Math]::Abs($pb - $pa) -ge 0.01) { return $true }
    $ra = if ($a.PSObject.Properties['resets_at']) { $a.resets_at } else { $null }
    $rb = if ($b.PSObject.Properties['resets_at']) { $b.resets_at } else { $null }
    if ($ra -and $rb -and [Math]::Abs([long]$ra - [long]$rb) -gt 60) { return $true }
    return $false
}

function Get-GroupMap($u) {
    $map = [ordered]@{}
    if ($u -and $u.PSObject.Properties['groups'] -and $u.groups) {
        foreach ($g in @($u.groups)) {
            if ($g -and $g.PSObject.Properties['name'] -and $g.name) {
                $map[[string]$g.name] = $g
            }
        }
    }
    return $map
}

function Show-Report($r) {
    $endT = if ($r.end) { [DateTime]$r.end } else { Get-Date }
    $u0 = $r.start_usage
    $u1 = if ($r.end_usage) { $r.end_usage } else { Get-Usage }
    "Task: $($r.task)   total $(Format-Dur ($endT - [DateTime]$r.start))$(if (-not $r.end) { ' (running)' })"
    $ph = @($r.phases)
    for ($i = 0; $i -lt $ph.Count; $i++) {
        $pe = if ($i + 1 -lt $ph.Count) { [DateTime]$ph[$i + 1].start } else { $endT }
        '  {0,-28} {1,9}' -f $ph[$i].name, (Format-Dur ($pe - [DateTime]$ph[$i].start))
    }

    $src = $null
    if ($u1 -and $u1.PSObject.Properties['source'] -and $u1.source) { $src = [string]$u1.source }
    elseif ($u0 -and $u0.PSObject.Properties['source'] -and $u0.source) { $src = [string]$u0.source }

    $g0 = Get-GroupMap $u0
    $g1 = Get-GroupMap $u1
    $allGroupNames = New-Object System.Collections.Generic.List[string]
    foreach ($k in $g0.Keys) { if (-not $allGroupNames.Contains($k)) { $allGroupNames.Add($k) } }
    foreach ($k in $g1.Keys) { if (-not $allGroupNames.Contains($k)) { $allGroupNames.Add($k) } }

    if ($allGroupNames.Count -gt 0) {
        $activeGroup = $null
        if ($u1 -and $u1.PSObject.Properties['group'] -and $u1.group) { $activeGroup = [string]$u1.group }
        elseif ($u0 -and $u0.PSObject.Properties['group'] -and $u0.group) { $activeGroup = [string]$u0.group }
        elseif ($allGroupNames.Count -gt 0) { $activeGroup = $allGroupNames[0] }

        $toShow = New-Object System.Collections.Generic.List[string]
        if ($activeGroup -and $allGroupNames.Contains($activeGroup)) { $toShow.Add($activeGroup) }
        foreach ($gn in $allGroupNames) {
            if ($toShow.Contains($gn)) { continue }
            $a = if ($g0.Contains($gn)) { $g0[$gn] } else { $null }
            $b = if ($g1.Contains($gn)) { $g1[$gn] } else { $null }
            if ((Test-BucketChanged ($a.five_hour) ($b.five_hour)) -or (Test-BucketChanged ($a.seven_day) ($b.seven_day))) {
                $toShow.Add($gn)
            }
        }
        if ($toShow.Count -eq 0) { $toShow.Add($allGroupNames[0]) }

        if ($toShow.Count -eq 1) {
            $gn = $toShow[0]
            $tag = if ($src) { " [$src / $gn]" } else { " [$gn]" }
            "Usage (start -> end)${tag}:"
            $a = if ($g0.Contains($gn)) { $g0[$gn] } else { $null }
            $b = if ($g1.Contains($gn)) { $g1[$gn] } else { $null }
            '  ' + (Format-Window '5h' ($a.five_hour) ($b.five_hour))
            '  ' + (Format-Window 'week' ($a.seven_day) ($b.seven_day))
        } else {
            $tag = if ($src) { " [$src]" } else { '' }
            "Usage (start -> end)${tag}:"
            foreach ($gn in $toShow) {
                $a = if ($g0.Contains($gn)) { $g0[$gn] } else { $null }
                $b = if ($g1.Contains($gn)) { $g1[$gn] } else { $null }
                "  [$gn]"
                '    ' + (Format-Window '5h' ($a.five_hour) ($b.five_hour))
                '    ' + (Format-Window 'week' ($a.seven_day) ($b.seven_day))
            }
        }
    } else {
        $tag = if ($src) { " [$src]" } else { '' }
        "Usage (start -> end)${tag}:"
        '  ' + (Format-Window '5h' $(if ($u0) { $u0.five_hour } else { $null }) $(if ($u1) { $u1.five_hour } else { $null }))
        '  ' + (Format-Window 'week' $(if ($u0) { $u0.seven_day } else { $null }) $(if ($u1) { $u1.seven_day } else { $null }))
    }

    if ($u1 -and $u1.PSObject.Properties['note'] -and $u1.note) {
        "  (note: $($u1.note))"
    }
    if ($u1 -and $u1.PSObject.Properties['ts'] -and $u1.ts) {
        if ($src -eq 'agy') {
            '  (usage snapshot at {0:HH:mm:ss}; live via agy usage)' -f [DateTime]$u1.ts
        } elseif ($src -eq 'claude') {
            '  (usage snapshot at {0:HH:mm:ss}; live via claude /usage)' -f [DateTime]$u1.ts
        } else {
            '  (usage snapshot at {0:HH:mm:ss}; reflects the statusline''s last refresh)' -f [DateTime]$u1.ts
        }
    }
}

function Format-StartSummary($u) {
    if (-not $u) { return 'usage start: N/A' }
    $p5 = if ($u.PSObject.Properties['five_hour'] -and $u.five_hour -and $null -ne $u.five_hour.used_percentage) { '{0:0.##}%' -f [double]$u.five_hour.used_percentage } else { 'N/A' }
    $p7 = if ($u.PSObject.Properties['seven_day'] -and $u.seven_day -and $null -ne $u.seven_day.used_percentage) { '{0:0.##}%' -f [double]$u.seven_day.used_percentage } else { 'N/A' }
    $parts = @()
    if ($u.PSObject.Properties['source'] -and $u.source) { $parts += [string]$u.source }
    if ($u.PSObject.Properties['group'] -and $u.group) { $parts += [string]$u.group }
    $tag = if ($parts.Count -gt 0) { ' [' + ($parts -join ' / ') + ']' } else { '' }
    "usage start${tag}: 5h $p5, week $p7"
}

if ($Start) {
    $u0 = Get-Usage
    $r = [ordered]@{ task = $Start; start = (Get-Date).ToString('o'); start_usage = $u0; phases = @(); end = $null; end_usage = $null }
    Save-Run $r
    "started '$Start' at $((Get-Date).ToString('HH:mm:ss'))"
    Format-StartSummary $u0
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
else { 'usage: task_timer.ps1 -Start <task> | -Phase <name> | -End | -Report [-Source auto|agy|claude|file] [-Group <name>]' }
