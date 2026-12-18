# user-path.ps1's decisions: Add-PathEntry, which puts a directory on the user PATH, and
# Get-PathPrunePlan, which picks the entries to take off it. Add-UserPathEntry and
# Invoke-UserPathPrune apply them to the real user environment and are not run here.

BeforeAll {
    . (Join-Path (Split-Path $PSScriptRoot -Parent) 'powershell\user-path.ps1')
}

Describe 'Get-ManagedUserPathEntries' {
    It "is the repo's bin and ~\.local\bin" {
        Get-ManagedUserPathEntries -RepoPath 'C:\src\dotfiles' -UserProfile 'C:\Users\me' |
            Should -Be @('C:\src\dotfiles\bin', 'C:\Users\me\.local\bin')
    }

    It 'is only ~\.local\bin with no repo, as from a folder that is not a checkout' {
        Get-ManagedUserPathEntries -RepoPath $null -UserProfile 'C:\Users\me' | Should -Be @('C:\Users\me\.local\bin')
    }
}

Describe 'Resolve-DotfilesCheckout' {
    It 'is the folder when it is a checkout or a worktree' {
        $repo = New-Item -ItemType Directory -Path (Join-Path $TestDrive 'repo\.git') -Force
        $worktree = New-Item -ItemType Directory -Path (Join-Path $TestDrive 'worktree') -Force
        Set-Content -LiteralPath (Join-Path $worktree '.git') -Value 'gitdir: elsewhere'
        Resolve-DotfilesCheckout -Path (Split-Path $repo -Parent) | Should -Be (Split-Path $repo -Parent)
        Resolve-DotfilesCheckout -Path $worktree.FullName | Should -Be $worktree.FullName
    }

    It 'is nothing for a staging folder' {
        $staging = New-Item -ItemType Directory -Path (Join-Path $TestDrive 'staging') -Force
        Resolve-DotfilesCheckout -Path $staging.FullName | Should -BeNullOrEmpty
    }
}

Describe 'Get-UserPathKeep' {
    It "is the managed entries and the user's .NET global tools folder" {
        Get-UserPathKeep -RepoPath 'C:\src\dotfiles' -UserProfile 'C:\Users\me' |
            Should -Be @('C:\src\dotfiles\bin', 'C:\Users\me\.local\bin', 'C:\Users\me\.dotnet\tools')
    }
}

Describe 'Add-PathEntry' {
    It 'appends an entry the list does not have' {
        Add-PathEntry -PathList 'C:\a;C:\b' -Entry 'C:\dotfiles\bin' | Should -Be 'C:\a;C:\b;C:\dotfiles\bin'
    }

    It 'returns nothing when the entry is already there' {
        Add-PathEntry -PathList 'C:\a;C:\dotfiles\bin' -Entry 'C:\dotfiles\bin' | Should -BeNullOrEmpty
    }

    It 'matches an entry whatever its case' {
        Add-PathEntry -PathList 'C:\DOTFILES\Bin' -Entry 'C:\dotfiles\bin' | Should -BeNullOrEmpty
    }

    It 'matches an entry written with a trailing backslash' {
        Add-PathEntry -PathList 'C:\dotfiles\bin\' -Entry 'C:\dotfiles\bin' | Should -BeNullOrEmpty
    }

    It 'matches an entry written with forward slashes' {
        Add-PathEntry -PathList 'C:/dotfiles/bin' -Entry 'C:\dotfiles\bin' | Should -BeNullOrEmpty
    }

    It 'matches an entry written with a %VAR% reference' {
        $env:DOTFILES_TEST_HOME = 'C:\Users\me'
        try {
            Add-PathEntry -PathList '%DOTFILES_TEST_HOME%\dotfiles\bin' -Entry 'C:\Users\me\dotfiles\bin' | Should -BeNullOrEmpty
        } finally {
            Remove-Item Env:DOTFILES_TEST_HOME
        }
    }

    It 'keeps %VAR% references unexpanded in the list it returns' {
        Add-PathEntry -PathList '%USERPROFILE%\a' -Entry 'C:\b' | Should -Be '%USERPROFILE%\a;C:\b'
    }

    It 'drops empty entries rather than carrying them forward' {
        Add-PathEntry -PathList 'C:\a;;C:\b;' -Entry 'C:\c' | Should -Be 'C:\a;C:\b;C:\c'
    }

    It 'starts a list when there is no user PATH yet' {
        Add-PathEntry -PathList $null -Entry 'C:\dotfiles\bin' | Should -Be 'C:\dotfiles\bin'
    }
}

