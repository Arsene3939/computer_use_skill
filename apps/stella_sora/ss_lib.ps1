# ステラソラ / 星塔旅人：per-instance Android helpers (dot-source this file).
# Input goes straight into Android (`ld -s <i> input tap`), state is read by OCR on an Android screencap,
# so nothing depends on window position, overlap, DPI, LDPlayer overlays or the synchronizer.
# ld.exe only sees the emulators from the interactive session -> everything runs through the
# computer_use daemon (`exec` / `ocr -Image` actions of computer_use.ps1).
#
# Coordinates are in a 1600x900 base (scaled to each instance's real resolution from `ldconsole list2`).
# Instances: SS-Init detects each instance's server from its installed package (com.YoStarJP.* -> JP / OCR
# lang ja, com.Stargazer.* -> TW / OCR default zh-Hant), so any index works (per-machine index mapping lives in
# local\preference.md; a server on a non-default index is logged as e.g. "TW#3"). Fallback when detection fails: 0 = JP, 2 = TW. A $SS_Lang hashtable set before
# dot-sourcing pins the OCR language per index.

$ErrorActionPreference = 'Stop'
$script:SS_Root   = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$script:SS_Runner = Join-Path $SS_Root 'run_in_session1.ps1'
$script:SS_LdDir  = if ($env:LDPLAYER_DIR) { $env:LDPLAYER_DIR } else {
  @('C:\LDPlayer\LDPlayer9', 'F:\LDPlayer\LDPlayer9', 'D:\LDPlayer\LDPlayer9') | Where-Object { Test-Path (Join-Path $_ 'ldconsole.exe') } | Select-Object -First 1
}
if (-not $script:SS_LdDir) { $script:SS_LdDir = 'C:\LDPlayer\LDPlayer9' }
$script:SS_LangFixed = [bool]$SS_Lang
if (-not $SS_Lang) { $script:SS_Lang = @{ 0 = 'ja'; 2 = '' } }
$script:SS_Names  = @{ 0 = 'JP'; 2 = 'TW' }
$script:SS_Pkg    = @{}
$script:SS_Res    = @{}
$script:SS_Pics   = @{}

# $env:SS_AGENT_ID (optional): agent id passed to the daemon, so calls pass while this agent holds a Display Lease.
# Since PR #8, headless `exec` bypasses the Input Lock, Display Lease, and User Lock; the retry loop below
# stays as a safeguard if any non-headless command hits DISPLAY_LEASE_DENIED/CONFLICT.
# ABORTED_BY_USER -> exit 9 at once; DAEMON_OUTDATED (or runner exit code 3) -> exit 3 at once (no retry).
$script:SS_Agent = $env:SS_AGENT_ID
function Invoke-CU([string[]]$Batch) {
  for ($try = 0; ; $try++) {
    $exitCode = 0
    try {
      $global:LASTEXITCODE = 0
      $out = if ($SS_Agent) { & $SS_Runner -AgentId $SS_Agent -Batch @Batch 2>&1 } else { & $SS_Runner -Batch @Batch 2>&1 }
      if ($null -ne $LASTEXITCODE) { $exitCode = [int]$LASTEXITCODE }
    } catch { $out = "ERROR: $_" }
    $s = (($out | ForEach-Object { "$_" }) -join "`n")
    if ($s -match '(?m)^ERROR:.*ABORTED_BY_USER') { Write-Host 'ERROR: ABORTED_BY_USER'; Write-Host 'RESULT: ABORTED'; exit 9 }
    if ($s -match '(?m)^ERROR:.*DAEMON_OUTDATED' -or $exitCode -eq 3) {
      $msg = ($s -split "`n" | Where-Object { $_ -match '(?m)^ERROR:.*DAEMON_OUTDATED' } | Select-Object -First 1)
      if (-not $msg) { $msg = 'ERROR: DAEMON_OUTDATED' }
      Write-Host $msg
      Write-Host 'RESULT: DAEMON_OUTDATED'
      exit 3
    }
    if ($s -match 'DISPLAY_LEASE_(DENIED|CONFLICT)' -and $try -lt 120) {
      if ($try % 10 -eq 0) { Write-Host "[$(Get-Date -Format 'HH:mm:ss')] display leased by another agent -> waiting" }
      Start-Sleep -Milliseconds 1000; continue
    }
    return $s
  }
}

