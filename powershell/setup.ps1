# PowerShell Dotfiles Setup Script
# This script sets up your PowerShell profile from the dotfiles repository
# Idempotent - safe to run multiple times

param(
    [string]$RepoUrl = "https://github.com/hugoforte/dotfiles.git",
    [switch]$Force,
    [switch]$Check,
    # Take the stale entries off the user PATH; without it, setup only lists them.
    [switch]$PruneUserPath,
    # Set by setup.ps1 on its own elevated copy: the user PATH step already ran, as the signed-in user.
    [switch]$UserPathDone
)

$ErrorActionPreference = "Stop"

. (Join-Path $PSScriptRoot "managed-link.ps1")
. (Join-Path $PSScriptRoot "overlays.ps1")
. (Join-Path $PSScriptRoot "user-path.ps1")
. (Join-Path $PSScriptRoot "relaunch.ps1")
. (Join-Path $PSScriptRoot "authorized-keys.ps1")
. (Join-Path $PSScriptRoot "aws-config.ps1")

$sshKeysPath = "$env:USERPROFILE\.ssh\authorized_keys"
$awsConfigPath = "$env:USERPROFILE\.aws\config"

# The one overlay's ssh/authorized_keys, or $null; see overlays.ps1.
function Get-SshKeysSource {
    param([Parameter(Mandatory)][string]$RepoPath)
    return Get-OverlaySource -Set (Get-Overlays -RepoPath $RepoPath) -Path "ssh/authorized_keys"
}

# Every managed link this script owns, in one list, so -Check and the apply path can never
# disagree about what "set up" means.
function Get-ManagedLinkPlan {
    param([Parameter(Mandatory)][string]$RepoPath)

    $plan = @(
        @{ Label = "PowerShell profile";           Path = $PROFILE;                                   Source = "$RepoPath\powershell\profile.ps1" }
        @{ Label = "PowerShell all-hosts profile"; Path = $PROFILE.CurrentUserAllHosts;               Source = "$RepoPath\powershell\profile.ps1" }
        @{ Label = "~/.gitconfig";                 Path = "$env:USERPROFILE\.gitconfig";              Source = "$RepoPath\git\gitconfig" }
    )
    # A source the repo does not ship is not a link this machine is missing.
    return @($plan | Where-Object { $_.Source -and (Test-Path -LiteralPath $_.Source) })
}

