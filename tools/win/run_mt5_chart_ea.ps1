<#
  tools/win/run_mt5_chart_ea.ps1
  Starts the terminal with a /config ini whose [StartUp] section attaches an EA
  to a chart, then polls for a completion marker in the Common\Files folder.

  Used to discover whether chart-attached EAs initialise on this build (the
  startup-SCRIPT mechanism does not).
#>
[CmdletBinding()]
param(
  [Parameter(Mandatory=$true)][string]$Expert,      # e.g. SMC\Phase2\SMC_Phase2_ChartProbe
  [Parameter(Mandatory=$true)][string]$DoneFile,    # relative to Common\Files
  [string]$Symbol = 'EURUSD',
  [string]$Period = 'M15',
  [int]$TimeoutSec = 150,
  [switch]$LeaveStopped
)

$ErrorActionPreference = 'Stop'
$TerminalData = Join-Path $env:APPDATA 'MetaQuotes\Terminal\D0E8209F77C8CF37AD8BF550E51FF075'
$CommonFiles  = Join-Path $env:APPDATA 'MetaQuotes\Terminal\Common\Files'
$TerminalExe  = 'C:\Program Files\MetaTrader 5\terminal64.exe'
$Ini          = Join-Path $env:TEMP 'smc_phase2_chart.ini'
$DonePath     = Join-Path $CommonFiles $DoneFile

if (Test-Path $DonePath) { Remove-Item $DonePath -Force }

Get-Process terminal64 -ErrorAction SilentlyContinue | ForEach-Object { $_.CloseMainWindow() | Out-Null }
Start-Sleep -Seconds 2
Get-Process terminal64 -ErrorAction SilentlyContinue | Stop-Process -Force
Start-Sleep -Seconds 2

$iniBody = @"
[Common]
NewsEnable=0
[StartUp]
Expert=$Expert
Symbol=$Symbol
Period=$Period
[Experts]
AllowLiveTrading=0
AllowDllImport=0
Enabled=1
[Charts]
MaxBars=500000
"@
Set-Content -Path $Ini -Value $iniBody -Encoding ASCII

Write-Host "starting terminal with chart EA '$Expert' (symbol=$Symbol period=$Period)"
$proc = Start-Process -FilePath $TerminalExe -ArgumentList "/config:`"$Ini`"" -WorkingDirectory 'C:\Program Files\MetaTrader 5' -PassThru

$deadline = (Get-Date).AddSeconds($TimeoutSec)
$found = $false
while ((Get-Date) -lt $deadline) {
  Start-Sleep -Seconds 2
  if (Test-Path $DonePath) { Start-Sleep -Seconds 1; $found = $true; break }
}

$outDir = Join-Path (Get-Location) 'build\run'
New-Item -ItemType Directory -Force -Path $outDir | Out-Null

if ($found) {
  Copy-Item $DonePath (Join-Path $outDir 'chart_ea_done.txt') -Force
  Write-Host 'CHART EA MARKER PRODUCED'
} else {
  Write-Host "NO MARKER $DoneFile within ${TimeoutSec}s"
}

if (-not $LeaveStopped) {
  Get-Process terminal64 -ErrorAction SilentlyContinue | Stop-Process -Force
  Start-Sleep -Seconds 2
  Start-Process -FilePath $TerminalExe -WorkingDirectory 'C:\Program Files\MetaTrader 5' | Out-Null
  Write-Host 'terminal restarted normally'
}

if (-not $found) { exit 1 }
exit 0
