<#
.SYNOPSIS
  Local "computer use" toolkit for Windows - no external dependencies (PowerShell 5.1 + .NET + Win32).
  Eyes  : screenshot (grid) / snapshot (UI Automation element list + numbered Set-of-Mark boxes)
  Hands : SendInput mouse & keyboard with real move events (reliable in WinUI apps such as the new Paint)
  Extras: target by -Label (from last snapshot) or -Name (live UIA lookup), wait_for, launch, windows,
          activate, clipboard.

.EXAMPLES
  .\computer_use.ps1 snapshot                         # annotated screenshot + element list (labels)
  .\computer_use.ps1 snapshot -Window "Paint"         # only windows whose title/process contains text
  .\computer_use.ps1 click -Label 12                  # click element #12 of the last snapshot
  .\computer_use.ps1 click -Name "Text" -Window "Paint"   # find element by name (exact > prefix > contains)
  .\computer_use.ps1 find  -Name "Save"               # list matching elements, no click
  .\computer_use.ps1 type  -Text "hello" -Name "Search" -Clear -Enter
  .\computer_use.ps1 wait_for -Condition window  -Text "Notepad" -Timeout 10
  .\computer_use.ps1 wait_for -Condition element -Text "OK"      # also: text, gone
  .\computer_use.ps1 launch   -Text "Notepad" [-Maximize]        # Start-menu app by name
  .\computer_use.ps1 windows | activate -Text "Notepad" [-Maximize]
  .\computer_use.ps1 clipboard -Mode get | clipboard -Mode set -Text "abc"
  .\computer_use.ps1 screenshot [-Out f.png] [-NoGrid]
  .\computer_use.ps1 move|click|right_click|double_click -X 100 -Y 200
  .\computer_use.ps1 drag -X 1 -Y 2 -X2 3 -Y2 4 | path -Points "x,y;x,y;..." | circle -X -Y -Radius
  .\computer_use.ps1 key -Keys "ctrl+s" | scroll -X -Y -Amount -3 | wait -Ms 500
#>
param(
  [Parameter(Position = 0, Mandatory = $true)]
  [ValidateSet('screenshot', 'snapshot', 'find', 'screen_size', 'cursor_position', 'move', 'move_rel', 'click', 'right_click',
    'double_click', 'drag', 'path', 'circle', 'type', 'key', 'key_hold', 'scroll', 'wait', 'wait_for', 'activate', 'launch',
    'windows', 'clipboard', 'ocr', 'ocr_status', 'click_text', 'wait_change', 'wait_stable', 'pixel', 'wait_pixel', 'exec')]
  [string]$Action,
  [int]$X = -999999, [int]$Y = -999999, [int]$X2, [int]$Y2,   # global coords (may be negative on multi-monitor)
  [int]$Label = 0,
  [string]$Name,
  [string]$Window,
  [string]$ControlType,
  [int]$Radius = 30,
  [string]$Points,
  # path only: while the left button is still held, after reaching waypoint index -HoldAt (0-based),
  # run -HoldAction: 'wheel:N' (wheel clicks), 'key:X' (e.g. key:r, key:ctrl+r), 'wait:Ms'. Separate several with ';'.
  [int]$HoldAt = -1,
  [string]$HoldAction,
  [string]$Text,
  [string]$Keys,
  [int]$Amount = -3,
  [int]$Ms = 500,
  [string]$Out,
  [switch]$NoGrid,
  [switch]$NoAnnotate,
  [switch]$IncludeText,
  [switch]$Maximize,
  [switch]$Clear,
  [switch]$Enter,
  [ValidateSet('window', 'element', 'text', 'gone', 'ocr', 'ocr_gone')]
  [string]$Condition = 'element',
  # capture area "x,y,w,h" in global coords (screenshot / ocr / click_text / wait_change / wait_stable); default = target display
  [string]$Rect,
  # screenshot: resize factor (0.5 = half size); ocr: upscale factor for small text (e.g. 2)
  [double]$Scale = 1,
  # ocr / click_text / wait_for(ocr): Windows OCR language tag prefix (e.g. 'ja', 'zh-Hant'); empty = user profile default
  [string]$Lang,
  # ocr: read an image FILE instead of the screen (-Rect = x,y,w,h in image pixels; output coords in image pixels)
  [string]$Image,
  # ocr / ocr_status / click_text / wait_for(ocr): force backend for testing ('auto' = OneOCR -> RapidOCR -> Windows.Media.Ocr)
  [ValidateSet('auto', 'oneocr', 'rapidocr', 'windows_ocr')]
  [string]$OcrEngine = 'auto',
  [switch]$Jpeg,
  # click_text: which match to use (1 = first, top-to-bottom)
  [int]$Index = 1,
  # wait_pixel: expected "RRGGBB", max per-channel distance; -Not waits until it is NOT that color
  [string]$Color,
  [int]$Tolerance = 24,
  [switch]$Not,
  # wait_change / wait_stable: fraction of thumbnail pixels that must differ to count as "changed"
  [double]$Threshold = 0.01,
  [double]$Timeout = 10,
  [ValidateSet('get', 'set')]
  [string]$Mode = 'get',
  [int]$Steps = 20,
  # Which display to work on: primary (default), secondary, all, or an index (0 = primary)
  [string]$Display = 'primary'
)

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.Encoding]::UTF8

# ---------- load native layer (compile once, cache DLL) ----------
$src = Join-Path $PSScriptRoot 'cu_native.cs'
$dll = Join-Path $PSScriptRoot 'bin\cu_native.dll'
if (-not ('CU.Uia' -as [type])) {
  if (-not (Test-Path $dll) -or (Get-Item $src).LastWriteTime -gt (Get-Item $dll).LastWriteTime) {
    New-Item -ItemType Directory -Force (Split-Path $dll) | Out-Null
    $refs = 'UIAutomationClient', 'UIAutomationTypes', 'WindowsBase', 'System.Drawing' |
      ForEach-Object { [Reflection.Assembly]::LoadWithPartialName($_).Location }
    Add-Type -Path $src -ReferencedAssemblies $refs -OutputAssembly $dll -OutputType Library
  }
  Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes, WindowsBase
  Add-Type -Path $dll
}
[CU.Native]::InitDpi()
Add-Type -AssemblyName System.Drawing

# ---------- target display region (global virtual-desktop coordinates) ----------
$displays = @([CU.Native]::Displays())
function Get-Region {
  switch -Regex ($Display) {
    '^all$' { return [pscustomobject]@{ Name = 'all displays'; L = [CU.Native]::VX; T = [CU.Native]::VY; R = [CU.Native]::VX + [CU.Native]::VW; B = [CU.Native]::VY + [CU.Native]::VH; D = $null } }
    '^primary$' { $d = $displays[0] }
    '^secondary$' {
      $d = $displays | Where-Object { -not $_.Primary } | Select-Object -First 1
      if (-not $d) { Write-Warning 'Only one display found (run DisplaySwitch.exe /extend). Using primary.'; $d = $displays[0] }
    }
    '^\d+$' { $d = $displays[[int]$Display] }
    default { throw "Bad -Display '$Display' (secondary|primary|all|<index>)" }
  }
  return [pscustomobject]@{ Name = "display $($d.Index) $($d.Device)"; L = $d.Bounds.Left; T = $d.Bounds.Top; R = $d.Bounds.Right; B = $d.Bounds.Bottom; D = $d }
}
$region = Get-Region
function Get-Elements([bool]$withText) { @([CU.Uia]::Collect($Window, $withText, $region.L, $region.T, $region.R, $region.B)) }