function SS-Log([string]$msg) { Write-Host ("[{0}] {1}" -f (Get-Date -Format 'HH:mm:ss'), $msg) }

function SS-Ld([string]$args_, [int]$timeout = 50) {   # killing a blocked ld.exe SIGINTs all of Android -> be patient
  return Invoke-CU @("exec -Text '$SS_LdDir\$args_' -Timeout $timeout")
}

function SS-List {
  $out = SS-Ld 'ldconsole.exe list2'
  $r = @{}
  foreach ($line in ($out -split "`n")) {
    $p = $line.Trim() -split ','
    # parse from the right: the title is not UTF-8 and can swallow its own comma ("台," -> "??")
    $n = $p.Count
    if ($n -ge 9 -and $p[0] -match '^\d+$' -and $p[$n - 1] -match '^\d+$') {
      $r[[int]$p[0]] = [pscustomobject]@{ Index = [int]$p[0]; Started = ($p[$n - 6] -eq '1'); Pid = [int]$p[$n - 5]; W = [int]$p[$n - 3]; H = [int]$p[$n - 2] }
    }
  }
  return $r
}

function SS-Init([int[]]$instances = @(0, 2)) {
  $list = SS-List
  foreach ($i in $instances) {
    if (-not $list.ContainsKey($i) -or -not $list[$i].Started) { throw "instance $i not running" }
    $SS_Res[$i] = @($list[$i].W, $list[$i].H)
    $pics = $null
    $cfg = Join-Path $SS_LdDir "vms\config\leidian$i.config"
    if (Test-Path $cfg) { try { $pics = (Get-Content $cfg -Raw -Encoding UTF8 | ConvertFrom-Json).'statusSettings.sharedPictures' } catch {} }
    if (-not $pics) { $pics = Join-Path $env:USERPROFILE 'Documents\XuanZhi9\Pictures' }
    $SS_Pics[$i] = $pics
    SS-DetectServer $i
  }
}

# Server of an instance from its installed Stella Sora package (index-independent).
function SS-DetectServer([int]$i) {
  $out = SS-Ld "ld.exe -s $i pm list packages"
  $pkg = $out -split "`n" | Where-Object { $_ -match 'package:(\S*stellasora\S*)' } | ForEach-Object { $Matches[1] } | Select-Object -First 1
  $srv = $null; $lang = ''
  if ($pkg -match 'YoStarJP') { $srv = 'JP'; $lang = 'ja' } elseif ($pkg -match 'Stargazer') { $srv = 'TW' }
  if ($srv) {
    $SS_Pkg[$i] = $pkg
    $SS_Names[$i] = if (($srv -eq 'JP' -and $i -eq 0) -or ($srv -eq 'TW' -and $i -eq 2)) { $srv } else { "$srv#$i" }
    if (-not $SS_LangFixed) { $SS_Lang[$i] = $lang }
  } elseif (-not $SS_Names.ContainsKey($i)) { $SS_Names[$i] = "#$i" }
}

function SS-Px([int]$i, [double]$x, [double]$y) {
  $w = $SS_Res[$i][0]; $h = $SS_Res[$i][1]
  return @([int][math]::Round($x * $w / 1600), [int][math]::Round($y * $h / 900))
}

function SS-Tap([int]$i, [double]$x, [double]$y) {
  $p = SS-Px $i $x $y
  $null = SS-Ld "ld.exe -s $i input tap $($p[0]) $($p[1])"
}

function SS-Swipe([int]$i, [double]$x1, [double]$y1, [double]$x2, [double]$y2, [int]$ms = 800) {
  $a = SS-Px $i $x1 $y1; $b = SS-Px $i $x2 $y2
  $null = SS-Ld "ld.exe -s $i input swipe $($a[0]) $($a[1]) $($b[0]) $($b[1]) $ms"
}

