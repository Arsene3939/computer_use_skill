<#
.SYNOPSIS
  Install or refresh the local computer-use skill links for Claude Code, Gemini, and Codex,
  and scaffold local\preference.md from preference.example.md if missing.

.EXAMPLE
  powershell -NoProfile -ExecutionPolicy Bypass -File .\install.ps1
  powershell -NoProfile -ExecutionPolicy Bypass -File .\install.ps1 -Agents claude,gemini -RestartDaemon
#>
param(
  [ValidateSet('claude', 'gemini', 'codex')]
  [string[]]$Agents = @('claude', 'gemini', 'codex'),
  [switch]$RestartDaemon
)

$ErrorActionPreference = 'Stop'
$repo = $PSScriptRoot

$targets = @{
  claude = Join-Path $HOME '.claude\skills\computer-use'
  gemini = Join-Path $HOME '.gemini\config\skills\computer-use'
  codex  = Join-Path $HOME '.codex\skills\computer-use'
}

foreach ($agent in $Agents) {
  $link = $targets[$agent]
  $parent = Split-Path $link -Parent
  New-Item -ItemType Directory -Force -Path $parent | Out-Null

  if (Test-Path $link) {
    $item = Get-Item -Force $link
    if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) {
      cmd /c rmdir "$link" | Out-Null
    } else {
      Write-Warning "Skipping '$link': exists as a regular directory (move/delete it first to link)."
      continue
    }
  }

  cmd /c mklink /J "$link" "$repo" | Out-Null
  Write-Host "[OK] $agent skill linked: $link -> $repo"
}

$localDir = Join-Path $repo 'local'
$prefFile = Join-Path $localDir 'preference.md'
$exampleFile = Join-Path $repo 'preference.example.md'

if (-not (Test-Path $prefFile) -and (Test-Path $exampleFile)) {
  New-Item -ItemType Directory -Force -Path $localDir | Out-Null
  Copy-Item -Path $exampleFile -Destination $prefFile
  Write-Host "[OK] Created $prefFile from preference.example.md (edit with your own settings)."
} else {
  Write-Host "[OK] Keeping existing $prefFile"
}

if ($RestartDaemon) {
  $runner = Join-Path $repo 'run_in_session1.ps1'
  & powershell -NoProfile -ExecutionPolicy Bypass -File $runner -Daemon restart
} else {
  Write-Host "Tip: if cu_daemon is already running after a git pull, run:"
  Write-Host "  powershell -NoProfile -ExecutionPolicy Bypass -File `"$repo\run_in_session1.ps1`" -Daemon restart"
}