$stateDir = Join-Path $PSScriptRoot 'state'
$snapFile = Join-Path $stateDir 'snapshot.json'

# ---------- helpers ----------
function Get-ScreenSize { @([CU.Native]::GetSystemMetrics(0), [CU.Native]::GetSystemMetrics(1)) }

function Format-Elem($e) {
  $lbl = if ($e.Label -gt 0) { "[$($e.Label)]" } else { '[-]' }
  $st = if ($e.State) { "  {$($e.State)}" } else { '' }
  "{0,-5} {1,-12} `"{2}`" @ ({3},{4}){5}" -f $lbl, $e.Type, $e.Name, $e.X, $e.Y, $st
}

function Find-Elements([string]$query, [bool]$withText) {
  $all = Get-Elements $withText
  if ($ControlType) { $all = @($all | Where-Object { $_.Type -like "*$ControlType*" }) }
  $q = $query.ToLower()
  $exact = @($all | Where-Object { $_.Name.ToLower() -eq $q })
  if ($exact.Count) { return $exact }
  $prefix = @($all | Where-Object { $_.Name.ToLower().StartsWith($q) })
  if ($prefix.Count) { return $prefix }
  return @($all | Where-Object { $_.Name.ToLower().Contains($q) })
}

# Resolve the target point from -Label / -Name / -X -Y. Returns $null when none was given.
function Resolve-Target {
  if ($Label -gt 0) {
    if (-not (Test-Path $snapFile)) { throw 'No snapshot yet - run "snapshot" first.' }
    $e = (Get-Content $snapFile -Raw -Encoding UTF8 | ConvertFrom-Json) | Where-Object { $_.Label -eq $Label } | Select-Object -First 1
    if (-not $e) { throw "Label $Label not found in last snapshot." }
    Write-Host "-> [$Label] $($e.Type) `"$($e.Name)`" @ ($($e.X),$($e.Y))"
    return [pscustomobject]@{ X = [int]$e.X; Y = [int]$e.Y }
  }
  if ($Name) {
    $m = @(Find-Elements $Name $IncludeText.IsPresent)
    if (-not $m.Count) { throw "No visible element matching '$Name'$(if ($Window) { " in window '$Window'" })." }
    $e = $m[0]
    $more = if ($m.Count -gt 1) { "  ($($m.Count) matches, using first; refine with -Window/-ControlType)" } else { '' }
    Write-Host "-> $($e.Type) `"$($e.Name)`" @ ($($e.X),$($e.Y)) in `"$($e.Window)`"$more"
    return [pscustomobject]@{ X = $e.X; Y = $e.Y }
  }
  if ($X -ne -999999 -and $Y -ne -999999) { return [pscustomobject]@{ X = $X; Y = $Y } }
  return $null
}

function Invoke-Hold {
  # Runs -HoldAction while the mouse button is still down (used by path -HoldAt).
  foreach ($step in @($HoldAction -split ';' | Where-Object { $_ })) {
    $kind, $arg = $step -split ':', 2
    switch ($kind.Trim().ToLower()) {
      'wheel' { [CU.Native]::Wheel([int]$arg) }
      'key'   { Send-Keys $arg.Trim() }
      'wait'  { Start-Sleep -Milliseconds ([int]$arg) }
      default { throw "Unknown -HoldAction step: $step (use wheel:N | key:X | wait:Ms)" }
    }
    Start-Sleep -Milliseconds 120
  }
}

function Invoke-Path([int[][]]$pts) {
  [CU.Native]::Move($pts[0][0], $pts[0][1]); Start-Sleep -Milliseconds 50
  [CU.Native]::LeftDown(); Start-Sleep -Milliseconds 50
  if ($HoldAction -and $HoldAt -eq 0) { Invoke-Hold }
  for ($i = 1; $i -lt $pts.Count; $i++) {
    [CU.Native]::GlideTo($pts[$i - 1][0], $pts[$i - 1][1], $pts[$i][0], $pts[$i][1], $Steps)
    if ($HoldAction -and $HoldAt -eq $i) { Invoke-Hold }
  }
  Start-Sleep -Milliseconds 50; [CU.Native]::LeftUp()
}

$vkMap = @{
  ctrl = 0x11; control = 0x11; alt = 0x12; shift = 0x10; win = 0x5B; enter = 0x0D; return = 0x0D; esc = 0x1B; escape = 0x1B
  tab = 0x09; space = 0x20; backspace = 0x08; delete = 0x2E; del = 0x2E; home = 0x24; end = 0x23; pageup = 0x21; pagedown = 0x22
  left = 0x25; up = 0x26; right = 0x27; down = 0x28; insert = 0x2D
}
function Get-Vk([string]$n) {
  $n = $n.ToLower()
  if ($vkMap.ContainsKey($n)) { return [uint16]$vkMap[$n] }
  if ($n -match '^f([1-9]|1[0-2])$') { return [uint16](0x6F + [int]$Matches[1]) }
  if ($n.Length -eq 1 -and $n -match '[a-z0-9]') { return [uint16][char]$n.ToUpper() }
  throw "Unknown key: $n"
}
function Send-Keys([string]$combo, [int]$holdMs = 20) {
  $vks = @($combo -split '\+' | ForEach-Object { Get-Vk $_.Trim() })
  foreach ($vk in $vks) { [CU.Native]::Key($vk, $false); Start-Sleep -Milliseconds 20 }
  if ($holdMs -gt 20) { Start-Sleep -Milliseconds ($holdMs - 20) }
  [array]::Reverse($vks)
  foreach ($vk in $vks) { [CU.Native]::Key($vk, $true); Start-Sleep -Milliseconds 20 }
}

function Find-Window([string]$q) {
  $ws = @([CU.Uia]::Windows() | Where-Object { $_.Class -notlike 'Shell_*TrayWnd' })
  $w = $ws | Where-Object { $_.Title -like "*$q*" } | Select-Object -First 1
  if (-not $w) { $w = $ws | Where-Object { $_.Process -like "*$q*" } | Select-Object -First 1 }
  return $w
}

# Bring a window onto the target display (unless -Display all), optionally maximized, and focus it.
function Set-WindowOnTarget($w) {
  $h = [IntPtr]$w.Hwnd
  if ($region.D) {
    $cx = ($w.Left + $w.Right) / 2; $cy = ($w.Top + $w.Bottom) / 2
    $inside = $cx -ge $region.L -and $cx -lt $region.R -and $cy -ge $region.T -and $cy -lt $region.B
    if (-not $inside -or $Maximize) { [CU.Native]::MoveToDisplay($h, $region.D, $Maximize.IsPresent) }
  }
  elseif ($Maximize) { [CU.Native]::ShowWindow($h, 3) | Out-Null }
  [CU.Native]::ForceForeground($h, $false)
}

# Capture area: -Rect "x,y,w,h" (global) or the whole target display
function Get-CaptureRect {
  if ($Rect) {
    $a = @($Rect -split ',' | ForEach-Object { [int]$_.Trim() })
    if ($a.Count -ne 4) { throw "-Rect must be 'x,y,w,h'" }
    return [pscustomobject]@{ L = $a[0]; T = $a[1]; R = $a[0] + $a[2]; B = $a[1] + $a[3] }
  }
  return [pscustomobject]@{ L = $region.L; T = $region.T; R = $region.R; B = $region.B }
}
$cap = Get-CaptureRect

