# The "sign-ins due" check (sign-in-check.ps1) by hand. The sync runs it on its own; this is for a
# look now or a test push.
#
#   .\check-sign-ins.ps1            check, and push when sign-ins are due and today's push is still to send
#   .\check-sign-ins.ps1 -DryRun    print what it would push; send and record nothing
#   .\check-sign-ins.ps1 -Test      push every login now, due or not, recording nothing

param(
    [switch]$Test,
    [switch]$DryRun
)

$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "overlays.ps1")
. (Join-Path $PSScriptRoot "sign-in-check.ps1")

$result = Invoke-SignInCheckHere -RepoPath (Split-Path $PSScriptRoot -Parent) -Test:$Test -DryRun:$DryRun
$result.Lines | ForEach-Object { Write-Host $_ }