# --- Check: report the managed links and change nothing ----------------------------------------
#
# Deliberately before the elevation, the update prompt and the clone: reading state needs none of
# them. This is the -Check that ai/install.sh, install-tools.ps1 and deploy-secrets.ps1 all had
# and this script did not.
if ($Check) {
    Write-Host "=== PowerShell Dotfiles Check ===" -ForegroundColor Cyan
    Write-Host ""

    $repoPath = Split-Path $PSScriptRoot -Parent
    $wrong = 0
    foreach ($entry in (Get-ManagedLinkPlan -RepoPath $repoPath)) {
        $state = Test-ManagedLink -Path $entry.Path -Source $entry.Source
        if ($state.IsCorrect) {
            Write-Host "[OK] $($entry.Label)" -ForegroundColor Green
        } else {
            $wrong++
            $detail = switch ($state.Reason) {
                'Missing'     { "missing" }
                'NotALink'    { "exists and is not a symlink" }
                'WrongTarget' { "points at $($state.ActualTarget)" }
            }
            Write-Host "[!!] $($entry.Label): $detail" -ForegroundColor Yellow
            Write-Host "     expected $($entry.Path) -> $($entry.Source)" -ForegroundColor DarkGray
        }
    }

    # ~/.gitconfig-overlays is generated rather than linked; see overlays.ps1.
    $fragments = Get-OverlaySource -Set (Get-Overlays -RepoPath $repoPath) -Path "git/gitconfig"
    if ((Update-GitOverlayInclude -Fragments $fragments -Check) -eq 'AlreadyCorrect') {
        Write-Host "[OK] ~/.gitconfig-overlays" -ForegroundColor Green
    } else {
        $wrong++
        Write-Host "[!!] ~/.gitconfig-overlays: missing or out of date" -ForegroundColor Yellow
    }

    # ~/.aws/config merges every aws/config, so it is generated rather than linked; see aws-config.ps1.
    try {
        $awsConfig = Test-AwsConfig -Path $awsConfigPath -Sources (Get-OverlaySource -Set (Get-Overlays -RepoPath $repoPath) -Path "aws/config")
    } catch {
        $awsConfig = [pscustomobject]@{ IsCorrect = $false; Reason = 'Error'; Message = $_.Exception.Message }
    }
    if ($awsConfig.IsCorrect) {
        Write-Host "[OK] ~/.aws/config" -ForegroundColor Green
    } else {
        $wrong++
        $detail = switch ($awsConfig.Reason) {
            'Missing'  { "missing" }
            'Stale'    { "behind the aws/config files it merges" }
            'NotOurs'  { "not the merged file (a link, or edited); setup.ps1 replaces it, backing up an edited one" }
            'Leftover' { "no aws/config is left in this repo or an overlay; setup.ps1 removes it" }
            'Error'    { $awsConfig.Message }
        }
        Write-Host "[!!] ~/.aws/config: $detail" -ForegroundColor Yellow
    }

    # ~/.ssh/authorized_keys is copied rather than linked; see authorized-keys.ps1.
    $sshKeysSource = Get-SshKeysSource -RepoPath $repoPath
    if ($sshKeysSource) {
        $sshKeys = Test-AuthorizedKeysCopy -Path $sshKeysPath -Source $sshKeysSource
        if ($sshKeys.IsCorrect) {
            Write-Host "[OK] ~/.ssh/authorized_keys" -ForegroundColor Green
        } else {
            $wrong++
            $detail = switch ($sshKeys.Reason) {
                'Missing' { "missing" }
                'Stale'   { "behind $sshKeysSource" }
                'NotOurs' { "written by something else; setup.ps1 backs it up and replaces it" }
            }
            Write-Host "[!!] ~/.ssh/authorized_keys: $detail" -ForegroundColor Yellow
        }
    } elseif ((Remove-AuthorizedKeysCopy -Path $sshKeysPath -Check).Action -eq 'Removed') {
        $wrong++
        Write-Host "[!!] ~/.ssh/authorized_keys: no overlay ships ssh/authorized_keys any more; setup.ps1 removes the copy" -ForegroundColor Yellow
    }

    # The same checkout test as setup below, so -Check expects what setup adds.
    $pathRepo = Resolve-DotfilesCheckout -Path $repoPath
    $pathEntries = Get-ManagedUserPathEntries -RepoPath $pathRepo -UserProfile $env:USERPROFILE
    foreach ($dir in $pathEntries) {
        if ((Add-UserPathEntry -Directory $dir -Check) -eq 'AlreadyPresent') {
            Write-Host "[OK] $dir on the user PATH" -ForegroundColor Green
        } else {
            $wrong++
            Write-Host "[!!] $dir is not on the user PATH" -ForegroundColor Yellow
        }
    }

    $prune = Invoke-UserPathPrune -Keep (Get-UserPathKeep -RepoPath $pathRepo -UserProfile $env:USERPROFILE)
    if ($prune.Removed.Count -eq 0) {
        Write-Host "[OK] user PATH has no stale entries" -ForegroundColor Green
    } else {
        $wrong++
        Write-Host "[!!] user PATH has $($prune.Removed.Count) stale entries; setup.ps1 -PruneUserPath removes them:" -ForegroundColor Yellow
        foreach ($item in $prune.Removed) { Write-Host "     $($item.Reason): $($item.Entry)" -ForegroundColor DarkGray }
    }

    Write-Host ""
    if ($wrong -gt 0) {
        $how = if ($prune.Removed.Count -gt 0) { "setup.ps1 -PruneUserPath" } else { "setup.ps1" }
        Write-Host "$wrong item(s) would change. Run $how to apply." -ForegroundColor Yellow
        exit 1
    }
    Write-Host "Every managed file is in place, and the user PATH is in order." -ForegroundColor Green
    exit 0
}

Write-Host "=== PowerShell Dotfiles Setup ===" -ForegroundColor Cyan
Write-Host ""