function Get-ScreenBitmap($r) {
  $bmp = New-Object System.Drawing.Bitmap ($r.R - $r.L), ($r.B - $r.T)
  $g = [System.Drawing.Graphics]::FromImage($bmp)
  $g.CopyFromScreen($r.L, $r.T, 0, 0, $bmp.Size); $g.Dispose()
  return $bmp
}

function Resize-Bitmap($bmp, [double]$f) {
  $w = [Math]::Max(1, [int]($bmp.Width * $f)); $h = [Math]::Max(1, [int]($bmp.Height * $f))
  $out = New-Object System.Drawing.Bitmap $w, $h
  $g = [System.Drawing.Graphics]::FromImage($out)
  $g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
  $g.DrawImage($bmp, 0, 0, $w, $h); $g.Dispose()
  return $out
}

# Capture $cap. Drawing callbacks receive GLOBAL coordinates (graphics is translated).
# -Scale resizes the saved image (coordinates in grid labels stay global); -Jpeg saves a smaller JPEG.
function Save-Screen([string]$prefix, [scriptblock]$draw) {
  $w = $cap.R - $cap.L; $h = $cap.B - $cap.T
  $bmp = Get-ScreenBitmap $cap
  $g = [System.Drawing.Graphics]::FromImage($bmp)
  $g.TranslateTransform(-$cap.L, -$cap.T)
  if ($draw) { & $draw $g $w $h }
  $p = New-Object CU.Native+POINT; [CU.Native]::GetCursorPos([ref]$p) | Out-Null
  $cp = New-Object System.Drawing.Pen ([System.Drawing.Color]::Lime), ([float][Math]::Max(2.0, 2.0 / $Scale))
  $cl = [int][Math]::Max(6.0, 6.0 / $Scale)
  $g.DrawLine($cp, $p.X - $cl, $p.Y, $p.X + $cl, $p.Y); $g.DrawLine($cp, $p.X, $p.Y - $cl, $p.X, $p.Y + $cl)
  $g.Dispose()
  if ($Scale -ne 1) { $small = Resize-Bitmap $bmp $Scale; $bmp.Dispose(); $bmp = $small }
  $ext = if ($Jpeg) { 'jpg' } else { 'png' }
  $file = $Out
  if (-not $file) {
    $dir = Join-Path $PSScriptRoot 'screenshots'; New-Item -ItemType Directory -Force $dir | Out-Null
    $file = Join-Path $dir ("{0}_{1:yyyyMMdd_HHmmss_fff}.{2}" -f $prefix, (Get-Date), $ext)
  }
  if (-not [IO.Path]::IsPathRooted($file)) { $file = Join-Path (Get-Location).Path $file }  # .NET cwd != PS cwd
  if ($Jpeg) {
    $enc = [System.Drawing.Imaging.ImageCodecInfo]::GetImageEncoders() | Where-Object { $_.MimeType -eq 'image/jpeg' }
    $ep = New-Object System.Drawing.Imaging.EncoderParameters 1
    $ep.Param[0] = New-Object System.Drawing.Imaging.EncoderParameter ([System.Drawing.Imaging.Encoder]::Quality), ([long]80)
    $bmp.Save($file, $enc, $ep)
  }
  else { $bmp.Save($file, [System.Drawing.Imaging.ImageFormat]::Png) }
  $bmp.Dispose()
  return $file
}

# ---------- OCR (3-tier: OneOCR -> RapidOCR -> Windows.Media.Ocr; cached in daemon + fallback signaling) ----------
function Set-OcrBackendStatus([string]$engine, [bool]$isFallback, [string]$reason) {
  $prev = $global:CU_OcrStatus
  $changed = (-not $prev) -or ($prev.engine -ne $engine) -or ($prev.fallback -ne $isFallback) -or ($prev.reason -ne $reason)
  $st = [pscustomobject]@{
    engine     = $engine
    fallback   = $isFallback
    reason     = $reason
    updated_at = (Get-Date).ToString('yyyy-MM-ddTHH:mm:ss.fffzzz')
  }
  $global:CU_OcrStatus = $st
  if ($changed) {
    try {
      New-Item -ItemType Directory -Force $stateDir | Out-Null
      $st | ConvertTo-Json -Compress | Set-Content -Path (Join-Path $stateDir 'ocr_status.json') -Encoding UTF8
    } catch { }
    if ($isFallback) {
      [Console]::Error.WriteLine("[OCR FALLBACK] engine=$engine reason=$reason")
    }
  }
}

