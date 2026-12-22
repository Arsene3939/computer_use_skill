# 蔚藍檔案 Android（LDPlayer 9）headless helpers — dot-source this file.
# Thin wrapper over apps\stella_sora\ss_lib.ps1 (ld input tap + screencap/OCR via the daemon's `exec`).
# Coordinates are in the 2560x1440 base used by apps\blue_archive\CLAUDE.md (1600x900 instance = x0.625).
# Instance index: set $BA_Index before dot-sourcing (default 1, see local\preference.md).
if ($null -eq $BA_Index) { $BA_Index = 1 }
$SS_Lang = @{ $BA_Index = '' }   # zh-Hant OCR (TW server)
. (Join-Path $PSScriptRoot '..\stella_sora\ss_lib.ps1')
[Console]::OutputEncoding = [Text.Encoding]::UTF8

$__list = SS-List
if (-not $__list.ContainsKey($BA_Index) -or -not $__list[$BA_Index].Started) { throw "LDPlayer instance $BA_Index not running" }
$script:SS_Res[$BA_Index] = @($__list[$BA_Index].W, $__list[$BA_Index].H)
$__pics = $null
$__cfg = Join-Path $SS_LdDir "vms\config\leidian$BA_Index.config"
if (Test-Path $__cfg) { try { $__pics = (Get-Content $__cfg -Raw -Encoding UTF8 | ConvertFrom-Json).'statusSettings.sharedPictures' } catch {} }
if (-not $__pics) { $__pics = Join-Path $env:USERPROFILE 'Documents\XuanZhi9\Pictures' }
$script:SS_Pics[$BA_Index] = $__pics
$script:SS_Names[$BA_Index] = 'BA'
$script:BA_Shot = Join-Path $__pics "cu_ss_$BA_Index.png"   # last screencap (view with Read to judge state)

# Tap at 2560x1440 base coords.
function BA-T([double]$x, [double]$y) { SS-Tap $BA_Index ($x * 0.625) ($y * 0.625) }
# Screencap + OCR; prints "text @(x,y)" in 2560 base. $rect = 'x,y,w,h' in 2560 base (optional).
function BA-O([string]$rect = '') {
  $r = ''
  if ($rect) { $r = (($rect -split ',') | ForEach-Object { [int]([double]$_ * 0.625) }) -join ',' }
  foreach ($l in (SS-Ocr $BA_Index $r)) { '{0} @({1},{2})' -f $l.Text, [int]($l.X / 0.625), [int]($l.Y / 0.625) }
}
# Android BACK = close popup / go back (no effect on the lobby).
function BA-Back { SS-Key $BA_Index KEYCODE_BACK }
# Bring the game back to the foreground (e.g. after a stray tap opened Chrome).
function BA-Run { $null = SS-Ld "ldconsole.exe runapp --index $BA_Index --packagename com.nexon.bluearchive" }