# Shared helpers for OpenEstate local Windows dev scripts (PowerShell 5.1 compatible).
# No Docker config files are committed to this repository; when local Docker
# Desktop containers named openestate-postgres / openestate-redis exist, these
# helpers can start/stop/inspect them alongside the Node dev processes.

$script:RepoRoot = Split-Path -Parent $PSScriptRoot
$script:LogsDir = Join-Path $script:RepoRoot 'logs'
$script:StateDir = Join-Path $env:LOCALAPPDATA 'openestate-dev'
$script:StateFile = Join-Path $script:StateDir 'state.json'

function Resolve-SelectedServiceNames {
  param(
    [Parameter(Mandatory = $true)]
    [string[]]$Only
  )
  $valid = @('all', 'api', 'web', 'portal', 'website')
  $tokens = @()
  foreach ($item in $Only) {
    foreach ($part in ($item -split ',')) {
      $trimmed = $part.Trim().ToLowerInvariant()
      if ($trimmed) {
        if ($valid -notcontains $trimmed) {
          throw "Invalid service name '$trimmed'. Allowed values: $($valid -join ', ')"
        }
        if ($tokens -notcontains $trimmed) {
          $tokens += $trimmed
        }
      }
    }
  }
  if ($tokens.Count -eq 0 -or ($tokens -contains 'all')) {
    return @('api', 'web', 'portal', 'website')
  }
  return $tokens
}

function Get-OpenEstateServices {
  return @(
    @{
      Name       = 'api'
      Filter     = '@openestate/api'
      PnpmArgs   = 'run dev'
      Port       = 3000
      HealthUrl  = 'http://127.0.0.1:3000/api/v1/health'
      DisplayUrl = 'http://localhost:3000/api/v1/docs'
      EnvPath    = (Join-Path $script:RepoRoot 'apps\api\.env')
      LogPath    = (Join-Path $script:LogsDir 'api.log')
    },
    @{
      Name       = 'web'
      Filter     = '@openestate/web'
      PnpmArgs   = 'run dev'
      Port       = 5173
      HealthUrl  = 'http://127.0.0.1:5173'
      DisplayUrl = 'http://localhost:5173'
      EnvPath    = (Join-Path $script:RepoRoot 'apps\web\.env')
      LogPath    = (Join-Path $script:LogsDir 'web.log')
    },
    @{
      Name       = 'portal'
      Filter     = '@openestate/portal'
      PnpmArgs   = 'run dev'
      Port       = 5174
      HealthUrl  = 'http://127.0.0.1:5174/portal'
      DisplayUrl = 'http://localhost:5174/portal'
      EnvPath    = (Join-Path $script:RepoRoot 'apps\portal\.env')
      LogPath    = (Join-Path $script:LogsDir 'portal.log')
    },
    @{
      Name       = 'website'
      Filter     = '@openestate/website'
      # Run on 5175 so it never collides with @openestate/portal's default port 5174.
      PnpmArgs   = 'exec vite --port 5175 --strictPort'
      Port       = 5175
      HealthUrl  = 'http://127.0.0.1:5175'
      DisplayUrl = 'http://localhost:5175'
      EnvPath    = $null
      LogPath    = (Join-Path $script:LogsDir 'website.log')
    }
  )
}

function Get-PnpmRunner {
  $env:COREPACK_ENABLE_DOWNLOAD_PROMPT = '0'
  $pnpmCmd = Get-Command pnpm -ErrorAction SilentlyContinue
  if ($pnpmCmd) {
    return @{ File = 'pnpm'; PrefixArgs = @() }
  }
  $corepackCmd = Get-Command corepack -ErrorAction SilentlyContinue
  if ($corepackCmd) {
    return @{ File = 'corepack'; PrefixArgs = @('pnpm') }
  }
  throw 'Neither pnpm nor corepack was found on PATH. Install Node.js 20+ with Corepack enabled.'
}

function Invoke-Pnpm {
  param(
    [Parameter(Mandatory = $true)]
    [string[]]$Arguments
  )
  $runner = Get-PnpmRunner
  $allArgs = @($runner.PrefixArgs) + $Arguments
  Push-Location $script:RepoRoot
  try {
    & $runner.File @allArgs
    if ($LASTEXITCODE -ne 0) {
      throw "Command failed ($($runner.File) $($allArgs -join ' ')) with exit code $LASTEXITCODE"
    }
  } finally {
    Pop-Location
  }
}

function Test-TcpPortListening {
  param([Parameter(Mandatory = $true)][int]$Port)
  $conn = Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction SilentlyContinue
  return ($null -ne $conn -and @($conn).Count -gt 0)
}

function Get-PortListeningPids {
  param([Parameter(Mandatory = $true)][int]$Port)
  $conns = @(Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction SilentlyContinue)
  $pids = @()
  foreach ($c in $conns) {
    if ($c.OwningProcess -and ($pids -notcontains $c.OwningProcess)) {
      $pids += [int]$c.OwningProcess
    }
  }
  return $pids
}

