# Antigravity CLI (agy) subscription quota fetcher.
# Queries `agy usage --json` and writes state\usage.json in the standard task_timer.ps1 shape:
#   { ts, five_hour: { used_percentage, resets_at }, seven_day: { used_percentage, resets_at }, ... }
# Auto-selects the active model group from settings.json (or -Model / -Group), and also records
# all quota groups under `groups` so task_timer.ps1 can detect cross-group usage (e.g. --model overrides
# or mixed-model subagents).
param(
    [string]$Group,
    [string]$Model,
    [string]$OutFile,
    [int]$TimeoutSec = 15,
    [switch]$Quiet,
    [switch]$PassThru
)

$ErrorActionPreference = 'Stop'

function Resolve-AgyExe {
    if ($env:ANTIGRAVITY_AGENTAPI_EXE -and (Test-Path -LiteralPath $env:ANTIGRAVITY_AGENTAPI_EXE)) {
        return $env:ANTIGRAVITY_AGENTAPI_EXE
    }
    $cmd = Get-Command agy -ErrorAction SilentlyContinue
    if ($cmd -and $cmd.Source) { return $cmd.Source }
    if ($env:LOCALAPPDATA) {
        $wingetLink = Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Links\agy.exe'
        if (Test-Path -LiteralPath $wingetLink) { return $wingetLink }
    }
    return $null
}

function Get-ConfiguredModel {
    if ($Model) { return $Model }
    $appDir = if ($env:ANTIGRAVITY_APP_DATA_DIR) {
        $env:ANTIGRAVITY_APP_DATA_DIR
    } else {
        Join-Path $HOME '.gemini\antigravity-cli'
    }
    $settingsPath = Join-Path $appDir 'settings.json'
    if (Test-Path -LiteralPath $settingsPath) {
        try {
            $s = Get-Content -Raw -Encoding UTF8 -LiteralPath $settingsPath | ConvertFrom-Json
            if ($s -and $s.PSObject.Properties['model'] -and $s.model) {
                return [string]$s.model
            }
        } catch {}
    }
    return $null
}

function Invoke-AgyUsageJson([string]$exe, [int]$timeoutSec) {
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $exe
    $psi.Arguments = 'usage --json'
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.StandardOutputEncoding = [Text.Encoding]::UTF8
    $psi.StandardErrorEncoding = [Text.Encoding]::UTF8

    $proc = New-Object System.Diagnostics.Process
    $proc.StartInfo = $psi
    if (-not $proc.Start()) { throw "failed to start $exe" }

    $stdoutTask = $proc.StandardOutput.ReadToEndAsync()
    $stderrTask = $proc.StandardError.ReadToEndAsync()

    if (-not $proc.WaitForExit($timeoutSec * 1000)) {
        try { $proc.Kill() } catch {}
        throw "agy usage --json timed out after ${timeoutSec}s"
    }
    $proc.WaitForExit()

    $stdout = $stdoutTask.GetAwaiter().GetResult()
    $stderr = $stderrTask.GetAwaiter().GetResult()
    $code = $proc.ExitCode
    $proc.Dispose()

    if ($code -ne 0) {
        $detail = if ($stderr) { $stderr.Trim() } elseif ($stdout) { $stdout.Trim() } else { "exit code $code" }
        throw "agy usage --json failed ($code): $detail"
    }
    if ([string]::IsNullOrWhiteSpace($stdout)) {
        throw "agy usage --json returned empty output"
    }
    return ($stdout | ConvertFrom-Json)
}

function Convert-Bucket($b) {
    if ($null -eq $b) { return $null }
    if (-not $b.PSObject.Properties['remaining_fraction'] -or $null -eq $b.remaining_fraction) { return $null }
    $rem = [double]$b.remaining_fraction
    $used = [Math]::Round((1.0 - $rem) * 100.0, 2)
    $used = [Math]::Min(100.0, [Math]::Max(0.0, $used))

    $resetsAt = $null
    if ($b.PSObject.Properties['reset_time'] -and -not [string]::IsNullOrWhiteSpace([string]$b.reset_time)) {
        try {
            $resetsAt = [DateTimeOffset]::Parse([string]$b.reset_time, [Globalization.CultureInfo]::InvariantCulture).ToUnixTimeSeconds()
        } catch {
            $resetsAt = $null
        }
    }
    return [ordered]@{
        used_percentage = $used
        resets_at       = $resetsAt
    }
}

function Convert-Group($g) {
    $five = $null
    $seven = $null
    $buckets = if ($g.PSObject.Properties['buckets'] -and $g.buckets) { @($g.buckets) } else { @() }
    foreach ($b in $buckets) {
        $win = if ($b.PSObject.Properties['window']) { [string]$b.window } else { '' }
        $id = if ($b.PSObject.Properties['id']) { [string]$b.id } else { '' }
        if ($win -eq '5h' -or $id -match '(^|-)5h$') {
            $five = Convert-Bucket $b
        } elseif ($win -eq 'weekly' -or $id -match '(^|-)weekly$') {
            $seven = Convert-Bucket $b
        }
    }
    $desc = if ($g.PSObject.Properties['description']) { [string]$g.description } else { '' }
    return [ordered]@{
        name        = [string]$g.name
        description = $desc
        five_hour   = $five
        seven_day   = $seven
    }
}

