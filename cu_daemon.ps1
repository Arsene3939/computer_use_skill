<#
  Persistent computer-use server. Runs INSIDE the interactive desktop session (started once by
  run_in_session1.ps1 through an elevated, headless Task Scheduler task) and serves commands over
  the named pipe \\.\pipe\cu_daemon, so each action costs milliseconds instead of a new process.

  Protocol (UTF-8 lines): client sends one computer_use.ps1 command line per line (PowerShell
  argument syntax, e.g.  click -X 10 -Y 20  /  click_text -Text '開始遊戲'), then a line <<END>>.
  Server runs them in order (stops at the first error), streams "### [i] <cmd> (<ms> ms)" + output
  per command, then <<END>>. Special commands: __ping, __stop.
  The pipe only accepts the current user. Restart the daemon after editing cu_native.cs.
#>
$ErrorActionPreference = 'Stop'
$dir = $PSScriptRoot
$script = Join-Path $dir 'computer_use.ps1'
$pipeName = 'cu_daemon'
$logFile = Join-Path $dir 'state\daemon.log'
New-Item -ItemType Directory -Force (Split-Path $logFile) | Out-Null
function Write-Log([string]$m) { Add-Content -Path $logFile -Value ("{0:HH:mm:ss.fff} {1}" -f (Get-Date), $m) -Encoding UTF8 }

# single instance
$created = $false
$mutex = New-Object Threading.Mutex($true, 'Global\cu_daemon_singleton', [ref]$created)
if (-not $created) { Write-Log 'another daemon is running - exit'; return }

Add-Type -AssemblyName System.Core
$sid = [Security.Principal.WindowsIdentity]::GetCurrent().User
$sec = New-Object IO.Pipes.PipeSecurity
$sec.AddAccessRule((New-Object IO.Pipes.PipeAccessRule($sid, 'FullControl', 'Allow')))

# warm-up: compile/load the native DLL, OCR runtime etc. once
try { & $script screen_size *> $null } catch { Write-Log "warm-up failed: $_" }
Write-Log "daemon started pid=$PID session=$([Diagnostics.Process]::GetCurrentProcess().SessionId)"

$utf8 = New-Object Text.UTF8Encoding($false)
$running = $true
while ($running) {
  $pipe = New-Object IO.Pipes.NamedPipeServerStream($pipeName, 'InOut', 1, 'Byte', 'None', 65536, 65536, $sec)
  try {
    $pipe.WaitForConnection()
    $reader = New-Object IO.StreamReader($pipe, $utf8, $false, 65536, $true)
    $writer = New-Object IO.StreamWriter($pipe, $utf8, 65536, $true); $writer.AutoFlush = $true
    $cmds = New-Object Collections.Generic.List[string]
    while ($true) { $l = $reader.ReadLine(); if ($null -eq $l -or $l -eq '<<END>>') { break }; if ($l.Trim()) { $cmds.Add($l) } }

    $i = 0
    foreach ($cmd in $cmds) {
      $i++
      if ($cmd -eq '__ping') { $writer.WriteLine("pong pid=$PID"); continue }
      if ($cmd -eq '__stop') { $writer.WriteLine('daemon stopping'); $running = $false; break }
      $sw = [Diagnostics.Stopwatch]::StartNew()
      $failed = $false
      try {
        # every stream (incl. Write-Host) into the reply; Invoke-Expression gives full PS quoting rules
        $out = Invoke-Expression "& '$script' $cmd *>&1" | ForEach-Object {
          if ($_ -is [Management.Automation.ErrorRecord]) { "ERROR: $($_.Exception.Message)" } else { "$_" }
        }
      }
      catch {
        $at = ($_.ScriptStackTrace -split "`n" | Select-Object -First 1)
        $out = @("ERROR: $($_.Exception.Message)  [$at]"); $failed = $true
      }
      $sw.Stop()
      $writer.WriteLine(("### [{0}] {1}  ({2} ms)" -f $i, $cmd, $sw.ElapsedMilliseconds))
      foreach ($o in $out) { $writer.WriteLine($o) }
      if ($failed) { $writer.WriteLine("batch stopped at command $i"); break }
    }
    $writer.WriteLine('<<END>>')
    $pipe.WaitForPipeDrain()
  }
  catch { Write-Log "connection error: $_" }
  finally { $pipe.Dispose() }
}
Write-Log 'daemon stopped'
$mutex.ReleaseMutex()
