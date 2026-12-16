<#
.SYNOPSIS
  Automated tests for agy_usage.ps1 and task_timer.ps1 (AGY live quota, Claude Code compatibility,
  multi-group delta detection, window reset vs jitter, and N/A fallback).
#>
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$agyScript = Join-Path $root 'agy_usage.ps1'
$timerScript = Join-Path $root 'task_timer.ps1'

$pass = 0
$fail = 0
function Assert($cond, [string]$msg) {
    if ($cond) {
        Write-Host "[PASS] $msg"
        $script:pass++
    } else {
        Write-Host "[FAIL] $msg" -ForegroundColor Red
        $script:fail++
    }
}

$tmpRoot = Join-Path ([IO.Path]::GetTempPath()) ("cu_timer_test_" + [Guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Force -Path $tmpRoot | Out-Null

try {
    # 1. Live agy_usage.ps1 tests
    $uFile = Join-Path $tmpRoot 'agy_default.json'
    $out = & $agyScript -OutFile $uFile -Model 'Gemini 4 Neon (High)'
    $u = Get-Content -Raw -Encoding UTF8 $uFile | ConvertFrom-Json
    Assert ($u.source -eq 'agy') 'agy_usage writes source=agy'
    Assert ($u.group -eq 'Gemini Models') "agy_usage selects Gemini Models for Gemini 4 Neon (got '$($u.group)')"
    Assert ($null -ne $u.five_hour -and $null -ne $u.five_hour.used_percentage) 'agy_usage populates five_hour.used_percentage'
    Assert ($null -ne $u.seven_day -and $null -ne $u.seven_day.used_percentage) 'agy_usage populates seven_day.used_percentage'
    Assert ($u.groups.Count -ge 1) "agy_usage records groups array (count=$($u.groups.Count))"
    Assert ($out -match 'agy / Gemini Models \| 5h .+ \| wk .+') "agy_usage prints summary line ($out)"

    $uFile3p = Join-Path $tmpRoot 'agy_3p.json'
    & $agyScript -OutFile $uFile3p -Model 'Claude Opus 5.5' -Quiet | Out-Null
    $u3p = Get-Content -Raw -Encoding UTF8 $uFile3p | ConvertFrom-Json
    Assert ($u3p.group -eq 'Claude and GPT models') "agy_usage selects Claude and GPT models for Claude Opus 5.5 (got '$($u3p.group)')"

    $uFileGrp = Join-Path $tmpRoot 'agy_grp.json'
    & $agyScript -OutFile $uFileGrp -Group '3p' -Quiet | Out-Null
    $uGrp = Get-Content -Raw -Encoding UTF8 $uFileGrp | ConvertFrom-Json
    Assert ($uGrp.group -eq 'Claude and GPT models') "agy_usage -Group 3p selects Claude and GPT models (got '$($uGrp.group)')"

    # 2. Live task_timer.ps1 under AGY auto-detection
    $dirLive = Join-Path $tmpRoot 'live_agy'
    $startOut = (& $timerScript -Start 'live agy test' -StateDir $dirLive) -join "`n"
    Assert ($startOut -match "started 'live agy test'") 'task_timer -Start prints started line'
    Assert ($startOut -match 'usage start \[agy /') "task_timer -Start prints AGY usage snapshot ($startOut)"
    & $timerScript -Phase 'step1' -StateDir $dirLive | Out-Null
    $repOut = (& $timerScript -Report -StateDir $dirLive) -join "`n"
    Assert ($repOut -match '\(running\)') 'task_timer -Report marks task as running'
    Assert ($repOut -match 'live via agy usage') 'task_timer -Report notes live via agy usage'
    $endOut = (& $timerScript -End -StateDir $dirLive) -join "`n"
    Assert ($endOut -match 'Task: live agy test') 'task_timer -End prints task name'
    Assert ($endOut -match 'step1') 'task_timer -End prints phase'
    Assert ($endOut -match '5h\s+\d') 'task_timer -End prints 5h usage'
    Assert ($endOut -match 'week\s+\d') 'task_timer -End prints week usage'

    # 3. Claude Code backward compatibility (-Source file)
    $dirClaude = Join-Path $tmpRoot 'claude_compat'
    New-Item -ItemType Directory -Force -Path $dirClaude | Out-Null
    $utf8 = New-Object System.Text.UTF8Encoding $false
    [IO.File]::WriteAllText((Join-Path $dirClaude 'usage.json'),
        '{"ts":"2026-12-16T20:00:00+08:00","five_hour":{"used_percentage":12,"resets_at":1797442167},"seven_day":{"used_percentage":35,"resets_at":1797769094}}', $utf8)
    & $timerScript -Start 'claude task' -Source file -StateDir $dirClaude | Out-Null
    [IO.File]::WriteAllText((Join-Path $dirClaude 'usage.json'),
        '{"ts":"2026-12-16T20:05:00+08:00","five_hour":{"used_percentage":15,"resets_at":1797442167},"seven_day":{"used_percentage":36,"resets_at":1797769094}}', $utf8)
    $cOut = (& $timerScript -End -Source file -StateDir $dirClaude) -join "`n"
    Assert ($cOut -match 'Usage \(start -> end\):') 'Claude compat header has no [agy] tag'
    Assert ($cOut -match '12% ->\s+15% \(\+3 pts\)') 'Claude compat integer formatting matches (+3 pts)'
    Assert ($cOut -match '35% ->\s+36% \(\+1 pts\)') 'Claude compat weekly integer formatting matches (+1 pts)'
    Assert ($cOut -match "reflects the statusline's last refresh") 'Claude compat footnote preserved'

    # 4. Multi-group cross-group delta detection
    $dirMulti = Join-Path $tmpRoot 'multi_group'
    New-Item -ItemType Directory -Force -Path $dirMulti | Out-Null
    [IO.File]::WriteAllText((Join-Path $dirMulti 'usage.json'),
        '{"ts":"2026-12-16T20:00:00+08:00","source":"agy","group":"Gemini Models","five_hour":{"used_percentage":1.0,"resets_at":1797442167},"seven_day":{"used_percentage":30.0,"resets_at":1797769094},"groups":[{"name":"Gemini Models","five_hour":{"used_percentage":1.0,"resets_at":1797442167},"seven_day":{"used_percentage":30.0,"resets_at":1797769094}},{"name":"Claude and GPT models","five_hour":{"used_percentage":0,"resets_at":null},"seven_day":{"used_percentage":50,"resets_at":1797525088}}]}', $utf8)
    & $timerScript -Start 'multi task' -Source file -StateDir $dirMulti | Out-Null
    [IO.File]::WriteAllText((Join-Path $dirMulti 'usage.json'),
        '{"ts":"2026-12-16T20:05:00+08:00","source":"agy","group":"Gemini Models","five_hour":{"used_percentage":1.5,"resets_at":1797442167},"seven_day":{"used_percentage":30.25,"resets_at":1797769094},"groups":[{"name":"Gemini Models","five_hour":{"used_percentage":1.5,"resets_at":1797442167},"seven_day":{"used_percentage":30.25,"resets_at":1797769094}},{"name":"Claude and GPT models","five_hour":{"used_percentage":2.25,"resets_at":1797445000},"seven_day":{"used_percentage":50.5,"resets_at":1797525088}}]}', $utf8)
    $mOut = (& $timerScript -End -Source file -StateDir $dirMulti) -join "`n"
    Assert ($mOut -match '\[Gemini Models\]') 'Multi-group report includes active Gemini Models group'
    Assert ($mOut -match '\[Claude and GPT models\]') 'Multi-group report includes changed Claude and GPT models group'
    Assert ($mOut -match '\+0\.5 pts') 'Multi-group report shows fractional Gemini 5h delta (+0.5 pts)'
    Assert ($mOut -match '\+2\.25 pts') 'Multi-group report shows fractional 3p 5h delta (+2.25 pts)'

    # 5. Window reset (>60s) vs small timestamp jitter (<=60s)
    $dirReset = Join-Path $tmpRoot 'reset_jitter'
    New-Item -ItemType Directory -Force -Path $dirReset | Out-Null
    [IO.File]::WriteAllText((Join-Path $dirReset 'usage.json'),
        '{"ts":"2026-12-16T20:00:00+08:00","five_hour":{"used_percentage":80,"resets_at":1797442000},"seven_day":{"used_percentage":40,"resets_at":1797769000}}', $utf8)
    & $timerScript -Start 'reset test' -Source file -StateDir $dirReset | Out-Null
    [IO.File]::WriteAllText((Join-Path $dirReset 'usage.json'),
        '{"ts":"2026-12-16T20:10:00+08:00","five_hour":{"used_percentage":5,"resets_at":1797460000},"seven_day":{"used_percentage":41.5,"resets_at":1797769015}}', $utf8)
    $rOut = (& $timerScript -End -Source file -StateDir $dirReset) -join "`n"
    Assert ($rOut -match '5h\s+80% ->\s+5% \(window reset during task\)') 'Window reset detected when resets_at shifts >60s'
    Assert ($rOut -match 'week\s+40% ->\s+41\.5% \(\+1\.5 pts\)') 'Small resets_at jitter (15s) does not falsely trigger window reset'

    # 6. Missing usage -> graceful N/A
    $dirNa = Join-Path $tmpRoot 'na_case'
    & $timerScript -Start 'na task' -Source file -StateDir $dirNa | Out-Null
    $naOut = (& $timerScript -End -Source file -StateDir $dirNa) -join "`n"
    Assert ($naOut -match '5h\s+N/A') 'Missing usage prints 5h N/A'
    Assert ($naOut -match 'week\s+N/A') 'Missing usage prints week N/A'

    # 7. CLAUDECODE ignores AGY-written usage.json in auto mode
    $dirIso = Join-Path $tmpRoot 'claude_isolation'
    New-Item -ItemType Directory -Force -Path $dirIso | Out-Null
    Copy-Item -LiteralPath $uFile -Destination (Join-Path $dirIso 'usage.json')
    $prevClaude = $env:CLAUDECODE
    try {
        $env:CLAUDECODE = '1'
        & $timerScript -Start 'claude iso' -StateDir $dirIso | Out-Null
        $isoOut = (& $timerScript -End -StateDir $dirIso) -join "`n"
        Assert ($isoOut -match '5h\s+N/A') 'CLAUDECODE ignores AGY-sourced usage.json in auto mode'
    } finally {
        if ($null -eq $prevClaude) { Remove-Item Env:CLAUDECODE -ErrorAction SilentlyContinue } else { $env:CLAUDECODE = $prevClaude }
    }
} finally {
    Remove-Item -Recurse -Force -LiteralPath $tmpRoot -ErrorAction SilentlyContinue
}

Write-Host ""
Write-Host ("Summary: {0} passed, {1} failed" -f $pass, $fail)
if ($fail -gt 0) { exit 1 }
exit 0
