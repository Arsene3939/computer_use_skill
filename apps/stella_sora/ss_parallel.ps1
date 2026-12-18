param(
  [Parameter(Mandatory)] [string]$Script,          # e.g. daily_helper.ps1 (relative to this folder) or a full path
  [int[]]$Instances = @(0, 2),
  [string]$ScriptArgs = '',                         # extra args, e.g. "-Step pre_stamina"
  [string]$InstanceParam = '-Instances',            # how the script takes its instance (daily_helper/run_rescue_ld: -Instances)
  [int]$TimeoutSec = 1500
)
# Run one per-instance ss_lib script for several LDPlayer instances AT THE SAME TIME (one child PowerShell per
# instance), wait for all, then print each log (prefixed) and a summary. Exit code = highest child exit code
# (9 = ABORTED_BY_USER in any child). Logs: %TEMP%\ss_par_<script>_<i>.log.
# Example: .\ss_parallel.ps1 -Script daily_helper.ps1 -ScriptArgs '-Step pre_stamina' -Instances 0,2
$ErrorActionPreference = 'Stop'
$path = if ([IO.Path]::IsPathRooted($Script)) { $Script } else { Join-Path $PSScriptRoot $Script }
$base = [IO.Path]::GetFileNameWithoutExtension($path)
$procs = @{}
foreach ($i in $Instances) {
  $log = Join-Path $env:TEMP "ss_par_${base}_$i.log"
  $err = "$log.err"
  Remove-Item $log, $err -ErrorAction SilentlyContinue
  # UTF-8 stdout so JP/zh OCR text survives the redirect (PS 5.1 default = OEM code page)
  # (scripts that end without `exit` leave a stale $LASTEXITCODE -> reset it first; -OutputFormat Text avoids
  # CLIXML-serialized Write-Host records on the redirected streams)
  $cmd = "[Console]::OutputEncoding = [Text.Encoding]::UTF8; `$global:LASTEXITCODE = 0; & '$($path -replace "'", "''")' $ScriptArgs $InstanceParam $i; exit `$LASTEXITCODE"
  $argLine = '-NoProfile -ExecutionPolicy Bypass -OutputFormat Text -EncodedCommand ' + [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($cmd))
  $procs[$i] = @{ P = (Start-Process powershell.exe -ArgumentList $argLine -NoNewWindow -PassThru -RedirectStandardOutput $log -RedirectStandardError $err); Log = $log; Err = $err }
}
$deadline = (Get-Date).AddSeconds($TimeoutSec)
foreach ($i in $Instances) {
  $p = $procs[$i].P
  $left = [math]::Max(1, ($deadline - (Get-Date)).TotalMilliseconds)
  if (-not $p.WaitForExit([int]$left)) { try { $p.Kill() } catch {}; $procs[$i].Timeout = $true }
}
$rc = 0; $summary = @()
foreach ($i in $Instances) {
  $x = $procs[$i]
  $code = if ($x.Timeout) { 124 } else { $x.P.ExitCode }
  if ($null -eq $code) { $code = 1 }
  $last = if (Test-Path $x.Log) { Get-Content $x.Log -Encoding UTF8 | Where-Object { $_ -match 'RESULT:' } | Select-Object -Last 1 } else { '' }
  if ($last -match 'RESULT: ABORTED') { $code = 9 } elseif ($code -eq 1 -and $last -match 'RESULT: DONE') { $code = 0 }
  $rc = [math]::Max($rc, $code)
  Write-Output "===== #$i (exit $code) ====="
  foreach ($f in @($x.Log, $x.Err)) {
    if (Test-Path $f) { Get-Content $f -Encoding UTF8 | Where-Object { $_ -and $_ -notmatch '^#< CLIXML|^<Objs ' } | ForEach-Object { "#${i}| $_" } }
  }
  $summary += "#${i}: exit=$code $last"
}
Write-Output '===== summary ====='
$summary
exit $rc
