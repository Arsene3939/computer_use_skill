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
