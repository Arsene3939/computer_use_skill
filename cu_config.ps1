# Shared configuration loader for computer_use_skill (PowerShell 5.1 compatible).
# Loads defaults from <repo>\config.json and deep-merges optional user overrides from <repo>\local\config.json.

function ConvertTo-CUHashtable($obj) {
  if ($null -eq $obj) { return $null }
  if ($obj -is [System.Collections.IDictionary]) {
    $ht = @{}
    foreach ($k in $obj.Keys) { $ht[$k] = ConvertTo-CUHashtable $obj[$k] }
    return $ht
  }
  if ($obj -is [pscustomobject]) {
    $ht = @{}
    foreach ($p in $obj.PSObject.Properties) {
      $ht[$p.Name] = ConvertTo-CUHashtable $p.Value
    }
    return $ht
  }
  if ($obj -is [System.Collections.IEnumerable] -and -not ($obj -is [string])) {
    $arr = @()
    foreach ($item in $obj) { $arr += ,(ConvertTo-CUHashtable $item) }
    return ,$arr
  }
  return $obj
}

function Merge-CUHashtable([hashtable]$Base, [hashtable]$Override) {
  if (-not $Override) { return $Base }
  foreach ($k in $Override.Keys) {
    $val = $Override[$k]
    if ($null -eq $val) { continue }
    if ($Base.ContainsKey($k) -and ($Base[$k] -is [hashtable])) {
      if ($val -is [hashtable]) {
        $Base[$k] = Merge-CUHashtable $Base[$k] $val
      }
    } else {
      $Base[$k] = $val
    }
  }
  return $Base
}

function Get-CUDefaultConfig {
  return @{
    preempt = @{
      lock_duration_ms        = 1500
      mouse_move_threshold_px = 3
      restore_cursor          = $true
      restore_focus           = $true
      max_wait_sec            = 0
      ignore_external_injected = $false
    }
    abort = @{
      hotkey = 'Ctrl+Alt+Backspace'
    }
    hud = @{
      enabled = $true
    }
    daemon = @{
      read_timeout_sec          = 60
      max_log_bytes             = 10485760
      screenshot_retention_days = 7
    }
    ocr = @{
      engine     = 'auto'
      timeout_ms = 10000
    }
    display_lease = @{
      ttl_sec            = 90
      renew_interval_sec = 20
    }
  }
}

function Get-CUConfig([string]$RepoRoot) {
  $cfg = Get-CUDefaultConfig
  if (-not $RepoRoot) { return $cfg }
  foreach ($rel in @('config.json', 'local\config.json')) {
    $path = Join-Path $RepoRoot $rel
    if (-not (Test-Path -LiteralPath $path)) { continue }
    try {
      $raw = Get-Content -LiteralPath $path -Raw -Encoding UTF8
      if ($raw -and $raw.Trim()) {
        $parsed = ConvertTo-CUHashtable ($raw | ConvertFrom-Json)
        if ($parsed -is [hashtable]) {
          $cfg = Merge-CUHashtable $cfg $parsed
        }
      }
    } catch {
      Write-Warning "Failed to parse ${rel}: $_"
    }
  }
  return $cfg
}

$script:CU_DaemonWatchedFiles = @('cu_daemon.ps1', 'cu_native.cs')

function Get-CUFileSha256([string]$FilePath) {
  if (-not $FilePath -or -not (Test-Path -LiteralPath $FilePath)) { return '' }
  $sha = [System.Security.Cryptography.SHA256]::Create()
  try {
    $bytes = [System.IO.File]::ReadAllBytes($FilePath)
    $hash = $sha.ComputeHash($bytes)
    return ([System.BitConverter]::ToString($hash) -replace '-', '').ToLowerInvariant()
  } finally {
    $sha.Dispose()
  }
}

function Get-CUDaemonFileHashes([string]$RepoRoot) {
  $map = @{}
  foreach ($rel in $script:CU_DaemonWatchedFiles) {
    $map[$rel] = Get-CUFileSha256 (Join-Path $RepoRoot $rel)
  }
  return $map
}

function Write-CUDaemonFingerprint([string]$RepoRoot, [int]$DaemonPid) {
  $stateDir = Join-Path $RepoRoot 'state'
  if (-not (Test-Path -LiteralPath $stateDir)) { New-Item -ItemType Directory -Force $stateDir | Out-Null }
  $fpPath = Join-Path $stateDir 'daemon_fingerprint.json'
  $tmpPath = "$fpPath.tmp"
  $payload = [ordered]@{
    pid         = $DaemonPid
    started_utc = (Get-Date).ToUniversalTime().ToString('o')
    files       = Get-CUDaemonFileHashes $RepoRoot
  }
  $json = $payload | ConvertTo-Json -Depth 4
  $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
  [System.IO.File]::WriteAllText($tmpPath, $json, $utf8NoBom)
  if (Test-Path -LiteralPath $fpPath) {
    try { [System.IO.File]::Replace($tmpPath, $fpPath, $null) } catch { Move-Item -LiteralPath $tmpPath -Destination $fpPath -Force }
  } else {
    Move-Item -LiteralPath $tmpPath -Destination $fpPath -Force
  }
  return $payload
}

function Test-CUDaemonUpToDate([string]$RepoRoot) {
  $stateDir = Join-Path $RepoRoot 'state'
  $fpPath = Join-Path $stateDir 'daemon_fingerprint.json'
  $pidPath = Join-Path $stateDir 'daemon.pid'
  $pidFromFile = $null
  if (Test-Path -LiteralPath $pidPath) {
    try {
      $rawPid = (Get-Content -LiteralPath $pidPath -Raw -ErrorAction SilentlyContinue)
      if ($rawPid -and $rawPid.Trim() -match '^\d+$') { $pidFromFile = [int]$rawPid.Trim() }
    } catch {}
  }

  if (-not (Test-Path -LiteralPath $fpPath)) {
    return @{
      up_to_date    = $false
      changed_files = @('fingerprint_missing')
      running_pid   = $pidFromFile
    }
  }

  $fp = $null
  try {
    $raw = Get-Content -LiteralPath $fpPath -Raw -Encoding UTF8
    if ($raw -and $raw.Trim()) {
      $fp = ConvertTo-CUHashtable ($raw | ConvertFrom-Json)
    }
  } catch {}

  if (-not ($fp -is [hashtable]) -or -not ($fp['files'] -is [hashtable])) {
    return @{
      up_to_date    = $false
      changed_files = @('fingerprint_corrupt')
      running_pid   = $pidFromFile
    }
  }

  $fpPid = $null
  try { if ($null -ne $fp['pid']) { $fpPid = [int]$fp['pid'] } } catch {}
  if ($null -ne $pidFromFile -and $null -ne $fpPid -and $pidFromFile -ne $fpPid) {
    return @{
      up_to_date    = $false
      changed_files = @('pid_mismatch')
      running_pid   = $pidFromFile
    }
  }

  $curHashes = Get-CUDaemonFileHashes $RepoRoot
  $changed = New-Object Collections.Generic.List[string]
  foreach ($rel in $script:CU_DaemonWatchedFiles) {
    $recorded = if ($fp['files'].ContainsKey($rel)) { "$($fp['files'][$rel])" } else { '' }
    $current = "$($curHashes[$rel])"
    if (-not $recorded -or $recorded -ne $current) {
      $changed.Add($rel)
    }
  }

  return @{
    up_to_date    = ($changed.Count -eq 0)
    changed_files = $changed.ToArray()
    running_pid   = $(if ($null -ne $fpPid) { $fpPid } else { $pidFromFile })
  }
}
