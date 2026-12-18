# The user PATH: the directories dotfiles keeps on it, so a program in them runs from any shell -
# including the Git Bash and -NoProfile PowerShell that agents use, which never load the profile -
# and the prune that takes out entries left behind in scratch and temp directories.
#
# Add-PathEntry and Get-PathPrunePlan are the decisions and functions of their arguments;
# Add-UserPathEntry and Invoke-UserPathPrune apply them to the real user environment. Only the
# user PATH (HKCU\Environment) is ever read or written, never the machine PATH. A shell or app
# already open keeps the PATH it started with.

# The directories setup.ps1 and sync.ps1 keep on the user PATH: the repo's bin/, and ~\.local\bin,
# where uv puts its tools (cswap) and Claude Code's installer puts claude. With no $RepoPath, as
# when setup.ps1 runs from a folder that is not a checkout, only ~\.local\bin.
function Get-ManagedUserPathEntries {
    param(
        [AllowEmptyString()][AllowNull()][string]$RepoPath,
        [Parameter(Mandatory)][string]$UserProfile
    )
    $entries = @()
    if ($RepoPath) { $entries += Join-Path $RepoPath 'bin' }
    return @($entries) + (Join-Path $UserProfile '.local\bin')
}

# $Path when it is a checkout (it has a .git, a folder or a worktree's file), else $null: the
# RepoPath setup.ps1 gives Get-ManagedUserPathEntries and Get-UserPathKeep, in -Check and in setup
# alike, so a staging folder's bin/ is neither added nor expected.
function Resolve-DotfilesCheckout {
    param([Parameter(Mandatory)][string]$Path)
    if (Test-Path -LiteralPath (Join-Path $Path '.git')) { return $Path }
    return $null
}

# The entries the prune never removes: the managed ones, and the user's own .NET global tools
# folder. The .NET SDK adds that folder once per user and leaves a sentinel so it never adds it
# again, so a prune that took it out while no tool was installed would hide every tool installed
# after.
function Get-UserPathKeep {
    param(
        [AllowEmptyString()][AllowNull()][string]$RepoPath,
        [Parameter(Mandatory)][string]$UserProfile
    )
    return @(Get-ManagedUserPathEntries -RepoPath $RepoPath -UserProfile $UserProfile) + (Join-Path $UserProfile '.dotnet\tools')
}