function Select-ActiveGroup($parsedGroups, [string]$groupFilter, [string]$modelName) {
    if (-not $parsedGroups -or $parsedGroups.Count -eq 0) { return $null }

    if ($groupFilter) {
        $gf = $groupFilter.Trim()
        foreach ($g in $parsedGroups) {
            if ($g.name -ieq $gf -or $g.name -like "*$gf*") { return $g }
        }
        if ($gf -match '^(3p|claude|gpt|openai)$') {
            foreach ($g in $parsedGroups) {
                if ($g.name -match 'Claude|GPT|3p') { return $g }
            }
        } elseif ($gf -match '^gemini$') {
            foreach ($g in $parsedGroups) {
                if ($g.name -match 'Gemini') { return $g }
            }
        }
    }

    if ($modelName) {
        # Strip trailing thinking/effort suffix like " (High)" before matching group descriptions.
        $baseModel = ($modelName -replace '\s*\((?:None|Low|Medium|High|Extra|XHigh|Max)\)\s*$', '').Trim()
        if ($baseModel) {
            foreach ($g in $parsedGroups) {
                if ($g.description -and $g.description.IndexOf($baseModel, [StringComparison]::OrdinalIgnoreCase) -ge 0) {
                    return $g
                }
            }
        }
        if ($modelName -match 'claude|gpt|openai|opus|sonnet|haiku|codex') {
            foreach ($g in $parsedGroups) {
                if ($g.name -match 'Claude|GPT|3p') { return $g }
            }
        } elseif ($modelName -match 'gemini|neon|carbon|hydrogen|argon|orchestrator|flash|pro') {
            foreach ($g in $parsedGroups) {
                if ($g.name -match 'Gemini') { return $g }
            }
        }
    }

    foreach ($g in $parsedGroups) {
        if ($g.five_hour -or $g.seven_day) { return $g }
    }
    return $parsedGroups[0]
}

$exe = Resolve-AgyExe
if (-not $exe) {
    throw "agy executable not found (checked ANTIGRAVITY_AGENTAPI_EXE and PATH)."
}

$raw = Invoke-AgyUsageJson -exe $exe -timeoutSec $TimeoutSec
if ($raw.status -ne 'SUCCESS') {
    throw "agy usage returned status '$($raw.status)'."
}

$rawGroups = @()
if ($raw.PSObject.Properties['command'] -and $raw.command -and
    $raw.command.PSObject.Properties['data'] -and $raw.command.data -and
    $raw.command.data.PSObject.Properties['groups'] -and $raw.command.data.groups) {
    $rawGroups = @($raw.command.data.groups)
}

$parsedList = New-Object System.Collections.Generic.List[object]
foreach ($rg in $rawGroups) {
    $parsedList.Add((Convert-Group $rg))
}

$activeModel = Get-ConfiguredModel
$selected = Select-ActiveGroup -parsedGroups $parsedList -groupFilter $Group -modelName $activeModel

$groupsOut = New-Object System.Collections.Generic.List[object]
foreach ($pg in $parsedList) {
    $groupsOut.Add([ordered]@{
        name      = $pg.name
        five_hour = $pg.five_hour
        seven_day = $pg.seven_day
    })
}

$hasNumeric = ($null -ne $selected) -and ($null -ne $selected.five_hour -or $null -ne $selected.seven_day)
$note = $null
if (-not $hasNumeric) {
    $note = 'no 5h/weekly quota buckets returned by agy usage (e.g. Workspace shared quota, PAYG, or API key)'
}

$outObj = [ordered]@{
    ts        = (Get-Date).ToString('o')
    source    = 'agy'
    model     = $activeModel
    group     = if ($selected) { $selected.name } else { $null }
    five_hour = if ($selected) { $selected.five_hour } else { $null }
    seven_day = if ($selected) { $selected.seven_day } else { $null }
    groups    = $groupsOut.ToArray()
}
if ($note) { $outObj['note'] = $note }

if (-not $OutFile) {
    $stateDir = Join-Path $PSScriptRoot 'state'
    if (-not (Test-Path -LiteralPath $stateDir)) { New-Item -ItemType Directory -Path $stateDir | Out-Null }
    $OutFile = Join-Path $stateDir 'usage.json'
} else {
    $parent = Split-Path -Parent $OutFile
    if ($parent -and -not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Path $parent | Out-Null }
}

$json = $outObj | ConvertTo-Json -Depth 6 -Compress
$tmp = "{0}.{1}.tmp" -f $OutFile, $PID
$utf8NoBom = New-Object System.Text.UTF8Encoding $false
[System.IO.File]::WriteAllText($tmp, $json, $utf8NoBom)
Move-Item -Force -LiteralPath $tmp -Destination $OutFile

if ($PassThru) {
    Write-Output $json
} elseif (-not $Quiet) {
    function Format-Pct($w) { if ($w -and $null -ne $w.used_percentage) { '{0:0.##}%' -f [double]$w.used_percentage } else { 'N/A' } }
    $label = if ($outObj.group) { "agy / $($outObj.group)" } else { 'agy' }
    Write-Output ("{0} | 5h {1} | wk {2}" -f $label, (Format-Pct $outObj.five_hour), (Format-Pct $outObj.seven_day))
}
