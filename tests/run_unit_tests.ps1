<#
.SYNOPSIS
  Runs the 76-scenario unit test suite for CU.UserPreempt, CU.DaemonScheduler, and game-daily workflows on Windows PowerShell 5.1.
#>
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$src = Join-Path $root 'cu_native.cs'
$dll = Join-Path $root 'bin\cu_native.dll'
$testSrc = Join-Path $PSScriptRoot 'test_native_scheduler.cs'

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

if (-not ('NativeSchedulerTestSuite' -as [type])) {
  Add-Type -Path $testSrc -ReferencedAssemblies @($dll)
}

$code = [NativeSchedulerTestSuite]::RunAll()
exit $code
