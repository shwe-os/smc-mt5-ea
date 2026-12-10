<#
  tools/win/run_mt5_script.ps1
  Written for Phase 2 (Windows host with a real MetaTrader 5 install).

  Runs an MQL5 script headlessly: the terminal is stopped, restarted with a
  generated /config: ini whose [StartUp] section runs the script on a chart,
  then the script's completion marker is polled. This mirrors what
  tools/mql_run_script.sh did on the macOS/Wine host of Phase 1, but uses the
  native terminal.

  The terminal is left running afterwards (normal restart, no startup script)
  unless -LeaveStopped is passed.
#>
[CmdletBinding()]
param(
  [Parameter(Mandatory=$true)][string]$Script,      # e.g. SMC_Phase2\SMC_ExportHistory
  [string]$Symbol = 'EURUSD',
  [string]$Period = 'M15',
  [Parameter(Mandatory=$true)][string]$DoneFile,    # relative to Common\Files, e.g. SMC\phase2\export_done.txt
  [int]$TimeoutSec = 900,
  [switch]$LeaveStopped
)

$ErrorActionPreference = 'Stop'

$TerminalData = Join-Path $env:APPDATA 'MetaQuotes\Terminal\D0E8209F77C8CF37AD8BF550E51FF075'
$CommonFiles  = Join-Path $env:APPDATA 'MetaQuotes\Terminal\Common\Files'
$TerminalExe  = 'C:\Program Files\MetaTrader 5\terminal64.exe'
$Ini          = Join-Path $env:TEMP 'smc_phase2_run.ini'
$DonePath     = Join-Path $CommonFiles $DoneFile

if (-not (Test-Path $TerminalExe)) { throw "terminal64.exe not found at $TerminalExe" }

if (Test-Path $DonePath) { Remove-Item $DonePath -Force }

# Stop any running terminal so the startup script actually executes.
Get-Process terminal64 -ErrorAction SilentlyContinue | ForEach-Object {
  $_.CloseMainWindow() | Out-Null
}
Start-Sleep -Seconds 2
Get-Process terminal64 -ErrorAction SilentlyContinue | Stop-Process -Force
Start-Sleep -Seconds 2

$iniBody = @"
[Common]
NewsEnable=0
[StartUp]
Script=$Script
Symbol=$Symbol
Period=$Period
[Experts]
AllowLiveTrading=0
AllowDllImport=0
Enabled=1
"@
Set-Content -Path $Ini -Value $iniBody -Encoding ASCII

Write-Host "starting terminal with startup script '$Script' (symbol=$Symbol period=$Period)"
$proc = Start-Process -FilePath $TerminalExe -ArgumentList "/config:`"$Ini`"" -WorkingDirectory 'C:\Program Files\MetaTrader 5' -PassThru

$deadline = (Get-Date).AddSeconds($TimeoutSec)
$found = $false
while ((Get-Date) -lt $deadline) {
  Start-Sleep -Seconds 2
  if (Test-Path $DonePath) { Start-Sleep -Seconds 2; $found = $true; break }
  if ($proc.HasExited) {
    Start-Sleep -Seconds 3
    if (Test-Path $DonePath) { $found = $true }
    break
  }
}

# Keep a copy of the newest terminal log (Print output) for the evidence trail.
$LogDir = Join-Path $TerminalData 'logs'
$newest = Get-ChildItem $LogDir -Filter '*.log' | Sort-Object LastWriteTime -Descending | Select-Object -First 1
$outDir = Join-Path (Get-Location) 'build\run'
New-Item -ItemType Directory -Force -Path $outDir | Out-Null
if ($newest) { Copy-Item $newest.FullName (Join-Path $outDir 'terminal_log.txt') -Force }

if ($found) {
  Copy-Item $DonePath (Join-Path $outDir 'script_done.txt') -Force
  Write-Host 'SCRIPT COMPLETED'
} else {
  Write-Host "SCRIPT DID NOT PRODUCE $DoneFile within ${TimeoutSec}s"
  if ($newest) { Get-Content $newest.FullName -Tail 40 }
}

if (-not $LeaveStopped) {
  Get-Process terminal64 -ErrorAction SilentlyContinue | Stop-Process -Force
  Start-Sleep -Seconds 2
  Start-Process -FilePath $TerminalExe -WorkingDirectory 'C:\Program Files\MetaTrader 5' | Out-Null
  Write-Host 'terminal restarted normally'
}

if (-not $found) { exit 1 }
exit 0