# --- The user PATH -----------------------------------------------------------------------------
#
# Before the elevation, so it is the signed-in user's PATH, with their mapped drives in sight: an
# elevated copy can run as another account, and does not see the drives this session mapped, which
# would make their entries look missing. The elevated copy gets -UserPathDone and skips this.
# bin/ and ~\.local\bin hold commands agents need too, so they go on PATH rather than in the profile.
# bin/ only when this script sits in a checkout: from a staging folder, the checkout is chosen or
# cloned further down, and its bin/ is added there.
$pathRepo = Resolve-DotfilesCheckout -Path (Split-Path $PSScriptRoot -Parent)
if (-not $UserPathDone) {
    $pathEntries = Get-ManagedUserPathEntries -RepoPath $pathRepo -UserProfile $env:USERPROFILE
    foreach ($dir in $pathEntries) {
        switch (Add-UserPathEntry -Directory $dir) {
            'AlreadyPresent' { Write-Host "[OK] $dir already on the user PATH" -ForegroundColor Green }
            'Added'          { Write-Host "[OK] $dir added to the user PATH; open a new shell to pick it up" -ForegroundColor Green }
        }
    }

    # Entries in temp and agent scratch directories, or that point nowhere; see user-path.ps1.
    $prune = Invoke-UserPathPrune -Keep (Get-UserPathKeep -RepoPath $pathRepo -UserProfile $env:USERPROFILE) -Apply:$PruneUserPath
    if ($prune.Removed.Count -eq 0) {
        Write-Host "[OK] user PATH has no stale entries" -ForegroundColor Green
    } elseif ($prune.Applied) {
        Write-Host "[OK] user PATH: removed $($prune.Removed.Count) stale entries, $($prune.LengthBefore) -> $($prune.LengthAfter) characters:" -ForegroundColor Green
        foreach ($item in $prune.Removed) { Write-Host "     $($item.Reason): $($item.Entry)" -ForegroundColor DarkGray }
        Write-Host "     the old user PATH is saved in $($prune.BackupPath)" -ForegroundColor Yellow
    } else {
        Write-Host "[!!] user PATH: $($prune.Removed.Count) stale entries, $($prune.LengthBefore) -> $($prune.LengthAfter) characters without them (dry run):" -ForegroundColor Yellow
        foreach ($item in $prune.Removed) { Write-Host "     $($item.Reason): $($item.Entry)" -ForegroundColor DarkGray }
        Write-Host "     run setup.ps1 -PruneUserPath to remove them" -ForegroundColor Yellow
    }
    Write-Host ""
}

