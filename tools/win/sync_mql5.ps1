<#
  tools/win/sync_mql5.ps1
  Mirror the repository MQL5 tree into the local MetaTrader 5 data folder so the
  terminal's MetaEditor can compile it. Phase 2 host is Windows (Phase 1 used
  macOS/Wine + tools/mql_sync.sh).

  Only the project's own subfolders are touched; MT5's stock files are left alone.
  Tests are mirrored to BOTH MQL5\Tests and MQL5\Include\SMC\Tests so the
  `#include <SMC/Tests/Unit/...>` form resolves (Phase 1 mapping).
#>
[CmdletBinding()]
param(
  [string]$TerminalData = (Join-Path $env:APPDATA 'MetaQuotes\Terminal\D0E8209F77C8CF37AD8BF550E51FF075')
)

$ErrorActionPreference = 'Stop'
$Repo = (Get-Location).Path
$Dst  = Join-Path $TerminalData 'MQL5'

if (-not (Test-Path (Join-Path $Dst 'Experts'))) { throw "not an MT5 data folder: $Dst" }

function Sync-Dir([string]$rel, [string]$target) {
  $src = Join-Path $Repo ("MQL5\" + $rel)
  if (-not (Test-Path $src)) { return }
  $dst = Join-Path $Dst $target
  New-Item -ItemType Directory -Force -Path $dst | Out-Null
  Copy-Item -Path (Join-Path $src '*') -Destination $dst -Recurse -Force
  $n = (Get-ChildItem $dst -Recurse -File | Measure-Object).Count
  Write-Host ("synced MQL5\{0} -> {1} ({2} files)" -f $rel, $dst, $n)
}

Sync-Dir 'Include\SMC'        'Include\SMC'
Sync-Dir 'Experts\SMC'        'Experts\SMC'
Sync-Dir 'Scripts\SMC_Phase2' 'Scripts\SMC_Phase2'
Sync-Dir 'Presets'            'Presets'
Sync-Dir 'Tests'              'Tests'
Sync-Dir 'Tests'              'Include\SMC\Tests'
