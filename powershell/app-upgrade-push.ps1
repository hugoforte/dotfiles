# The phone push that says which declared apps and packages on this machine have an upgrade, from
# what upgrade-tools.ps1 last found. sync.ps1 runs it after that; push-app-upgrades.ps1 runs it by
# hand. macos/push-app-upgrades.sh is the Mac's twin. Dot-source it.
#
# It is quiet: a version is told once per machine and never again, new ones wait for one push at
# most every 7 days, not before 08:00, at a priority that makes no sound. It runs on every sync and
# not only after a lookup, because a machine that is always on does the day's lookup before 08:00.
#
# Two files in %LOCALAPPDATA%\dotfiles, tab-separated:
#   app-upgrades.found  id, versions as shown, available version; written by upgrade-tools.ps1
#   app-upgrades.told   when (seconds since 1970), id, available version; added to by a sent push

. (Join-Path $PSScriptRoot 'phone-push.ps1')

$AppUpgradePushDays = 7
# ntfy turns a message over 4096 bytes into an attachment.
$AppUpgradePushMaxBytes = 4000

# The rows of one of the two files, its fields named by Header; none when there is no file.
function Read-AppUpgradeFile {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string[]]$Header)

    if (Test-Path -LiteralPath $Path -PathType Leaf) {
        Import-Csv -LiteralPath $Path -Delimiter "`t" -Header $Header -Encoding UTF8
    }
}

# The push: a line per upgrade, as many as fit in MaxBytes, then how many were left out.
function Format-AppUpgradePush {
    param(
        [Parameter(Mandatory)][string]$Box,
        [Parameter(Mandatory)][object[]]$Upgrade,
        [int]$MaxBytes = $AppUpgradePushMaxBytes
    )

    $utf8 = [Text.Encoding]::UTF8
    $lines = @($Upgrade | ForEach-Object { "$($_.Id): $($_.Versions)" })
    $body = $lines -join "`n"
    if ($utf8.GetByteCount($body) -gt $MaxBytes) {
        # 40 bytes for the last line.
        $room = $MaxBytes - 40
        $shown = 0
        foreach ($line in $lines) {
            $room -= $utf8.GetByteCount($line) + 1
            if ($room -lt 0) { break }
            $shown++
        }
        $body = (@($lines | Select-Object -First $shown) + "and $($lines.Count - $shown) more, see the sync log") -join "`n"
    }
    # Priority 2 is ntfy's low: no sound and no vibration. The count is in the title because a phone
    # shows only the first lines of a long message until it is opened.
    $title = if ($lines.Count -eq 1) { "1 app upgrade on $Box" } else { "$($lines.Count) app upgrades on $Box" }
    [pscustomobject]@{ Title = $title; Body = $body; Priority = '2'; Tags = 'package' }
}

# Pushes the upgrades in FoundPath that ToldPath does not hold, when a push may go, then adds them
# to ToldPath, the ones cut from a long push included: the push pointed to the log for those.
# -DryRun sends nothing and records nothing. Returns { Lines; Pushed }: Lines is what to log.
function Invoke-AppUpgradePush {
    param(
        [Parameter(Mandatory)][string]$Box,
        [Parameter(Mandatory)][DateTimeOffset]$Now,
        [Parameter(Mandatory)][string]$FoundPath,
        [Parameter(Mandatory)][string]$ToldPath,
        [AllowNull()]$AlertConfig,
        [Parameter(Mandatory)][string]$SecretsHome,
        [scriptblock]$Send = { param($Url, $Token, $Push) Send-PhonePush -Url $Url -Token $Token -Push $Push },
        [switch]$DryRun
    )

    $told = @{}
    $lastPush = [long]0
    $seconds = $Now.ToUnixTimeSeconds()
    foreach ($row in @(Read-AppUpgradeFile -Path $ToldPath -Header When, Id, Available)) {
        $told["$($row.Id)`t$($row.Available)"] = $true
        # A time after now is no push: the clock was wrong then, and it would hold every push back
        # until it.
        if ($row.When -match '^\d{1,18}$' -and [long]$row.When -le $seconds) { $lastPush = [Math]::Max($lastPush, [long]$row.When) }
    }
    $new = @(Read-AppUpgradeFile -Path $FoundPath -Header Id, Versions, Available |
        Where-Object { -not $told.ContainsKey("$($_.Id)`t$($_.Available)") })
    if (-not $new) { return [pscustomobject]@{ Lines = @('no new app upgrades to push'); Pushed = $false } }

    if ($Now.ToLocalTime().Hour -lt $PhonePushNotBefore -or $seconds - $lastPush -lt $AppUpgradePushDays * 86400) {
        $line = "$($new.Count) new app upgrades to push; the last push was under $AppUpgradePushDays days ago, or it is before $($PhonePushNotBefore):00"
        return [pscustomobject]@{ Lines = @($line); Pushed = $false }
    }

    # The record is written before the push, so that a disk or a folder that takes none stops the
    # push: one sent and not recorded would go again on every sync.
    $record = "$ToldPath.new"
    if (-not $DryRun) {
        $old = @(if (Test-Path -LiteralPath $ToldPath -PathType Leaf) { [IO.File]::ReadAllLines($ToldPath) })
        [IO.File]::WriteAllLines($record, [string[]]($old + @($new | ForEach-Object { "$seconds`t$($_.Id)`t$($_.Available)" })))
    }
    $sent = Publish-PhonePush -Push (Format-AppUpgradePush -Box $Box -Upgrade $new) -AlertConfig $AlertConfig `
        -SecretsHome $SecretsHome -Send $Send -DryRun:$DryRun
    if ($sent.Sent) {
        Move-Item -LiteralPath $record -Destination $ToldPath -Force
    } elseif (-not $DryRun) {
        Remove-Item -LiteralPath $record
    }
    return [pscustomobject]@{ Lines = $sent.Lines; Pushed = $sent.Sent }
}

# Invoke-AppUpgradePush on this machine: the overlays' alert config, ~/.agent-secrets, and the
# files in %LOCALAPPDATA%\dotfiles. Needs overlays.ps1.
function Invoke-AppUpgradePushHere {
    param(
        [Parameter(Mandatory)][string]$RepoPath,
        [switch]$DryRun
    )

    $stateDir = Join-Path $env:LOCALAPPDATA 'dotfiles'
    Invoke-AppUpgradePush -Box $env:COMPUTERNAME -Now ([DateTimeOffset]::Now) -DryRun:$DryRun `
        -AlertConfig (Get-SignInAlertConfig -Set (Get-Overlays -RepoPath $RepoPath)) `
        -FoundPath (Join-Path $stateDir 'app-upgrades.found') -ToldPath (Join-Path $stateDir 'app-upgrades.told') `
        -SecretsHome (Join-Path $env:USERPROFILE '.agent-secrets')
}
