# Register (or remove) a scheduled task that runs `cswap auto --once` at sign-in and every minute
# after, the Windows counterpart of macos/install-cswap-agent.sh, so claude-swap moves
# ~/.claude to another of the accounts it holds before the active one reaches its 5-hour or
# 7-day limit. Part of the claude-swap option in tools.psd1: run it once the accounts are added
# (cswap add). Safe to re-run; it also starts the task, so there is no need to sign in again.

param(
    [switch]$Uninstall
)

$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "cswap-task.ps1")
. (Join-Path $PSScriptRoot "tool-selection.ps1")
. (Join-Path $PSScriptRoot "native.ps1")
. (Join-Path $PSScriptRoot "uv-tool-processes.ps1")
$taskName = "Claude Swap Auto"
$logPath = Join-Path $env:LOCALAPPDATA "dotfiles\cswap-auto.log"

# Unregistering a task leaves the copy it started running, so stop that first. Stopping it ends
# the task's powershell.exe but not the cswap it started, which would run on with no loop to
# restart it, so end the processes under the loop too. The loop is the powershell.exe whose
# command line writes to cswap-auto.log.
function Stop-CswapTask {
    if (!(Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue)) {
        return $false
    }
    $processes = @(Get-CimInstance Win32_Process)
    $tree = @($processes | Where-Object { $_.Name -eq 'powershell.exe' -and $_.CommandLine -like '*cswap-auto.log*' })
    for ($i = 0; $i -lt $tree.Count; $i++) {
        $tree += @($processes | Where-Object { $_.ParentProcessId -eq $tree[$i].ProcessId })
    }
    Stop-ScheduledTask -TaskName $taskName
    $tree | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
    return $true
}

if ($Uninstall) {
    if (Stop-CswapTask) {
        Unregister-ScheduledTask -TaskName $taskName -Confirm:$false
        Write-Host "[OK] Removed scheduled task '$taskName'" -ForegroundColor Green
    } else {
        Write-Host "Scheduled task '$taskName' not found" -ForegroundColor Yellow
    }
    exit 0
}

# By full path, so the task does not depend on uv's bin directory being on the PATH it starts with.
$cswap = Get-Command cswap -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
$cswapPath = if ($cswap) { $cswap.Source } else { Join-Path $env:USERPROFILE ".local\bin\cswap.exe" }
if (!(Test-Path -LiteralPath $cswapPath)) {
    Write-Host "ERROR: cswap is not on PATH or at $cswapPath. Add claude-swap to OptionalTools in ai\secrets\machine.local.psd1 and run dotfiles-tools" -ForegroundColor Red
    exit 1
}

# Through a hidden powershell.exe, as the sync task is: cswap is a console program and would
# otherwise open a console window each time it runs. The loop runs one `cswap auto --once` a
# minute, trimming the log to about 1 MB plus one older log first (cswap-task.ps1).
New-Item -ItemType Directory -Force (Split-Path $logPath) | Out-Null
$loop = Get-CswapLoopCommand -Cswap $cswapPath -Log $logPath
$action = New-ScheduledTaskAction -Execute "powershell.exe" `
    -Argument "-NoProfile -WindowStyle Hidden -Command `"$loop`""

$logon = New-ScheduledTaskTrigger -AtLogOn -User $env:USERNAME

# The loop runs until sign-out, so no time limit; on a laptop it must also start and keep running
# on battery, which a scheduled task by default does not.
$settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -MultipleInstances IgnoreNew `
    -ExecutionTimeLimit ([TimeSpan]::Zero) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries

# A re-run replaces the task, so stop the copy already running; the new one starts below.
Stop-CswapTask | Out-Null

# With the task stopped, the task no longer holds claude-swap open, so this is where an older one
# is brought up to its MinVersion in tools.psd1 (install-tools.ps1 will not replace a running
# copy). A cswap started some other way, in a terminal say, still runs, and uv would break the
# install under it, so then, as when uv cannot say, the upgrade is refused. A failed or refused
# upgrade still registers and starts the task, on the claude-swap there is, and exits 1.
$minVersion = ((Import-PowerShellDataFile (Join-Path $PSScriptRoot "tools.psd1")).Tools |
    Where-Object { $_.Id -eq 'claude-swap' }).MinVersion
$installed = Get-CswapVersion -VersionOutput (Invoke-Native $cswapPath --version).StdOut
function Update-ClaudeSwap {
    param([string]$Installed, [string]$MinVersion)
    $shown = if ($Installed) { $Installed } else { "of unknown version" }
    $refused = "claude-swap $shown is older than $MinVersion and was not upgraded"
    try { $running = @(Get-UvToolProcesses 'claude-swap') } catch { return "$refused`: $($_.Exception.Message)" }
    if ($running.Count) {
        return "$refused`: it is running outside the task (process $(($running | ForEach-Object { $_.ProcessId }) -join ', ')); close it and run this again"
    }
    Write-Host "claude-swap $shown is older than $MinVersion; upgrading it" -ForegroundColor Cyan
    $upgrade = Invoke-Native uv tool install --force "claude-swap>=$MinVersion"
    if (-not $upgrade.Ok) { return "uv could not install claude-swap>=$MinVersion`: $($upgrade.Output)" }
    $after = Get-CswapVersion -VersionOutput (Invoke-Native $cswapPath --version).StdOut
    if (-not (Test-UvToolCurrent -Installed $after -MinVersion $MinVersion)) {
        return "after the upgrade $cswapPath is still claude-swap $after; it is not uv's copy, so remove it or put uv's ~\.local\bin first on PATH"
    }
    Write-Host "[OK] Upgraded claude-swap $shown to $after" -ForegroundColor Green
}

$upgradeFailed = $null
if (-not (Test-UvToolCurrent -Installed $installed -MinVersion $minVersion)) {
    $upgradeFailed = Update-ClaudeSwap -Installed $installed -MinVersion $minVersion
}

Register-ScheduledTask -TaskName $taskName -Action $action -Trigger $logon `
    -Settings $settings -Description "cswap auto: switch ~/.claude to another claude-swap account before a usage limit" `
    -Force | Out-Null

Start-ScheduledTask -TaskName $taskName

Write-Host "[OK] Registered and started scheduled task '$taskName'" -ForegroundColor Green
Write-Host "    Runs $cswapPath auto --once at sign-in, now and every minute. Log: $logPath. Accounts and usage: cswap list" -ForegroundColor DarkGray
Write-Host "    Remove with: .\install-cswap-task.ps1 -Uninstall" -ForegroundColor DarkGray
if ($upgradeFailed) {
    Write-Host "ERROR: $upgradeFailed" -ForegroundColor Red
    exit 1
}
