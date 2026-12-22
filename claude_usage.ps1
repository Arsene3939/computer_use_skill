# Claude Code subscription quota fetcher.
# Runs `claude -p "/usage"` (handled locally by the CLI: 0 turns, 0 tokens, ~5 s) and writes
# state\usage.json in the standard task_timer.ps1 shape:
#   { ts, source:"claude", five_hour: { used_percentage, resets_at }, seven_day: { ... } }
# Why: statusline_usage.ps1 only runs in the interactive terminal UI. Sessions started with
# `claude -p` / the Agent SDK (e.g. a web UI) never render a status line, so usage.json went stale.
# Throws (and leaves usage.json untouched) when no percentages are available, e.g. API-key auth.
# Env: CU_CLAUDE_EXE overrides the claude executable.
param(
    [string]$OutFile,
    [int]$TimeoutSec = 30,
    [switch]$Quiet,
    [switch]$PassThru
)
$ErrorActionPreference = 'Stop'

function Resolve-ClaudeExe {
    if ($env:CU_CLAUDE_EXE) { return $env:CU_CLAUDE_EXE }
    $cmd = Get-Command claude -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($cmd) { return $cmd.Source }
    $native = Join-Path $HOME '.local\bin\claude.exe'
    if (Test-Path -LiteralPath $native) { return $native }
    throw 'claude executable not found (checked CU_CLAUDE_EXE, PATH and ~\.local\bin).'
}

function Invoke-ClaudeUsage([string]$exe, [int]$timeoutSec) {
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $exe
    $psi.Arguments = '-p "/usage" --output-format json --no-session-persistence --strict-mcp-config'
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardInput = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.StandardOutputEncoding = [Text.Encoding]::UTF8
    $psi.StandardErrorEncoding = [Text.Encoding]::UTF8
    $proc = New-Object System.Diagnostics.Process
    $proc.StartInfo = $psi
    if (-not $proc.Start()) { throw "failed to start $exe" }
    try {
        $proc.StandardInput.Close()   # otherwise `claude -p` waits for piped input
        $outTask = $proc.StandardOutput.ReadToEndAsync()
        $errTask = $proc.StandardError.ReadToEndAsync()
        if (-not $proc.WaitForExit($timeoutSec * 1000)) {
            try { $proc.Kill() } catch {}
            throw "claude /usage timed out after ${timeoutSec}s"
        }
        $proc.WaitForExit()
        $stdout = $outTask.GetAwaiter().GetResult()
        $stderr = $errTask.GetAwaiter().GetResult()
        if ($proc.ExitCode -ne 0) { throw "claude /usage failed ($($proc.ExitCode)): $($stderr.Trim())" }
    } finally { $proc.Dispose() }
    return [string](($stdout | ConvertFrom-Json).result)
}

# "Dec 22, 9:20pm" / "Dec 24, 7pm" / "9:20pm" (the CLI prints local time) -> unix seconds, or $null
function Convert-ResetTime([string]$text) {
    $inv = [Globalization.CultureInfo]::InvariantCulture
    $styles = [Globalization.DateTimeStyles]::AllowWhiteSpaces
    $now = Get-Date
    $t = [DateTime]::MinValue
    if ([DateTime]::TryParseExact($text, [string[]]@('h:mmtt', 'htt'), $inv, $styles, [ref]$t)) {
        if ($t -lt $now.AddMinutes(-5)) { $t = $t.AddDays(1) }
    } elseif ([DateTime]::TryParseExact("$($now.Year) $text", [string[]]@('yyyy MMM d, h:mmtt', 'yyyy MMM d, htt'), $inv, $styles, [ref]$t)) {
        if ($t -lt $now.AddDays(-30)) { $t = $t.AddYears(1) }   # December -> January
    } else { return $null }
    return ([DateTimeOffset]$t).ToUnixTimeSeconds()
}

# "Current session: 20% used ... resets Dec 22, 9:20pm (Asia/Taipei)"
function Get-Window([string]$text, [string]$label) {
    $m = [regex]::Match($text, "(?m)^\s*${label}:\s*(\d+(?:\.\d+)?)% used([^\r\n]*)")
    if (-not $m.Success) { return $null }
    $r = [regex]::Match($m.Groups[2].Value, 'resets\s+([^(]+)')
    return [ordered]@{
        used_percentage = [double]::Parse($m.Groups[1].Value, [Globalization.CultureInfo]::InvariantCulture)
        resets_at       = if ($r.Success) { Convert-ResetTime $r.Groups[1].Value.Trim() } else { $null }
    }
}

$text = Invoke-ClaudeUsage (Resolve-ClaudeExe) $TimeoutSec
$five = Get-Window $text 'Current session'
$week = Get-Window $text 'Current week(?: \(all models\))?'
if (-not $five -and -not $week) {
    throw 'claude /usage returned no 5h/weekly percentages (API-key auth, or the output format changed).'
}

$json = [ordered]@{
    ts        = (Get-Date).ToString('o')
    source    = 'claude'
    five_hour = $five
    seven_day = $week
} | ConvertTo-Json -Depth 5 -Compress

if (-not $OutFile) { $OutFile = Join-Path $PSScriptRoot 'state\usage.json' }
$parent = Split-Path -Parent $OutFile
if ($parent -and -not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Path $parent | Out-Null }
$tmp = '{0}.{1}.tmp' -f $OutFile, $PID
[IO.File]::WriteAllText($tmp, $json, (New-Object Text.UTF8Encoding $false))
Move-Item -Force -LiteralPath $tmp -Destination $OutFile

if ($PassThru) { $json }
elseif (-not $Quiet) {
    $pct = { param($w) if ($w) { '{0:0.##}%' -f $w.used_percentage } else { 'N/A' } }
    'claude | 5h {0} | wk {1}' -f (& $pct $five), (& $pct $week)
}
