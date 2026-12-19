<#
.SYNOPSIS
  Jittered automation helper for Wuthering Waves "第二索拉：未名之夢" (第二ソラリス：題なき夢).
  Always routes through <cu_skill_root>\run_in_session1.ps1 (resolved via $PSScriptRoot); target monitor via -Display (default primary).

.DESCRIPTION
  Supports realistic human-like random jitter on click coordinates, key hold durations (125-185 ms),
  drag endpoints, and inter-step delays. Coordinates default to 2560x1440 logical space and auto-scale
  to the current primary monitor resolution.

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File apps\wuthering_waves\dream_helper.ps1 -Action status
  powershell -ExecutionPolicy Bypass -File apps\wuthering_waves\dream_helper.ps1 -Action jitter_click -X 2145 -Y 678
  powershell -ExecutionPolicy Bypass -File apps\wuthering_waves\dream_helper.ps1 -Action jitter_hold -Key g
  powershell -ExecutionPolicy Bypass -File apps\wuthering_waves\dream_helper.ps1 -Action pan_map -Dir left
  powershell -ExecutionPolicy Bypass -File apps\wuthering_waves\dream_helper.ps1 -Action advance_vn -MaxSteps 20
  powershell -ExecutionPolicy Bypass -File apps\wuthering_waves\dream_helper.ps1 -Action run_week -Start -MaxSeconds 90
  powershell -ExecutionPolicy Bypass -File apps\wuthering_waves\dream_helper.ps1 -Action clear_popups
#>
param(
    [Parameter(Mandatory = $true)]
    [ValidateSet('status', 'jitter_click', 'jitter_hold', 'pan_map', 'advance_vn', 'run_week', 'clear_popups')]
    [string]$Action,

    [int]$X = 0,
    [int]$Y = 0,
    [int]$Jitter = 7,
    [string]$Key = 'space',
    [int]$MinMs = 125,
    [int]$MaxMs = 185,
    [ValidateSet('left', 'right', 'center')]
    [string]$Dir = 'left',

    [int]$MaxSteps = 25,
    [int]$MaxSeconds = 90,
    [switch]$AutoF,
    [switch]$StopOnPopup,
    [switch]$Start,
    [switch]$NoActivate,
    # Target display (primary | <index>); 2560x1440 logical coords are scaled to it and offset by its origin
    [string]$Display = 'primary',
    [string]$ScreenshotOut = ''
)

$ErrorActionPreference = 'Stop'
$SkillRoot = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$RunScript = Join-Path $SkillRoot 'run_in_session1.ps1'
if (-not $ScreenshotOut) {
    $ScreenshotOut = Join-Path $SkillRoot 'screenshots\dream_helper.jpg'
}

function Invoke-CU {
    param([string[]]$Cmds)
    $Cmds = @($Cmds | ForEach-Object { if ($_ -match '\s-Display\s' -or $_ -match '^wait\s') { $_ } else { "$_ -Display $Display" } })
    $global:LASTEXITCODE = 0
    if ($Cmds.Count -eq 1) {
        $argStr = $Cmds[0]
        $out = & powershell -ExecutionPolicy Bypass -File $RunScript -Batch $argStr 2>&1
    } else {
        $out = & powershell -ExecutionPolicy Bypass -File $RunScript -Batch @Cmds 2>&1
    }
    $code = if ($null -ne $LASTEXITCODE) { [int]$LASTEXITCODE } else { 0 }
    $s = ($out -join "`n")
    if ($s -match '(?m)^ERROR:.*ABORTED_BY_USER') {
        Write-Host 'ERROR: ABORTED_BY_USER'
        Write-Host 'RESULT: ABORTED_BY_USER'
        exit 9
    }
    if ($s -match '(?m)^ERROR:.*DAEMON_OUTDATED' -or $code -eq 3) {
        $msg = ($s -split "`n" | Where-Object { $_ -match '(?m)^ERROR:.*DAEMON_OUTDATED' } | Select-Object -First 1)
        if (-not $msg) { $msg = 'ERROR: DAEMON_OUTDATED' }
        Write-Host $msg
        Write-Host 'RESULT: DAEMON_OUTDATED'
        exit 3
    }
    return $s
}

