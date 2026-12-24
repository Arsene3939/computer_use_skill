# skip_event_story.ps1 - Auto-skip Blue Archive PC (TW & JP) Event Story stages, Epilogue (後日談), and claim Event Mission rewards.
# Usage:
#   powershell -ExecutionPolicy Bypass -File .\apps\blue_archive\skip_event_story.ps1 -Window "Blue Archive" -Display 1
#   powershell -ExecutionPolicy Bypass -File .\apps\blue_archive\skip_event_story.ps1 -Window "BlueArchive"  -Display 1
#
# Exit codes:
#   0  = All event stories skipped (and optional epilogue/missions checked & claimed)
#   1  = Timeout or stuck (check last screenshot)
#   2  = Stopped safely because AP ran out / Pyroxene refill popup detected
#   9  = ABORTED_BY_USER
#   11 = DAEMON_OUTDATED

param(
    [string]$Window = 'Blue Archive',
    [string]$Display = '1',
    [string]$AgentId = 'ba_story',
    [int]$MaxSec = 600,
    [switch]$SkipEpilogue,
    [switch]$SkipMissions,
    [switch]$NoLease,
    [int]$QuestFrom = 0,        # >0: skip Story; fight Quest stages QuestFrom..QuestTo once each
    [int]$QuestTo = 0,
    [switch]$AutoFormation,     # press quick-edit -> auto -> confirm before every sortie (event-bonus team)
    [switch]$StoryOnly          # never enter Quest/Challenge stages: re-select the Story tab before each entry
)

$ErrorActionPreference = 'Stop'
$root = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$cu = Join-Path $root 'run_in_session1.ps1'
. (Join-Path $PSScriptRoot '..\_common.ps1')

$leaseCfg = Get-CULeaseConfig $root
$leaseAcquired = $false
$isJp = ($Window -eq 'BlueArchive')   # JP client window title has no space
$t0 = Get-Date

function Log([string]$msg) {
    $sec = [int]((Get-Date) - $t0).TotalSeconds
    [Console]::WriteLine(("[{0,3}s] {1}" -f $sec, $msg))
}

function Invoke-Cu([string[]]$steps) {
    if (Test-CUAborted $root) { Log 'ABORTED_BY_USER'; exit 9 }
    $o = & $cu -AgentId $AgentId -Display $Display -Batch @steps 2>&1 | Out-String
    $ec = $LASTEXITCODE
    if ($o -match 'ABORTED_BY_USER' -or $ec -eq 2 -or (Test-CUAborted $root)) {
        Log 'ABORTED_BY_USER'
        exit 9
    }
    if ($o -match 'DAEMON_OUTDATED' -or $ec -eq 3) {
        Write-Output $o.Trim()
        exit 11
    }
    return $o
}

function Get-DisplayRect {
    $out = Invoke-Cu @('screen_size')
    # Match: display 1 \\.\DISPLAY3: (640,-1387)-(2560,-307)  1920x1080
    $pattern = if ($Display -match '^\d+$') {
        "display\s+$Display\s+[^:]+:\s*\((-?\d+),(-?\d+)\)-\((-?\d+),(-?\d+)\)"
    } elseif ($Display -eq 'primary') {
        "display\s+\d+\s+[^:]+\[primary\]:\s*\((-?\d+),(-?\d+)\)-\((-?\d+),(-?\d+)\)"
    } else {
        "display\s+1\s+[^:]+:\s*\((-?\d+),(-?\d+)\)-\((-?\d+),(-?\d+)\)"
    }
    $m = [regex]::Match($out, $pattern)
    if (-not $m.Success) { throw "Could not parse display rect for Display='$Display' from: $out" }
    $l = [int]$m.Groups[1].Value; $t = [int]$m.Groups[2].Value
    $r = [int]$m.Groups[3].Value; $b = [int]$m.Groups[4].Value
    return [pscustomobject]@{ L = $l; T = $t; R = $r; B = $b; W = ($r - $l); H = ($b - $t) }
}

function Get-Lines([string]$o) {
    $r = @()
    foreach ($m in [regex]::Matches($o, '"(.*)" @ \((-?\d+),(-?\d+)\)')) {
        $r += [pscustomobject]@{
            T = $m.Groups[1].Value
            X = [int]$m.Groups[2].Value
            Y = [int]$m.Groups[3].Value
        }
    }
    return $r
}

function Pt($rect, [double]$rx, [double]$ry) {
    return [pscustomobject]@{
        X = [int]([Math]::Round($rect.L + $rx * $rect.W))
        Y = [int]([Math]::Round($rect.T + $ry * $rect.H))
    }
}

function Renew-IfNeeded {
    if (-not $NoLease -and $leaseAcquired) {
        Renew-CUScriptSession -RunnerPath $cu -AgentId $AgentId -Display $Display -TtlSec $leaseCfg.TtlSec -MinIntervalSec $leaseCfg.RenewIntervalSec
    }
}

