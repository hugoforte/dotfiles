# Which manifest entries a machine gets, and the pure parts of the github-release, download and uv
# install methods and of the upgrade check.
# Dot-sourced by install-tools.ps1 and upgrade-tools.ps1.
#
# An entry with Optional = '<name>' belongs to that option. A machine opts into it by listing the
# name under OptionalTools in ai/secrets/machine.local.psd1 (git-ignored) or in an overlay's
# machines/<KEY>.psd1 (tracked), and then gets every entry of the option - its install
# and its manual steps together.

# The options the given files opt into, each named once, in the order first listed. A file that
# does not exist, or has no OptionalTools key, adds none.
function Get-OptedInOptionList {
    param([Parameter(Mandatory)][string[]]$Path)

    $options = [ordered]@{}
    foreach ($file in $Path) {
        if (-not (Test-Path -LiteralPath $file)) { continue }
        foreach ($name in @((Import-PowerShellDataFile -LiteralPath $file).OptionalTools)) {
            if ($name -and -not $options.Contains($name)) { $options[$name] = $true }
        }
    }
    return @($options.Keys)
}

# Every entry of the given tools.psd1 files, in order: dotfiles' own, then each overlay's. A file
# that does not exist contributes nothing. The same Id twice is an error naming where each was
# declared, because installing either would be a guess. An entry's Configure is written relative
# to the root of the repo that declares it (the folder holding its powershell/), and comes back
# as a full path; a script that is not there is an error naming the manifest. So is Upgrade on an
# entry npm does not install, which would otherwise be a mark that does nothing.
function Get-MergedToolManifest {
    param([Parameter(Mandatory)][string[]]$Path)

    $seen = @{}
    foreach ($file in $Path) {
        if (-not (Test-Path -LiteralPath $file)) { continue }
        foreach ($tool in @((Import-PowerShellDataFile -LiteralPath $file).Tools | Where-Object { $_ })) {
            if (-not $tool.Id) { throw "an entry in $file has no Id" }
            if ($seen.ContainsKey($tool.Id)) {
                throw "tool '$($tool.Id)' is declared in both $($seen[$tool.Id]) and $file"
            }
            $seen[$tool.Id] = $file
            if ($tool.Upgrade -and $tool.Source -ne 'npm') {
                throw "tool '$($tool.Id)': only an npm entry can have Upgrade, declared in $file"
            }
            if ($tool.Configure) {
                if ($tool.Source -eq 'manual') {
                    throw "tool '$($tool.Id)': a manual entry is never installed, so its Configure would never run, declared in $file"
                }
                $root = Split-Path (Split-Path $file -Parent) -Parent
                $tool.Configure = Join-Path $root $tool.Configure
                if (-not (Test-Path -LiteralPath $tool.Configure)) {
                    throw "tool '$($tool.Id)': Configure script $($tool.Configure) not found, declared in $file"
                }
            }
            $tool
        }
    }
}

# What -IfChanged compares: every manifest read, and the options. Opting in changes what a machine
# needs without touching any manifest, so the options count too; their order does not.
function Get-ToolStateHash {
    param(
        [Parameter(Mandatory)][string[]]$ManifestPath,
        [AllowEmptyCollection()][string[]]$OptedIn = @()
    )

    $hashes = @($ManifestPath | ForEach-Object { (Get-FileHash -LiteralPath $_ -Algorithm SHA256).Hash })
    return ($hashes -join "+") + ":" + ((@($OptedIn) | Sort-Object) -join ",")
}

# Splits the manifest for one machine:
#   Selected   every entry that is not optional, and every entry of an opted-in option
#   Available  options the manifest declares that the machine did not opt into
#   Unknown    opted-in names no entry declares - a typo would otherwise install nothing, silently
function Select-MachineTools {
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][hashtable[]]$Tools,
        [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$OptedIn
    )

    $declared = @($Tools | Where-Object { $_.Optional } | ForEach-Object { $_.Optional } | Select-Object -Unique)
    [pscustomobject]@{
        Selected  = @($Tools | Where-Object { -not $_.Optional -or $OptedIn -contains $_.Optional })
        Available = @($declared | Where-Object { $OptedIn -notcontains $_ })
        Unknown   = @($OptedIn | Where-Object { $declared -notcontains $_ })
    }
}