# An entry as Windows resolves it, for comparison: surrounding quotes dropped (cmd.exe reads a
# quoted entry), %VAR% references expanded, forward slashes turned back, '.' and '..' collapsed
# in a full path with every %VAR% expanded, and a trailing backslash ignored but a drive root's
# ('C:\' stays a root, 'C:' stays drive-relative). A %VAR% left unexpanded keeps its '..' too, so
# '..' cannot fold it away before Get-PathPrunePlan sees it. Compare the results
# case-insensitively.
function ConvertTo-PathKey {
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Entry)
    $path = [Environment]::ExpandEnvironmentVariables($Entry.Trim().Trim('"').Trim()).Replace('/', '\')
    if ($path -match '^([A-Za-z]:\\|\\\\[^\\]+\\[^\\]+)' -and $path -notmatch '%[^%;]+%') {
        # A path Windows itself cannot read, such as one with a '|' in it, is compared as written.
        try { $path = [IO.Path]::GetFullPath($path) } catch [ArgumentException], [NotSupportedException], [IO.PathTooLongException] { }
    }
    $key = $path.TrimEnd('\')
    if ($key -match '^[A-Za-z]:$' -and $path -match '^[A-Za-z]:\\') { $key += '\' }
    return $key
}

# The root of a full path key: 'C:\' or '\\server\share'.
function Get-PathKeyRoot {
    param([Parameter(Mandatory)][string]$Key)
    if ($Key -match '^([A-Za-z]:\\|\\\\[^\\]+\\[^\\]+)') { return $Matches[1] }
    return $null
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
#   Scratch      in a temp or agent scratch directory: under one of $ScratchRoots (where agents'
#                scratchpads live), or in a top-level Temp or tmp folder of a drive
#   Missing      the directory does not exist, as $Exists says. Kept instead: a folder it cannot
#                look at (access denied, or $Exists throws), one whose drive or share is not
#                there (an unplugged disk, a drive mapped only in another session), and one under
#                $KeepMissingUnder, where installers put a per-user bin folder on PATH before they
#                create it (%USERPROFILE%\go\bin)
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
        [string[]]$KeepMissingUnder = @(),
        # -ErrorAction Stop: Test-Path says $false for a folder it may not read, which is not missing.
        [scriptblock]$Exists = { param($Path) Test-Path -LiteralPath $Path -PathType Container -ErrorAction Stop }
    )
    $scratchKeys = @($ScratchRoots | Where-Object { $_ } | ForEach-Object { ConvertTo-PathKey $_ })
    $keepKeys = @($Keep | Where-Object { $_ } | ForEach-Object { ConvertTo-PathKey $_ })
    $keepMissingKeys = @($KeepMissingUnder | Where-Object { $_ } | ForEach-Object { ConvertTo-PathKey $_ })
    $test = { param($Path) try { [bool](& $Exists $Path) } catch { $true } }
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
        } elseif (($key -match '^[A-Za-z]:\\(temp|tmp)(\\|$)') -or
                  @($scratchKeys | Where-Object { Test-PathUnder -Path $key -Root $_ }).Count -gt 0) {
            $reason = 'Scratch'
        } elseif (-not (& $test $key) -and (& $test (Get-PathKeyRoot $key)) -and
                  @($keepMissingKeys | Where-Object { Test-PathUnder -Path $key -Root $_ }).Count -eq 0) {
            $reason = 'Missing'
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

# The candidates that are temp directories: a folder named Temp or tmp on the way down, and no
# protected folder (the profile, AppData, Program Files, Windows) at or below it. So a TEMP set
# somewhere odd, such as %LOCALAPPDATA% itself or D:\Data, cannot sweep up real entries.
function Select-ScratchRoots {
    param(
        [string[]]$Candidates = @(),
        [string[]]$Protected = @()
    )
    $protectedKeys = @($Protected | Where-Object { $_ } | ForEach-Object { ConvertTo-PathKey $_ })
    return @($Candidates | Where-Object { $_ } | ForEach-Object { ConvertTo-PathKey $_ } | Sort-Object -Unique | Where-Object {
            $root = $_
            ($root -split '\\' | Where-Object { $_ -in 'temp', 'tmp' }) -and
            @($protectedKeys | Where-Object { Test-PathUnder -Path $_ -Root $root }).Count -eq 0
        })
}

# The temp directories of this user and machine, as Select-ScratchRoots keeps them.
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
    return Select-ScratchRoots -Candidates $roots.ToArray() -Protected @(
        $env:USERPROFILE, $env:LOCALAPPDATA, $env:APPDATA, $env:ProgramFiles, ${env:ProgramFiles(x86)}, $env:SystemRoot)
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

# Writes $Value to a new timestamped file in $Directory and returns its path. The file holds the
# value alone, so it can be read as it is; its name carries the registry kind
# (user-path-<time>.ExpandString.txt), which decides whether %VAR% references in it expand.
function Save-UserPathBackup {
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Value,
        [Parameter(Mandatory)][string]$Directory,
        [Microsoft.Win32.RegistryValueKind]$Kind = [Microsoft.Win32.RegistryValueKind]::ExpandString
    )
    if (-not (Test-Path -LiteralPath $Directory)) { New-Item -ItemType Directory -Path $Directory -Force | Out-Null }
    $path = Join-Path $Directory ("user-path-{0}.{1}.txt" -f (Get-Date -Format 'yyyyMMdd-HHmmss-fff'), $Kind)
    if (Test-Path -LiteralPath $path) { throw "user PATH backup $path already exists; not overwriting it" }
    [IO.File]::WriteAllText($path, $Value, (New-Object System.Text.UTF8Encoding $false))
    return $path
}

# The value and registry kind a Save-UserPathBackup file holds; a file whose name names no kind is
# ExpandString, the kind Windows gives the user PATH. Read as UTF-8 whatever the console's code
# page: Windows PowerShell's Get-Content would read the file as ANSI and garble a non-ASCII path.
function Read-UserPathBackup {
    param([Parameter(Mandatory)][string]$Path)
    $kind = [Microsoft.Win32.RegistryValueKind]::ExpandString
    if ((Split-Path $Path -Leaf) -match '\.(String|ExpandString)\.txt$') { $kind = [Microsoft.Win32.RegistryValueKind]$Matches[1] }
    return [pscustomobject]@{
        Value = [IO.File]::ReadAllText($Path, [Text.Encoding]::UTF8)
        Kind  = $kind
    }
}

# Puts a Save-UserPathBackup file back as the user PATH, with the kind it had.
function Restore-UserPathBackup {
    param([Parameter(Mandatory)][string]$Path)
    $backup = Read-UserPathBackup -Path $Path
    Set-UserPathValue -Value $backup.Value -Kind $backup.Kind
}

# The prune of the stored user PATH: what Get-PathPrunePlan would remove, and with -Apply, the
# removal, after the old value is saved to a file in $BackupDirectory (BackupPath in the result).
# Without -Apply nothing is written. -NoDiskCheck skips the Missing rule, which looks at every
# entry on disk, for a caller that only counts and must stay fast while a share is offline. A
# user PATH that changes while the plan is made or the backup written, as an installer can change
# it, stops the prune rather than lose the new entry. The registry has no compare-and-set, so a
# change between the last read and the write, two registry calls apart, is still overwritten.
function Invoke-UserPathPrune {
    param(
        [string[]]$Keep = @(),
        [switch]$Apply,
        [switch]$NoDiskCheck,
        [string]$BackupDirectory = (Join-Path $env:LOCALAPPDATA 'dotfiles')
    )
    $current = Get-UserPathValue
    $planArgs = @{
        PathList         = $current.Value
        ScratchRoots     = Get-ScratchRoots
        Keep             = $Keep
        KeepMissingUnder = @($env:USERPROFILE)
    }
    if ($NoDiskCheck) { $planArgs.Exists = { param($Path) $true } }
    $plan = Get-PathPrunePlan @planArgs
    $result = [pscustomobject]@{
        Removed      = $plan.Removed
        LengthBefore = $current.Value.Length
        LengthAfter  = $plan.PathList.Length
        Applied      = $false
        BackupPath   = $null
    }
    if ($Apply -and $plan.Removed.Count -gt 0) {
        $result.BackupPath = Save-UserPathBackup -Value $current.Value -Directory $BackupDirectory -Kind $current.Kind
        if ((Get-UserPathValue).Value -cne $current.Value) {
            throw "the user PATH changed while the prune was being planned; nothing was removed, run it again"
        }
        Set-UserPathValue -Value $plan.PathList -Kind $current.Kind
        $result.Applied = $true
    }
    return $result
}