function Run-VnAndBattleUntilEventHub($rect, [string]$winEsc, [int]$stageTimeoutSec = 180) {
    $st0 = Get-Date
    $unknownStreak = 0
    $battleTicks = 0
    $skippedCount = 0

    while (((Get-Date) - $st0).TotalSeconds -lt $stageTimeoutSec -and ((Get-Date) - $t0).TotalSeconds -lt $MaxSec) {
        Renew-IfNeeded
        $ocrOut = Invoke-Cu @('ocr')
        $L = Get-Lines $ocrOut
        $all = ($L | ForEach-Object { $_.T }) -join ' | '

        # 0) Pyroxene / AP shortage safety guard
        if ($all -match 'AP回復|回復AP|AP不足|APが不足|青輝石.*(消費|使用|消耗|購入|購買)|購入しますか|購買.*青輝石') {
            Invoke-Cu @('screenshot -Scale 0.5 -Jpeg -Out screenshots\ba_story_safety.jpg') | Out-Null
            Invoke-Cu @("activate -Text '$winEsc'", "key -Keys 'esc'", 'wait -Ms 500') | Out-Null
            Log "SAFETY STOP: Pyroxene / AP refill dialog detected! Pressed Esc. OCR: $all"
            return 'OUT_OF_AP'
        }

        # 1) Back on Event Main Screen? (Story + Quest + Challenge tabs visible, AND no reward overlay blocking)
        $hasEventTabs = ($all -match '\bStory\b') -and ($all -match '\bQuest\b') -and ($all -match '\bChallenge\b|舉辦期間|開催期間')
        $hasRewardOverlay = ($all -match '獲得獎勵|報酬獲得|報酬を獲得|TAP TO CONTINUE')
        $hasStagePopup = ($all -match '章節資訊|ステージ情報|エピソード情報|チャプター情報|任務情報|任務資訊|進入章節|ストーリー開始|任務開始|獲得期待獎勵|獲得期待報酬|獲得可能報酬')

        if ($hasRewardOverlay) {
            $unknownStreak = 0
            $okBtn = $L | Where-Object { $_.T -match '^(OK|確認|確定)$' -and $_.Y -gt ($rect.T + 0.72 * $rect.H) } | Select-Object -First 1
            if ($okBtn) {
                Log "reward overlay -> click '$($okBtn.T)' ($($okBtn.X),$($okBtn.Y))"
                Invoke-Cu @("activate -Text '$winEsc'", "click -X $($okBtn.X) -Y $($okBtn.Y)", 'wait -Ms 900') | Out-Null
            } else {
                $p = Pt $rect 0.50 0.90
                Log "reward overlay -> click ($($p.X),$($p.Y))"
                Invoke-Cu @("activate -Text '$winEsc'", "click -X $($p.X) -Y $($p.Y)", 'wait -Ms 700') | Out-Null
            }
            continue
        }

        if ($hasEventTabs -and -not $hasStagePopup) {
            return 'EVENT_HUB'
        }

        # 2) Skip confirmation dialog (TW: 概要 / 是否略過; JP: あらすじ / スキップ)
        if ($all -match '是否略過|スキップしますか|スキップしても|ストーリーをスキップ|概要.*確認|あらすじ.*(OK|確認)') {
            $unknownStreak = 0
            $skippedCount++
            # JP dialog is confirmed with OK / Enter (Space does nothing there); TW uses Space
            $okSkip = $L | Where-Object { $_.T -match '^OK$' -and $_.X -gt ($rect.L + 0.5 * $rect.W) -and $_.Y -gt ($rect.T + 0.5 * $rect.H) } | Select-Object -First 1
            if ($okSkip) {
                Log "skip confirm (#$skippedCount) -> click OK ($($okSkip.X),$($okSkip.Y))"
                Invoke-Cu @("activate -Text '$winEsc'", "click -X $($okSkip.X) -Y $($okSkip.Y)", 'wait -Ms 2200') | Out-Null
            } else {
                Log "skip confirm (#$skippedCount) -> Space"
                Invoke-Cu @("activate -Text '$winEsc'", "key -Keys 'space'", 'wait -Ms 2200') | Out-Null
            }
            continue
        }

        # 3) VN Story screen: MENU button in top-right (x > 85%, y < 12%)
        $menuBtn = $L | Where-Object { $_.T -match '^MENU$' -and $_.X -gt ($rect.L + 0.85 * $rect.W) -and $_.Y -lt ($rect.T + 0.12 * $rect.H) } | Select-Object -First 1
        if ($menuBtn) {
            $unknownStreak = 0
            $skipIcon = $L | Where-Object { $_.T -match '»|>>|≫' -and $_.X -gt ($rect.L + 0.88 * $rect.W) -and $_.Y -gt ($rect.T + 0.10 * $rect.H) -and $_.Y -lt ($rect.T + 0.25 * $rect.H) } | Select-Object -First 1
            $pSkip = Pt $rect 0.947 0.165
            if ($skipIcon) {
                Log "VN skip icon visible -> click ($($skipIcon.X),$($skipIcon.Y))"
                Invoke-Cu @("activate -Text '$winEsc'", "click -X $($skipIcon.X) -Y $($skipIcon.Y)", 'wait -Ms 650') | Out-Null
            } else {
                Log "VN MENU -> click MENU ($($menuBtn.X),$($menuBtn.Y)) then SKIP ($($pSkip.X),$($pSkip.Y))"
                Invoke-Cu @(
                    "activate -Text '$winEsc'",
                    "click -X $($menuBtn.X) -Y $($menuBtn.Y)",
                    'wait -Ms 1000',
                    "click -X $($pSkip.X) -Y $($pSkip.Y)",
                    'wait -Ms 650'
                ) | Out-Null
            }
            continue
        }

        # 4) Standalone SKIP button (e.g., student recruitment animation or cutscene)
        $topSkip = $L | Where-Object { $_.T -match '^(SKIP|スキップ|略過)$' -and $_.X -gt ($rect.L + 0.80 * $rect.W) -and $_.Y -lt ($rect.T + 0.18 * $rect.H) } | Select-Object -First 1
        if ($topSkip) {
            $unknownStreak = 0
            Log "top-right SKIP -> click ($($topSkip.X),$($topSkip.Y))"
            Invoke-Cu @("activate -Text '$winEsc'", "click -X $($topSkip.X) -Y $($topSkip.Y)", 'wait -Ms 900') | Out-Null
            continue
        }

        # 5) Story battle formation screen (出擊 / 出撃)
        $deployBtn = $L | Where-Object { $_.T -match '^(出擊|出撃|任務開始|戦闘開始)$' -and $_.X -gt ($rect.L + 0.72 * $rect.W) -and $_.Y -gt ($rect.T + 0.78 * $rect.H) } | Select-Object -First 1
        if ($deployBtn) {
            $unknownStreak = 0
            if ($AutoFormation -and -not $script:autoFormed) {
                $qe = Pt $rect 0.9385 0.257; $au = Pt $rect 0.4875 0.824; $cf = Pt $rect 0.913 0.823
                $tx = if ($isJp) { @('生徒を部隊に編成', '自動的に部隊', '部隊情報') } else { @('可編輯部隊的學生', '已自動編輯部隊', '部隊資訊') }
                $o = Invoke-Cu @("activate -Text '$winEsc'", "click -X $($qe.X) -Y $($qe.Y)", "wait_for -Condition ocr -Text '$($tx[0])' -Timeout 6", 'wait -Ms 500',
                    "click -X $($au.X) -Y $($au.Y)", "wait_for -Condition ocr -Text '$($tx[1])' -Timeout 4", 'wait -Ms 1200',
                    "click -X $($cf.X) -Y $($cf.Y)", "wait_for -Condition ocr -Text '$($tx[2])' -Timeout 6", 'wait -Ms 1200',
                    "screenshot -NoGrid -Scale 0.5 -Jpeg -Out screenshots\ba_quest_team_$($script:questNo).jpg")
                if ($o -cmatch 'ERROR|TIMEOUT') { Log "ERROR: auto formation failed: $($o.Trim())"; return 'AUTOFORM_FAILED' }
                $script:autoFormed = $true
                Log "auto formation applied"
                continue
            }
            Log "battle formation ($($deployBtn.T)) -> click ($($deployBtn.X),$($deployBtn.Y))"
            Invoke-Cu @("activate -Text '$winEsc'", "click -X $($deployBtn.X) -Y $($deployBtn.Y)", 'wait -Ms 3000') | Out-Null
            continue
        }

        # 6) Battle victory / result screen
        if ($all -match 'VICTORY|Mission Complete|Battle Complete|勝利|戰鬥結果|戦闘結果|戦闘時間|獲得經驗|獲得EXP') {
            $unknownStreak = 0
            $confirmBtn = $L | Where-Object { $_.T -match '^(確認|OK|次へ|下一步|繼續)$' -and $_.Y -gt ($rect.T + 0.72 * $rect.H) } | Select-Object -First 1
            if ($confirmBtn) {
                if ($script:questNo) { Invoke-Cu @("screenshot -NoGrid -Scale 0.5 -Jpeg -Out screenshots\ba_quest_result_$($script:questNo).jpg") | Out-Null }
                Log "battle result ($($confirmBtn.T)) -> click ($($confirmBtn.X),$($confirmBtn.Y))"
                Invoke-Cu @("activate -Text '$winEsc'", "click -X $($confirmBtn.X) -Y $($confirmBtn.Y)", 'wait -Ms 1500') | Out-Null
            } else {
                $p = Pt $rect 0.50 0.88
                Log "battle victory screen -> click ($($p.X),$($p.Y))"
                Invoke-Cu @("activate -Text '$winEsc'", "click -X $($p.X) -Y $($p.Y)", 'wait -Ms 1500') | Out-Null
            }
            continue
        }

        # 7) Active battle in progress (AUTO at bottom-right, or COST / WAVE)
        $battleAuto = $L | Where-Object { $_.T -match '^AUTO$' -and $_.Y -gt ($rect.T + 0.80 * $rect.H) } | Select-Object -First 1
        if ($battleAuto -or ($all -match '\bWAVE\b|\bCOST\b' -and $all -match '\d+:\d+')) {
            $unknownStreak = 0
            $battleTicks++
            if ($battleTicks -eq 1 -or ($battleTicks % 5 -eq 0)) { Log "story battle running (tick $battleTicks)..." }
            Invoke-Cu @('wait -Ms 3000') | Out-Null
            continue
        }

        # 8) Stage info popup still open? (e.g., start button click/Space didn't register)
        if ($hasStagePopup) {
            $unknownStreak++
            if ($unknownStreak -ge 2) {
                $sBtn = $L | Where-Object { $_.T -match '^(進入章節|ストーリー開始|任務開始|エピソード開始|エピソード入場)$' } | Select-Object -First 1
                if ($sBtn) {
                    Log "stage popup still open -> click '$($sBtn.T)' ($($sBtn.X),$($sBtn.Y))"
                    Invoke-Cu @("activate -Text '$winEsc'", "click -X $($sBtn.X) -Y $($sBtn.Y)", 'wait -Ms 2200') | Out-Null
                } else {
                    Log "stage popup still open -> Space"
                    Invoke-Cu @("activate -Text '$winEsc'", "key -Keys 'space'", 'wait -Ms 2200') | Out-Null
                }
                $unknownStreak = 0
            } else {
                Invoke-Cu @('wait -Ms 1000') | Out-Null
            }
            continue
        }

        # 9) Loading / title card / tap-to-advance cutscene / refocus if another window stole z-order
        $unknownStreak++
        if ($unknownStreak -eq 2) {
            Invoke-Cu @("activate -Text '$winEsc'", 'wait -Ms 400') | Out-Null
            continue
        }
        if ($all -match '日期已變|日付が変更') {
            Log "daily reset dialog inside stage -> Space & return to outer loop"
            Invoke-Cu @("activate -Text '$winEsc'", "key -Keys 'space'", 'wait -Ms 2500') | Out-Null
            return 'DAILY_RESET'
        }
        if ($all -match '(咖啡廳|カフェ)' -and $all -match '(課程表|スケジュール)') {
            Log "landed on Lobby -> return to outer loop for recovery"
            return 'LOBBY'
        }
        if ($all -match '出席簿|簽到簿') {
            $p = Pt $rect 0.50 0.90
            Log "attendance overlay -> click ($($p.X),$($p.Y))"
            Invoke-Cu @("activate -Text '$winEsc'", "click -X $($p.X) -Y $($p.Y)", 'wait -Ms 1200') | Out-Null
            $unknownStreak = 0
            continue
        }
        if ($all -match 'Now Loading|Loading|第\d+話|Episode|Prologue|Epilogue') {
            Invoke-Cu @('wait -Ms 1500') | Out-Null
        } elseif ($unknownStreak -ge 3) {
            $p = Pt $rect 0.50 0.88
            Log "idle/cutscene (streak=$unknownStreak) -> tap ($($p.X),$($p.Y))"
            Invoke-Cu @("activate -Text '$winEsc'", "click -X $($p.X) -Y $($p.Y)", 'wait -Ms 1200') | Out-Null
            $unknownStreak = 0
        } else {
            Invoke-Cu @('wait -Ms 1200') | Out-Null
        }
    }
    return 'TIMEOUT'
}

