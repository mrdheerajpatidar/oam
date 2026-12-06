<#
.SYNOPSIS
  Starts the OpenEstate local development stack (Postgres, Redis, API, Web, Portal, Website).
.PARAMETER Only
  Start only selected services: all (default), api, web, portal, website.
.PARAMETER SkipInfra
  Skip starting the openestate-postgres / openestate-redis Docker containers.
.PARAMETER Build
  Rebuild workspace libraries (@openestate/shared, @openestate/plugin-sdk,
  @openestate/generic-sales, @openestate/db, @openestate/api) before starting.
#>
[CmdletBinding()]
param(
  [string[]]$Only = @('all'),
  [switch]$SkipInfra,
  [switch]$Build
)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\dev-common.ps1"

if (-not (Test-Path (Join-Path $script:RepoRoot 'node_modules'))) {
  throw "Dependencies are not installed. Run 'corepack pnpm install' from $script:RepoRoot first."
}

$allServices = Get-OpenEstateServices
$selectedNames = Resolve-SelectedServiceNames -Only $Only
$targets = @($allServices | Where-Object { $selectedNames -contains $_.Name })

if ($selectedNames -contains 'api') {
  $vcRuntimeSys = Join-Path $env:SystemRoot 'System32\vcruntime140.dll'
  if (-not (Test-Path $vcRuntimeSys)) {
    $inPath = $null
    try { $inPath = & where.exe vcruntime140.dll 2>$null } catch {}
    if (-not $inPath) {
      throw "Missing vcruntime140.dll (required by @node-rs/argon2 in @openestate/api). Install Microsoft Visual C++ 2015-2022 Redistributable (x64): https://aka.ms/vs/17/release/vc_redist.x64.exe"
    }
  }
}

if (-not $SkipInfra) {
  Start-InfraContainers
}

$needBuild = $Build.IsPresent
$requiredOutputs = @(
  'packages\shared\dist\index.js',
  'packages\plugin-sdk\dist\index.js',
  'plugins\generic-sales\dist\index.js',
  'packages\db\dist\index.js'
)
foreach ($rel in $requiredOutputs) {
  if (-not (Test-Path (Join-Path $script:RepoRoot $rel))) {
    $needBuild = $true
    break
  }
}

if ($needBuild) {
  Write-Host 'Building shared workspace packages...' -ForegroundColor Cyan
  Invoke-Pnpm -Arguments @('--filter', '@openestate/shared', '--filter', '@openestate/plugin-sdk', '--filter', '@openestate/generic-sales', '--filter', '@openestate/db', 'build')
  if ($Build) {
    Invoke-Pnpm -Arguments @('--filter', '@openestate/api', 'build')
  }
}

if (-not (Test-Path $script:LogsDir)) {
  New-Item -ItemType Directory -Path $script:LogsDir -Force | Out-Null
}

$state = Read-DevState
$runner = Get-PnpmRunner
$pnpmPrefix = if ($runner.PrefixArgs.Count -gt 0) { "$($runner.File) $($runner.PrefixArgs -join ' ')" } else { $runner.File }

foreach ($svc in $targets) {
  if ($svc.EnvPath -and -not (Test-Path $svc.EnvPath)) {
    throw "Missing environment file: $($svc.EnvPath)"
  }

  $existingPid = $null
  if ($state.ContainsKey($svc.Name) -and $state[$svc.Name].pid) {
    $candidate = [int]$state[$svc.Name].pid
    if (Test-ProcessAlive -ProcessId $candidate) {
      $existingPid = $candidate
    }
  }

  if ($existingPid -and (Test-TcpPortListening -Port $svc.Port)) {
    Write-Host "$($svc.Name) is already running (PID $existingPid, port $($svc.Port))." -ForegroundColor DarkGray
    continue
  }

  if (Test-TcpPortListening -Port $svc.Port) {
    $owners = (Get-PortListeningPids -Port $svc.Port) -join ', '
    throw "Port $($svc.Port) (needed by $($svc.Name)) is already in use by PID(s): $owners. Run scripts\stop.ps1 or free the port first."
  }

  $cmdLine = "set COREPACK_ENABLE_DOWNLOAD_PROMPT=0 && set NO_COLOR=1 && $pnpmPrefix --filter $($svc.Filter) $($svc.PnpmArgs) > `"$($svc.LogPath)`" 2>&1"
  Write-Host "Starting $($svc.Name) ($($svc.Filter))..." -ForegroundColor Cyan
  $proc = Start-Process -FilePath 'cmd.exe' -ArgumentList '/d', '/c', $cmdLine -WorkingDirectory $script:RepoRoot -WindowStyle Hidden -PassThru

  $state[$svc.Name] = @{
    pid       = $proc.Id
    port      = $svc.Port
    filter    = $svc.Filter
    logPath   = $svc.LogPath
    startedAt = (Get-Date).ToString('o')
  }
}

Write-DevState -State $state

Write-Host 'Waiting for services to listen...' -ForegroundColor Cyan
foreach ($svc in $targets) {
  $deadline = (Get-Date).AddSeconds(60)
  $ready = $false
  while ((Get-Date) -lt $deadline) {
    $trackedPid = [int]$state[$svc.Name].pid
    if (-not (Test-ProcessAlive -ProcessId $trackedPid)) {
      Write-Host "--- Tail of $($svc.LogPath) ---" -ForegroundColor Red
      if (Test-Path $svc.LogPath) { Get-Content $svc.LogPath -Tail 40 }
      throw "$($svc.Name) exited unexpectedly before opening port $($svc.Port)."
    }

    if (Test-TcpPortListening -Port $svc.Port) {
      if ($svc.Name -eq 'api') {
        try {
          $resp = Invoke-WebRequest -Uri $svc.HealthUrl -UseBasicParsing -TimeoutSec 5
          if ($resp.StatusCode -eq 200) {
            $health = ConvertFrom-Json $resp.Content
            if ($health.status -eq 'ok') {
              $ready = $true
              break
            }
          }
        } catch {
          # Still booting NestJS routes
        }
      } else {
        $ready = $true
        break
      }
    }
    Start-Sleep -Milliseconds 500
  }

  if (-not $ready) {
    Write-Host "--- Tail of $($svc.LogPath) ---" -ForegroundColor Red
    if (Test-Path $svc.LogPath) { Get-Content $svc.LogPath -Tail 40 }
    throw "Timed out waiting for $($svc.Name) on $($svc.HealthUrl)."
  }
}

Write-Host ''
Write-Host 'OpenEstate local stack is running:' -ForegroundColor Green
foreach ($svc in $targets) {
  Write-Host ("  {0,-7} {1,-36} (PID {2}, log: {3})" -f $svc.Name, $svc.DisplayUrl, $state[$svc.Name].pid, $svc.LogPath)
}