# The one release asset whose name matches Pattern (a -like wildcard). None, or several, is an
# error: installing a guess is worse than installing nothing.
function Select-ReleaseAsset {
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Assets,
        [Parameter(Mandatory)][string]$Pattern
    )

    $found = @($Assets | Where-Object { $_.name -like $Pattern })
    if ($found.Count -eq 0) { throw "no release asset matches '$Pattern'" }
    if ($found.Count -gt 1) {
        throw "more than one release asset matches '$Pattern': $(($found | ForEach-Object { $_.name }) -join ', ')"
    }
    return $found[0]
}

# What is wrong with a github-release or download entry, or nothing when it has every field its
# install method needs. A missing field would otherwise stop the whole run partway through the
# manifest.
function Test-InstallerEntry {
    param([Parameter(Mandatory)][hashtable]$Tool)

    $needs = if ($Tool.Source -eq 'download') { 'Url', 'Sha256', 'InstallArgs', 'Present' } else { 'Asset', 'InstallArgs', 'Present' }
    $missing = @($needs | Where-Object { -not $Tool[$_] })
    if ($missing.Count -gt 0) { return "$($Tool.Id): a $($Tool.Source) entry needs $($missing -join ', ')" }

    # The installer is saved under the last segment of the Url's path, and run by its extension.
    if ($Tool.Source -eq 'download') {
        $uri = $null
        if (-not [Uri]::TryCreate($Tool.Url, 'Absolute', [ref]$uri) -or $uri.Scheme -ne 'https') {
            return "$($Tool.Id): a download Url must be an absolute https address, not '$($Tool.Url)'"
        }
        if (-not [IO.Path]::GetExtension($uri.AbsolutePath)) {
            return "$($Tool.Id): a download Url's path must end in the installer's file name, not '$($Tool.Url)'"
        }
    }
}

# The version of each tool `uv tool list` reports installed, by name, without the leading v. It
# prints each tool as "<name> v<version>", followed by a "- <executable>" line per command the
# tool put on PATH, or "No tools installed".
function Get-UvToolVersions {
    param([Parameter(Mandatory)][AllowEmptyString()][string]$ListOutput)

    $versions = @{}
    foreach ($line in ($ListOutput -split "`r?`n")) {
        if ($line -match '^(\S+) v(\d\S*)') { $versions[$Matches[1]] = $Matches[2] }
    }
    return $versions
}

# Which of the packages in Id have an upgrade, from what `winget list --upgrade-available --source
# winget` prints: each with its Id, its Versions, "<installed> -> <available>", and the Available one
# alone. A row is read by the columns of its table's header (name, id, version, available, and at
# times source), since a name can hold an id and a version can hold spaces. The header is in the
# machine's language, so a column is known by its place. winget can print a second table, with
# columns of its own. One space can separate two titles or two words of one, so a header with another
# number of words than of columns fails: its rows would be cut at the wrong places, and their
# packages left out unseen.
function Get-WingetUpgrades {
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$ListOutput,
        [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$Id
    )

    # winget lines the columns up as a terminal shows them, where an East Asian character is two wide
    # and a combining mark has no width.
    $wide = '[\u1100-\u115F\u2E80-\uA4CF\uAC00-\uD7A3\uF900-\uFAFF\uFE30-\uFE6F\uFF00-\uFF60\uFFE0-\uFFE6]'
    # Its progress spinner can be in the output, on the header's line: each step ends in a carriage
    # return, and only what follows the last one would show.
    $lines = @($ListOutput -replace $wide, 'xx' -replace '\p{M}', '' -split "`r?`n" -replace '^.*\r', '')
    $start = @()
    $rows = @(for ($i = 0; $i -lt $lines.Count; $i++) {
        $line = $lines[$i]
        if ($i -gt 0 -and $line -match '^-{10,}$') {
            $titles = @([regex]::Matches($lines[$i - 1], '\S+'))
            if ($titles.Count -ne 4 -and -not ($titles.Count -eq 5 -and $titles[4].Value -eq 'Source')) {
                throw "winget's table has $($titles.Count) words in its header, not one for each of its 4 columns, so it cannot be read"
            }
            $start = @($titles | ForEach-Object { $_.Index }) + [int]::MaxValue
        } elseif ($start -and $line.Length -gt $start[3]) {
            $cells = @(1..3 | ForEach-Object {
                $line.Substring($start[$_], [Math]::Min($start[$_ + 1], $line.Length) - $start[$_]).Trim()
            })
            [pscustomobject]@{ Id = $cells[0]; Versions = "$($cells[1]) -> $($cells[2])"; Available = $cells[2] }
        }
    })
    foreach ($package in $Id) {
        $rows | Where-Object { $_.Id -eq $package } |
            Select-Object @{ Name = 'Id'; Expression = { $package } }, Versions, Available -Unique
    }
}