function Test-ProcessAlive {
  param([Parameter(Mandatory = $true)][int]$ProcessId)
  $p = Get-Process -Id $ProcessId -ErrorAction SilentlyContinue
  return ($null -ne $p)
}

function Stop-ProcessTree {
  param([Parameter(Mandatory = $true)][int]$RootPid)
  if ($RootPid -le 0) { return }
  if (-not (Test-ProcessAlive -ProcessId $RootPid)) { return }

  $all = @(Get-CimInstance Win32_Process -ErrorAction SilentlyContinue)
  $toVisit = New-Object System.Collections.Queue
  $ordered = New-Object System.Collections.Generic.List[int]
  $toVisit.Enqueue($RootPid)

  while ($toVisit.Count -gt 0) {
    $current = [int]$toVisit.Dequeue()
    if (-not $ordered.Contains($current)) {
      $ordered.Add($current)
    }
    foreach ($proc in $all) {
      if ([int]$proc.ParentProcessId -eq $current -and -not $ordered.Contains([int]$proc.ProcessId)) {
        $toVisit.Enqueue([int]$proc.ProcessId)
      }
    }
  }

  for ($i = $ordered.Count - 1; $i -ge 0; $i--) {
    $targetPid = $ordered[$i]
    Stop-Process -Id $targetPid -Force -ErrorAction SilentlyContinue
  }
}

function Read-DevState {
  if (-not (Test-Path $script:StateFile)) {
    return @{}
  }
  try {
    $raw = Get-Content -Path $script:StateFile -Raw -Encoding UTF8
    if ([string]::IsNullOrWhiteSpace($raw)) { return @{} }
    $obj = ConvertFrom-Json -InputObject $raw
    $map = @{}
    foreach ($prop in $obj.PSObject.Properties) {
      $map[$prop.Name] = $prop.Value
    }
    return $map
  } catch {
    return @{}
  }
}

function Write-DevState {
  param([Parameter(Mandatory = $true)][hashtable]$State)
  if (-not (Test-Path $script:StateDir)) {
    New-Item -ItemType Directory -Path $script:StateDir -Force | Out-Null
  }
  $json = ConvertTo-Json -InputObject $State -Depth 5
  $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
  [System.IO.File]::WriteAllText($script:StateFile, $json + "`n", $utf8NoBom)
}

function Test-DockerContainerExists {
  param([Parameter(Mandatory = $true)][string]$Name)
  if (-not (Get-Command docker -ErrorAction SilentlyContinue)) { return $false }
  $out = & docker ps -a --filter "name=^/${Name}$" --format "{{.Names}}" 2>$null
  return ($LASTEXITCODE -eq 0 -and ($out -join "`n").Trim() -eq $Name)
}

function Get-DockerContainerRunning {
  param([Parameter(Mandatory = $true)][string]$Name)
  if (-not (Get-Command docker -ErrorAction SilentlyContinue)) { return $false }
  $out = & docker inspect -f "{{.State.Running}}" $Name 2>$null
  return ($LASTEXITCODE -eq 0 -and ($out -join '').Trim() -eq 'true')
}

function Start-InfraContainers {
  $containers = @('openestate-postgres', 'openestate-redis')
  foreach ($c in $containers) {
    if (-not (Test-DockerContainerExists -Name $c)) {
      Write-Warning "Docker container '$c' does not exist. Ensure PostgreSQL/Redis are running or pass -SkipInfra."
      continue
    }
    if (-not (Get-DockerContainerRunning -Name $c)) {
      Write-Host "Starting container $c..." -ForegroundColor Cyan
      & docker start $c | Out-Null
      if ($LASTEXITCODE -ne 0) { throw "Failed to start Docker container '$c'." }
    } else {
      Write-Host "Container $c is already running." -ForegroundColor DarkGray
    }
  }

  if (Get-DockerContainerRunning -Name 'openestate-postgres') {
    $pgReady = $false
    for ($i = 0; $i -lt 30; $i++) {
      & docker exec openestate-postgres pg_isready -U postgres -d openestate 2>$null | Out-Null
      if ($LASTEXITCODE -eq 0) { $pgReady = $true; break }
      Start-Sleep -Seconds 1
    }
    if (-not $pgReady) { throw 'PostgreSQL container did not become ready within 30s.' }
  }

  if (Get-DockerContainerRunning -Name 'openestate-redis') {
    $redisReady = $false
    for ($i = 0; $i -lt 30; $i++) {
      $pong = & docker exec openestate-redis redis-cli ping 2>$null
      if (($pong -join '').Trim() -eq 'PONG') { $redisReady = $true; break }
      Start-Sleep -Seconds 1
    }
    if (-not $redisReady) { throw 'Redis container did not become ready within 30s.' }
  }
}

function Stop-InfraContainers {
  $containers = @('openestate-postgres', 'openestate-redis')
  foreach ($c in $containers) {
    if (Get-DockerContainerRunning -Name $c) {
      Write-Host "Stopping container $c..." -ForegroundColor Cyan
      & docker stop $c | Out-Null
    }
  }
}
