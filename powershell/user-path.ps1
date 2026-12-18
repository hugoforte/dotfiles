# The user PATH: the directories dotfiles keeps on it, so a program in them runs from any shell -
# including the Git Bash and -NoProfile PowerShell that agents use, which never load the profile -
# and the prune that takes out entries left behind in scratch and temp directories.
#
# Add-PathEntry and Get-PathPrunePlan are the decisions and functions of their arguments;
# Add-UserPathEntry and Invoke-UserPathPrune apply them to the real user environment. Only the
# user PATH (HKCU\Environment) is ever read or written, never the machine PATH. A shell or app
# already open keeps the PATH it started with.

# The directories setup.ps1 and sync.ps1 keep on the user PATH: the repo's bin/, and ~\.local\bin,
# where uv puts its tools (cswap) and Claude Code's installer puts claude.
function Get-ManagedUserPathEntries {
    param(
        [Parameter(Mandatory)][string]$RepoPath,
        [Parameter(Mandatory)][string]$UserProfile
    )
    return @(
        (Join-Path $RepoPath 'bin'),
        (Join-Path $UserProfile '.local\bin')
    )
}

# The entries the prune never removes: the managed ones, and the user's own .NET global tools
# folder. The .NET SDK adds that folder once per user and leaves a sentinel so it never adds it
# again, so a prune that took it out while no tool was installed would hide every tool installed
# after.
function Get-UserPathKeep {
    param(
        [Parameter(Mandatory)][string]$RepoPath,
        [Parameter(Mandatory)][string]$UserProfile
    )
    return @(Get-ManagedUserPathEntries -RepoPath $RepoPath -UserProfile $UserProfile) + (Join-Path $UserProfile '.dotnet\tools')
}

# An entry as Windows resolves it, for comparison: %VAR% references expanded, forward slashes
# turned back, a trailing backslash ignored. Compare the results case-insensitively.
function ConvertTo-PathKey {
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Entry)
    return [Environment]::ExpandEnvironmentVariables($Entry.Trim()).Replace('/', '\').TrimEnd('\')
}

# The PATH list with $Entry on the end, or $null when it is already there. Entries compare as
# ConvertTo-PathKey resolves them. The list comes back as written, its %VAR% references unexpanded.
function Add-PathEntry {
    param(
        [AllowEmptyString()][AllowNull()][string]$PathList,
        [Parameter(Mandatory)][string]$Entry
    )
    $entries = @(($PathList -split ';') | Where-Object { $_.Trim() })
    foreach ($existing in $entries) {
        if ((ConvertTo-PathKey $existing) -ieq (ConvertTo-PathKey $Entry)) { return $null }
    }
    return (@($entries) + $Entry) -join ';'
}