function SS-Key([int]$i, [string]$key) { $null = SS-Ld "ld.exe -s $i input keyevent $key" }   # e.g. KEYCODE_BACK

# Screencap + OCR in one daemon round trip. Returns lines @{Text; Norm; X; Y} in 1600x900 base coords.
# $rect = 'x,y,w,h' in base coords (optional).
function SS-Ocr([int]$i, [string]$rect = '', [double]$scale = 1, [switch]$NoCap) {
  $name = "cu_ss_$i.png"
  $file = Join-Path $SS_Pics[$i] $name
  $kx = $SS_Res[$i][0] / 1600.0; $ky = $SS_Res[$i][1] / 900.0
  $ocr = "ocr -Image '$file'"
  if ($SS_Lang[$i]) { $ocr += " -Lang $($SS_Lang[$i])" }
  if ($rect) {
    $p = $rect -split ','
    $ocr += (" -Rect '{0},{1},{2},{3}'" -f [int]([double]$p[0] * $kx), [int]([double]$p[1] * $ky), [int]([double]$p[2] * $kx), [int]([double]$p[3] * $ky))
  }
  if ($scale -gt 1) { $ocr += " -Scale $scale" }
  $cmds = @($ocr)
  if (-not $NoCap) { $cmds = @("exec -Text '$SS_LdDir\ld.exe -s $i screencap -p /sdcard/Pictures/$name' -Timeout 50") + $cmds }
  $out = Invoke-CU $cmds
  $lines = @()
  foreach ($l in ($out -split "`n")) {
    if ($l -match '^"(.*)" @ \((-?\d+),(-?\d+)\)') {
      $lines += [pscustomobject]@{
        Text = $Matches[1]; Norm = ($Matches[1] -replace '\s', '')
        X = [int]([int]$Matches[2] / $kx); Y = [int]([int]$Matches[3] / $ky)
      }
    }
  }
  if ($out -match 'ERROR') { SS-Log "  ocr error on $($SS_Names[$i]): $(($out -split "`n" | Where-Object { $_ -match 'ERROR' }) -join ' | ')" }
  return , $lines
}

function SS-Find([object[]]$lines, [string]$pattern) {
  foreach ($l in $lines) { if ($l.Norm -match $pattern) { return $l } }
  return $null
}

# Poll until a line matching $pattern appears. Returns the line or $null on timeout.
function SS-Wait([int]$i, [string]$pattern, [double]$timeout = 15, [string]$rect = '', [double]$scale = 1) {
  $deadline = (Get-Date).AddSeconds($timeout)
  do {
    $hit = SS-Find (SS-Ocr $i $rect $scale) $pattern
    if ($hit) { return $hit }
  } while ((Get-Date) -lt $deadline)
  return $null
}

# Poll until NO line matches $pattern. Returns $true when gone.
function SS-WaitGone([int]$i, [string]$pattern, [double]$timeout = 15, [string]$rect = '', [double]$scale = 1) {
  $deadline = (Get-Date).AddSeconds($timeout)
  do {
    if (-not (SS-Find (SS-Ocr $i $rect $scale) $pattern)) { return $true }
  } while ((Get-Date) -lt $deadline)
  return $false
}

# Wait for text then tap its center (optionally offset). Returns the line tapped or $null.
function SS-TapText([int]$i, [string]$pattern, [double]$timeout = 15, [string]$rect = '', [double]$dx = 0, [double]$dy = 0, [double]$scale = 1) {
  $hit = SS-Wait $i $pattern $timeout $rect $scale
  if ($hit) { SS-Tap $i ($hit.X + $dx) ($hit.Y + $dy) }
  return $hit
}

# Robust presence check for small labels: one screencap, OCR the rect at several scales (Windows OCR
# misses short CJK labels at some scales and reads them at others).
function SS-Has([int]$i, [string]$pattern, [string]$rect, [double[]]$scales = @(1, 2, 3)) {
  $first = $true
  foreach ($s in $scales) {
    $hit = SS-Find (SS-Ocr $i $rect $s -NoCap:(-not $first)) $pattern
    $first = $false
    if ($hit) { return $hit }
  }
  return $null
}