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

    It 'drops a scratchpad folder that is not under a temp directory' {
        $entry = 'E:\work\scratchpad\tool'
        Get-Reason (Get-PathPrunePlan -PathList $entry -Exists $everything) $entry | Should -Be 'Scratch'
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

    It 'checks existence on the real disk by default' {
        # Not TestDrive: that is under a temp directory, which the plan drops before it looks.
        $real = $PSScriptRoot
        $gone = Join-Path $PSScriptRoot "no-such-dir-$([guid]::NewGuid())"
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

    It 'keeps an entry whose %VAR% does not expand here' {
        $plan = Get-PathPrunePlan -PathList '%DOTFILES_TEST_UNSET%\bin' -Exists { param($Path) $false }
        $plan.Removed | Should -BeNullOrEmpty
    }

    It 'drops empty entries and handles an empty list' {
        (Get-PathPrunePlan -PathList 'C:\a;;C:\b;' -Exists $everything).PathList | Should -Be 'C:\a;C:\b'
        (Get-PathPrunePlan -PathList $null -Exists $everything).PathList | Should -Be ''
    }
}

Describe 'Save-UserPathBackup' {
    It 'writes the value to a new file in the directory, creating it' {
        $dir = Join-Path $TestDrive 'backups'
        $path = Save-UserPathBackup -Value '%USERPROFILE%\a;C:\b' -Directory $dir
        Split-Path $path -Parent | Should -Be $dir
        [IO.File]::ReadAllText($path) | Should -Be '%USERPROFILE%\a;C:\b'
    }
}
