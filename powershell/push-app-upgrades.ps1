# The app upgrades push (app-upgrade-push.ps1) by hand. The sync runs it on its own.
#
#   .\push-app-upgrades.ps1            push the upgrades not told yet, when a push may go
#   .\push-app-upgrades.ps1 -DryRun    print what it would push; send and record nothing

param([switch]$DryRun)

$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "overlays.ps1")
. (Join-Path $PSScriptRoot "app-upgrade-push.ps1")

$result = Invoke-AppUpgradePushHere -RepoPath (Split-Path $PSScriptRoot -Parent) -DryRun:$DryRun
$result.Lines | ForEach-Object { Write-Host $_ }