function Get-Rand {
    param([int]$Min, [int]$Max)
    if ($Max -le $Min) { return $Min }
    return (Get-Random -Minimum $Min -Maximum ($Max + 1))
}

function Get-PrimaryScale {
    $raw = Invoke-CU @('screen_size -Display all')
    $ox = 0; $oy = 0; $w = 2560; $h = 1440
    $pat = if ($Display -eq 'primary') { '\[primary\]' } else { "^display $Display\s" }
    foreach ($ln in ($raw -split "`r?`n")) {
        if ($ln -match $pat -and $ln -match '\((-?\d+),(-?\d+)\)-\((-?\d+),(-?\d+)\)\s+(\d+)x(\d+)') {
            $ox = [int]$Matches[1]; $oy = [int]$Matches[2]; $w = [int]$Matches[5]; $h = [int]$Matches[6]
            break
        }
    }
    return @{ OX = $ox; OY = $oy; W = $w; H = $h; SX = ($w / 2560.0); SY = ($h / 1440.0) }
}

function Scale-X([double]$vx, $sc) { return $sc.OX + [int][Math]::Round($vx * $sc.SX) }
function Scale-Y([double]$vy, $sc) { return $sc.OY + [int][Math]::Round($vy * $sc.SY) }
function Scale-Rect([int]$rx, [int]$ry, [int]$rw, [int]$rh, $sc) {
    return "$(Scale-X $rx $sc),$(Scale-Y $ry $sc),$([int][Math]::Round($rw * $sc.SX)),$([int][Math]::Round($rh * $sc.SY))"
}

function Normalize-Ocr([string]$raw) {
    if (-not $raw) { return '' }
    $lines = @()
    foreach ($ln in ($raw -split "`r?`n")) {
        if ($ln -match '^"(.+)"\s*@\s*\((-?\d+),(-?\d+)\)') {
            $lines += ($Matches[1] -replace '\s+', '')
        }
    }
    return ($lines -join ' ')
}

function Get-OcrText([int]$rx, [int]$ry, [int]$rw, [int]$rh, $sc, [int]$scale = 1) {
    $rect = Scale-Rect $rx $ry $rw $rh $sc
    $cmd = "ocr -Rect '$rect'"
    if ($scale -gt 1) { $cmd += " -Scale $scale" }
    $raw = Invoke-CU @($cmd)
    return (Normalize-Ocr $raw)
}

function Get-OcrRaw([int]$rx, [int]$ry, [int]$rw, [int]$rh, $sc, [int]$scale = 1) {
    $rect = Scale-Rect $rx $ry $rw $rh $sc
    $cmd = "ocr -Rect '$rect'"
    if ($scale -gt 1) { $cmd += " -Scale $scale" }
    return (Invoke-CU @($cmd))
}

function Do-JitterClick([int]$vx, [int]$vy, [int]$jit, $sc) {
    $dx = Get-Rand (-$jit) $jit
    $dy = Get-Rand (-$jit) $jit
    $tx = [Math]::Max($sc.OX + 5, [Math]::Min($sc.OX + $sc.W - 5, (Scale-X $vx $sc) + $dx))
    $ty = [Math]::Max($sc.OY + 5, [Math]::Min($sc.OY + $sc.H - 5, (Scale-Y $vy $sc) + $dy))
    $pause = Get-Rand 190 380
    $null = Invoke-CU @("click -X $tx -Y $ty", "wait -Ms $pause")
    return "click($tx,$ty)"
}

function Do-JitterHold([string]$k, [int]$lo, [int]$hi) {
    $ms = Get-Rand $lo $hi
    $pause = Get-Rand 190 390
    $null = Invoke-CU @("key_hold -Keys $k -Ms $ms", "wait -Ms $pause")
    return "hold($k,${ms}ms)"
}