# Elevation is NOT for the symlinks. The managed-link module uses `cmd /c mklink`, which honours
# Developer Mode and works unelevated - measured; PowerShell 5.1's New-Item -ItemType SymbolicLink
# does not, which is why this script used to need admin.
#
# What the elevation still earns is install-tools.ps1 below: winget installs machine-wide only
# when elevated, and this deliberate, watched run is where that is wanted. sync.ps1 runs the same
# installer unelevated on purpose, and gets --scope user.
$isAdmin = ([Security.Principal.WindowsPrincipal] [Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) {
    Write-Host "Requesting Administrator privileges..." -ForegroundColor Yellow
    
    # Relaunch script as Administrator
    $scriptPath = $PSCommandPath
    # The user PATH is done above, as this user, so the elevated copy leaves it alone.
    $relaunchArgs = Get-RelaunchArguments -BoundParameters $PSBoundParameters -Exclude 'PruneUserPath', 'UserPathDone'
    $relaunchCommand = Get-RelaunchCommand -WorkingDirectory $PWD.Path -ScriptPath $scriptPath -Arguments "$relaunchArgs -UserPathDone"
    Start-Process -FilePath "powershell.exe" -ArgumentList "-NoExit -Command $relaunchCommand" -Verb RunAs
    exit
}

# Detect dotfiles path - either use existing location or default
$dotfilesPath = "$env:USERPROFILE\dotfiles"

# Check if we're already running from within dotfiles repo
if ($PSScriptRoot -match "dotfiles") {
    # We're running from within the dotfiles repo, go up one level from powershell folder
    $potentialPath = Split-Path $PSScriptRoot -Parent
    if (Test-Path "$potentialPath\.git") {
        $dotfilesPath = $potentialPath
        Write-Host "Detected existing dotfiles at: $dotfilesPath" -ForegroundColor Green
    }
} elseif (Test-Path $dotfilesPath) {
    if (Test-Path "$dotfilesPath\.git") {
        Write-Host "Found existing dotfiles at: $dotfilesPath" -ForegroundColor Green
        $update = Read-Host "Update repository? (Y/n)"
        if ($update -ne "n" -and $update -ne "N") {
            Write-Host "Pulling latest changes..." -ForegroundColor Green
            Push-Location $dotfilesPath
            git pull
            Pop-Location
            Write-Host "[OK] Repository updated" -ForegroundColor Green
        }
    } elseif ($Force) {
        Write-Host "Removing existing directory at $dotfilesPath..." -ForegroundColor Yellow
        Remove-Item $dotfilesPath -Recurse -Force
    } else {
        Write-Host "ERROR: Directory exists at $dotfilesPath but is not a git repository" -ForegroundColor Red
        Write-Host "Use -Force to overwrite" -ForegroundColor Yellow
        exit 1
    }
}

# Clone the repository if it doesn't exist
if (!(Test-Path "$dotfilesPath\.git")) {
    Write-Host "Cloning dotfiles repository..." -ForegroundColor Green
    Write-Host "Repository: $RepoUrl" -ForegroundColor DarkGray
    git clone $RepoUrl $dotfilesPath
    if ($LASTEXITCODE -ne 0) {
        Write-Host "ERROR: Failed to clone repository" -ForegroundColor Red
        exit 1
    }
    Write-Host "[OK] Repository cloned successfully" -ForegroundColor Green
}
Write-Host ""

# --- The managed links -------------------------------------------------------------------------
#
# Four links, one implementation. This used to be the same ~28-line probe/backup/link block
# written out four times - three inline and once as Set-DotfileSymlink, which was the
# generalisation, defined below the copies that should have used it and called only for the
# gitconfigs. All of it now lives in managed-link.ps1 (hugoforte/dotfiles#6).

# Parent directories the managed files need. Set-ManagedLink and Set-AwsConfig create a missing
# parent themselves, but these two are directories Windows and the AWS CLI expect to exist in
# their own right, not just as somewhere to put a file.
foreach ($dir in @("$env:USERPROFILE\Documents\WindowsPowerShell", "$env:USERPROFILE\.aws")) {
    if (!(Test-Path $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        Write-Host "[OK] Created $dir" -ForegroundColor Green
    }
}

Write-Host "Linking managed files..." -ForegroundColor Green
foreach ($entry in (Get-ManagedLinkPlan -RepoPath $dotfilesPath)) {
    $result = Set-ManagedLink -Path $entry.Path -Source $entry.Source

    switch ($result.Action) {
        'AlreadyCorrect'    { Write-Host "[OK] $($entry.Label) already linked correctly" -ForegroundColor Green }
        'Created'           { Write-Host "[OK] $($entry.Label) linked" -ForegroundColor Green }
        'Repointed'         { Write-Host "[OK] $($entry.Label) repointed at the repo" -ForegroundColor Green }
        'BackedUpAndLinked' {
            Write-Host "[OK] $($entry.Label) linked" -ForegroundColor Green
            Write-Host "     backed up what was there to $(Split-Path $result.BackupPath -Leaf)" -ForegroundColor Yellow
        }
    }
}

# A failure here leaves ~/.aws/config as it was and setup carries on with the rest.
try {
    $awsConfig = Set-AwsConfig -Path $awsConfigPath -Sources (Get-OverlaySource -Set (Get-Overlays -RepoPath $dotfilesPath) -Path "aws/config")
} catch {
    Write-Host "[XX] ~/.aws/config left as it was: $($_.Exception.Message)" -ForegroundColor Red
    $awsConfig = [pscustomobject]@{ Action = 'Failed' }
}
switch ($awsConfig.Action) {
    'AlreadyCorrect'     { Write-Host "[OK] ~/.aws/config already current" -ForegroundColor Green }
    'Created'            { Write-Host "[OK] ~/.aws/config written" -ForegroundColor Green }
    'Updated'            { Write-Host "[OK] ~/.aws/config updated" -ForegroundColor Green }
    'BackedUpAndWritten' {
        Write-Host "[OK] ~/.aws/config written" -ForegroundColor Green
        Write-Host "     backed up what was there to $(Split-Path $awsConfig.BackupPath -Leaf)" -ForegroundColor Yellow
    }
    'Removed'            { Write-Host "[OK] ~/.aws/config removed: no aws/config is left in this repo or an overlay" -ForegroundColor Green }
    'Missing'            { Write-Host "[--] AWS config: neither this repo nor an overlay has aws/config; skipped" -ForegroundColor DarkGray }
}
if ($awsConfig.Action -in 'Created', 'Updated', 'BackedUpAndWritten') {
    Write-Host "     Run 'aws sso login' to authenticate" -ForegroundColor DarkGray
}

switch (Update-GitOverlayInclude -Fragments (Get-OverlaySource -Set (Get-Overlays -RepoPath $dotfilesPath) -Path "git/gitconfig")) {
    'AlreadyCorrect' { Write-Host "[OK] ~/.gitconfig-overlays already current" -ForegroundColor Green }
    'Written'        { Write-Host "[OK] ~/.gitconfig-overlays written" -ForegroundColor Green }
}

$sshKeysSource = Get-SshKeysSource -RepoPath $dotfilesPath
if ($sshKeysSource) {
    $sshKeys = Set-AuthorizedKeysCopy -Path $sshKeysPath -Source $sshKeysSource
    switch ($sshKeys.Action) {
        'AlreadyCorrect'     { Write-Host "[OK] ~/.ssh/authorized_keys already current" -ForegroundColor Green }
        'Created'            { Write-Host "[OK] ~/.ssh/authorized_keys written" -ForegroundColor Green }
        'Updated'            { Write-Host "[OK] ~/.ssh/authorized_keys updated" -ForegroundColor Green }
        'BackedUpAndWritten' {
            Write-Host "[OK] ~/.ssh/authorized_keys written" -ForegroundColor Green
            Write-Host "     backed up what was there to $(Split-Path $sshKeys.BackupPath -Leaf)" -ForegroundColor Yellow
        }
    }
} elseif ((Remove-AuthorizedKeysCopy -Path $sshKeysPath).Action -eq 'Removed') {
    Write-Host "[OK] ~/.ssh/authorized_keys removed: no overlay ships ssh/authorized_keys any more" -ForegroundColor Green
} else {
    Write-Host "[--] SSH keys: no overlay has ssh/authorized_keys; skipped" -ForegroundColor DarkGray
}

# Run from outside a checkout, setup uses the clone above, whose bin/ the user PATH step at the top
# could not know. This is the one user PATH write after the elevation, so on a machine where the
# elevated copy runs as another account, that account's PATH gets it.
if ($dotfilesPath -ne $pathRepo) {
    $cloneBin = Join-Path $dotfilesPath "bin"
    if ((Add-UserPathEntry -Directory $cloneBin) -eq 'Added') {
        Write-Host "[OK] $cloneBin added to the user PATH; open a new shell to pick it up" -ForegroundColor Green
    }
}
Write-Host ""
# Tools: this script is already elevated, so the whole manifest installs here, including the
# entries sync.ps1 is not allowed to install unwatched.
Write-Host "Installing declared tools..." -ForegroundColor Green
& (Join-Path $PSScriptRoot "install-tools.ps1")
Write-Host ""
Write-Host "Moving stores to the data drive..." -ForegroundColor Green
& (Join-Path $PSScriptRoot "install-data-drive.ps1")
Write-Host ""

Write-Host "=== Setup Complete ===" -ForegroundColor Cyan
Write-Host ""
Write-Host "Dotfiles location: $dotfilesPath" -ForegroundColor DarkGray
Write-Host "Profile location:  $PROFILE" -ForegroundColor DarkGray
Write-Host ""
Write-Host "To reload your profile, run:" -ForegroundColor Cyan
Write-Host "  & `$PROFILE" -ForegroundColor White
Write-Host ""
Write-Host "To verify AWS functions are loaded, try:" -ForegroundColor Cyan
Write-Host "  list-functions" -ForegroundColor White
Write-Host "  aws-whoami" -ForegroundColor White
Write-Host "  aws-switch-profile" -ForegroundColor White
Write-Host ""

# Ask if user wants to reload now
$reload = Read-Host "Reload profile now? (Y/n)"
if ($reload -ne "n" -and $reload -ne "N") {
    Write-Host "Reloading profile..." -ForegroundColor Green
    & $PROFILE
    Write-Host "[OK] Profile reloaded" -ForegroundColor Green
}
