<#
.SYNOPSIS
  Shows the status of OpenEstate local services and infrastructure containers.
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\dev-common.ps1"

Write-Host '=== Infrastructure ===' -ForegroundColor Cyan
foreach ($c in @('openestate-postgres', 'openestate-redis')) {
  if (-not (Test-DockerContainerExists -Name $c)) {
    Write-Host ("  {0,-22} not created" -f $c) -ForegroundColor Yellow
  } elseif (Get-DockerContainerRunning -Name $c) {
    Write-Host ("  {0,-22} running" -f $c) -ForegroundColor Green
  } else {
    Write-Host ("  {0,-22} stopped" -f $c) -ForegroundColor DarkGray
  }
}

Write-Host ''
Write-Host '=== Applications ===' -ForegroundColor Cyan
$state = Read-DevState
foreach ($svc in (Get-OpenEstateServices)) {
  $listening = Test-TcpPortListening -Port $svc.Port
  $trackedPid = if ($state.ContainsKey($svc.Name) -and $state[$svc.Name].pid) { [int]$state[$svc.Name].pid } else { $null }
  $alive = if ($trackedPid) { Test-ProcessAlive -ProcessId $trackedPid } else { $false }

  if ($listening -and $alive) {
    $extra = ''
    if ($svc.Name -eq 'api') {
      try {
        $resp = Invoke-WebRequest -Uri $svc.HealthUrl -UseBasicParsing -TimeoutSec 5
        $extra = " [health: $($resp.Content)]"
      } catch {
        $extra = ' [health: unreachable]'
      }
    }
    Write-Host ("  {0,-8} RUNNING  port {1}  PID {2}  {3}{4}" -f $svc.Name, $svc.Port, $trackedPid, $svc.DisplayUrl, $extra) -ForegroundColor Green
  } elseif ($listening) {
    $owners = (Get-PortListeningPids -Port $svc.Port) -join ', '
    Write-Host ("  {0,-8} PORT IN USE (untracked PID(s): {1})  port {2}" -f $svc.Name, $owners, $svc.Port) -ForegroundColor Yellow
  } else {
    Write-Host ("  {0,-8} STOPPED  port {1}" -f $svc.Name, $svc.Port) -ForegroundColor DarkGray
  }
}