# The processes, of those given (Win32_Process objects, or anything with an ExecutablePath), that
# run from uv tool Id's environment under ToolDir, the directory `uv tool dir` prints. uv cannot
# replace a tool while one runs. An unknown ToolDir fails: "none running" would be a guess.
function Select-UvToolProcesses {
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$ToolDir,
        [Parameter(Mandatory)][string]$Id,
        [AllowEmptyCollection()][object[]]$Processes = @()
    )

    if (-not $ToolDir) { throw "uv tool dir gave no directory, so whether $Id is running is unknown" }
    $root = (Join-Path $ToolDir.TrimEnd('\') $Id) + '\'
    return @($Processes | Where-Object {
        $_.ExecutablePath -and $_.ExecutablePath.StartsWith($root, [StringComparison]::OrdinalIgnoreCase)
    })
}

# Whether an installed uv tool meets its entry's MinVersion: any installed version does when the
# entry names none, and a tool that is not installed never does. Versions compare by their release
# numbers, so 1.10.0 is newer than 1.3.0; a pre-release suffix (1.3.0b1) counts as its release.
function Test-UvToolCurrent {
    param(
        [AllowNull()][AllowEmptyString()][string]$Installed,
        [AllowNull()][AllowEmptyString()][string]$MinVersion
    )

    if (-not $Installed) { return $false }
    if (-not $MinVersion) { return $true }
    return ((ConvertTo-ReleaseVersion $Installed) -ge (ConvertTo-ReleaseVersion $MinVersion))
}

function ConvertTo-ReleaseVersion {
    param([Parameter(Mandatory)][string]$Version)

    if ($Version -notmatch '^(\d+(\.\d+){0,3})') { throw "Cannot read '$Version' as a version (expected numbers such as 1.3.0)" }
    # [version] ranks 1.3 below 1.3.0, so every version gets all four parts.
    $parts = @($Matches[1] -split '\.')
    while ($parts.Count -lt 4) { $parts += '0' }
    return [version]($parts -join '.')
}

# Whether an installed npm version is behind npm's latest: by their release numbers, and with the
# same numbers when a pre-release (4.10.0-rc.1) is installed and its release is out. Two pre-releases
# of one release count as the same. What follows a + is build metadata, no part of the order.
function Test-NpmBehind {
    param([Parameter(Mandatory)][string]$Installed, [Parameter(Mandatory)][string]$Latest)

    $from = ConvertTo-ReleaseVersion $Installed
    $to = ConvertTo-ReleaseVersion $Latest
    if ($from -ne $to) { return $from -lt $to }
    return (($Installed -replace '\+.*') -match '-') -and (($Latest -replace '\+.*') -notmatch '-')
}

# Whether a program whose display name matches DisplayName (a -like wildcard) is in Listed - the
# display names Windows lists under Installed apps.
function Test-ProgramListed {
    param(
        [Parameter(Mandatory)][string]$DisplayName,
        [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$Listed
    )

    return [bool]($Listed | Where-Object { $_ -like $DisplayName } | Select-Object -First 1)
}
