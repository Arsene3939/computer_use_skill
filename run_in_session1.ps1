<#
.SYNOPSIS
  Client for cu_daemon.ps1 - run computer_use.ps1 commands on the INTERACTIVE desktop (Session 1),
  also from a non-interactive shell such as SSH (Session 0), with millisecond overhead per command.

.DESCRIPTION
  First call starts the daemon via an elevated, headless (conhost --headless) Task Scheduler task:
  elevated because UIPI drops input from a medium-integrity process when an elevated window is in
  front; headless because a visible console would cover the target app. Later calls only talk to the
  named pipe \\.\pipe\cu_daemon.

.EXAMPLE
  .\run_in_session1.ps1 click -X 100 -Y 200                 # one command, same args as computer_use.ps1
  .\run_in_session1.ps1 -Batch "click_text -Text '開始'" "wait_stable" "screenshot -Scale 0.5"
  .\run_in_session1.ps1 -Daemon status|start|stop|restart   # restart after editing cu_native.cs
#>
$ErrorActionPreference = 'Stop'
$dir = $PSScriptRoot
$pipeName = 'cu_daemon'
$taskName = 'ClaudeComputerUse_Daemon'

function Send-Request([string[]]$lines, [int]$connectMs = 500) {
  $c = New-Object IO.Pipes.NamedPipeClientStream('.', $pipeName, 'InOut')
  try { $c.Connect($connectMs) } catch { $c.Dispose(); return $null }
  $utf8 = New-Object Text.UTF8Encoding($false)
  $w = New-Object IO.StreamWriter($c, $utf8, 65536, $true); $w.AutoFlush = $true
  $r = New-Object IO.StreamReader($c, $utf8, $false, 65536, $true)
  foreach ($l in $lines) { $w.WriteLine($l) }
  $w.WriteLine('<<END>>')
  $out = New-Object Collections.Generic.List[string]
  while ($true) { $l = $r.ReadLine(); if ($null -eq $l -or $l -eq '<<END>>') { break }; $out.Add($l) }
  $c.Dispose()
  return , $out
}

function Start-Daemon {
  $user = (Get-CimInstance Win32_ComputerSystem -Property UserName).UserName
  if (-not $user) { throw 'no interactive user logged on - no desktop session to drive' }
  $taskArgs = '--headless powershell.exe -NoProfile -ExecutionPolicy Bypass -File "{0}"' -f (Join-Path $dir 'cu_daemon.ps1')
  $action = New-ScheduledTaskAction -Execute 'conhost.exe' -WorkingDirectory $dir -Argument $taskArgs
  $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
    -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew
  Register-ScheduledTask -TaskName $taskName -Action $action -Settings $settings -User $user -RunLevel Highest `
    -Force -Description 'computer_use daemon on the interactive desktop (Claude Code)' | Out-Null
  Start-ScheduledTask -TaskName $taskName
  $deadline = (Get-Date).AddSeconds(30)
  while ((Get-Date) -lt $deadline) {
    if (Send-Request @('__ping') 300) { return }
    Start-Sleep -Milliseconds 200
  }
  throw "daemon did not come up - see $(Join-Path $dir 'state\daemon.log')"
}

# quote one argument the way PowerShell will parse it back in the daemon
function ConvertTo-Arg([string]$s) {
  if ($s -match '^-?[A-Za-z_]\w*$' -or $s -match '^-?\d+(\.\d+)?$') { return $s }
  return "'" + ($s -replace "'", "''") + "'"
}

# legacy option from the per-call task bridge: drop "-WaitSec <n>" (the pipe has no time limit)
$args = @(for ($i = 0; $i -lt $args.Count; $i++) { if ("$($args[$i])" -eq '-WaitSec') { $i++ } else { $args[$i] } })

# already on the interactive desktop -> no daemon needed
if ([Diagnostics.Process]::GetCurrentProcess().SessionId -ne 0 -and $args.Count -and $args[0] -notin '-Batch', '-Daemon') {
  & (Join-Path $dir 'computer_use.ps1') @args
  return
}

if ($args.Count -ge 2 -and $args[0] -eq '-Daemon') {
  switch ($args[1]) {
    'status' { $r = Send-Request @('__ping'); if ($r) { $r } else { 'daemon not running' } }
    'start' { if (-not (Send-Request @('__ping'))) { Start-Daemon }; 'daemon running' }
    'stop' { $r = Send-Request @('__stop'); if ($r) { $r } else { 'daemon not running' } }
    'restart' {
      if (Send-Request @('__stop')) { Start-Sleep -Milliseconds 500 }
      Start-Daemon; 'daemon restarted'
    }
  }
  return
}

$lines = if ($args.Count -and $args[0] -eq '-Batch') { @($args | Select-Object -Skip 1) }
else { , ((@($args) | ForEach-Object { ConvertTo-Arg "$_" }) -join ' ') }

$res = Send-Request $lines
if ($null -eq $res) { Start-Daemon; $res = Send-Request $lines }
$res
if ($res | Where-Object { $_ -like 'ERROR: *' }) { exit 1 }
