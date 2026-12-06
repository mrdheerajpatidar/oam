<#
.SYNOPSIS
  Stops the OpenEstate local development stack (API, Web, Portal, Website, and DB/Redis containers).
.PARAMETER Only
  Stop only selected app services: all (default), api, web, portal, website.
.PARAMETER KeepInfra
  Keep the openestate-postgres and openestate-redis Docker containers running.
#>
[CmdletBinding()]
param(
  [string[]]$Only = @('all'),
  [switch]$KeepInfra
)

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\dev-common.ps1"

$allServices = Get-OpenEstateServices
$selectedNames = Resolve-SelectedServiceNames -Only $Only
$targets = @($allServices | Where-Object { $selectedNames -contains $_.Name })
$stoppingAll = ($selectedNames.Count -eq $allServices.Count)

$state = Read-DevState
$escapedRoot = [Regex]::Escape($script:RepoRoot)

foreach ($svc in $targets) {
  $stoppedAny = $false

  if ($state.ContainsKey($svc.Name) -and $state[$svc.Name].pid) {
    $trackedPid = [int]$state[$svc.Name].pid
    if (Test-ProcessAlive -ProcessId $trackedPid) {
      Write-Host "Stopping $($svc.Name) (PID $trackedPid)..." -ForegroundColor Cyan
      Stop-ProcessTree -RootPid $trackedPid
      $stoppedAny = $true
    }
    $state.Remove($svc.Name)
  }

  $portPids = Get-PortListeningPids -Port $svc.Port
  foreach ($portPid in $portPids) {
    $procInfo = Get-CimInstance Win32_Process -Filter "ProcessId=$portPid" -ErrorAction SilentlyContinue
    if ($procInfo -and ($procInfo.CommandLine -match $escapedRoot -or $procInfo.CommandLine -match [Regex]::Escape($svc.Filter))) {
      Write-Host "Stopping lingering $($svc.Name) listener on port $($svc.Port) (PID $portPid)..." -ForegroundColor Cyan
      Stop-ProcessTree -RootPid $portPid
      $stoppedAny = $true
    }
  }

  if (-not $stoppedAny) {
    Write-Host "$($svc.Name) is not running." -ForegroundColor DarkGray
  }
}

Write-DevState -State $state

if (-not $KeepInfra -and $stoppingAll) {
  Stop-InfraContainers
}

Write-Host 'Done.' -ForegroundColor Green
