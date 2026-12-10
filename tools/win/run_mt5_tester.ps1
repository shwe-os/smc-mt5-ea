<#
  tools/win/run_mt5_tester.ps1
  Windows-native Strategy Tester driver for Phase 2 (the Phase 1 host was
  macOS/Wine, so tools/mql_run_tester.sh does not apply here).

  The terminal is stopped, restarted with a generated /config: ini whose
  [Tester] section runs the named EA, then a completion marker in
  Common\Files is polled. Tester logs are copied to build/run/.
#>
[CmdletBinding()]
param(
  [Parameter(Mandatory=$true)][string]$Expert,      # e.g. SMC\Phase2\SMC_Phase2_ExportEA
  [Parameter(Mandatory=$true)][string]$DoneFile,    # relative to Common\Files
  [string]$Symbol = 'EURUSD',
  [string]$Period = 'M15',
  [int]$Model = 3,
  [string]$FromDate = '2026.05.01',
  [string]$ToDate = '2026.12.10',
  [int]$TimeoutSec = 900,
  [switch]$LeaveStopped,
  [string]$Login = $env:MT5_TEST_LOGIN,
  [string]$Server = 'Exness-MT5Trial7',
  [string]$SetFile = '',                           # optional .set name under MQL5\Presets
  [string]$Inputs = ''                             # expert inputs as "Name=value;Name=value"
)

$ErrorActionPreference = 'Stop'

$TerminalData = Join-Path $env:APPDATA 'MetaQuotes\Terminal\D0E8209F77C8CF37AD8BF550E51FF075'
$CommonFiles  = Join-Path $env:APPDATA 'MetaQuotes\Terminal\Common\Files'
$TerminalExe  = 'C:\Program Files\MetaTrader 5\terminal64.exe'
$Ini          = Join-Path $env:TEMP 'smc_phase2_tester.ini'
$DonePath     = Join-Path $CommonFiles $DoneFile

if (-not (Test-Path $TerminalExe)) { throw "terminal64.exe not found at $TerminalExe" }
if (Test-Path $DonePath) { Remove-Item $DonePath -Force }

Get-Process terminal64 -ErrorAction SilentlyContinue | ForEach-Object { $_.CloseMainWindow() | Out-Null }
Start-Sleep -Seconds 2
Get-Process terminal64 -ErrorAction SilentlyContinue | Stop-Process -Force
Start-Sleep -Seconds 2

$agents = Get-ChildItem (Join-Path $TerminalData 'Tester') -Directory -Filter 'Agent-*' -ErrorAction SilentlyContinue
if ($agents) { $agents | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue }

# The demo login is OPTIONAL: when MT5_TEST_LOGIN is not set the terminal uses its
# own saved account (the ini simply omits the [Common] Login/Server lines).
$loginBlock = ''
if ($Login -ne '') { $loginBlock = "Login=$Login`r`nServer=$Server" }
$extra = ''
$inputsBlock = ''
if ($Inputs -ne '') {
  $lines = @()
  foreach ($pair in ($Inputs -split ';')) {
    if ($pair.Trim() -eq '') { continue }
    $lines += $pair.Trim()
  }
  $inputsBlock = "[TesterInputs]`r`n" + ($lines -join "`r`n")
}
if ($SetFile -ne '') {
  $presets = Join-Path $TerminalData 'MQL5\Presets'
  $abs = Join-Path $presets $SetFile
  if (-not (Test-Path $abs)) { throw "expert parameters file not found: $abs" }
  $extra = "ExpertParameters=$SetFile"
}

$iniBody = @"
[Common]
$loginBlock
NewsEnable=0
[Tester]
Expert=$Expert
Symbol=$Symbol
Period=$Period
Model=$Model
FromDate=$FromDate
ToDate=$ToDate
Deposit=10000
Currency=USD
Optimization=0
Visual=0
ShutdownTerminal=1
ReplaceReport=1
$extra
$inputsBlock
[Experts]
AllowLiveTrading=0
AllowDllImport=0
Enabled=1
"@
Set-Content -Path $Ini -Value $iniBody -Encoding ASCII

Write-Host "starting Strategy Tester: expert='$Expert' symbol=$Symbol period=$Period model=$Model window=$FromDate..$ToDate set='$SetFile'"
$proc = Start-Process -FilePath $TerminalExe -ArgumentList "/config:`"$Ini`"" -WorkingDirectory 'C:\Program Files\MetaTrader 5' -PassThru

$deadline = (Get-Date).AddSeconds($TimeoutSec)
$found = $false
while ((Get-Date) -lt $deadline) {
  Start-Sleep -Seconds 3
  if (Test-Path $DonePath) { Start-Sleep -Seconds 2; $found = $true; break }
  if ($proc.HasExited -and -not (Get-Process terminal64 -ErrorAction SilentlyContinue)) {
    Start-Sleep -Seconds 3
    if (Test-Path $DonePath) { $found = $true }
    break
  }
}

$outDir = Join-Path (Get-Location) 'build\run'
New-Item -ItemType Directory -Force -Path $outDir | Out-Null

$tlog = Get-ChildItem (Join-Path $TerminalData 'Tester\logs') -Filter '*.log' -ErrorAction SilentlyContinue |
        Sort-Object LastWriteTime -Descending | Select-Object -First 1
if ($tlog) {
  try { Get-Content $tlog.FullName | Out-File (Join-Path $outDir 'tester_log.txt') -Encoding utf8 }
  catch { Copy-Item $tlog.FullName (Join-Path $outDir 'tester_log.txt') -Force }
}

if ($found) {
  Copy-Item $DonePath (Join-Path $outDir 'tester_done.txt') -Force
  Write-Host 'TESTER RUN COMPLETED'
} else {
  Write-Host "TESTER DID NOT PRODUCE $DoneFile within ${TimeoutSec}s"
  if ($tlog) { Get-Content $tlog.FullName -Tail 40 }
}

if (-not $LeaveStopped) {
  Get-Process terminal64 -ErrorAction SilentlyContinue | Stop-Process -Force
  Start-Sleep -Seconds 2
  Start-Process -FilePath $TerminalExe -WorkingDirectory 'C:\Program Files\MetaTrader 5' | Out-Null
  Write-Host 'terminal restarted normally'
}

if (-not $found) { exit 1 }
exit 0