# Whether $Path is $Root or below it. Both are path keys.
function Test-PathUnder {
    param([string]$Path, [string]$Root)
    return ($Path -ieq $Root) -or $Path.StartsWith("$Root\", [StringComparison]::OrdinalIgnoreCase)
}

# Which entries of a PATH list to remove, and why. Each entry is checked in this order:
#
#   NotAbsolute  not a full path, such as '/tmp\.dotnet\tools' or the drive-relative
#                'D:Temp\x': Windows resolves those against the current directory or drive
#   Scratch      in a temp or agent scratch directory: under one of $ScratchRoots, in a top-level
#                Temp or tmp folder of a drive, or under a folder named 'scratchpad'
#   Missing      the directory does not exist, as $Exists says; one it cannot look at, because
#                access is denied or $Exists throws, is kept
#   Duplicate    resolves to an entry kept earlier in the list
#
# An entry in $Keep is never removed but as a duplicate, so a directory dotfiles manages stays even
# before anything is installed in it. An entry whose %VAR% reference does not expand here is kept:
# whether it points anywhere is not this process's to judge. The list returned is the kept entries
# as written, with their %VAR% references unexpanded.
function Get-PathPrunePlan {
    param(
        [AllowEmptyString()][AllowNull()][string]$PathList,
        [string[]]$ScratchRoots = @(),
        [string[]]$Keep = @(),
        # -ErrorAction Stop: Test-Path says $false for a folder it may not read, which is not missing.
        [scriptblock]$Exists = { param($Path) Test-Path -LiteralPath $Path -PathType Container -ErrorAction Stop }
    )
    $scratchKeys = @($ScratchRoots | Where-Object { $_ } | ForEach-Object { ConvertTo-PathKey $_ })
    $keepKeys = @($Keep | Where-Object { $_ } | ForEach-Object { ConvertTo-PathKey $_ })
    $seen = @{}
    $kept = New-Object System.Collections.Generic.List[string]
    $removed = New-Object System.Collections.Generic.List[object]

    foreach ($entry in @(($PathList -split ';') | Where-Object { $_.Trim() })) {
        $key = ConvertTo-PathKey $entry
        $reason = $null
        if ($seen.ContainsKey($key.ToLowerInvariant())) {
            $reason = 'Duplicate'
        } elseif ($keepKeys -icontains $key -or $key -match '%[^%;]+%') {
            $reason = $null
        } elseif ($key -notmatch '^([A-Za-z]:\\|\\\\[^\\]+\\[^\\]+)') {
            $reason = 'NotAbsolute'
        } elseif (($key -match '^[A-Za-z]:\\(temp|tmp)(\\|$)') -or ($key -match '\\scratchpad(\\|$)') -or
                  @($scratchKeys | Where-Object { Test-PathUnder -Path $key -Root $_ }).Count -gt 0) {
            $reason = 'Scratch'
        } else {
            try { $found = [bool](& $Exists $key) } catch { $found = $true }
            if (-not $found) { $reason = 'Missing' }
        }

        if ($reason) {
            $removed.Add([pscustomobject]@{ Entry = $entry; Reason = $reason })
        } else {
            $seen[$key.ToLowerInvariant()] = $true
            $kept.Add($entry)
        }
    }

    return [pscustomobject]@{
        PathList = $kept -join ';'
        Kept     = $kept.ToArray()
        Removed  = $removed.ToArray()
    }
}

# The temp directories of this user and machine. A root that is a whole drive, or that holds the
# user profile, is left out, so a TEMP set somewhere odd cannot sweep up real entries.
function Get-ScratchRoots {
    $roots = New-Object System.Collections.Generic.List[string]
    foreach ($hive in @(
            @{ Key = [Microsoft.Win32.Registry]::CurrentUser; Path = 'Environment' },
            @{ Key = [Microsoft.Win32.Registry]::LocalMachine; Path = 'SYSTEM\CurrentControlSet\Control\Session Manager\Environment' })) {
        $key = $hive.Key.OpenSubKey($hive.Path)
        if (-not $key) { continue }
        try {
            foreach ($name in 'TEMP', 'TMP') {
                $value = $key.GetValue($name)
                if ($value) { $roots.Add($value) }
            }
        } finally {
            $key.Close()
        }
    }
    foreach ($value in @($env:TEMP, $env:TMP, (Join-Path $env:LOCALAPPDATA 'Temp'))) {
        if ($value) { $roots.Add($value) }
    }
    $profileKey = ConvertTo-PathKey $env:USERPROFILE
    return @($roots | ForEach-Object { ConvertTo-PathKey $_ } | Sort-Object -Unique | Where-Object {
            $_ -notmatch '^[A-Za-z]:$' -and -not (Test-PathUnder -Path $profileKey -Root $_)
        })
}

# The stored user PATH, %VAR% references unexpanded, and its registry kind.
function Get-UserPathValue {
    $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey('Environment')
    try {
        $names = @($key.GetValueNames())
        if ($names -notcontains 'Path') {
            return [pscustomobject]@{ Value = ''; Kind = [Microsoft.Win32.RegistryValueKind]::ExpandString }
        }
        return [pscustomobject]@{
            Value = $key.GetValue('Path', '', [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
            Kind  = $key.GetValueKind('Path')
        }
    } finally {
        $key.Close()
    }
}

# Writes the user PATH through the registry, not [Environment]::SetEnvironmentVariable: that reads
# the list expanded and writes it back as a plain string, turning every %VAR% entry into a fixed
# path. Then broadcasts the change, so Explorer - and what it starts - sees it.
function Set-UserPathValue {
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Value,
        [Microsoft.Win32.RegistryValueKind]$Kind = [Microsoft.Win32.RegistryValueKind]::ExpandString
    )
    $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey('Environment', $true)
    try {
        $key.SetValue('Path', $Value, $Kind)
    } finally {
        $key.Close()
    }
    # A no-op set that broadcasts WM_SETTINGCHANGE.
    [Environment]::SetEnvironmentVariable('DotfilesPathRefresh', $null, 'User')
}

# 'AlreadyPresent', 'Added', or with -Check 'Missing'.
function Add-UserPathEntry {
    param(
        [Parameter(Mandatory)][string]$Directory,
        [switch]$Check
    )
    $current = Get-UserPathValue
    $updated = Add-PathEntry -PathList $current.Value -Entry $Directory
    if ($null -eq $updated) { return 'AlreadyPresent' }
    if ($Check) { return 'Missing' }
    Set-UserPathValue -Value $updated -Kind $current.Kind
    return 'Added'
}

# Writes $Value to a new timestamped file in $Directory and returns its path.
function Save-UserPathBackup {
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Value,
        [Parameter(Mandatory)][string]$Directory
    )
    if (-not (Test-Path -LiteralPath $Directory)) { New-Item -ItemType Directory -Path $Directory -Force | Out-Null }
    $path = Join-Path $Directory ("user-path-{0}.txt" -f (Get-Date -Format 'yyyyMMdd-HHmmss-fff'))
    if (Test-Path -LiteralPath $path) { throw "user PATH backup $path already exists; not overwriting it" }
    [IO.File]::WriteAllText($path, $Value, (New-Object System.Text.UTF8Encoding $false))
    return $path
}

# The prune of the stored user PATH: what Get-PathPrunePlan would remove, and with -Apply, the
# removal, after the old value is saved to a file in $BackupDirectory (BackupPath in the result).
# Without -Apply nothing is written.
function Invoke-UserPathPrune {
    param(
        [string[]]$Keep = @(),
        [switch]$Apply,
        [string]$BackupDirectory = (Join-Path $env:LOCALAPPDATA 'dotfiles')
    )
    $current = Get-UserPathValue
    $plan = Get-PathPrunePlan -PathList $current.Value -ScratchRoots (Get-ScratchRoots) -Keep $Keep
    $result = [pscustomobject]@{
        Removed      = $plan.Removed
        LengthBefore = $current.Value.Length
        LengthAfter  = $plan.PathList.Length
        Applied      = $false
        BackupPath   = $null
    }
    if ($Apply -and $plan.Removed.Count -gt 0) {
        $result.BackupPath = Save-UserPathBackup -Value $current.Value -Directory $BackupDirectory
        Set-UserPathValue -Value $plan.PathList -Kind $current.Kind
        $result.Applied = $true
    }
    return $result
}