try {
    $winEsc = $Window -replace "'", "''"
    if (-not $NoLease) {
        $leaseAcquired = Enter-CUScriptSession -RunnerPath $cu -AgentId $AgentId -Display $Display -WindowQuery $Window -RepoRoot $root -TtlSec $leaseCfg.TtlSec
    } else {
        Invoke-Cu @("activate -Text '$winEsc'") | Out-Null
    }

    $rect = Get-DisplayRect
    Log "Started for window='$Window' on display='$Display' rect=($($rect.L),$($rect.T)) $($rect.W)x$($rect.H)"

    if ($QuestFrom -gt 0) {
        for ($q = $QuestFrom; $q -le $QuestTo; $q++) {
            $script:questNo = $q; $script:autoFormed = $false
            $tab = if ($isJp) { Pt $rect 0.7375 0.152 } else { Pt $rect 0.84 0.153 }; $ps = Pt $rect 0.75 0.55
            $amt = if ($q -le 4) { 30 } else { -30 }
            $o = Invoke-Cu @("activate -Text '$winEsc'", "click -X $($tab.X) -Y $($tab.Y)", 'wait -Ms 1000', "scroll -X $($ps.X) -Y $($ps.Y) -Amount $amt", 'wait -Ms 1200', 'ocr')
            $L = Get-Lines $o
            $num = '{0:00}' -f $q
            $ap0 = if ($o -match '"(\d+)/\d+"') { [int]$Matches[1] } else { -1 }
            $row = $L | Where-Object { $_.T -match "^$num\b" -and $_.X -gt ($rect.L + 0.53 * $rect.W) -and $_.X -lt ($rect.L + 0.61 * $rect.W) } | Select-Object -First 1
            $btn = if ($row) { $L | Where-Object { $_.T -eq '入場' -and [Math]::Abs($_.Y - $row.Y - 17) -lt (0.04 * $rect.H) } | Select-Object -First 1 }
            if (-not $btn) { Log "ERROR: Quest $num entry not found"; exit 1 }
            $o = Invoke-Cu @("click -X $($btn.X) -Y $($btn.Y)", "wait_for -Condition ocr -Text '任務開始' -Timeout 6", 'wait -Ms 500', 'ocr')
            $L = Get-Lines $o
            $start = $L | Where-Object { $_.T -eq '任務開始' } | Select-Object -First 1
            $okTitle = $L | Where-Object { $_.T -match "^$num\b" -and $_.X -lt ($rect.L + 0.5 * $rect.W) }
            if (-not $start -or -not $okTitle) { Log "ERROR: Quest $num popup mismatch"; exit 1 }
            Log "Quest $num (AP $ap0) -> start"
            Invoke-Cu @("click -X $($start.X) -Y $($start.Y)", 'wait -Ms 2500') | Out-Null
            $res = Run-VnAndBattleUntilEventHub $rect $winEsc 300
            $o = Invoke-Cu @('wait -Ms 1000', 'ocr')
            $ap1 = if ($o -match '"(\d+)/\d+"') { [int]$Matches[1] } else { -1 }
            Log "Quest $num result=$res AP $ap0->$ap1 autoFormed=$($script:autoFormed)"
            if ($res -eq 'OUT_OF_AP') { exit 2 }
            if ($res -ne 'EVENT_HUB' -or $ap1 -lt 0 -or ($ap0 - $ap1) -lt 5) { Log "ERROR: Quest $num not confirmed as cleared"; exit 1 }
        }
        Log "DONE! Quest $QuestFrom..$QuestTo finished"
        exit 0
    }

    # ============================================================
    # PHASE 1: Clear all Event Story tab stages
    # ============================================================
    $stagesCleared = 0
    $scrolledAfterReplay = $false
    $needSelectStoryTab = [bool]$StoryOnly
    $idleLoops = 0
    $emptyStreak = 0

    while (((Get-Date) - $t0).TotalSeconds -lt $MaxSec) {
        Renew-IfNeeded
        $ocrOut = Invoke-Cu @('ocr')
        $L = Get-Lines $ocrOut
        $all = ($L | ForEach-Object { $_.T }) -join ' | '

        # Safety guard
        if ($all -match 'AP回復|回復AP|AP不足|APが不足|青輝石.*(消費|使用|消耗|購入|購買)') {
            Invoke-Cu @("activate -Text '$winEsc'", "key -Keys 'esc'", 'wait -Ms 500') | Out-Null
            Log "SAFETY STOP: AP shortage / Pyroxene refill popup detected."
            exit 2
        }

        # Dismiss stray reward overlay
        if ($all -match '獲得獎勵|報酬獲得|報酬を獲得|TAP TO CONTINUE') {
            $okBtn = $L | Where-Object { $_.T -match '^(OK|確認|確定)$' -and $_.Y -gt ($rect.T + 0.72 * $rect.H) } | Select-Object -First 1
            if ($okBtn) {
                Log "dismiss reward overlay -> click '$($okBtn.T)' ($($okBtn.X),$($okBtn.Y))"
                Invoke-Cu @("activate -Text '$winEsc'", "click -X $($okBtn.X) -Y $($okBtn.Y)", 'wait -Ms 900') | Out-Null
            } else {
                $p = Pt $rect 0.50 0.90
                Log "dismiss reward overlay"
                Invoke-Cu @("activate -Text '$winEsc'", "click -X $($p.X) -Y $($p.Y)", 'wait -Ms 700') | Out-Null
            }
            continue
        }

        # If we are already inside a VN story / skip dialog / battle / battle result (e.g. script started mid-story)
        $menuBtn = $L | Where-Object { $_.T -match '^MENU$' -and $_.X -gt ($rect.L + 0.85 * $rect.W) -and $_.Y -lt ($rect.T + 0.12 * $rect.H) } | Select-Object -First 1
        if ($menuBtn -or ($all -match '是否略過|スキップしますか|Battle Complete|VICTORY|Mission Complete')) {
            $res = Run-VnAndBattleUntilEventHub $rect $winEsc
            if ($res -eq 'OUT_OF_AP') { exit 2 }
            if ($res -eq 'TIMEOUT') { Log "ERROR: timeout inside mid-story"; exit 1 }
            $stagesCleared++
            continue
        }

        # If Stage Info popup is already open
        if ($all -match '章節資訊|ステージ情報|エピソード情報|チャプター情報|任務情報|任務資訊|進入章節|ストーリー開始|任務開始|獲得期待獎勵|獲得期待報酬|獲得可能報酬') {
            if ($StoryOnly -and $all -match '任務目標|掃討|掃蕩') {
                Log "StoryOnly: this popup is a Quest/Challenge stage -> closing with Esc, Story done."
                Invoke-Cu @("activate -Text '$winEsc'", "key -Keys 'esc'", 'wait -Ms 600') | Out-Null
                break
            }
            $isFirstClear = ($all -match '首次|初回')
            if (-not $isFirstClear) {
                Log "Stage popup has no First-Clear marker (首次/初回) -> closing with Esc."
                Invoke-Cu @("activate -Text '$winEsc'", "key -Keys 'esc'", 'wait -Ms 600') | Out-Null
                if (-not $scrolledAfterReplay) {
                    $scrolledAfterReplay = $true
                    $ps = Pt $rect 0.75 0.55
                    Log "Scrolling Story list down once to check for more stages..."
                    Invoke-Cu @("activate -Text '$winEsc'", "scroll -X $($ps.X) -Y $($ps.Y) -Amount -8", 'wait -Ms 700') | Out-Null
                    continue
                } else {
                    Log "Confirmed: all Story stages already cleared!"
                    break
                }
            }

            # Check AP preview if present (e.g. 181→171)
            $apMatch = [regex]::Match($all, '(\d+)\s*[→\->]+\s*(\d+)')
            $apNote = if ($apMatch.Success) { "AP $($apMatch.Groups[1].Value)->$($apMatch.Groups[2].Value)" } else { "AP?" }
            $stageMatch = [regex]::Match($all, '(?:^|\|\s*)(0?\d|1\d|2\d)\s*[\| ]')
            $stLabel = if ($stageMatch.Success) { "Stage $($stageMatch.Groups[1].Value)" } else { "Stage #$($stagesCleared + 1)" }

            $startBtn = $L | Where-Object { $_.T -match '^(進入章節|ストーリー開始|任務開始|エピソード開始|エピソード入場)$' } | Select-Object -First 1
            $scrolledAfterReplay = $false
            if ($startBtn) {
                Log "Entering $stLabel (first-clear, $apNote) -> click '$($startBtn.T)' ($($startBtn.X),$($startBtn.Y))"
                Invoke-Cu @("activate -Text '$winEsc'", "click -X $($startBtn.X) -Y $($startBtn.Y)", 'wait -Ms 2500') | Out-Null
            } else {
                Log "Entering $stLabel (first-clear, $apNote) -> Space"
                Invoke-Cu @("activate -Text '$winEsc'", "key -Keys 'space'", 'wait -Ms 2500') | Out-Null
            }

            $res = Run-VnAndBattleUntilEventHub $rect $winEsc
            if ($res -eq 'OUT_OF_AP') { exit 2 }
            if ($res -eq 'TIMEOUT') { Log "ERROR: timeout while running $stLabel"; exit 1 }
            $stagesCleared++
            Log "Finished $stLabel (total cleared this run: $stagesCleared)"
            continue
        }

        # Event Main Screen
        $hasEventTabs = ($all -match '\bStory\b') -and ($all -match '\bQuest\b') -and ($all -match '\bChallenge\b|舉辦期間|開催期間')
        if ($hasEventTabs) {
            $idleLoops = 0
            if ($needSelectStoryTab) {
                $storyTab = $L | Where-Object { $_.T -match '^Story$' -and $_.Y -lt ($rect.T + 0.25 * $rect.H) } | Select-Object -First 1
                if ($storyTab) {
                    Log "Re-selecting Story tab at ($($storyTab.X),$($storyTab.Y))"
                    Invoke-Cu @("activate -Text '$winEsc'", "click -X $($storyTab.X) -Y $($storyTab.Y)", 'wait -Ms 700') | Out-Null
                    $needSelectStoryTab = $false
                    continue
                }
                if ($StoryOnly) { Invoke-Cu @('wait -Ms 700') | Out-Null; continue }   # never click an entry on an unknown tab
            }
            # Find all unlocked '入場' buttons on the right list; pick the BOTTOM-MOST one
            # (since stages unlock sequentially 01->02->...->N, bottom-most unlocked 入場 is always the newest stage!)
            $enterBtns = @($L | Where-Object {
                $_.T -match '^入場$' -and
                $_.X -gt ($rect.L + 0.80 * $rect.W) -and
                $_.Y -gt ($rect.T + 0.18 * $rect.H) -and
                $_.Y -lt ($rect.T + 0.96 * $rect.H)
            } | Sort-Object Y)

            if ($enterBtns.Count -eq 0) {
                # The list may still be fading in after a stage, or be scrolled away: re-poll, then look down and up
                $emptyStreak++
                if ($emptyStreak -le 3) { Invoke-Cu @('wait -Ms 700') | Out-Null; continue }
                if ($emptyStreak -le 5) {
                    $amt = if ($emptyStreak -eq 4) { -8 } else { 30 }
                    $ps = Pt $rect 0.75 0.55
                    Log "No '入場' visible; scrolling Story list ($amt)..."
                    Invoke-Cu @("activate -Text '$winEsc'", "scroll -X $($ps.X) -Y $($ps.Y) -Amount $amt", 'wait -Ms 1000') | Out-Null
                    continue
                }
                Log "No unlocked '入場' found -> Story tab complete!"
                break
            }
            $emptyStreak = 0

            $targetBtn = $enterBtns[$enterBtns.Count - 1]
            if ($StoryOnly) { $needSelectStoryTab = $true }   # re-check the tab before the next entry
            Log "Clicking bottom-most '入場' ($($enterBtns.Count) visible) at ($($targetBtn.X),$($targetBtn.Y))"
            Invoke-Cu @("activate -Text '$winEsc'", "click -X $($targetBtn.X) -Y $($targetBtn.Y)", 'wait -Ms 750') | Out-Null
            continue
        }

        # Daily reset / Attendance / Notice / Lobby recovery
        if ($all -match '日期已變|日付が変更') {
            Log "Daily reset dialog -> Space"
            Invoke-Cu @("activate -Text '$winEsc'", "key -Keys 'space'", 'wait -Ms 2500') | Out-Null
            $idleLoops = 0
            continue
        }
        if ($all -match '出席簿|簽到簿') {
            $p = Pt $rect 0.50 0.92
            Log "Attendance book -> click ($($p.X),$($p.Y))"
            Invoke-Cu @("activate -Text '$winEsc'", "click -X $($p.X) -Y $($p.Y)", 'wait -Ms 1200') | Out-Null
            $idleLoops = 0
            continue
        }
        if ($all -match '(咖啡廳|カフェ)' -and $all -match '(課程表|スケジュール)') {
            # On Lobby! Click bottom-right 任務/お仕事 to reach Campaign hub -> Event icon
            $p = Pt $rect 0.935 0.925
            Log "On Lobby -> clicking Campaign/Work ($($p.X),$($p.Y))"
            Invoke-Cu @("activate -Text '$winEsc'", "click -X $($p.X) -Y $($p.Y)", 'wait -Ms 1500') | Out-Null
            $idleLoops = 0
            continue
        }
        if ($all -match '(戰術大賽|戦術対抗戦|學園交流會|学園交流会|懸賞通緝|指名手配)') {
            # On Campaign/Work hub! Click top-left Event circular icon
            $evIcon = $L | Where-Object { $_.T -match '距離結束|開催期間|あと\d+|剩餘|イベント' -and $_.X -lt ($rect.L + 0.30 * $rect.W) -and $_.Y -lt ($rect.T + 0.35 * $rect.H) } | Select-Object -First 1
            $p = if ($evIcon) { [pscustomobject]@{ X = $evIcon.X; Y = $evIcon.Y } } else { Pt $rect 0.055 0.145 }
            Log "On Campaign Hub -> clicking Event icon ($($p.X),$($p.Y))"
            Invoke-Cu @("activate -Text '$winEsc'", "click -X $($p.X) -Y $($p.Y)", 'wait -Ms 1800') | Out-Null
            $needSelectStoryTab = $true
            $idleLoops = 0
            continue
        }

        $idleLoops++
        if ($idleLoops -eq 2 -or $idleLoops -eq 5) {
            Log "Unrecognized screen (idle=$idleLoops) -> refocusing '$Window'"
            Invoke-Cu @("activate -Text '$winEsc'", 'wait -Ms 500') | Out-Null
            continue
        }
        if ($idleLoops -ge 10) {
            Log "ERROR: Stuck on unrecognized screen after $idleLoops polls. OCR: $all"
            Invoke-Cu @("screenshot -Scale 0.5 -Jpeg -Out screenshots\ba_story_stuck.jpg") | Out-Null
            exit 1
        }
        Invoke-Cu @('wait -Ms 1000') | Out-Null
    }

    Log "=== Story tab done: cleared $stagesCleared stage(s) ==="

    # ============================================================
    # PHASE 2: Check Epilogue (後日談) if visible on Event screen
    # ============================================================
    $epiloguesCleared = 0
    if (-not $SkipEpilogue) {
        Renew-IfNeeded
        $L = Get-Lines (Invoke-Cu @('ocr'))
        $epBtn = $L | Where-Object { $_.T -match '後日談|後記' -and $_.X -lt ($rect.L + 0.55 * $rect.W) -and $_.Y -gt ($rect.T + 0.82 * $rect.H) } | Select-Object -First 1
        if ($epBtn) {
            Log "Found Epilogue button '$($epBtn.T)' at ($($epBtn.X),$($epBtn.Y)) -> checking..."
            Invoke-Cu @("activate -Text '$winEsc'", "click -X $($epBtn.X) -Y $($epBtn.Y)", 'wait -Ms 1200') | Out-Null
            $epOcr = Invoke-Cu @('ocr')
            $epL = Get-Lines $epOcr
            $epAll = ($epL | ForEach-Object { $_.T }) -join ' | '
            $stillHub = ($epAll -match '\bStory\b') -and ($epAll -match '\bQuest\b') -and ($epAll -match '\bChallenge\b|舉辦期間|開催期間')

            if ($stillHub) {
                Log "Epilogue did not open (probably locked or not yet available)."
            } else {
                # Carousel of cards with 再生する / 播放 / 觀看 buttons
                $playBtns = @($epL | Where-Object { $_.T -match '再生する|播放|觀看|入場' -and $_.Y -gt ($rect.T + 0.70 * $rect.H) } | Sort-Object X)
                foreach ($pb in $playBtns) {
                    Renew-IfNeeded
                    Invoke-Cu @("activate -Text '$winEsc'", "click -X $($pb.X) -Y $($pb.Y)", 'wait -Ms 700') | Out-Null
                    $popOcr = Invoke-Cu @('ocr')
                    if ($popOcr -match '首次|初回' -and $popOcr -notmatch '主な報酬をすべて獲得|已獲得全部主要獎勵') {
                        $popL = Get-Lines $popOcr
                        $goBtn = $popL | Where-Object { $_.T -match '^(エピソード入場|進入章節|故事開始|ストーリー開始)$' } | Select-Object -First 1
                        if ($goBtn) {
                            Log "Unclaimed Epilogue -> click '$($goBtn.T)' ($($goBtn.X),$($goBtn.Y))"
                            Invoke-Cu @("activate -Text '$winEsc'", "click -X $($goBtn.X) -Y $($goBtn.Y)", 'wait -Ms 2500') | Out-Null
                        } else {
                            Invoke-Cu @("activate -Text '$winEsc'", "key -Keys 'enter'", 'wait -Ms 2500') | Out-Null
                        }
                        $null = Run-VnAndBattleUntilEventHub $rect $winEsc 90
                        $epiloguesCleared++
                    } else {
                        Invoke-Cu @("activate -Text '$winEsc'", "key -Keys 'esc'", 'wait -Ms 450') | Out-Null
                    }
                }
                # Return to Event Hub
                Invoke-Cu @("activate -Text '$winEsc'", "key -Keys 'esc'", 'wait -Ms 900') | Out-Null
            }
        }
    }

    # ============================================================
    # PHASE 3: Claim Event Mission rewards (任務 / ミッション)
    # ============================================================
    $missionsClaimed = 0
    if (-not $SkipMissions) {
        Renew-IfNeeded
        $L = Get-Lines (Invoke-Cu @('ocr'))
        $misBtn = $L | Where-Object { $_.T -match '^(任務|ミッション)$' -and $_.X -lt ($rect.L + 0.55 * $rect.W) -and $_.Y -gt ($rect.T + 0.82 * $rect.H) } | Select-Object -First 1
        if ($misBtn) {
            Log "Opening Event Missions '$($misBtn.T)' at ($($misBtn.X),$($misBtn.Y))"
            Invoke-Cu @("activate -Text '$winEsc'", "click -X $($misBtn.X) -Y $($misBtn.Y)", 'wait -Ms 1200') | Out-Null

            for ($round = 1; $round -le 4; $round++) {
                Renew-IfNeeded
                $mOcr = Invoke-Cu @('ocr')
                $mL = Get-Lines $mOcr
                $mAll = ($mL | ForEach-Object { $_.T }) -join ' | '

                if ($mAll -match '獲得獎勵|報酬獲得|報酬を獲得|TAP TO CONTINUE') {
                    $p = Pt $rect 0.50 0.90
                    Invoke-Cu @("activate -Text '$winEsc'", "click -X $($p.X) -Y $($p.Y)", 'wait -Ms 700') | Out-Null
                    $missionsClaimed++
                    continue
                }

                $claimAll = $mL | Where-Object { $_.T -match '全部領取|一次領取|一括受取|すべて受取' -and $_.Y -gt ($rect.T + 0.78 * $rect.H) } | Select-Object -First 1
                if ($claimAll) {
                    Log "Missions round #$round -> clicking '$($claimAll.T)' ($($claimAll.X),$($claimAll.Y))"
                    Invoke-Cu @("activate -Text '$winEsc'", "click -X $($claimAll.X) -Y $($claimAll.Y)", 'wait -Ms 900') | Out-Null
                    # Check if reward overlay appeared
                    $afterOcr = Invoke-Cu @('ocr')
                    if ($afterOcr -match '獲得獎勵|報酬獲得|報酬を獲得|TAP TO CONTINUE') {
                        $p = Pt $rect 0.50 0.90
                        Log "Missions reward claimed! Dismissing overlay."
                        Invoke-Cu @("activate -Text '$winEsc'", "click -X $($p.X) -Y $($p.Y)", 'wait -Ms 700') | Out-Null
                        $missionsClaimed++
                    } else {
                        Log "No more claimable event missions."
                        break
                    }
                } else {
                    Log "No claim-all button found in Missions."
                    break
                }
            }

            # Return to Event Hub
            Log "Returning from Missions to Event Hub (Esc)"
            Invoke-Cu @("activate -Text '$winEsc'", "key -Keys 'esc'", 'wait -Ms 800') | Out-Null
        }
    }

    # Final status screenshot + AP summary
    $finalOcr = Invoke-Cu @('ocr', "screenshot -Scale 0.5 -Jpeg -Out screenshots\ba_story_done_$AgentId.jpg")
    $apNow = if ($finalOcr -match '(\d+/\d+)') { $Matches[1] } else { 'unknown' }
    Log "DONE! window='$Window' stagesCleared=$stagesCleared epiloguesCleared=$epiloguesCleared missionClaimRounds=$missionsClaimed remainingAP=$apNow"
    exit 0
} catch {
    if ($_.Exception.Message -like '*ABORTED_BY_USER*') { Log 'ABORTED_BY_USER'; exit 9 }
    if ($_.Exception.Message -like '*DAEMON_OUTDATED*') { Write-Output $_.Exception.Message; exit 11 }
    throw
} finally {
    if ($leaseAcquired) { Exit-CUScriptSession -RunnerPath $cu -AgentId $AgentId -Display $Display }
}