function Ensure-Activated {
    if (-not $NoActivate) {
        $null = Invoke-CU @("activate -Text 'Client-Win64-Shipping'", "wait -Ms $(Get-Rand 180 300)")
    }
}

function Inspect-ScreenState($sc) {
    # Batch 7 fast targeted OCR rects (~280ms total)
    $rGoal   = Scale-Rect 1800 150 700 360 $sc
    $rOk     = Scale-Rect 950 1120 660 130 $sc
    $rChoice = Scale-Rect 1640 580 910 490 $sc
    $rStatCh = Scale-Rect 1060 550 1250 510 $sc
    $rCtrl   = Scale-Rect 2160 1160 390 230 $sc
    $rMonth  = Scale-Rect 1860 1140 680 260 $sc
    $rSolar  = Scale-Rect 300 60 450 90 $sc

    $raw = Invoke-CU @(
        "ocr -Rect '$rGoal'",
        "ocr -Rect '$rOk'",
        "ocr -Rect '$rChoice'",
        "ocr -Rect '$rStatCh'",
        "ocr -Rect '$rCtrl'",
        "ocr -Rect '$rMonth'",
        "ocr -Rect '$rSolar'"
    )

    $parts = @('', '', '', '', '', '', '')
    $idx = -1
    foreach ($ln in ($raw -split "`r?`n")) {
        if ($ln -match '^### \[(\d+)\]') {
            $idx = [int]$Matches[1] - 1
        } elseif ($idx -ge 0 -and $idx -lt 7 -and $ln -match '^"(.+)"\s*@\s*\((-?\d+),(-?\d+)\)') {
            $parts[$idx] += (($Matches[1] -replace '\s+', '') + ' ')
        }
    }
    return @{
        Goal   = $parts[0].Trim()
        Ok     = $parts[1].Trim()
        Choice = $parts[2].Trim()
        StatCh = $parts[3].Trim()
        Ctrl   = $parts[4].Trim()
        Month  = $parts[5].Trim()
        Solar  = $parts[6].Trim()
    }
}

function Test-SensitiveChoice([string]$txt) {
    if (-not $txt) { return $false }
    # Stop unconditionally on faction choices, exams, or stat-check prompts
    $patterns = @('生徒会', '部活動連合', 'テスト', '試験', '問題', '知識', '思考', '芸術', '体力', '感情')
    foreach ($p in $patterns) {
        if ($txt -match $p) { return $true }
    }
    return $false
}

$sc = Get-PrimaryScale
Ensure-Activated

