# Upgrade the npm entries of tools.psd1 marked Upgrade = $true, and report which declared winget
# packages have an upgrade. install-tools.ps1 installs what is missing; this is for what is there.
#
#   upgrade-tools.ps1            upgrade the marked npm entries; report winget upgrades
#   upgrade-tools.ps1 -Check     report only; exit 1 if a marked entry is behind or a lookup failed
#   upgrade-tools.ps1 -Daily     do nothing if a run today already finished cleanly, and only report
#                                a marked entry with Unattended = $false
#   upgrade-tools.ps1 -PassThru  also return the result object, for a caller that reads it
#
# A winget upgrade is never installed here: the app may be open with unsaved work. Unless -Check, the
# ones found are saved for app-upgrade-push.ps1, which tells the phone.
#
# sync.ps1 calls this as -Daily -Quiet -PassThru, so the lookups cost one sync a day. Each has a
# time limit, and one that fails (an offline machine) is a warning, not a failure, and is tried
# again on the next sync. So is a failed upgrade, which exits 1.
#
# An npm upgrade has a time limit too, since the "Dotfiles Sync" task stops the whole sync after 10
# minutes. One stopped halfway, by either limit or by the machine going off, can leave the CLI gone,
# or without its command while npm lists the new version. So its id is in upgrades.unfinished from
# before it starts until it succeeds, and the next run installs an entry named there again.

param(
    [switch]$Check,
    [switch]$Daily,
    [switch]$Quiet,
    [switch]$PassThru
)

$ErrorActionPreference = "Stop"

. (Join-Path $PSScriptRoot "output.ps1")
. (Join-Path $PSScriptRoot "tool-selection.ps1")
. (Join-Path $PSScriptRoot "overlays.ps1")
. (Join-Path $PSScriptRoot "native.ps1")

$repoRoot = Split-Path $PSScriptRoot -Parent
$stateDir = Join-Path $env:LOCALAPPDATA "dotfiles"
$statePath = Join-Path $stateDir "upgrades.state"
$unfinishedPath = Join-Path $stateDir "upgrades.unfinished"
$today = Get-Date -Format 'yyyy-MM-dd'
$behind = 0
$unread = 0
$failed = 0

$result = New-ScriptResult -Name "upgrade-tools.ps1" -Quiet:$Quiet -PassThru:$PassThru

# Quoted, because Get-Content gives $null for a file a stopped run left empty.
if ($Daily -and -not (Test-Path $unfinishedPath) -and (Test-Path $statePath) -and "$(Get-Content $statePath -Raw)".Trim() -eq $today) {
    Ok "already checked for upgrades today"
    Exit-WithResult $result 0
}

try {
    $overlaySet = Get-Overlays -RepoPath $repoRoot
    $allTools = @(Get-MergedToolManifest -Path @(Get-OverlaySource -Set $overlaySet -Path "powershell/tools.psd1"))
    $machinePath = Get-OverlaySource -Set $overlaySet -Path "machines/{KEY}.psd1"
    $optedIn = @(Get-OptedInOptionList -Path (@(Join-Path $repoRoot "ai\secrets\machine.local.psd1") + @($machinePath | Where-Object { $_ })))
} catch {
    Fail "could not read the manifests or the options: $($_.Exception.Message)"
    Exit-WithResult $result 1
}
$tools = (Select-MachineTools -Tools $allTools -OptedIn $optedIn).Selected

# The first lines a failed command printed, on one line.
function Get-Reason {
    param([psobject]$Run)
    return (@($Run.Output -split "`r?`n" | Where-Object { $_.Trim() }) | Select-Object -First 3) -join ' | '
}

# Writes the ids whose upgrade has not finished; none removes the file.
function Save-Unfinished {
    param([AllowEmptyCollection()][string[]]$Id)
    if ($Id) {
        New-Item -ItemType Directory -Path $stateDir -Force | Out-Null
        [IO.File]::WriteAllLines($unfinishedPath, $Id)
    } elseif (Test-Path $unfinishedPath) {
        Remove-Item -LiteralPath $unfinishedPath
    }
}

# --- npm entries marked Upgrade ------------------------------------------------------------------

$marked = @($tools | Where-Object { $_.Upgrade })
$unfinished = @(if (Test-Path $unfinishedPath) { Get-Content $unfinishedPath | Where-Object { $marked.Id -contains $_ } })
$globals = $null
if ($marked.Count) {
    # The exit code is not read: npm ls exits 1 over any problem in the tree, and still answers. An
    # error with no packages is no answer: npm could not read the folder.
    $list = Invoke-NativeWithin -Seconds 60 -Command npm -Arguments @('ls', '-g', '--depth=0', '--json')
    try { $globals = $list.StdOut | ConvertFrom-Json } catch { $globals = $null }
    if (-not $globals -or ($globals.error -and -not $globals.dependencies)) {
        $globals = $null
        Warn "could not list the installed npm packages, so none was upgraded: $(Get-Reason $list)"
        $unread++
    }
}

