# Pull the dotfiles repo and its overlays, and re-apply the AI tooling links, what the overlays
# supply, and the skill secrets.
# Safe to run unattended: fast-forward only, never commits or pushes.
# Used by the "Dotfiles Sync" scheduled task (see install-sync-task.ps1) and the dotfiles-sync function.

param(
    [switch]$Quiet
)

$ErrorActionPreference = "Stop"

. (Join-Path $PSScriptRoot "output.ps1")
. (Join-Path $PSScriptRoot "native.ps1")

$repoRoot = Split-Path $PSScriptRoot -Parent
$logDir = Join-Path $env:LOCALAPPDATA "dotfiles"
$logFile = Join-Path $logDir "sync.log"
if (!(Test-Path $logDir)) { New-Item -ItemType Directory -Path $logDir | Out-Null }

function Write-Log {
    param([string]$Message)
    $line = "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') $Message"
    Add-Content -Path $logFile -Value $line
    if (-not $Quiet) { Write-Host $line }
}

# The sync.log adapter over a child script's result: what it did, then the lines worth keeping.
# The child reports through Write-Host too, but that is the information stream and does not
# survive the call - the result does.
function Write-ResultLog {
    param([psobject]$Result, [string[]]$Kinds = @('Warn', 'Error', 'Todo'))
    if (-not $Result) {
        Write-Log "no result returned (the script exited before reporting one)"
        return
    }
    Write-Log (Get-ResultSummary $Result)
    foreach ($line in (Get-ResultLines $Result -Kinds $Kinds)) { Write-Log "  $line" }
}

function Find-Sh {
    # Git Bash's sh.exe lives next to git: <Git>\cmd\git.exe -> <Git>\bin\sh.exe
    $git = (Get-Command git -ErrorAction SilentlyContinue).Source
    if ($git) {
        $gitRoot = Split-Path (Split-Path $git -Parent) -Parent
        foreach ($candidate in @("$gitRoot\bin\sh.exe", "$gitRoot\usr\bin\sh.exe")) {
            if (Test-Path $candidate) { return $candidate }
        }
    }
    foreach ($candidate in @("$env:ProgramFiles\Git\bin\sh.exe", "$env:LOCALAPPDATA\Programs\Git\bin\sh.exe")) {
        if (Test-Path $candidate) { return $candidate }
    }
    return $null
}

Write-Log "sync start ($repoRoot)"