switch ($Action) {
    'status' {
        $rDate  = Scale-Rect 0 30 360 180 $sc
        $rTop   = Scale-Rect 1550 30 750 120 $sc
        $rGoal  = Scale-Rect 1800 150 700 360 $sc
        $rStats = Scale-Rect 0 840 520 540 $sc
        $raw = Invoke-CU @(
            "ocr -Rect '$rDate'",
            "ocr -Rect '$rTop'",
            "ocr -Rect '$rGoal'",
            "ocr -Rect '$rStats'"
        )
        Write-Output $raw
    }

    'jitter_click' {
        $res = Do-JitterClick $X $Y $Jitter $sc
        Write-Output "OK: $res"
    }

    'jitter_hold' {
        $res = Do-JitterHold $Key $MinMs $MaxMs
        Write-Output "OK: $res"
    }

    'pan_map' {
        $jy1 = Get-Rand -25 25
        $jy2 = Get-Rand -25 25
        $jx1 = Get-Rand -30 30
        $jx2 = Get-Rand -30 30
        if ($Dir -eq 'left') {
            $x1 = Scale-X (620 + $jx1) $sc; $y1 = Scale-Y (710 + $jy1) $sc
            $x2 = Scale-X (1860 + $jx2) $sc; $y2 = Scale-Y (715 + $jy2) $sc
            $null = Invoke-CU @("drag -X $x1 -Y $y1 -X2 $x2 -Y2 $y2", "wait -Ms $(Get-Rand 320 480)")
        } elseif ($Dir -eq 'right') {
            $x1 = Scale-X (1860 + $jx1) $sc; $y1 = Scale-Y (710 + $jy1) $sc
            $x2 = Scale-X (620 + $jx2) $sc; $y2 = Scale-Y (715 + $jy2) $sc
            $null = Invoke-CU @("drag -X $x1 -Y $y1 -X2 $x2 -Y2 $y2", "wait -Ms $(Get-Rand 320 480)")
        } else {
            # Pan left then half-right to reliably center
            $x1 = Scale-X (620 + $jx1) $sc; $y1 = Scale-Y (710 + $jy1) $sc
            $x2 = Scale-X (1860 + $jx2) $sc; $y2 = Scale-Y (715 + $jy2) $sc
            $x3 = Scale-X (1500 + $jx1) $sc; $x4 = Scale-X (900 + $jx2) $sc
            $null = Invoke-CU @(
                "drag -X $x1 -Y $y1 -X2 $x2 -Y2 $y2",
                "wait -Ms $(Get-Rand 240 360)",
                "drag -X $x3 -Y $y1 -X2 $x4 -Y2 $y2",
                "wait -Ms $(Get-Rand 320 480)"
            )
        }
        Write-Output "OK: pan_map($Dir)"
    }

    'clear_popups' {
        $cleared = 0
        for ($i = 0; $i -lt $MaxSteps; $i++) {
            $st = Inspect-ScreenState $sc
            if ($st.Month -match '翌月|来月') {
                $res = Do-JitterHold 'space' $MinMs $MaxMs
                Write-Output "Step $($i+1): 翌月へ -> $res"
                $cleared++
                Start-Sleep -Milliseconds (Get-Rand 900 1300)
            } elseif ($st.Ok -match 'OK|決定') {
                $res = Do-JitterHold 'space' $MinMs $MaxMs
                Write-Output "Step $($i+1): Popup($($st.Ok)) -> $res"
                $cleared++
                Start-Sleep -Milliseconds (Get-Rand 650 950)
            } else {
                Write-Output "STOP: NO_POPUP (cleared=$cleared)"
                break
            }
        }
    }

    'advance_vn' {
        $didR = $false
        $consecAutoF = 0
        for ($i = 0; $i -lt $MaxSteps; $i++) {
            $st = Inspect-ScreenState $sc

            # 0. SOLAR-X.net forum popup (like for +100 popularity then close)
            if ($st.Solar -match 'SOLAR') {
                $r1 = Do-JitterClick 2075 1235 10 $sc
                Start-Sleep -Milliseconds (Get-Rand 250 400)
                $r2 = Do-JitterClick 2195 130 8 $sc
                Write-Output "Step $($i+1): SOLAR-X popup -> $r1, $r2"
                Start-Sleep -Milliseconds (Get-Rand 650 950)
                $didR = $false; $consecAutoF = 0
                continue
            }

            # 1. Returned to Home or Map?
            if ($st.Goal -match '段階|期末|テスト|/\s*100') {
                Write-Output "STOP: RETURNED_TO_UI (Goal=$($st.Goal))"
                break
            }

            # 2. Month-end summary (今月の振り返り / [Space] 翌月へ)?
            if (($st.Month -match '翌月|来月') -or ($st.StatCh -match '達成.*依頼|来月')) {
                $res = Do-JitterHold 'space' $MinMs $MaxMs
                Write-Output "Step $($i+1): 翌月へ -> $res"
                Start-Sleep -Milliseconds (Get-Rand 1200 1600)
                $didR = $false; $consecAutoF = 0
                continue
            }

            # 3. OK popup (rank-up, level-up, item)?
            if ($st.Ok -match 'OK') {
                if ($StopOnPopup) {
                    Write-Output "STOP: POPUP_DETECTED ($($st.Ok))"
                    break
                }
                $res = Do-JitterHold 'space' $MinMs $MaxMs
                Write-Output "Step $($i+1): OK popup -> $res"
                Start-Sleep -Milliseconds (Get-Rand 750 1050)
                $didR = $false; $consecAutoF = 0
                continue
            }

            # 4. Choice or Stat-check detection (when Ctrl fast-forward prompt is absent AND choice text present)
            $hasCtrl = ($st.Ctrl -match 'Ctrl|早送|長押')
            $hasChoiceText = (-not $hasCtrl) -and (($st.Choice.Length -ge 4) -or ($st.StatCh.Length -ge 10))
            if ($hasChoiceText) {
                $combined = "$($st.Choice) $($st.StatCh)"
                if ((-not $AutoF) -or (Test-SensitiveChoice $combined) -or ($consecAutoF -ge 3)) {
                    $null = Invoke-CU @("screenshot -Out $ScreenshotOut -Scale 0.5 -Jpeg")
                    Write-Output "STOP: CHOICE_DETECTED (Choice='$($st.Choice)' | StatCh='$($st.StatCh)' | Shot=$ScreenshotOut)"
                    break
                } else {
                    $consecAutoF++
                    $res = Do-JitterHold 'f' $MinMs $MaxMs
                    Write-Output "Step $($i+1): AutoF choice ($consecAutoF) -> $res"
                    Start-Sleep -Milliseconds (Get-Rand 450 700)
                    $didR = $false
                    continue
                }
            }
            $consecAutoF = 0

            # 5. Check if in location screen (left menu: 贈る / お出かけ / 特別依頼)
            $locTxt = Get-OcrText 600 450 500 480 $sc
            if ($locTxt -match '贈る|お出かけ|特別依頼') {
                Write-Output "STOP: LOCATION_SCREEN ($locTxt)"
                break
            }

            # 6. Normal VN line: try R once to skip to choice/end, then click bottom box to finish final line
            if (-not $didR) {
                $res = Do-JitterHold 'r' $MinMs $MaxMs
                Write-Output "Step $($i+1): VN skip -> $res"
                Start-Sleep -Milliseconds (Get-Rand 650 950)
                $didR = $true
            } else {
                $res = Do-JitterClick 1280 1290 22 $sc
                Write-Output "Step $($i+1): VN advance click -> $res"
                Start-Sleep -Milliseconds (Get-Rand 600 900)
                $didR = $false
            }
        }
    }

    'run_week' {
        if ($Start) {
            $res = Do-JitterHold 'space' $MinMs $MaxMs
            Write-Output "Start week: $res"
            Start-Sleep -Milliseconds (Get-Rand 1800 2300)
        }

        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        $didR = $false
        $consecAutoF = 0
        $step = 0
        while ($sw.Elapsed.TotalSeconds -lt $MaxSeconds) {
            $step++
            $st = Inspect-ScreenState $sc

            # 0. SOLAR-X.net forum popup (like for +100 popularity then close)
            if ($st.Solar -match 'SOLAR') {
                $r1 = Do-JitterClick 2075 1235 10 $sc
                Start-Sleep -Milliseconds (Get-Rand 250 400)
                $r2 = Do-JitterClick 2195 130 8 $sc
                Write-Output "[$($step)] SOLAR-X popup -> $r1, $r2"
                Start-Sleep -Milliseconds (Get-Rand 650 950)
                $didR = $false; $consecAutoF = 0
                continue
            }

            # 1. Back on Home screen (usually Saturday morning or next Monday)
            if ($st.Goal -match '段階|期末|/\s*100') {
                $dTxt = Get-OcrText 0 30 360 180 $sc 1
                $tTxt = Get-OcrText 1550 30 750 120 $sc
                Write-Output "STOP: WEEK_COMPLETE (Date='$dTxt' | Top='$tTxt' | Goal='$($st.Goal)')"
                break
            }

            # 2. Month-end summary (今月の振り返り / [Space] 翌月へ)
            if (($st.Month -match '翌月|来月') -or ($st.StatCh -match '達成.*依頼|来月')) {
                $res = Do-JitterHold 'space' $MinMs $MaxMs
                Write-Output "[$($step)] 翌月へ -> $res"
                Start-Sleep -Milliseconds (Get-Rand 1200 1600)
                $didR = $false; $consecAutoF = 0
                continue
            }

            # 3. OK popup (Lv up / Special Commission complete / Item)
            if ($st.Ok -match 'OK') {
                $res = Do-JitterHold 'space' $MinMs $MaxMs
                Write-Output "[$($step)] OK popup -> $res"
                Start-Sleep -Milliseconds (Get-Rand 900 1300)
                $didR = $false; $consecAutoF = 0
                continue
            }

            # 4. Special Commission completion banner (yellow banner with 特別依頼を達成 without OK text)
            $midTxt = Get-OcrText 550 520 1300 220 $sc
            if ($midTxt -match '特別依頼.*達成|達成しました') {
                $res = Do-JitterHold 'space' $MinMs $MaxMs
                Write-Output "[$($step)] Commission banner ($midTxt) -> $res"
                Start-Sleep -Milliseconds (Get-Rand 900 1300)
                $didR = $false; $consecAutoF = 0
                continue
            }

            # 5. Chibi animation running? (Ctrl 早送り without 長押し)
            $isChibi = ($st.Ctrl -match '早送') -and (-not ($st.Ctrl -match '長押'))
            if ($isChibi) {
                Write-Output "[$($step)] Chibi week animating... ($([int]$sw.Elapsed.TotalSeconds)s)"
                Start-Sleep -Milliseconds (Get-Rand 1200 1600)
                $didR = $false; $consecAutoF = 0
                continue
            }

            # 6. VN cutscene interrupted the week!
            $isVnCtrl = ($st.Ctrl -match '長押')
            $hasChoiceText = (-not $isVnCtrl) -and (-not $isChibi) -and (($st.Choice.Length -ge 4) -or ($st.StatCh.Length -ge 10))
            if ($hasChoiceText) {
                $combined = "$($st.Choice) $($st.StatCh)"
                if ((-not $AutoF) -or (Test-SensitiveChoice $combined) -or ($consecAutoF -ge 3)) {
                    $null = Invoke-CU @("screenshot -Out $ScreenshotOut -Scale 0.5 -Jpeg")
                    Write-Output "STOP: INTERACTIVE_CHOICE (Choice='$($st.Choice)' | StatCh='$($st.StatCh)' | Shot=$ScreenshotOut)"
                    break
                } else {
                    $consecAutoF++
                    $res = Do-JitterHold 'f' $MinMs $MaxMs
                    Write-Output "[$($step)] AutoF VN choice ($consecAutoF) -> $res"
                    Start-Sleep -Milliseconds (Get-Rand 500 750)
                    $didR = $false
                    continue
                }
            }
            $consecAutoF = 0

            if ($isVnCtrl) {
                if (-not $didR) {
                    $res = Do-JitterHold 'r' $MinMs $MaxMs
                    Write-Output "[$($step)] Mid-week VN skip -> $res"
                    Start-Sleep -Milliseconds (Get-Rand 700 1000)
                    $didR = $true
                } else {
                    $res = Do-JitterClick 1280 1290 22 $sc
                    Write-Output "[$($step)] Mid-week VN advance -> $res"
                    Start-Sleep -Milliseconds (Get-Rand 700 1000)
                    $didR = $false
                }
                continue
            }

            # 7. Transition/loading frame — wait patiently
            Start-Sleep -Milliseconds (Get-Rand 900 1300)
        }
        if ($sw.Elapsed.TotalSeconds -ge $MaxSeconds) {
            $null = Invoke-CU @("screenshot -Out $ScreenshotOut -Scale 0.5 -Jpeg")
            Write-Output "STOP: TIMEOUT (${MaxSeconds}s) Shot=$ScreenshotOut"
        }
    }
}
