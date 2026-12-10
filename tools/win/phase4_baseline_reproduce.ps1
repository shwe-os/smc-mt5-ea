<#
  tools/win/phase4_baseline_reproduce.ps1
  Phase 4A - reproduce the Phase 3 baseline exactly:
    1. sync + compile every delivered MQL5 program
    2. execute the full unit/acceptance suite
    3. execute the replay with the exact Phase 3 configuration
  Artefacts are copied to build/phase4/baseline for comparison with
  build/phase3/raw_validation. Nothing is committed.
#>
[CmdletBinding()]
param(
  [string]$RunName = 'P4_baseline',
  [int]$TimeoutSec = 3600
)
$ErrorActionPreference = 'Stop'
Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass -Force
$repo = (Get-Location).Path
$T = Join-Path $env:APPDATA 'MetaQuotes\Terminal\D0E8209F77C8CF37AD8BF550E51FF075'
$C = Join-Path $env:APPDATA 'MetaQuotes\Terminal\Common\Files'
$out = Join-Path $repo 'build\phase4\baseline'
New-Item -ItemType Directory -Force -Path $out | Out-Null

function Compile-Program([string]$path) {
  $log = Join-Path $env:TEMP ('compile_' + [System.IO.Path]::GetFileNameWithoutExtension($path) + '.log')
  if (Test-Path $log) { Remove-Item $log -Force }
  Start-Process -FilePath 'C:\Program Files\MetaTrader 5\MetaEditor64.exe' `
    -ArgumentList "/compile:`"$path`"","/log:`"$log`"" -Wait | Out-Null
  $line = (Get-Content $log | Select-String -Pattern 'Result').Line
  $errors = (Get-Content $log | Select-String -Pattern ' : error ').Count
  [pscustomobject]@{ Program = [System.IO.Path]::GetFileName($path); Result = $line; Errors = $errors }
}

& (Join-Path $repo 'tools\win\sync_mql5.ps1') | Out-Null
$compiles = @()
foreach ($src in @(
    "$T\MQL5\Experts\SMC\SMC_MultiSymbol_EA.mq5",
    "$T\MQL5\Experts\SMC\Tests\SMC_UnitTestRunner.mq5",
    "$T\MQL5\Experts\SMC\Replay\SMC_ReplayRunner.mq5",
    "$T\MQL5\Experts\SMC\Phase2\SMC_Phase2_ReplayEA.mq5")) {
  $compiles += Compile-Program $src
}
$compiles | ForEach-Object { "{0} : {1}" -f $_.Program, $_.Result } | Set-Content (Join-Path $out 'compile_results.txt')
$compileErrors = ($compiles | Measure-Object -Property Errors -Sum).Sum
"compile_errors_total=$compileErrors" | Add-Content (Join-Path $out 'compile_results.txt')

# unit / acceptance suite
& (Join-Path $repo 'tools\win\run_mt5_tester.ps1') -Expert 'SMC\Tests\SMC_UnitTestRunner' `
   -DoneFile 'smc_unit_test_report.txt' -Symbol EURUSD -Period M15 `
   -FromDate '2026.06.10' -ToDate '2026.06.17' -TimeoutSec 900 | Out-Null
Copy-Item (Join-Path $C 'smc_unit_test_report.txt') (Join-Path $out 'unit_test_report.txt') -Force

# replay with the exact Phase 3 configuration
$inputs = "InpRunName=$RunName;InpRearmTerminal=true;InpVerboseProgress=false;InpFrom=2026.06.10 00:00;InpTo=2026.12.10 00:00;InpSymbolsCsv=XAUUSD,EURUSD;InpFullCadenceRun=false"
& (Join-Path $repo 'tools\win\run_mt5_tester.ps1') -Expert 'SMC\Phase2\SMC_Phase2_ReplayEA' `
   -DoneFile "smc_phase2_replay_report_$RunName.txt" -Symbol EURUSD -Period M15 `
   -FromDate '2026.06.10' -ToDate '2026.06.17' -Inputs $inputs -TimeoutSec $TimeoutSec | Out-Null
Copy-Item (Join-Path $C "smc_phase2_replay_report_$RunName.txt") (Join-Path $out 'run_report.txt') -Force
$runDir = Join-Path $C "SMC\phase2\$RunName"
if (Test-Path $runDir) { Copy-Item (Join-Path $runDir '*') $out -Force }
"baseline_dir=$out" | Add-Content (Join-Path $out 'compile_results.txt')
Write-Host 'PHASE4_BASELINE_REPRODUCE_DONE'