function Initialize-WinOcr([string]$langTag = '') {
  if (-not $global:CU_OcrEngines) {
    Add-Type -AssemblyName System.Runtime.WindowsRuntime
    $null = [Windows.Media.Ocr.OcrEngine, Windows.Foundation, ContentType = WindowsRuntime]
    $null = [Windows.Graphics.Imaging.BitmapDecoder, Windows.Foundation, ContentType = WindowsRuntime]
    $null = [Windows.Globalization.Language, Windows.Foundation, ContentType = WindowsRuntime]
    $global:CU_AsTask = [System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
      $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1' } |
      Select-Object -First 1
    $global:CU_OcrEngines = @{}
  }
  $key = if ($langTag) { $langTag.ToLower() } else { '' }
  if ($global:CU_OcrEngines.ContainsKey($key)) { return $global:CU_OcrEngines[$key] }
  $eng = $null
  if ($key) {
    $avail = @([Windows.Media.Ocr.OcrEngine]::AvailableRecognizerLanguages)
    $match = $avail | Where-Object { $_.LanguageTag.ToLower() -eq $key -or $_.LanguageTag.ToLower().StartsWith("$key-") } | Select-Object -First 1
    if (-not $match) {
      $list = ($avail | ForEach-Object LanguageTag) -join ', '
      throw "Windows OCR language '$langTag' not installed (available: $list)."
    }
    $eng = [Windows.Media.Ocr.OcrEngine]::TryCreateFromLanguage($match)
  } else {
    $eng = [Windows.Media.Ocr.OcrEngine]::TryCreateFromUserProfileLanguages()
    if (-not $eng) {
      $lang = [Windows.Media.Ocr.OcrEngine]::AvailableRecognizerLanguages | Select-Object -First 1
      if ($lang) { $eng = [Windows.Media.Ocr.OcrEngine]::TryCreateFromLanguage($lang) }
    }
  }
  if (-not $eng) { throw 'No Windows OCR language installed (Settings > Language > add a language with OCR).' }
  $global:CU_OcrEngines[$key] = $eng
  return $eng
}
function Wait-WinRT($op, [type]$t) {
  $task = $global:CU_AsTask.MakeGenericMethod($t).Invoke($null, @($op))
  $task.Wait(-1) | Out-Null
  return $task.Result
}

function Get-RapidOcrWorker([string]$langTag = '') {
  $key = if ($langTag) { $langTag.ToLower() } else { 'zh-hant' }
  if (-not $global:CU_RapidOcrWorkers) { $global:CU_RapidOcrWorkers = @{} }
  if (-not $global:CU_RapidOcrErrors) { $global:CU_RapidOcrErrors = @{} }
  if ($global:CU_RapidOcrWorkers.ContainsKey($key)) {
    $w = $global:CU_RapidOcrWorkers[$key]
    if ($w -and $w.Proc -and (-not $w.Proc.HasExited)) { return $w }
    if ($w -and $w.Proc) { try { $w.Proc.Dispose() } catch { } }
    $global:CU_RapidOcrWorkers.Remove($key)
  }
  if ($global:CU_RapidOcrErrors.ContainsKey($key)) {
    $errInfo = $global:CU_RapidOcrErrors[$key]
    if ($errInfo -and (([DateTime]::UtcNow - $errInfo.At).TotalSeconds -lt 60)) { return $null }
    $global:CU_RapidOcrErrors.Remove($key)
  }

  $scriptPath = Join-Path $PSScriptRoot 'tools\rapidocr_worker.py'
  if (-not (Test-Path $scriptPath)) {
    $global:CU_RapidOcrErrors[$key] = @{ Msg = "tools\rapidocr_worker.py not found"; At = [DateTime]::UtcNow }
    return $null
  }
  $lastErr = 'Python with rapidocr not found'
  $pyCandidates = New-Object Collections.Generic.List[string]
  if ($env:CU_PYTHON -and (Test-Path $env:CU_PYTHON)) { $pyCandidates.Add($env:CU_PYTHON) }
  foreach ($rel in @('.venv\Scripts\python.exe', 'tools\.venv\Scripts\python.exe')) {
    $p = Join-Path $PSScriptRoot $rel
    if (Test-Path $p) { $pyCandidates.Add($p) }
  }
  foreach ($p in @('python', 'py', 'python3')) { $pyCandidates.Add($p) }
  foreach ($py in $pyCandidates) {
    try {
      $psi = New-Object System.Diagnostics.ProcessStartInfo
      $psi.FileName = $py
      $psi.Arguments = "$(if ($py -eq 'py') { '-3 ' } else { '' })-u `"$scriptPath`" --lang `"$key`""
      $psi.UseShellExecute = $false
      $psi.CreateNoWindow = $true
      $psi.RedirectStandardInput = $true
      $psi.RedirectStandardOutput = $true
      $psi.RedirectStandardError = $true
      $psi.StandardOutputEncoding = [Text.Encoding]::UTF8
      $psi.StandardErrorEncoding = [Text.Encoding]::UTF8
      $proc = [System.Diagnostics.Process]::Start($psi)
      if (-not $proc) { continue }
      $task = $proc.StandardOutput.ReadLineAsync()
      if (-not $task.Wait(30000)) {
        try { $proc.Kill() } catch { }
        try { $proc.Dispose() } catch { }
        $lastErr = "RapidOCR worker startup timeout ($py)"
        continue
      }
      $line = $task.Result
      if (-not $line) {
        $errOut = try { $proc.StandardError.ReadToEnd().Trim() } catch { '' }
        try { $proc.Kill() } catch { }
        try { $proc.Dispose() } catch { }
        $lastErr = if ($errOut) { $errOut } else { "RapidOCR worker exited ($py)" }
        continue
      }
      $hs = $line | ConvertFrom-Json
      if ($hs.ready) {
        # Drain stderr continuously to prevent OS pipe buffer deadlock on long-running workers
        $null = $proc.StandardError.BaseStream.CopyToAsync([System.IO.Stream]::Null)
        $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
        $stdinWriter = New-Object System.IO.StreamWriter($proc.StandardInput.BaseStream, $utf8NoBom)
        $stdinWriter.AutoFlush = $true
        $w = [pscustomobject]@{ Proc = $proc; In = $stdinWriter; Out = $proc.StandardOutput }
        $global:CU_RapidOcrWorkers[$key] = $w
        return $w
      }
      $lastErr = if ($hs.error) { [string]$hs.error } else { 'RapidOCR init failed' }
      try { $proc.Kill() } catch { }
      try { $proc.Dispose() } catch { }
      continue
    } catch {
      $lastErr = $_.Exception.Message
    }
  }
  $global:CU_RapidOcrErrors[$key] = @{ Msg = $lastErr; At = [DateTime]::UtcNow }
  return $null
}

function Invoke-RapidOcrBitmap([System.Drawing.Bitmap]$bmp, [string]$langTag, [double]$f) {
  $w = Get-RapidOcrWorker $langTag
  if (-not $w) { return $null }
  $ms = New-Object IO.MemoryStream
  try {
    $bmp.Save($ms, [System.Drawing.Imaging.ImageFormat]::Png)
    $b64 = [Convert]::ToBase64String($ms.ToArray())
  } finally {
    $ms.Dispose()
  }
  $req = '{"png_b64":"' + $b64 + '"}'
  $w.In.WriteLine($req)
  $w.In.Flush()
  $task = $w.Out.ReadLineAsync()
  if (-not $task.Wait(25000) -or (-not $task.Result)) {
    throw 'RapidOCR worker timeout or EOF'
  }
  $rep = $task.Result | ConvertFrom-Json
  if ($rep.error) { throw [string]$rep.error }
  $out = @()
  foreach ($ln in @($rep.lines)) {
    if (-not $ln -or (-not $ln.text)) { continue }
    $txt = [string]$ln.text
    $norm = ($txt -replace '\s', '').ToLower()
    if (-not $norm) { continue }
    $L = [int]($cap.L + $ln.l / $f); $T = [int]($cap.T + $ln.t / $f)
    $R = [int]($cap.L + $ln.r / $f); $B = [int]($cap.T + $ln.b / $f)
    $len = $norm.Length
    $words = @()
    for ($ci = 0; $ci -lt $len; $ci++) {
      $wl = [int]($L + ($R - $L) * $ci / $len)
      $wr = [int]($L + ($R - $L) * ($ci + 1) / $len)
      $words += [pscustomobject]@{ Norm = $norm.Substring($ci, 1); L = $wl; T = $T; R = $wr; B = $B }
    }
    $out += [pscustomobject]@{ Text = $txt; Norm = $norm; Words = $words }
  }
  return ,$out
}

# OCR the capture area -> lines: Text, Norm (no whitespace, lower-case), Words (Norm text + GLOBAL rect)
function Get-OcrLines {
  if ($Image) {
    $raw = [IO.File]::ReadAllBytes((Resolve-Path -LiteralPath $Image).Path)
    $src = [System.Drawing.Bitmap]::FromStream((New-Object IO.MemoryStream(, $raw)))
    if ($Rect) { $p = $Rect -split ','; $cap = [pscustomobject]@{ L = [int]$p[0]; T = [int]$p[1]; W = [int]$p[2]; H = [int]$p[3] } }
    else { $cap = [pscustomobject]@{ L = 0; T = 0; W = $src.Width; H = $src.Height } }
    $bmp = $src.Clone((New-Object System.Drawing.Rectangle($cap.L, $cap.T, $cap.W, $cap.H)), [System.Drawing.Imaging.PixelFormat]::Format24bppRgb)
    $src.Dispose()
  }
  else { $bmp = Get-ScreenBitmap $cap }
  $f = if ($Scale -gt 1) { $Scale } else { 1 }
  if ($f -ne 1) { $big = Resize-Bitmap $bmp $f; $bmp.Dispose(); $bmp = $big }
  try {
    $wantEngine = if ($OcrEngine -and $OcrEngine -ne 'auto') { $OcrEngine.ToLower() } elseif ($env:CU_OCR_ENGINE) { $env:CU_OCR_ENGINE.ToLower() } else { 'auto' }
    if ($wantEngine -notin 'auto', 'oneocr', 'rapidocr', 'windows_ocr') {
      throw "Unknown OcrEngine '$wantEngine' (expected: auto, oneocr, rapidocr, windows_ocr)"
    }
    $oneErr = ''
    # 1) Primary: local Windows 11 OneOCR (native neural engine, same as Win+Shift+T)
    if ($wantEngine -in 'auto', 'oneocr') {
      if ([CU.OneOcr]::Init($PSScriptRoot)) {
        try {
          $raw = [CU.OneOcr]::Recognize($bmp)
          Set-OcrBackendStatus 'oneocr' $false ''
          $lines = @()
          foreach ($ln in $raw) {
            $words = @(foreach ($wd in $ln.Words) {
              $wn = ($wd.Text -replace '\s', '').ToLower()
              if (-not $wn) { continue }
              [pscustomobject]@{
                Norm = $wn
                L = [int]($cap.L + $wd.L / $f); T = [int]($cap.T + $wd.T / $f)
                R = [int]($cap.L + $wd.R / $f); B = [int]($cap.T + $wd.B / $f)
              }
            })
            if (-not $words.Count) { continue }
            $lines += [pscustomobject]@{ Text = $ln.Text; Norm = (($words | ForEach-Object Norm) -join ''); Words = $words }
          }
          return $lines
        } catch {
          $oneErr = $_.Exception.Message
        }
      } else {
        $oneErr = [CU.OneOcr]::LastError
      }
      if ($wantEngine -eq 'oneocr') { throw "OneOCR unavailable: $oneErr" }
    } else {
      $oneErr = "skipped (forced $wantEngine)"
    }

    # 2) Fallback #1: local open-source neural OCR (RapidOCR / PP-OCR ONNX)
    $rapidErr = ''
    if ($wantEngine -in 'auto', 'rapidocr') {
      try {
        $rLines = Invoke-RapidOcrBitmap $bmp $Lang $f
        if ($null -ne $rLines) {
          $isFb = ($wantEngine -eq 'auto')
          $reason = if ($isFb) { "OneOCR unavailable ($oneErr); fell back to local RapidOCR" } else { "forced rapidocr" }
          Set-OcrBackendStatus 'rapidocr' $isFb $reason
          return $rLines
        }
        $langKey = if ($Lang) { $Lang.ToLower() } else { 'zh-hant' }
        $rapidErr = if ($global:CU_RapidOcrErrors -and $global:CU_RapidOcrErrors.ContainsKey($langKey)) { $global:CU_RapidOcrErrors[$langKey].Msg } else { 'RapidOCR unavailable' }
      } catch {
        $rapidErr = $_.Exception.Message
        $langKey = if ($Lang) { $Lang.ToLower() } else { 'zh-hant' }
        if ($global:CU_RapidOcrWorkers -and $global:CU_RapidOcrWorkers.ContainsKey($langKey)) {
          try { $global:CU_RapidOcrWorkers[$langKey].Proc.Kill() } catch { }
          try { $global:CU_RapidOcrWorkers[$langKey].Proc.Dispose() } catch { }
          $global:CU_RapidOcrWorkers.Remove($langKey)
        }
      }
      if ($wantEngine -eq 'rapidocr') { throw "RapidOCR unavailable: $rapidErr" }
    }

    # 3) Fallback #2: built-in Windows.Media.Ocr
    $isFbWin = ($wantEngine -eq 'auto')
    $winReason = if ($isFbWin) { "OneOCR unavailable ($oneErr); RapidOCR unavailable ($rapidErr); fell back to Windows.Media.Ocr" } else { "forced windows_ocr" }
    Set-OcrBackendStatus 'windows_ocr' $isFbWin $winReason
    $eng = Initialize-WinOcr $Lang
    $winBmp = $bmp
    $winF = [double]$f
    $disposeWinBmp = $false
    if ($f -eq 1 -and ($bmp.Width -le 600 -or $bmp.Height -le 450)) {
      $winBmp = Resize-Bitmap $bmp 2
      $winF = 2.0
      $disposeWinBmp = $true
    }
    $ms = New-Object IO.MemoryStream
    try {
      $winBmp.Save($ms, [System.Drawing.Imaging.ImageFormat]::Bmp); $ms.Position = 0
    } finally {
      if ($disposeWinBmp) { $winBmp.Dispose() }
    }
    $ras = [System.IO.WindowsRuntimeStreamExtensions]::AsRandomAccessStream($ms)
    $dec = Wait-WinRT ([Windows.Graphics.Imaging.BitmapDecoder]::CreateAsync($ras)) ([Windows.Graphics.Imaging.BitmapDecoder])
    $sb = Wait-WinRT ($dec.GetSoftwareBitmapAsync()) ([Windows.Graphics.Imaging.SoftwareBitmap])
    $res = Wait-WinRT ($eng.RecognizeAsync($sb)) ([Windows.Media.Ocr.OcrResult])
    $sb.Dispose(); $ms.Dispose()
    $lines = @()
    foreach ($line in $res.Lines) {
      $words = @(foreach ($wd in $line.Words) {
          $r = $wd.BoundingRect
          [pscustomobject]@{
            Norm = ($wd.Text -replace '\s', '').ToLower()
            L = [int]($cap.L + $r.X / $winF); T = [int]($cap.T + $r.Y / $winF)
            R = [int]($cap.L + ($r.X + $r.Width) / $winF); B = [int]($cap.T + ($r.Y + $r.Height) / $winF)
          }
        })
      if (-not $words.Count) { continue }
      $lines += [pscustomobject]@{ Text = $line.Text; Norm = (($words | ForEach-Object Norm) -join ''); Words = $words }
    }
    return $lines
  } finally {
    $bmp.Dispose()
  }
}

# Find text (whitespace/case-insensitive) -> matches with GLOBAL rect + center, sorted top-to-bottom
function Find-OcrText([string]$q) {
  $nq = ($q -replace '\s', '').ToLower()
  $hits = foreach ($ln in Get-OcrLines) {
    $start = 0
    while (($idx = $ln.Norm.IndexOf($nq, $start)) -ge 0) {
      $pos = 0; $sel = @()
      foreach ($wd in $ln.Words) {
        $a = $pos; $b = $pos + $wd.Norm.Length; $pos = $b
        if ($b -gt $idx -and $a -lt $idx + $nq.Length) { $sel += $wd }
      }
      $L = ($sel | Measure-Object L -Minimum).Minimum; $T = ($sel | Measure-Object T -Minimum).Minimum
      $R = ($sel | Measure-Object R -Maximum).Maximum; $B = ($sel | Measure-Object B -Maximum).Maximum
      [pscustomobject]@{ Line = $ln.Text; L = $L; T = $T; R = $R; B = $B; X = [int](($L + $R) / 2); Y = [int](($T + $B) / 2) }
      $start = $idx + [Math]::Max(1, $nq.Length)
    }
  }
  return @($hits | Sort-Object Y, X)
}

function Get-Thumb { [CU.Img]::Thumb($cap.L, $cap.T, $cap.R - $cap.L, $cap.B - $cap.T) }

# ---------- actions ----------
switch ($Action) {
  'screenshot' {
    $grid = if ($NoGrid) { $null } else {
      {
        param($g, $w, $h)
        # grid labelled in GLOBAL coordinates, so values can be passed straight to click -X -Y
        # keep labels readable after -Scale: denser grid only when the saved image is large
        # (use doubles in [Math] calls: an int first argument picks the int overload and truncates 0.5 to 0)
        $step = if ($w -gt 2000 -or $Scale -lt 1) { 100 } else { 50 }; $lab = $step * 2
        $fs = [Math]::Max(8.0, $(if ($w -gt 2000) { 14.0 } else { 8.0 }) / [Math]::Min(1.0, $Scale))
        $pen = New-Object System.Drawing.Pen ([System.Drawing.Color]::FromArgb(70, 255, 0, 0)), ([float][Math]::Max(1.0, 1.0 / $Scale))
        $font = New-Object System.Drawing.Font 'Consolas', $fs
        $brush = New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::FromArgb(220, 255, 0, 0))
        $x0 = [Math]::Ceiling($cap.L / $step) * $step; $y0 = [Math]::Ceiling($cap.T / $step) * $step
        for ($gx = $x0; $gx -lt $cap.R; $gx += $step) { $g.DrawLine($pen, $gx, $cap.T, $gx, $cap.B); if ($gx % $lab -eq 0) { $g.DrawString("$gx", $font, $brush, $gx + 1, $cap.T + 1) } }
        for ($gy = $y0; $gy -lt $cap.B; $gy += $step) { $g.DrawLine($pen, $cap.L, $gy, $cap.R, $gy); if ($gy % $lab -eq 0) { $g.DrawString("$gy", $font, $brush, $cap.L + 1, $gy + 1) } }
      }
    }
    Write-Output (Save-Screen 'shot' $grid)
    Write-Output "area: ($($cap.L),$($cap.T))-($($cap.R),$($cap.B)) scale=$Scale; grid labels are global coordinates"
  }

  'snapshot' {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $els = Get-Elements $IncludeText.IsPresent
    $tree = $sw.Elapsed.TotalSeconds
    New-Item -ItemType Directory -Force $stateDir | Out-Null
    $els | Where-Object { $_.Label -gt 0 } | Select-Object Label, Type, Name, X, Y, Window, State |
      ConvertTo-Json -Depth 3 | Set-Content $snapFile -Encoding UTF8
    $annot = if ($NoAnnotate) { $null } else {
      {
        param($g, $w, $h)
        $palette = 'Red', 'Blue', 'DarkGreen', 'DarkOrange', 'Purple', 'Teal', 'Crimson', 'DarkCyan', 'Brown', 'DeepPink'
        $font = New-Object System.Drawing.Font 'Consolas', $(if ($w -gt 2000) { 12 } else { 8 }), ([System.Drawing.FontStyle]::Bold)
        foreach ($e in $els | Where-Object { $_.Label -gt 0 }) {
          $c = [System.Drawing.Color]::FromName($palette[$e.Label % $palette.Count])
          $g.DrawRectangle((New-Object System.Drawing.Pen $c, 1), $e.Left, $e.Top, $e.Right - $e.Left, $e.Bottom - $e.Top)
          $t = "$($e.Label)"; $sz = $g.MeasureString($t, $font)
          $g.FillRectangle((New-Object System.Drawing.SolidBrush $c), $e.Left, [Math]::Max(0, $e.Top - $sz.Height + 2), $sz.Width, $sz.Height - 2)
          $g.DrawString($t, $font, [System.Drawing.Brushes]::White, $e.Left, [Math]::Max(0, $e.Top - $sz.Height + 2))
        }
      }
    }
    $file = Save-Screen 'snap' $annot
    Write-Output "screenshot: $file"
    Write-Output "region: $($region.Name) ($($region.L),$($region.T))-($($region.R),$($region.B)) - all coordinates are global"
    Write-Output ("{0} elements ({1:N2}s UIA scan). Labels saved for -Label." -f $els.Count, $tree)
    $wins = [CU.Uia]::Windows()
    Write-Output "`nWindows (top -> bottom):"
    foreach ($w in $wins) { Write-Output ("  {0}{1} [{2}, {3}] ({4},{5})-({6},{7})" -f $(if ($w.Foreground) { '* ' } else { '  ' }), $w.Title, $w.Process, $w.State, $w.Left, $w.Top, $w.Right, $w.Bottom) }
    foreach ($grp in ($els | Group-Object Window)) {
      Write-Output "`n== $($grp.Name) =="
      foreach ($e in $grp.Group) { Write-Output ('  ' + (Format-Elem $e)) }
    }
  }

  'find' {
    if (-not $Name) { throw 'find needs -Name' }
    $m = @(Find-Elements $Name $IncludeText.IsPresent)
    if (-not $m.Count) { Write-Output "no match for '$Name'"; break }
    foreach ($e in $m) { Write-Output ((Format-Elem $e) + "  in `"$($e.Window)`"") }
  }

  'screen_size' {
    foreach ($d in $displays) {
      Write-Output ("display {0} {1}{2}: ({3},{4})-({5},{6})  {7}x{8}" -f $d.Index, $d.Device, $(if ($d.Primary) { ' [primary]' } else { '' }), $d.Bounds.Left, $d.Bounds.Top, $d.Bounds.Right, $d.Bounds.Bottom, ($d.Bounds.Right - $d.Bounds.Left), ($d.Bounds.Bottom - $d.Bounds.Top))
    }
    Write-Output "target (-Display $Display): $($region.Name)"
  }
  'cursor_position' { $p = New-Object CU.Native+POINT; [CU.Native]::GetCursorPos([ref]$p) | Out-Null; Write-Output "$($p.X),$($p.Y)" }

  'move_rel' {
    $dx = if ($X -eq -999999) { 0 } else { $X }
    $dy = if ($Y -eq -999999) { 0 } else { $Y }
    [CU.Native]::MoveRel($dx, $dy, $Steps)
  }

  { $_ -in 'move', 'click', 'right_click', 'double_click' } {
    $pt = Resolve-Target
    if (-not $pt) { throw "$Action needs -X/-Y, -Label or -Name" }
    switch ($Action) {
      'move' { [CU.Native]::Move($pt.X, $pt.Y) }
      'click' { [CU.Native]::Click($pt.X, $pt.Y) }
      'right_click' { [CU.Native]::RightClick($pt.X, $pt.Y) }
      'double_click' { [CU.Native]::Click($pt.X, $pt.Y); Start-Sleep -Milliseconds 60; [CU.Native]::Click($pt.X, $pt.Y) }
    }
  }

  'drag' { Invoke-Path @(@($X, $Y), @($X2, $Y2)) }
  'path' {
    $pts = @($Points -split ';' | Where-Object { $_ } | ForEach-Object { $a = $_ -split ','; , @([int]$a[0], [int]$a[1]) })
    Invoke-Path $pts
  }
  'circle' {
    $pts = @(0..36 | ForEach-Object { $t = $_ * 2 * [Math]::PI / 36; , @([int]($X + $Radius * [Math]::Cos($t)), [int]($Y + $Radius * [Math]::Sin($t))) })
    $Steps = 3; Invoke-Path $pts
  }

  'type' {
    # optional target: click it first (like Windows-MCP Type), then optional clear / enter
    $pt = Resolve-Target
    if ($pt) { [CU.Native]::Click($pt.X, $pt.Y); Start-Sleep -Milliseconds 300 }
    if ($Clear) { Send-Keys 'ctrl+a'; Send-Keys 'backspace' }
    foreach ($c in $Text.ToCharArray()) { [CU.Native]::TypeChar($c); Start-Sleep -Milliseconds 15 }
    if ($Enter) { Send-Keys 'enter' }
  }

  'key' { Send-Keys $Keys }
  'key_hold' {
    if (-not $Keys) { throw 'key_hold needs -Keys' }
    Send-Keys $Keys $Ms
  }
  'scroll' {
    $pt = Resolve-Target
    if ($pt) { [CU.Native]::Move($pt.X, $pt.Y) }
    [CU.Native]::Wheel($Amount)
  }
  'wait' { Start-Sleep -Milliseconds $Ms }

  'exec' {
    # Run a console command line in THIS session (via the daemon: Session 1) and print its output.
    # For tools that only see the interactive desktop (e.g. LDPlayer ldconsole / ld.exe). -Timeout in seconds.
    if (-not $Text) { throw 'exec needs -Text "<command line>"' }
    # Output goes to a temp file, not pipes: tools like ld.exe leave child processes that inherit and hold
    # the pipe handles open, so ReadToEnd would never return.
    $tmp = [IO.Path]::Combine([IO.Path]::GetTempPath(), 'cu_exec_' + [Guid]::NewGuid().ToString('N') + '.txt')
    $psi = New-Object Diagnostics.ProcessStartInfo 'cmd.exe', ('/d /s /c "' + $Text + ' > "' + $tmp + '" 2>&1"')
    $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
    $p = [Diagnostics.Process]::Start($psi)
    if (-not $p.WaitForExit([int]($Timeout * 1000))) { try { $p.Kill() } catch {}; throw "exec timeout after $Timeout s" }
    $o = ''
    try {
      $fs = New-Object IO.FileStream($tmp, 'Open', 'Read', 'ReadWrite,Delete')
      $o = (New-Object IO.StreamReader($fs, [Text.Encoding]::Default)).ReadToEnd().TrimEnd(); $fs.Dispose()
      Remove-Item -LiteralPath $tmp -ErrorAction SilentlyContinue
    } catch {}
    if ($o) { Write-Output $o }
    Write-Output "exit=$($p.ExitCode)"
  }

  'wait_for' {
    # Poll UI Automation instead of taking repeated screenshots (Windows-MCP WaitFor idea)
    if (-not $Text) { throw 'wait_for needs -Text' }
    $deadline = (Get-Date).AddSeconds($Timeout); $q = $Text.ToLower()
    while ($true) {
      $hit = $null
      switch ($Condition) {
        'window' { $hit = [CU.Uia]::Windows() | Where-Object { $_.Title.ToLower().Contains($q) } | Select-Object -First 1 }
        'element' { $hit = Get-Elements $false | Where-Object { $_.Name.ToLower().Contains($q) } | Select-Object -First 1 }
        'text' { $hit = Get-Elements $true | Where-Object { $_.Name.ToLower().Contains($q) -or $_.State.ToLower().Contains($q) } | Select-Object -First 1 }
        'gone' { if (-not (Get-Elements $true | Where-Object { $_.Name.ToLower().Contains($q) })) { $hit = 'gone' } }
        'ocr' { $m = @(Find-OcrText $Text); if ($m.Count) { Write-Output "OK: '$Text' @ ($($m[0].X),$($m[0].Y)) in line `"$($m[0].Line)`""; $hit = 'ocr' } }
        'ocr_gone' { if (-not @(Find-OcrText $Text).Count) { $hit = 'gone' } }
      }
      if ($hit) {
        if ($hit -eq 'ocr') { }
        elseif ($hit -is [string]) { Write-Output "OK: '$Text' is gone" }
        elseif ($hit.PSObject.Properties['Title']) { Write-Output "OK: window `"$($hit.Title)`"" }
        else { Write-Output ("OK: " + (Format-Elem $hit) + " in `"$($hit.Window)`"") }
        break
      }
      if ((Get-Date) -gt $deadline) { throw "TIMEOUT after ${Timeout}s waiting for $Condition '$Text'" }
      Start-Sleep -Milliseconds 400
    }
  }

  'activate' {
    $w = Find-Window $Text
    if (-not $w) { throw "No window titled like '$Text'" }
    $ok = Set-WindowOnTarget $w
    Start-Sleep -Milliseconds 300
    Write-Output "activated: $($w.Title) on $($region.Name) (foreground=$ok)"
  }

  'launch' {
    # Launch by .exe/.lnk path, Desktop/Start-menu .lnk target (.exe), or Start-menu AppsFolder fallback
    if (-not $Text) { throw 'launch needs -Text' }
    $q = $Text.ToLower()
    $exe = $null; $argStr = ''; $wd = $null; $launchLabel = $Text; $appId = $null
    $sh = New-Object -ComObject WScript.Shell

    if (Test-Path -LiteralPath $Text -PathType Leaf) {
      $full = (Resolve-Path -LiteralPath $Text).Path
      $launchLabel = [IO.Path]::GetFileNameWithoutExtension($full)
      if ($full -match '\.lnk$') {
        $sc = $sh.CreateShortcut($full)
        if ($sc.TargetPath -and (Test-Path -LiteralPath $sc.TargetPath -PathType Leaf)) {
          $exe = $sc.TargetPath; $argStr = $sc.Arguments; $wd = $sc.WorkingDirectory
        } else { $exe = $full }
      } else {
        $exe = $full; $wd = Split-Path -Parent $full
      }
    } else {
      $lnkDirs = @(
        [Environment]::GetFolderPath('Desktop'),
        [Environment]::GetFolderPath('CommonDesktopDirectory'),
        [Environment]::GetFolderPath('Programs'),
        [Environment]::GetFolderPath('CommonPrograms')
      ) | Where-Object { $_ -and (Test-Path -LiteralPath $_) } | Select-Object -Unique
      $lnks = @(foreach ($d in $lnkDirs) { Get-ChildItem -LiteralPath $d -Filter '*.lnk' -Recurse -Depth 2 -ErrorAction SilentlyContinue })
      $cands = @(
        $lnks | Where-Object { $_.BaseName.ToLower() -eq $q }
        $lnks | Where-Object { $_.BaseName.ToLower().StartsWith($q) }
        $lnks | Where-Object { $_.BaseName.ToLower().Contains($q) }
      ) | Select-Object -Unique
      foreach ($lnk in $cands) {
        try {
          $sc = $sh.CreateShortcut($lnk.FullName)
          if ($sc.TargetPath -match '\.exe$' -and (Test-Path -LiteralPath $sc.TargetPath -PathType Leaf)) {
            $exe = $sc.TargetPath; $argStr = $sc.Arguments; $wd = $sc.WorkingDirectory; $launchLabel = $lnk.BaseName
            break
          }
        } catch {}
      }
      if (-not $exe) {
        $apps = @(Get-StartApps)
        $app = ($apps | Where-Object { $_.Name.ToLower() -eq $q } | Select-Object -First 1)
        if (-not $app) { $app = $apps | Where-Object { $_.Name.ToLower().StartsWith($q) } | Select-Object -First 1 }
        if (-not $app) { $app = $apps | Where-Object { $_.Name.ToLower().Contains($q) } | Select-Object -First 1 }
        if (-not $app) { throw "No shortcut or Start-menu app matching '$Text'" }
        $appId = $app.AppID; $launchLabel = $app.Name
      }
    }

    $before = @([CU.Uia]::Windows() | ForEach-Object { $_.Hwnd })
    if ($exe) {
      $sp = @{ FilePath = $exe }
      if ($argStr) { $sp.ArgumentList = $argStr }
      if ($wd -and (Test-Path -LiteralPath $wd -PathType Container)) { $sp.WorkingDirectory = $wd }
      else { $sp.WorkingDirectory = Split-Path -Parent $exe }
      Start-Process @sp
    } else {
      Start-Process "shell:AppsFolder\$appId"
    }

    $matchQ = $launchLabel.ToLower()
    $deadline = (Get-Date).AddSeconds($Timeout); $w = $null
    while (-not $w -and (Get-Date) -lt $deadline) {
      Start-Sleep -Milliseconds 400
      $ws = @([CU.Uia]::Windows() | Where-Object { $_.Class -notlike 'Shell_*TrayWnd' })
      $w = $ws | Where-Object { $before -notcontains $_.Hwnd } | Select-Object -First 1
      if (-not $w) { $w = $ws | Where-Object { $_.Title.ToLower().Contains($matchQ) -or $_.Title.ToLower().Contains($q) } | Select-Object -First 1 }
    }
    $src = if ($exe) { " ($exe)" } else { '' }
    if (-not $w) { Write-Output "launched '$launchLabel'$src but no window detected within ${Timeout}s"; break }
    Start-Sleep -Milliseconds 500
    Set-WindowOnTarget $w | Out-Null
    Write-Output "launched '$launchLabel'$src -> window `"$($w.Title)`" [$($w.Process)] on $($region.Name)"
  }

  'windows' {
    foreach ($w in [CU.Uia]::Windows()) {
      Write-Output ("{0}{1,-45} {2,-18} {3,-9} ({4},{5})-({6},{7})" -f $(if ($w.Foreground) { '* ' } else { '  ' }), $w.Title, $w.Process, $w.State, $w.Left, $w.Top, $w.Right, $w.Bottom)
    }
  }

  'clipboard' {
    if ($Mode -eq 'set') { Set-Clipboard -Value $Text; Write-Output 'clipboard set' }
    else { Get-Clipboard -Raw }
  }

  'ocr' {
    # read on-screen text (works where UI Automation is blind: games, canvases, remote screens)
    if ($Text) {
      $m = @(Find-OcrText $Text)
      if (-not $m.Count) { Write-Output "no text matching '$Text'" }
      foreach ($h in $m) { Write-Output ("`"{0}`" @ ({1},{2})  [{3},{4},{5},{6}]" -f $h.Line, $h.X, $h.Y, $h.L, $h.T, $h.R, $h.B) }
    }
    else {
      foreach ($ln in Get-OcrLines) {
        $L = ($ln.Words | Measure-Object L -Minimum).Minimum; $T = ($ln.Words | Measure-Object T -Minimum).Minimum
        $R = ($ln.Words | Measure-Object R -Maximum).Maximum; $B = ($ln.Words | Measure-Object B -Maximum).Maximum
        Write-Output ("`"{0}`" @ ({1},{2})" -f $ln.Text, [int](($L + $R) / 2), [int](($T + $B) / 2))
      }
    }
  }

  'ocr_status' {
    if (-not $global:CU_OcrStatus) {
      if ([CU.OneOcr]::Init($PSScriptRoot)) { Set-OcrBackendStatus 'oneocr' $false '' }
      else {
        $oneErr = [CU.OneOcr]::LastError
        $w = Get-RapidOcrWorker $Lang
        if ($w) { Set-OcrBackendStatus 'rapidocr' $true "OneOCR unavailable ($oneErr); fell back to local RapidOCR" }
        else {
          $langKey = if ($Lang) { $Lang.ToLower() } else { 'zh-hant' }
          $rErr = if ($global:CU_RapidOcrErrors -and $global:CU_RapidOcrErrors.ContainsKey($langKey)) { $global:CU_RapidOcrErrors[$langKey] } else { 'RapidOCR unavailable' }
          Set-OcrBackendStatus 'windows_ocr' $true "OneOCR unavailable ($oneErr); RapidOCR unavailable ($rErr); fell back to Windows.Media.Ocr"
        }
      }
    }
    $global:CU_OcrStatus | ConvertTo-Json -Compress
  }

  'click_text' {
    # OCR until the text shows up (-Timeout), then click the -Index-th match
    if (-not $Text) { throw 'click_text needs -Text' }
    $deadline = (Get-Date).AddSeconds($Timeout)
    while ($true) {
      $m = @(Find-OcrText $Text)
      if ($m.Count -ge $Index) { break }
      if ((Get-Date) -gt $deadline) { throw "TIMEOUT after ${Timeout}s: text '$Text' not found on screen ($($m.Count) matches)" }
      Start-Sleep -Milliseconds 250
    }
    $h = $m[$Index - 1]
    [CU.Native]::Click($h.X, $h.Y)
    Write-Output "clicked '$Text' @ ($($h.X),$($h.Y)) in line `"$($h.Line)`"$(if ($m.Count -gt 1) { " ($($m.Count) matches)" })"
  }

  'wait_change' {
    # wait until the capture area differs from how it looked when this command started
    $base = Get-Thumb; $deadline = (Get-Date).AddSeconds($Timeout); $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($true) {
      Start-Sleep -Milliseconds 80
      $d = [CU.Img]::Diff($base, (Get-Thumb))
      if ($d -ge $Threshold) { Write-Output ("changed after {0} ms (diff {1:P1})" -f $sw.ElapsedMilliseconds, $d); break }
      if ((Get-Date) -gt $deadline) { throw "TIMEOUT after ${Timeout}s: screen did not change" }
    }
  }

  'wait_stable' {
    # wait until the capture area stops changing for -Ms milliseconds (default 500 -> use e.g. -Ms 800 for games)
    $prev = Get-Thumb; $deadline = (Get-Date).AddSeconds($Timeout); $sw = [Diagnostics.Stopwatch]::StartNew()
    $still = [Diagnostics.Stopwatch]::StartNew()
    while ($true) {
      Start-Sleep -Milliseconds 100
      $cur = Get-Thumb
      if ([CU.Img]::Diff($prev, $cur) -ge $Threshold) { $still.Restart() }
      $prev = $cur
      if ($still.ElapsedMilliseconds -ge $Ms) { Write-Output "stable after $($sw.ElapsedMilliseconds) ms"; break }
      if ((Get-Date) -gt $deadline) { throw "TIMEOUT after ${Timeout}s: screen kept changing" }
    }
  }

  'pixel' {
    $pt = Resolve-Target
    if (-not $pt) { $p = New-Object CU.Native+POINT; [CU.Native]::GetCursorPos([ref]$p) | Out-Null; $pt = [pscustomobject]@{ X = $p.X; Y = $p.Y } }
    Write-Output ("{0},{1} {2}" -f $pt.X, $pt.Y, [CU.Img]::Pixel($pt.X, $pt.Y))
  }

  'wait_pixel' {
    # wait until pixel -X -Y is (or with -Not: is no longer) -Color RRGGBB within -Tolerance
    if (-not $Color -or $X -eq -999999) { throw 'wait_pixel needs -X -Y -Color RRGGBB' }
    $want = $Color.TrimStart('#').ToUpper(); $deadline = (Get-Date).AddSeconds($Timeout); $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($true) {
      $c = [CU.Img]::Pixel($X, $Y)
      $match = [CU.Img]::ColorDistance($c, $want) -le $Tolerance
      if ($match -ne $Not.IsPresent) { Write-Output "OK after $($sw.ElapsedMilliseconds) ms: $X,$Y is $c"; break }
      if ((Get-Date) -gt $deadline) { throw "TIMEOUT after ${Timeout}s: $X,$Y is $c" }
      Start-Sleep -Milliseconds 50
    }
  }
}