Describe 'Get-PathPrunePlan' {
    BeforeAll {
        # Every directory exists unless a test says otherwise, so each test sees one rule at a time.
        $everything = { param($Path) $true }
        function Get-Reason {
            param($Plan, [string]$Entry)
            return @($Plan.Removed | Where-Object { $_.Entry -eq $Entry } | ForEach-Object { $_.Reason })
        }
    }

    It 'keeps real directories, in order and as written' {
        $plan = Get-PathPrunePlan -PathList 'C:\Program Files\Git\cmd;%USERPROFILE%\.dotnet\tools;D:\git\dotfiles\bin' -Exists $everything
        $plan.PathList | Should -Be 'C:\Program Files\Git\cmd;%USERPROFILE%\.dotnet\tools;D:\git\dotfiles\bin'
        $plan.Removed | Should -BeNullOrEmpty
    }

    It 'drops an agent scratchpad entry' {
        $entry = 'D:\Temp\User\claude\1aa4\a1eb\scratchpad\dotnethome\.dotnet\tools'
        $plan = Get-PathPrunePlan -PathList "C:\a;$entry" -Exists $everything
        Get-Reason $plan $entry | Should -Be 'Scratch'
        $plan.PathList | Should -Be 'C:\a'
    }

    It 'drops a scratchpad entry written with forward slashes' {
        $entry = 'D:/Temp/User/claude/1aa4/5af2/scratchpad/dotnet-home\.dotnet\tools'
        Get-Reason (Get-PathPrunePlan -PathList $entry -Exists $everything) $entry | Should -Be 'Scratch'
    }

    It 'keeps a folder named scratchpad that is not in a temp directory' {
        (Get-PathPrunePlan -PathList 'D:\git\scratchpad\bin' -Exists $everything).Removed | Should -BeNullOrEmpty
    }

    It 'keeps a quoted entry, which cmd.exe resolves' {
        (Get-PathPrunePlan -PathList '"C:\Program Files\Git\cmd";C:\a' -Exists $everything).Removed | Should -BeNullOrEmpty
    }

    It 'keeps a drive root' {
        (Get-PathPrunePlan -PathList 'C:\;D:/' -Exists $everything).Removed | Should -BeNullOrEmpty
    }

    It 'drops a bare drive as drive-relative, and keeps the root beside it' {
        $plan = Get-PathPrunePlan -PathList 'C:;C:\' -Exists $everything
        Get-Reason $plan 'C:' | Should -Be 'NotAbsolute'
        $plan.Kept | Should -Be @('C:\')
    }

    It 'judges an entry with .. by where it leads' {
        $plan = Get-PathPrunePlan -PathList 'C:\Temp\..\Tools\bin;C:\Tools\x\..\bin;D:\Tools\..\Temp\x' -Exists $everything
        $plan.Kept | Should -Be @('C:\Temp\..\Tools\bin')
        Get-Reason $plan 'C:\Tools\x\..\bin' | Should -Be 'Duplicate'
        Get-Reason $plan 'D:\Tools\..\Temp\x' | Should -Be 'Scratch'
    }

    It "drops an entry under a drive's top-level Temp or tmp folder" {
        $plan = Get-PathPrunePlan -PathList 'D:\Temp\dotnet-cli-home\.dotnet\tools;C:\tmp\x' -Exists $everything
        Get-Reason $plan 'D:\Temp\dotnet-cli-home\.dotnet\tools' | Should -Be 'Scratch'
        Get-Reason $plan 'C:\tmp\x' | Should -Be 'Scratch'
    }

    It 'keeps a folder that only starts like Temp' {
        $plan = Get-PathPrunePlan -PathList 'D:\Templates\bin;D:\tools\temp\bin' -Exists $everything
        $plan.Removed | Should -BeNullOrEmpty
    }

    It 'drops an entry under a scratch root it is given, and keeps its neighbor' {
        $plan = Get-PathPrunePlan -PathList 'C:\Users\me\AppData\Local\Temp\x\bin;C:\Users\me\AppData\Local\Temporary\bin' `
            -ScratchRoots 'C:\Users\me\AppData\Local\Temp\' -Exists $everything
        Get-Reason $plan 'C:\Users\me\AppData\Local\Temp\x\bin' | Should -Be 'Scratch'
        $plan.Kept | Should -Be @('C:\Users\me\AppData\Local\Temporary\bin')
    }

    It 'drops a POSIX-style entry' {
        $plan = Get-PathPrunePlan -PathList '/tmp\.dotnet\tools;/tmp/dncli\.dotnet\tools' -Exists $everything
        Get-Reason $plan '/tmp\.dotnet\tools' | Should -Be 'NotAbsolute'
        Get-Reason $plan '/tmp/dncli\.dotnet\tools' | Should -Be 'NotAbsolute'
    }

    It 'drops a drive-relative entry whose backslashes were lost' {
        $entry = 'D:Tempdotnet-cli-home\.dotnet\tools'
        Get-Reason (Get-PathPrunePlan -PathList $entry -Exists $everything) $entry | Should -Be 'NotAbsolute'
    }

    It 'drops a relative entry' {
        Get-Reason (Get-PathPrunePlan -PathList '.\bin' -Exists $everything) '.\bin' | Should -Be 'NotAbsolute'
    }

    It 'keeps a UNC path' {
        (Get-PathPrunePlan -PathList '\\server\share\bin' -Exists $everything).Removed | Should -BeNullOrEmpty
    }

    It 'drops a directory that no longer exists' {
        $plan = Get-PathPrunePlan -PathList 'D:/dev/old-work/cargo\bin;C:\a' -Exists { param($Path) $Path -ne 'D:\dev\old-work\cargo\bin' }
        Get-Reason $plan 'D:/dev/old-work/cargo\bin' | Should -Be 'Missing'
        $plan.PathList | Should -Be 'C:\a'
    }

    It 'keeps a missing directory whose drive or share is not there' {
        $plan = Get-PathPrunePlan -PathList 'Z:\tools\bin;\\nas\share\bin' -Exists { param($Path) $false }
        $plan.Removed | Should -BeNullOrEmpty
    }

    It 'keeps a missing directory under a folder it keeps missing ones in' {
        $plan = Get-PathPrunePlan -PathList 'C:\Users\me\go\bin;C:\Apps\gone' -KeepMissingUnder 'C:\Users\me' `
            -Exists { param($Path) $Path -eq 'C:\' }
        $plan.Kept | Should -Be @('C:\Users\me\go\bin')
        Get-Reason $plan 'C:\Apps\gone' | Should -Be 'Missing'
    }

    It 'checks existence on the real disk by default' {
        # Not TestDrive, nor this checkout: either can sit under a temp directory, which the plan
        # drops before it looks.
        $real = Join-Path $env:SystemRoot 'System32'
        $gone = Join-Path $real "no-such-dir-$([guid]::NewGuid())"
        $plan = Get-PathPrunePlan -PathList "$real;$gone"
        $plan.Kept | Should -Be @($real)
        Get-Reason $plan $gone | Should -Be 'Missing'
    }

    It 'keeps a directory it cannot look at' {
        $plan = Get-PathPrunePlan -PathList 'C:\Users\me\.dotnet\tools' -Exists { param($Path) throw [UnauthorizedAccessException]::new('Access is denied') }
        $plan.Removed | Should -BeNullOrEmpty
    }

    It 'drops a later duplicate, however it is written, and keeps the first' {
        $env:DOTFILES_TEST_HOME = 'C:\Users\me'
        try {
            $plan = Get-PathPrunePlan -PathList 'C:\Users\me\.dotnet\tools;C:\a;c:/users/ME/.dotnet/tools\;%DOTFILES_TEST_HOME%\.dotnet\tools' -Exists $everything
        } finally {
            Remove-Item Env:DOTFILES_TEST_HOME
        }
        $plan.PathList | Should -Be 'C:\Users\me\.dotnet\tools;C:\a'
        @($plan.Removed | ForEach-Object Reason) | Should -Be @('Duplicate', 'Duplicate')
    }

    It 'keeps an entry it is told to keep, even missing or in a temp folder' {
        $plan = Get-PathPrunePlan -PathList 'C:\Users\me\.local\bin;D:\Temp\dotfiles\bin' `
            -Keep 'C:\Users\me\.local\bin\', 'D:\Temp\dotfiles\bin' -Exists { param($Path) $false }
        $plan.Removed | Should -BeNullOrEmpty
    }

    It 'still drops a duplicate of an entry it is told to keep' {
        $plan = Get-PathPrunePlan -PathList 'C:\Users\me\.local\bin;C:\Users\me\.local\bin' -Keep 'C:\Users\me\.local\bin' -Exists $everything
        $plan.PathList | Should -Be 'C:\Users\me\.local\bin'
        @($plan.Removed | ForEach-Object Reason) | Should -Be @('Duplicate')
    }

    It 'keeps an entry whose %VAR% does not expand here, even with a .. after it' {
        $plan = Get-PathPrunePlan -PathList 'C:\%DOTFILES_TEST_UNSET%\..\Temp\bin' -Exists $everything
        $plan.Removed | Should -BeNullOrEmpty
    }

    It 'keeps an entry whose %VAR% does not expand here' {
        $plan = Get-PathPrunePlan -PathList '%DOTFILES_TEST_UNSET%\bin' -Exists { param($Path) $false }
        $plan.Removed | Should -BeNullOrEmpty
    }

    It 'drops empty entries and handles an empty list' {
        (Get-PathPrunePlan -PathList 'C:\a;;C:\b;' -Exists $everything).PathList | Should -Be 'C:\a;C:\b'
        (Get-PathPrunePlan -PathList $null -Exists $everything).PathList | Should -Be ''
    }
}

Describe 'Select-ScratchRoots' {
    It 'keeps temp directories' {
        Select-ScratchRoots -Candidates 'D:\Temp\User', 'C:\Users\me\AppData\Local\Temp\', 'C:\Windows\TEMP' -Protected 'C:\Users\me', 'C:\Windows' |
            Should -Be @('C:\Users\me\AppData\Local\Temp', 'C:\Windows\TEMP', 'D:\Temp\User')
    }

    It 'leaves out a root with no Temp or tmp folder in it' {
        Select-ScratchRoots -Candidates 'D:\Data', 'C:\Users\me\AppData\Local' | Should -BeNullOrEmpty
    }

    It 'leaves out a root that holds a protected folder' {
        Select-ScratchRoots -Candidates 'C:\tmp', 'C:\' -Protected 'C:\tmp\home\me' | Should -BeNullOrEmpty
    }
}

Describe 'Save-UserPathBackup and Read-UserPathBackup' {
    It 'writes the value to a new file in the directory, creating it' {
        $dir = Join-Path $TestDrive 'backups'
        $path = Save-UserPathBackup -Value '%USERPROFILE%\a;C:\b' -Directory $dir
        Split-Path $path -Parent | Should -Be $dir
        [IO.File]::ReadAllText($path) | Should -Be '%USERPROFILE%\a;C:\b'
    }

    It 'reads back a non-ASCII value as it was written' {
        $value = "C:\Users\J$([char]0xF6)hn\B$([char]0xF6)cker\bin;C:\b"
        (Read-UserPathBackup -Path (Save-UserPathBackup -Value $value -Directory (Join-Path $TestDrive 'utf8'))).Value | Should -BeExactly $value
    }

    It 'reads back the registry kind it was saved with' {
        $dir = Join-Path $TestDrive 'kinds'
        (Read-UserPathBackup -Path (Save-UserPathBackup -Value 'C:\a' -Directory $dir -Kind String)).Kind | Should -Be 'String'
        Start-Sleep -Milliseconds 5
        (Read-UserPathBackup -Path (Save-UserPathBackup -Value 'C:\a' -Directory $dir)).Kind | Should -Be 'ExpandString'
    }

    It 'reads a backup whose name names no kind as ExpandString' {
        $path = Join-Path $TestDrive 'user-path-old.txt'
        [IO.File]::WriteAllText($path, 'C:\a')
        (Read-UserPathBackup -Path $path).Kind | Should -Be 'ExpandString'
    }
}

Describe 'Invoke-UserPathPrune' {
    BeforeEach {
        # The kept entry is the Windows folder wherever Windows is installed, as the plan looks on disk.
        $script:windows = $env:SystemRoot
        $script:calls = New-Object System.Collections.Generic.List[string]
        $script:stored = "$script:windows;D:\Temp\agent\.dotnet\tools"
        Mock Get-UserPathValue { $script:calls.Add('read'); [pscustomobject]@{ Value = $script:stored; Kind = [Microsoft.Win32.RegistryValueKind]::String } }
        Mock Get-ScratchRoots { @() }
        Mock Save-UserPathBackup { $script:calls.Add("backup:${Value}:$Kind"); 'C:\backup.txt' }
        Mock Set-UserPathValue { $script:calls.Add("set:${Value}:$Kind") }
        function Get-Writes { @($script:calls | Where-Object { $_ -ne 'read' }) }
    }

    It 'only lists without -Apply' {
        $result = Invoke-UserPathPrune
        @($result.Removed | ForEach-Object Entry) | Should -Be @('D:\Temp\agent\.dotnet\tools')
        $result.Applied | Should -BeFalse
        Get-Writes | Should -BeNullOrEmpty
    }

    It 'backs up, reads again, then writes, keeping the value kind, with -Apply' {
        $result = Invoke-UserPathPrune -Apply
        $script:calls | Should -Be @('read', "backup:${script:stored}:String", 'read', "set:${script:windows}:String")
        $result.BackupPath | Should -Be 'C:\backup.txt'
        $result.Applied | Should -BeTrue
    }

    It 'writes nothing when nothing is stale' {
        $script:stored = $script:windows
        (Invoke-UserPathPrune -Apply).Applied | Should -BeFalse
        Get-Writes | Should -BeNullOrEmpty
    }

    It 'does not write the user PATH when it changed while it planned or backed up' {
        $script:reads = 0
        Mock Get-UserPathValue {
            $script:reads++
            $value = if ($script:reads -eq 1) { $script:stored } else { "$script:stored;C:\new" }
            [pscustomobject]@{ Value = $value; Kind = [Microsoft.Win32.RegistryValueKind]::ExpandString }
        }
        { Invoke-UserPathPrune -Apply } | Should -Throw '*changed*'
        @(Get-Writes | Where-Object { $_ -like 'set:*' }) | Should -BeNullOrEmpty
    }

    It 'does not look on disk with -NoDiskCheck' {
        $script:stored = Join-Path $script:windows "no-such-dir-$([guid]::NewGuid())"
        (Invoke-UserPathPrune -NoDiskCheck).Removed | Should -BeNullOrEmpty
        (Invoke-UserPathPrune).Removed.Reason | Should -Be 'Missing'
    }
}