foreach ($tool in @($marked | Where-Object { $globals })) {
    $id = $tool.Id
    $installed = if ($globals.dependencies) { $globals.dependencies.$id.version }
    $again = $unfinished -contains $id
    if (-not $installed -and -not $again) {
        Warn "$id is not installed; run dotfiles-tools to install it"
        continue
    }
    $view = Invoke-NativeWithin -Seconds 60 -Command npm -Arguments @('view', $id, 'version', '--fetch-retries=0')
    $latest = $view.StdOut
    if (-not $installed) { $installed = '(missing)' }
    if (-not $view.Ok -or $latest -notmatch '^\d+\.\d+\.\d+\S*$' -or (-not $again -and $installed -notmatch '^\d')) {
        Warn "could not compare $id $installed with npm's latest: $(Get-Reason $view)"
        $unread++
        continue
    }
    if ($again) {
        Warn "the last upgrade of $id did not finish, so it may not run; it has to be installed again"
    } elseif (-not (Test-NpmBehind -Installed $installed -Latest $latest)) {
        Ok "$id $installed"
        continue
    }
    $attendedOnly = $tool.ContainsKey('Unattended') -and -not $tool.Unattended
    if ($Check -or ($Daily -and $attendedOnly)) {
        $how = if ($attendedOnly) { 'not upgraded unattended: run upgrade-tools.ps1 yourself' } else { 'the sync installs it' }
        Todo "$id`: upgrade available, $installed -> $latest; $how"
        $behind++
        continue
    }
    $unfinished = @($unfinished | Where-Object { $_ -ne $id }) + $id
    Save-Unfinished $unfinished
    # An upgrade takes a minute or two. With the lookups at their limits this one still ends before the
    # task's 10 minutes.
    $install = Invoke-NativeWithin -Seconds 300 -Command npm -Arguments @(
        'install', '-g', "$id@$latest", '--fetch-retries=1', '--fetch-timeout=60000')
    if ($install.Ok) {
        $unfinished = @($unfinished | Where-Object { $_ -ne $id })
        Save-Unfinished $unfinished
        Change "upgraded $id $installed -> $latest"
    } else {
        Warn "$id failed to upgrade, $installed -> $latest`: $(Get-Reason $install); it may not run until the next sync has installed it again"
        $failed++
    }
}

# --- winget entries: reported, never installed ---------------------------------------------------

$packages = @($tools | Where-Object { $_.Source -eq 'winget' } | ForEach-Object { $_.Id })
if ($packages.Count) {
    $list = Invoke-NativeWithin -Seconds 120 -Command winget -Arguments @(
        'list', '--upgrade-available', '--source', 'winget', '--accept-source-agreements', '--disable-interactivity')
    # 0x8A150014, no package found: winget's answer when nothing has an upgrade.
    if ($list.Ok -or $list.ExitCode -eq -1978335212) {
        $upgrades = $null
        try {
            $upgrades = @(Get-WingetUpgrades -ListOutput $list.StdOut -Id $packages)
        } catch {
            Warn "could not read winget's upgrades, so none is reported: $($_.Exception.Message)"
            $unread++
        }
        if ($null -ne $upgrades) {
            foreach ($upgrade in $upgrades) { Todo "$($upgrade.Id): upgrade available, $($upgrade.Versions)" }
            if (-not $upgrades.Count) { Ok "no declared winget package has an upgrade" }
            if (-not $Check) {
                if (-not (Test-Path $stateDir)) { New-Item -ItemType Directory -Path $stateDir | Out-Null }
                [IO.File]::WriteAllLines((Join-Path $stateDir "app-upgrades.found"),
                    [string[]]@($upgrades | ForEach-Object { "$($_.Id)`t$($_.Versions)`t$($_.Available)" }))
            }
        }
    } else {
        Warn "could not ask winget for upgrades: $(Get-Reason $list)"
        $unread++
    }
}

if (-not $Check -and ($unread + $failed) -eq 0) {
    if (-not (Test-Path $stateDir)) { New-Item -ItemType Directory -Path $stateDir | Out-Null }
    Set-Content -Path $statePath -Value $today -Encoding utf8
    # Without the ids of entries that are gone or no longer marked.
    Save-Unfinished $unfinished
}

if ($failed -gt 0 -or ($Check -and ($behind + $unread) -gt 0)) { Exit-WithResult $result 1 }
Exit-WithResult $result 0