Push-Location $repoRoot
try {
    $status = git status --porcelain
    if ($status) {
        Write-Log "working tree dirty; pulling anyway (ff-only) but local changes are yours to commit"
    }

    $before = git rev-parse HEAD
    $pull = Invoke-Native git pull --ff-only
    if (-not $pull.Ok) {
        Write-Log "git pull failed: $($pull.Output)"
        exit 1
    }
    $after = git rev-parse HEAD
    if ($before -eq $after) {
        Write-Log "already up to date at $($after.Substring(0,7))"
    } else {
        Write-Log "updated $($before.Substring(0,7)) -> $($after.Substring(0,7))"
    }

    # bin/ and ~\.local\bin on the user PATH, so a machine set up before either was managed picks
    # them up without setup.ps1. The prune is only reported, without looking at each entry on disk
    # (an offline share would stall every sync): removing entries is setup.ps1's, on an explicit
    # -PruneUserPath.
    . (Join-Path $PSScriptRoot "user-path.ps1")
    $pathEntries = Get-ManagedUserPathEntries -RepoPath $repoRoot -UserProfile $env:USERPROFILE
    foreach ($dir in $pathEntries) {
        if ((Add-UserPathEntry -Directory $dir) -eq 'Added') { Write-Log "added $dir to the user PATH" }
    }
    $stale = (Invoke-UserPathPrune -Keep (Get-UserPathKeep -RepoPath $repoRoot -UserProfile $env:USERPROFILE) -NoDiskCheck).Removed.Count
    if ($stale -gt 0) { Write-Log "user PATH has $stale stale entries; setup.ps1 -PruneUserPath removes them" }

    # Overlays (see overlays.ps1): pull each overlay repo, then bring what they supply in line, so
    # a change pushed to an overlay reaches this machine without anyone re-running setup.ps1.
    . (Join-Path $PSScriptRoot "managed-link.ps1")
    . (Join-Path $PSScriptRoot "overlays.ps1")
    try {
        $overlaySet = Get-Overlays -RepoPath $repoRoot
    } catch {
        Write-Log $_.Exception.Message
        exit 1
    }
    # A failed overlay pull leaves that overlay as it was, which the steps below can still apply;
    # stopping here would leave the links and secrets stale until someone read this log.
    $overlayPullFailed = $false
    foreach ($overlayRepo in $overlaySet.RepoRoots) {
        $overlayPull = Invoke-Native git -C $overlayRepo pull --ff-only
        if (-not $overlayPull.Ok) {
            Write-Log "git pull failed in $overlayRepo`: $($overlayPull.Output)"
            $overlayPullFailed = $true
            continue
        }
        Write-Log "pulled $overlayRepo"
    }

    # rig, so a release reaches this machine on its next sync, before ai/install.sh links the
    # skills it ships. rig update exits non-zero whenever its doctor checks report anything, which
    # is a healthy update, so its exit says nothing here. What says it worked is its own line about
    # the tool or a data root: a rig that printed neither never got that far. It only fast-forwards,
    # and leaves a data root with changes in it alone.
    . (Join-Path $PSScriptRoot "rig.ps1")
    $rigFailed = $false
    $rigRoot = Get-RigRoot
    if (-not $rigRoot) {
        Write-Log "rig update skipped (no rig checkout)"
    } else {
        $rigUpdate = Invoke-Native node ([System.IO.Path]::Combine($rigRoot, "bin\rig.mjs")) update
        $rigLines = (Remove-AnsiEscape $rigUpdate.Output) -split "`r?`n"
        $rigSaid = @($rigLines | Where-Object { $_ -match '^\S+ ((tool|data root( [^ :]+)?): |the update landed)' })
        if ($rigSaid.Count -gt 0) {
            Write-Log "rig update ran"
            foreach ($line in $rigSaid) { Write-Log "  $line" }
        } else {
            Write-Log "rig update failed: it said nothing of the tool or a data root"
            foreach ($line in $rigLines) { Write-Log "  $line" }
            $rigFailed = $true
        }
    }

    # After the overlay pull, as macos/sync.sh runs it, so the skills, Bruno collections, rules and
    # agents an overlay now ships are linked on this sync rather than the next.
    $sh = Find-Sh
    if (-not $sh) {
        Write-Log "sh.exe (Git Bash) not found; skipping ai/install.sh"
        exit 1
    }

    # install.sh colours its output; the escape sequences are noise in a log file.
    $install = Invoke-Native $sh "$repoRoot/ai/install.sh"
    if (-not $install.Ok) {
        Write-Log "ai/install.sh failed:`n$(Remove-AnsiEscape $install.Output)"
        exit 1
    }
    Write-Log "ai/install.sh ok"
    Write-Log "~/.gitconfig-overlays: $(Update-GitOverlayInclude -Fragments (Get-OverlaySource -Set $overlaySet -Path 'git/gitconfig'))"

    # Tools: after the overlay pull, so a tool an overlay adds lands on this sync rather than the
    # next. Installs only when a manifest or the options changed since the last successful run, and
    # only the entries marked safe to install unwatched - this task must never raise a UAC prompt.
    # Configure scripts run every time.
    # A failure is logged and the run carries on, like a failed overlay pull: an overlay's manifest
    # can now fail this step, and stopping here would leave the links and secrets below stale.
    $toolsResult = & (Join-Path $PSScriptRoot "install-tools.ps1") -IfChanged -Unattended -Quiet -PassThru
    $toolsExit = $LASTEXITCODE
    Write-ResultLog $toolsResult
    $toolsFailed = $toolsExit -ne 0
    if ($toolsFailed) { Write-Log "install-tools.ps1 exited $toolsExit" }

    # The stores that fill the system drive, on the machine's DataDrive: after the tools, so a
    # store a tool installed just now moves on this sync. A store in use waits for the next one.
    $dataDriveResult = & (Join-Path $PSScriptRoot "install-data-drive.ps1") -Quiet -PassThru
    $dataDriveExit = $LASTEXITCODE
    Write-ResultLog $dataDriveResult
    $dataDriveFailed = $dataDriveExit -ne 0
    if ($dataDriveFailed) { Write-Log "install-data-drive.ps1 exited $dataDriveExit" }

    # A link into this repo whose source the repo no longer ships is left over from a file that
    # moved out, to an overlay or away entirely.
    foreach ($path in @(Get-ChildItem -LiteralPath $env:USERPROFILE -Filter ".gitconfig-*" -Force | ForEach-Object { $_.FullName })) {
        if ((Remove-DanglingManagedLink -Path $path -Under $repoRoot).Action -eq 'Removed') {
            Write-Log "removed $path`: its source is no longer in the repo"
        }
    }

    # Every aws/config among this repo and the overlays, merged; see aws-config.ps1.
    . (Join-Path $PSScriptRoot "aws-config.ps1")
    # A failure, such as two overlays declaring one section, is logged and the run carries on, as a
    # failed overlay pull does: stopping here would leave the SSH keys and the secrets below stale.
    $awsConfigPath = "$env:USERPROFILE\.aws\config"
    $awsFailed = $false
    try {
        $awsConfig = Set-AwsConfig -Path $awsConfigPath -Sources (Get-OverlaySource -Set $overlaySet -Path "aws/config")
    } catch {
        Write-Log "~/.aws/config left as it was: $($_.Exception.Message)"
        $awsFailed = $true
        $awsConfig = [pscustomobject]@{ Action = 'AlreadyCorrect'; BackupPath = $null }
    }
    switch ($awsConfig.Action) {
        'AlreadyCorrect' { }
        'Missing'        {
            if (-not (Test-Path -LiteralPath $awsConfigPath)) {
                Write-Log "no aws/config in the repo or any overlay, and ~/.aws/config is absent; if this machine should have one, run install-overlays.ps1"
            }
        }
        'Removed'        { Write-Log "removed ~/.aws/config: no aws/config is left in the repo or any overlay" }
        default          { Write-Log "~/.aws/config: $($awsConfig.Action)" }
    }
    if ($awsConfig.BackupPath) { Write-Log "backed up what was in ~/.aws/config to $($awsConfig.BackupPath)" }

    # The keys that may log in over SSH: overlays only, since the public repo never ships them.
    . (Join-Path $PSScriptRoot "authorized-keys.ps1")
    try {
        $sshKeysSource = Get-OverlaySource -Set $overlaySet -Path "ssh/authorized_keys"
    } catch {
        Write-Log $_.Exception.Message
        exit 1
    }
    if ($sshKeysSource) {
        $sshKeys = Set-AuthorizedKeysCopy -Path "$env:USERPROFILE\.ssh\authorized_keys" -Source $sshKeysSource
        if ($sshKeys.Action -ne 'AlreadyCorrect') { Write-Log "~/.ssh/authorized_keys from $sshKeysSource ($($sshKeys.Action))" }
        if ($sshKeys.BackupPath) { Write-Log "backed up what was in ~/.ssh/authorized_keys to $($sshKeys.BackupPath)" }
    } elseif ((Remove-AuthorizedKeysCopy -Path "$env:USERPROFILE\.ssh\authorized_keys").Action -eq 'Removed') {
        Write-Log "removed ~/.ssh/authorized_keys: no overlay ships ssh/authorized_keys any more"
    }

    # Skill secrets: only on machines whose machine.local.psd1 declares SearchRoots
    $secretsExit = 0
    if (Test-SkillSecretsOptIn -LocalPath (Join-Path $repoRoot "ai\secrets\machine.local.psd1")) {
        try {
            $secretsResult = & (Join-Path $PSScriptRoot "deploy-secrets.ps1") -Quiet -PassThru
            $secretsExit = $LASTEXITCODE
            Write-ResultLog $secretsResult
            if ($secretsExit -ne 0) { Write-Log "deploy-secrets.ps1 exited $secretsExit" }
        } catch {
            Write-Log "deploy-secrets.ps1 failed: $($_.Exception.Message)"
            $secretsExit = 1
        }
    } else {
        Write-Log "deploy-secrets.ps1 skipped (no SearchRoots in ai/secrets/machine.local.psd1)"
    }

    # The "sign-ins due" push (sign-in-check.ps1): at most once a day, from 08:00. After the
    # secrets step, so it reads the token just deployed, and run even when that step failed. A
    # login it cannot read is a line of the push; a push the server refuses or cannot take is only
    # logged, and tried again on the next sync.
    . (Join-Path $PSScriptRoot "sign-in-check.ps1")
    $signInFailed = $false
    try {
        foreach ($line in (Invoke-SignInCheckHere -RepoPath $repoRoot).Lines) { Write-Log $line }
    } catch {
        Write-Log "sign-in check failed: $($_.Exception.Message)"
        $signInFailed = $true
    }

    # Upgrades: the npm entries marked Upgrade are upgraded, winget's are only reported, once a day.
    # Near the end, because the task stops the whole sync after 10 minutes and these lookups wait on
    # the network. An upgrade that was made is logged too, since nobody watched it.
    $upgradesResult = & (Join-Path $PSScriptRoot "upgrade-tools.ps1") -Daily -Quiet -PassThru
    $upgradesExit = $LASTEXITCODE
    Write-ResultLog $upgradesResult -Kinds Change, Warn, Error, Todo
    $upgradesFailed = $upgradesExit -ne 0
    if ($upgradesFailed) { Write-Log "upgrade-tools.ps1 exited $upgradesExit" }

    # The app upgrades push (app-upgrade-push.ps1): what the step above last found and the phone was
    # not told, at most every 7 days, from 08:00. A push that cannot go is only logged, and tried
    # again on the next sync.
    . (Join-Path $PSScriptRoot "app-upgrade-push.ps1")
    $upgradePushFailed = $false
    try {
        foreach ($line in (Invoke-AppUpgradePushHere -RepoPath $repoRoot).Lines) { Write-Log $line }
    } catch {
        Write-Log "app upgrades push failed: $($_.Exception.Message)"
        $upgradePushFailed = $true
    }

    if ($secretsExit -ne 0) { exit 1 }

    if ($overlayPullFailed) {
        Write-Log "sync finished, but an overlay repo could not be pulled (above)"
        exit 1
    }
    if ($toolsFailed) {
        Write-Log "sync finished, but install-tools.ps1 failed (above)"
        exit 1
    }
    if ($dataDriveFailed) {
        Write-Log "sync finished, but install-data-drive.ps1 failed (above)"
        exit 1
    }
    if ($rigFailed) {
        Write-Log "sync finished, but rig update failed (above)"
        exit 1
    }
    if ($signInFailed) {
        Write-Log "sync finished, but the sign-in check failed (above)"
        exit 1
    }
    if ($awsFailed) {
        Write-Log "sync finished, but ~/.aws/config could not be written (above)"
        exit 1
    }
    if ($upgradesFailed) {
        Write-Log "sync finished, but upgrade-tools.ps1 failed (above)"
        exit 1
    }
    if ($upgradePushFailed) {
        Write-Log "sync finished, but the app upgrades push failed (above)"
        exit 1
    }
}
catch {
    # Anything not foreseen above would otherwise end the run with nothing in sync.log.
    Write-Log "sync failed at $($_.InvocationInfo.ScriptName):$($_.InvocationInfo.ScriptLineNumber): $($_.Exception.Message)"
    exit 1
}
finally {
    Pop-Location
}

Write-Log "sync done"
