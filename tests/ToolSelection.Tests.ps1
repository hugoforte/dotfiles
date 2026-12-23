# Which manifest entries a machine gets (optional tools are opted into per machine, by name, in
# machine.local.psd1 or an overlay's machines/<KEY>.psd1), how the manifests of dotfiles
# and its overlays merge (an entry's Configure script resolved against its own repo), the pure
# parts of the github-release and download install methods (checking an entry's fields, picking
# the installer asset and recognising the installed program) and of the uv one (reading what uv
# has installed). Everything happens under TestDrive:.

BeforeAll {
    . (Join-Path (Split-Path $PSScriptRoot -Parent) 'powershell\tool-selection.ps1')

    function New-LocalFile {
        param([string]$Content)
        $path = Join-Path $TestDrive ("machine-{0}.local.psd1" -f [guid]::NewGuid().ToString('N').Substring(0, 8))
        Set-Content -LiteralPath $path -Value $Content
        return $path
    }

    $always = @{ Id = 'jqlang.jq'; Source = 'winget' }
    $app = @{ Id = 'hugoforte/openwhispr'; Source = 'github-release'; Optional = 'openwhispr' }
    $firstRun = @{ Id = 'openwhispr-first-run'; Source = 'manual'; Optional = 'openwhispr' }
    $manifest = @($always, $app, $firstRun)
}

Describe 'Get-OptedInOptionList' {

    It 'is empty when the machine has no machine.local.psd1' {
        @(Get-OptedInOptionList -Path (Join-Path $TestDrive 'absent.psd1')).Count | Should -Be 0
    }

    It 'is empty when machine.local.psd1 opts into nothing' {
        $local = New-LocalFile "@{ Overlays = @() }"

        @(Get-OptedInOptionList -Path $local).Count | Should -Be 0
    }

    It 'returns the options the machine lists' {
        $local = New-LocalFile "@{ OptionalTools = @('openwhispr') }"

        Get-OptedInOptionList -Path $local | Should -Be @('openwhispr')
    }

    It 'takes a single option written as a bare string' {
        $local = New-LocalFile "@{ OptionalTools = 'openwhispr' }"

        @(Get-OptedInOptionList -Path $local) | Should -Be @('openwhispr')
    }

    It 'adds the options of the machine file to those of machine.local.psd1' {
        $local = New-LocalFile "@{ OptionalTools = @('openwhispr') }"
        $machine = New-LocalFile "@{ OptionalTools = @('media-server') }"

        Get-OptedInOptionList -Path $local, $machine | Should -Be @('openwhispr', 'media-server')
    }

    It 'lists an option named in both files once' {
        $local = New-LocalFile "@{ OptionalTools = @('openwhispr') }"
        $machine = New-LocalFile "@{ OptionalTools = @('openwhispr', 'dev') }"

        Get-OptedInOptionList -Path $local, $machine | Should -Be @('openwhispr', 'dev')
    }
}

Describe 'Get-MergedToolManifest' {

    BeforeAll {
        function New-Manifest {
            param([string[]]$Ids)
            $entries = ($Ids | ForEach-Object { "@{ Id = '$_'; Source = 'manual' }" }) -join "`n"
            return New-LocalFile "@{ Tools = @(`n$entries`n) }"
        }
    }

    It 'returns the entries of every manifest, in the order given' {
        $dotfiles = New-Manifest 'jqlang.jq', 'OpenJS.NodeJS'
        $overlay = New-Manifest 'media-backups-setup'

        (Get-MergedToolManifest -Path $dotfiles, $overlay).Id | Should -Be @('jqlang.jq', 'OpenJS.NodeJS', 'media-backups-setup')
    }

    It 'skips a manifest that does not exist, as an overlay that ships none' {
        $dotfiles = New-Manifest 'jqlang.jq'

        (Get-MergedToolManifest -Path $dotfiles, (Join-Path $TestDrive 'absent.psd1')).Id | Should -Be @('jqlang.jq')
    }

    It 'refuses an id declared in two manifests, naming both' {
        $dotfiles = New-Manifest 'jqlang.jq'
        $overlay = New-Manifest 'jqlang.jq'

        { Get-MergedToolManifest -Path $dotfiles, $overlay } | Should -Throw "*$dotfiles*$overlay*"
    }

    It 'refuses an id declared twice in one manifest' {
        $dotfiles = New-Manifest 'jqlang.jq', 'jqlang.jq'

        { Get-MergedToolManifest -Path $dotfiles } | Should -Throw "*'jqlang.jq'*"
    }

    It 'takes nothing from a manifest with no Tools' {
        $dotfiles = New-Manifest 'jqlang.jq'
        $overlay = New-LocalFile "@{ }"

        (Get-MergedToolManifest -Path $dotfiles, $overlay).Id | Should -Be @('jqlang.jq')
    }

    It 'takes a single entry written without @()' {
        $overlay = New-LocalFile "@{ Tools = @{ Id = 'media-backups-setup'; Source = 'manual' } }"

        @(Get-MergedToolManifest -Path $overlay).Id | Should -Be @('media-backups-setup')
    }

    It 'reads a manifest whose path has brackets, which a wildcard path would not match' {
        $dir = Join-Path $TestDrive 'overlay[1]'
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        $overlay = Join-Path $dir 'tools.psd1'
        [IO.File]::WriteAllText($overlay, "@{ Tools = @( @{ Id = 'a'; Source = 'manual' } ) }")

        @(Get-MergedToolManifest -Path $overlay).Id | Should -Be @('a')
    }

    It 'refuses an entry with no Id, naming its manifest' {
        $overlay = New-LocalFile "@{ Tools = @( @{ Source = 'manual'; Note = 'x' } ) }"

        { Get-MergedToolManifest -Path $overlay } | Should -Throw "*$overlay*"
    }

    It 'takes Upgrade on an npm entry, and refuses it on any other, naming the manifest' {
        $npm = New-LocalFile "@{ Tools = @( @{ Id = 'a'; Source = 'npm'; Upgrade = `$true } ) }"
        $winget = New-LocalFile "@{ Tools = @( @{ Id = 'Vendor.App'; Source = 'winget'; Upgrade = `$true } ) }"

        (Get-MergedToolManifest -Path $npm).Upgrade | Should -BeTrue
        { Get-MergedToolManifest -Path $winget } | Should -Throw "*'Vendor.App'*only an npm entry can have Upgrade*$winget*"
    }

    Context 'an entry with Configure' {

        BeforeAll {
            # An overlay as it is on disk: its manifest in powershell/, its script beside it.
            function New-Overlay {
                param([string]$Configure, [switch]$WithScript, [string]$Source = 'winget')
                $root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N').Substring(0, 8))
                New-Item -ItemType Directory -Path (Join-Path $root 'powershell') -Force | Out-Null
                if ($WithScript) { Set-Content -LiteralPath (Join-Path $root $Configure) -Value 'exit 0' }
                $manifest = Join-Path $root 'powershell\tools.psd1'
                Set-Content -LiteralPath $manifest -Value "@{ Tools = @( @{ Id = 'a'; Source = '$Source'; Configure = '$Configure' } ) }"
                return [pscustomobject]@{ Root = $root; Manifest = $manifest }
            }
        }

        It 'refuses Configure on a manual entry, which is never installed for it to run after' {
            $overlay = New-Overlay -Configure 'powershell\configure-a.ps1' -WithScript -Source 'manual'

            { Get-MergedToolManifest -Path $overlay.Manifest } | Should -Throw "*'a'*manual*$($overlay.Manifest)*"
        }

        It 'resolves the script against the root of the repo whose manifest declares it' {
            $overlay = New-Overlay -Configure 'powershell\configure-a.ps1' -WithScript

            (Get-MergedToolManifest -Path $overlay.Manifest).Configure |
                Should -Be (Join-Path $overlay.Root 'powershell\configure-a.ps1')
        }

        It 'refuses a script that does not exist, naming the manifest' {
            $overlay = New-Overlay -Configure 'powershell\absent.ps1'

            { Get-MergedToolManifest -Path $overlay.Manifest } | Should -Throw "*absent.ps1*$($overlay.Manifest)*"
        }
    }
}

Describe 'Get-ToolStateHash' {

    BeforeAll {
        $dotfiles = New-LocalFile "@{ Tools = @( @{ Id = 'jqlang.jq'; Source = 'winget' } ) }"
        $overlay = New-LocalFile "@{ Tools = @( @{ Id = 'a'; Source = 'manual' } ) }"
    }

    It 'is the same for the same manifests and options' {
        Get-ToolStateHash -ManifestPath $dotfiles, $overlay -OptedIn 'dev' |
            Should -Be (Get-ToolStateHash -ManifestPath $dotfiles, $overlay -OptedIn 'dev')
    }

    It 'changes when an overlay manifest changes, so the sync installs what it added' {
        $before = Get-ToolStateHash -ManifestPath $dotfiles, $overlay -OptedIn @()
        Set-Content -LiteralPath $overlay -Value "@{ Tools = @( @{ Id = 'b'; Source = 'manual' } ) }"

        Get-ToolStateHash -ManifestPath $dotfiles, $overlay -OptedIn @() | Should -Not -Be $before
    }

    It 'changes when the options change' {
        Get-ToolStateHash -ManifestPath $dotfiles -OptedIn 'dev' |
            Should -Not -Be (Get-ToolStateHash -ManifestPath $dotfiles -OptedIn @())
    }

    It 'does not depend on the order the options are listed in' {
        Get-ToolStateHash -ManifestPath $dotfiles -OptedIn 'dev', 'laptop' |
            Should -Be (Get-ToolStateHash -ManifestPath $dotfiles -OptedIn 'laptop', 'dev')
    }
}

Describe 'Test-InstallerEntry' {

    It 'accepts a github-release entry with Asset, InstallArgs and Present' {
        Test-InstallerEntry -Tool @{ Id = 'o/r'; Source = 'github-release'; Asset = 'x-*.exe'; InstallArgs = @('/S'); Present = 'X *' } |
            Should -BeNullOrEmpty
    }

    It 'names the fields a github-release entry is missing' {
        Test-InstallerEntry -Tool @{ Id = 'o/r'; Source = 'github-release'; Asset = 'x-*.exe' } |
            Should -Be 'o/r: a github-release entry needs InstallArgs, Present'
    }

    It 'accepts a download entry with Url, Sha256, InstallArgs and Present' {
        Test-InstallerEntry -Tool @{ Id = 'x'; Source = 'download'; Url = 'https://example.com/x.exe'; Sha256 = 'AB12'; InstallArgs = @('/S'); Present = 'X' } |
            Should -BeNullOrEmpty
    }

    It 'names the fields a download entry is missing' {
        Test-InstallerEntry -Tool @{ Id = 'x'; Source = 'download'; Present = 'X' } |
            Should -Be 'x: a download entry needs Url, Sha256, InstallArgs'
    }

    It 'refuses a download Url that is not https' {
        Test-InstallerEntry -Tool @{ Id = 'x'; Source = 'download'; Url = 'http://example.com/x.exe'; Sha256 = 'AB12'; InstallArgs = @('/S'); Present = 'X' } |
            Should -BeLike 'x: *https*'
    }

    It 'refuses a download Url whose path names no installer file, which would be saved with no extension' {
        Test-InstallerEntry -Tool @{ Id = 'x'; Source = 'download'; Url = 'https://example.com/get?f=x.exe'; Sha256 = 'AB12'; InstallArgs = @('/S'); Present = 'X' } |
            Should -BeLike 'x: *file*'
    }
}

Describe 'Select-MachineTools' {

    It 'keeps every entry that is not optional' {
        (Select-MachineTools -Tools $manifest -OptedIn @()).Selected.Id | Should -Contain 'jqlang.jq'
    }

    It 'leaves out an option the machine did not opt into' {
        (Select-MachineTools -Tools $manifest -OptedIn @()).Selected.Id | Should -Not -Contain 'hugoforte/openwhispr'
    }

    It 'names an option the machine did not opt into as available' {
        (Select-MachineTools -Tools $manifest -OptedIn @()).Available | Should -Be @('openwhispr')
    }

    It 'brings every entry of an opted-in option, its manual step included' {
        (Select-MachineTools -Tools $manifest -OptedIn @('openwhispr')).Selected.Id |
            Should -Be @('jqlang.jq', 'hugoforte/openwhispr', 'openwhispr-first-run')
    }

    It 'names no option as available once the machine opted into it' {
        @((Select-MachineTools -Tools $manifest -OptedIn @('openwhispr')).Available).Count | Should -Be 0
    }

    It 'names an opted-in option the manifest does not declare, so a typo is not silent' {
        (Select-MachineTools -Tools $manifest -OptedIn @('open-whisper')).Unknown | Should -Be @('open-whisper')
    }
}

Describe 'Select-ReleaseAsset' {

    BeforeAll {
        $assets = @(
            @{ name = 'latest.yml'; browser_download_url = 'https://example/latest.yml' }
            @{ name = 'OpenWhispr-Setup-1.10.2-hf.1.exe.blockmap'; browser_download_url = 'https://example/x.blockmap' }
            @{ name = 'OpenWhispr-Setup-1.10.2-hf.1.exe'; browser_download_url = 'https://example/setup.exe' }
        )
    }

    It 'picks the one asset matching the pattern' {
        (Select-ReleaseAsset -Assets $assets -Pattern 'OpenWhispr-Setup-*.exe').browser_download_url |
            Should -Be 'https://example/setup.exe'
    }

    It 'refuses when no asset matches, naming the pattern' {
        { Select-ReleaseAsset -Assets $assets -Pattern 'Nothing-*.msi' } | Should -Throw '*Nothing-*.msi*'
    }

    It 'refuses when the pattern matches more than one asset' {
        { Select-ReleaseAsset -Assets $assets -Pattern 'OpenWhispr-Setup-*' } | Should -Throw '*more than one*'
    }

    It 'refuses a release with no assets the same way, naming the pattern' {
        { Select-ReleaseAsset -Assets @() -Pattern 'OpenWhispr-Setup-*.exe' } | Should -Throw '*OpenWhispr-Setup-*.exe*'
    }
}

Describe 'Get-UvToolVersions' {

    It 'gives each installed tool its version, without the v, and skips its commands' {
        $versions = Get-UvToolVersions -ListOutput "claude-swap v1.3.0`n- claude-swap.exe`n- cswap.exe`nruff v0.6.2`n- ruff.exe"

        $versions['claude-swap'] | Should -Be '1.3.0'
        $versions['ruff'] | Should -Be '0.6.2'
        $versions.Count | Should -Be 2
    }

    It 'reads output with Windows line endings' {
        (Get-UvToolVersions -ListOutput "claude-swap v1.4.0`r`n- cswap.exe`r`n")['claude-swap'] | Should -Be '1.4.0'
    }

    It 'has no versions when uv has no tools installed' {
        (Get-UvToolVersions -ListOutput 'No tools installed').Count | Should -Be 0
    }

    It 'has no versions for empty output' {
        (Get-UvToolVersions -ListOutput '').Count | Should -Be 0
    }
}

Describe 'Get-WingetUpgrades' {

    BeforeAll {
        # As winget 1.30 prints it, some rows shortened. A wide character fills two columns.
        $wide = [string][char]0x5B57
        $list = @(
            'Name                      Id                     Version          Available'
            '------------------------------------------------------------------------------'
            'Zoom Workplace            Zoom.Zoom.EXE          7.2.5 (51704)    7.3.0 (55624)'
            'Python Launcher           Python.Launcher        < 3.14.7         3.15.3'
            'Vendor.App Helper         Vendor.App.Helper      1.0              2.0'
            'The Vendor.App Helper     Vendor.App.Helper      1.0              2.0'
            'Get Vendor.Named          Vendor.Named           1.0              2.0'
            'SDK 8.0.403 (x64)         Vendor.Sdk.8           8.0.403          8.0.428'
            'SDK 8.0.100 (x64)         Vendor.Sdk.8           8.0.100          8.0.428'
            'SDK 8.0.403 (x64)         Vendor.Sdk.8           8.0.403          8.0.428'
            'The Vendor.App Helper     7zip.7zip              1.0              2.0'
            'Spaced                    Vendor.Spaced          1.0 beta 2       2.0'
            'Dotted                    Vendor.Dotted          1.0 beta.preview 2.0'
            "$($wide * 4) App              Vendor.Wide            1.0              2.0"
            '11 upgrades available.'
            'These packages have an upgrade available, but it has to be asked for by name:'
            'Name    Id            Version Available'
            '---------------------------------------'
            'Pinned  Vendor.Pinned 1.0     2.0'
        ) -join "`r`n"
    }

    It 'reads <Id> as <Versions>' -TestCases @(
        @{ Id = 'Zoom.Zoom.EXE'; Versions = '7.2.5 (51704) -> 7.3.0 (55624)' }
        @{ Id = 'Python.Launcher'; Versions = '< 3.14.7 -> 3.15.3' }
        @{ Id = 'Vendor.Named'; Versions = '1.0 -> 2.0' }
        @{ Id = '7zip.7zip'; Versions = '1.0 -> 2.0' }
        @{ Id = 'Vendor.Spaced'; Versions = '1.0 beta 2 -> 2.0' }
        @{ Id = 'Vendor.Dotted'; Versions = '1.0 beta.preview -> 2.0' }
        @{ Id = 'Vendor.Wide'; Versions = '1.0 -> 2.0' }
        @{ Id = 'Vendor.Pinned'; Versions = '1.0 -> 2.0' }
    ) {
        param($Id, $Versions)
        $upgrade = Get-WingetUpgrades -ListOutput $list -Id $Id
        $upgrade.Versions | Should -Be $Versions
        $upgrade.Available | Should -Be ($Versions -split ' -> ')[1]
    }

    It 'does not take a longer id, or a name, for the id asked about' {
        Get-WingetUpgrades -ListOutput $list -Id 'Vendor.App' | Should -BeNullOrEmpty
    }

    It 'gives a package installed in several versions once per version' {
        (Get-WingetUpgrades -ListOutput $list -Id 'Vendor.Sdk.8').Versions | Should -Be @('8.0.403 -> 8.0.428', '8.0.100 -> 8.0.428')
    }

    It 'reads a table by the place of its columns, in any language' {
        $table = @(
            "$($wide * 2) ID         $($wide * 2) $($wide * 2)"
            '-------------------------'
            'App  Vendor.App 1.0  2.0'
        ) -join "`n"
        (Get-WingetUpgrades -ListOutput $table -Id 'Vendor.App').Versions | Should -Be '1.0 -> 2.0'
    }

    It 'leaves out the source, which winget prints when it lists several' {
        $table = @(
            'Name Id         Version Available Source'
            '----------------------------------------'
            'App  Vendor.App 1.0     2.0       winget'
        ) -join "`n"
        (Get-WingetUpgrades -ListOutput $table -Id 'Vendor.App').Versions | Should -Be '1.0 -> 2.0'
    }

    It 'fails on a header with a title of more than one word, rather than leave a package out: <Header>' -TestCases @(
        @{ Header = 'Name Package ID Version Available' }
        @{ Header = 'Name Package ID Version Can Be Had' }
    ) {
        param($Header)
        $table = @($Header, '--------------------------------', 'App  Vendor.App 1.0     2.0') -join "`n"
        { Get-WingetUpgrades -ListOutput $table -Id 'Vendor.App' } | Should -Throw '*words in its header*'
    }

    It 'reads a header the progress spinner was printed in front of' {
        $spinner = "-`r   \ `r   | `r" + (' ' * 40) + "`r"
        (Get-WingetUpgrades -ListOutput ($spinner + $list) -Id 'Vendor.Named').Versions | Should -Be '1.0 -> 2.0'
    }

    It 'finds none in empty output' {
        Get-WingetUpgrades -ListOutput '' -Id 'Vendor.App' | Should -BeNullOrEmpty
    }
}

Describe 'Test-NpmBehind' {

    It 'says <Behind> for <Installed> installed and <Latest> out' -TestCases @(
        @{ Installed = '4.9.0'; Latest = '4.10.0'; Behind = $true }
        @{ Installed = '4.10.0'; Latest = '4.10.0'; Behind = $false }
        @{ Installed = '4.11.0'; Latest = '4.10.0'; Behind = $false }
        @{ Installed = '4.10.0-rc.1'; Latest = '4.10.0'; Behind = $true }
        @{ Installed = '4.10.0'; Latest = '4.10.0-rc.1'; Behind = $false }
        @{ Installed = '4.11.0-rc.1'; Latest = '4.10.0'; Behind = $false }
        @{ Installed = '4.10.0+build-1'; Latest = '4.10.0'; Behind = $false }
    ) {
        param($Installed, $Latest, $Behind)
        Test-NpmBehind -Installed $Installed -Latest $Latest | Should -Be $Behind
    }
}

Describe 'Select-UvToolProcesses' {

    BeforeAll {
        $processes = @(
            [pscustomobject]@{ ProcessId = 1; ExecutablePath = 'C:\uv\tools\claude-swap\Scripts\python.exe' }
            [pscustomobject]@{ ProcessId = 2; ExecutablePath = 'C:\UV\Tools\Claude-Swap\Scripts\pythonw.exe' }
            [pscustomobject]@{ ProcessId = 3; ExecutablePath = 'C:\uv\tools\claude-swap-extra\Scripts\python.exe' }
            [pscustomobject]@{ ProcessId = 4; ExecutablePath = 'C:\uv\tools\ruff\Scripts\ruff.exe' }
            [pscustomobject]@{ ProcessId = 5; ExecutablePath = $null }
        )
    }

    It 'picks the processes running from the tool''s own environment, in any case' {
        @(Select-UvToolProcesses -ToolDir 'C:\uv\tools' -Id 'claude-swap' -Processes $processes).ProcessId | Should -Be @(1, 2)
    }

    It 'takes a tool directory given with a trailing backslash' {
        @(Select-UvToolProcesses -ToolDir 'C:\uv\tools\' -Id 'claude-swap' -Processes $processes).ProcessId | Should -Be @(1, 2)
    }

    It 'picks none when nothing runs from it' {
        @(Select-UvToolProcesses -ToolDir 'C:\uv\tools' -Id 'black' -Processes $processes).Count | Should -Be 0
    }

    It 'fails, rather than answering none, when the tool directory is unknown' {
        { Select-UvToolProcesses -ToolDir '' -Id 'claude-swap' -Processes $processes } | Should -Throw '*claude-swap*'
    }
}

Describe 'Test-UvToolCurrent' {

    It 'takes any installed version when the entry names no MinVersion' {
        Test-UvToolCurrent -Installed '0.1.0' | Should -BeTrue
    }

    It 'takes a version equal to the MinVersion' {
        Test-UvToolCurrent -Installed '1.3.0' -MinVersion '1.3.0' | Should -BeTrue
    }

    It 'takes a newer version' {
        Test-UvToolCurrent -Installed '1.10.0' -MinVersion '1.3.0' | Should -BeTrue
    }

    It 'refuses an older version, comparing numbers rather than text' {
        Test-UvToolCurrent -Installed '0.26.0' -MinVersion '1.3.0' | Should -BeFalse
        Test-UvToolCurrent -Installed '1.2.9' -MinVersion '1.10.0' | Should -BeFalse
    }

    It 'refuses a tool that is not installed' {
        Test-UvToolCurrent -Installed $null -MinVersion '1.3.0' | Should -BeFalse
    }

    It 'reads a version with fewer parts as zeros, as uv and the Mac do' {
        Test-UvToolCurrent -Installed '1.3' -MinVersion '1.3.0' | Should -BeTrue
        Test-UvToolCurrent -Installed '1.3.0' -MinVersion '1.3.0.0' | Should -BeTrue
        Test-UvToolCurrent -Installed '2' -MinVersion '1.3.0' | Should -BeTrue
        Test-UvToolCurrent -Installed '1.2' -MinVersion '1.3.0' | Should -BeFalse
    }

    It 'compares the release part of a pre-release version' {
        Test-UvToolCurrent -Installed '1.3.0b1' -MinVersion '1.3.0' | Should -BeTrue
        Test-UvToolCurrent -Installed '1.2.0rc1' -MinVersion '1.3.0' | Should -BeFalse
    }

    It 'fails, naming the version, when it cannot read one' {
        { Test-UvToolCurrent -Installed 'garbage' -MinVersion '1.3.0' } | Should -Throw '*garbage*'
    }

    It 'is given a MinVersion it can read for every uv entry that names one' {
        $uv = @((Import-PowerShellDataFile (Join-Path (Split-Path $PSScriptRoot -Parent) 'powershell\tools.psd1')).Tools |
            Where-Object { $_.Source -eq 'uv' -and $_.MinVersion })

        $uv.Count | Should -BeGreaterThan 0
        foreach ($entry in $uv) { { Test-UvToolCurrent -Installed $entry.MinVersion -MinVersion $entry.MinVersion } | Should -Not -Throw }
    }
}

Describe 'Test-ProgramListed' {

    It 'finds a program whose display name matches' {
        Test-ProgramListed -DisplayName 'OpenWhispr*' -Listed @('Git', 'OpenWhispr 1.10.2-hf.1') | Should -BeTrue
    }

    It 'does not find a program that is not listed' {
        Test-ProgramListed -DisplayName 'OpenWhispr*' -Listed @('Git', 'Node.js') | Should -BeFalse
    }

    It 'does not take upstream OpenWhispr for the fork the manifest declares' {
        $entry = (Import-PowerShellDataFile (Join-Path (Split-Path $PSScriptRoot -Parent) 'powershell\tools.psd1')).Tools |
            Where-Object { $_.Id -eq 'hugoforte/openwhispr' }

        Test-ProgramListed -DisplayName $entry.Present -Listed @('OpenWhispr 1.10.2') | Should -BeFalse
    }

    It 'finds the fork the manifest declares once it is installed' {
        $entry = (Import-PowerShellDataFile (Join-Path (Split-Path $PSScriptRoot -Parent) 'powershell\tools.psd1')).Tools |
            Where-Object { $_.Id -eq 'hugoforte/openwhispr' }

        Test-ProgramListed -DisplayName $entry.Present -Listed @('OpenWhispr 1.10.2-hf.1') | Should -BeTrue
    }

    It 'finds nothing on a machine that lists no programs' {
        Test-ProgramListed -DisplayName 'OpenWhispr*' -Listed @() | Should -BeFalse
    }
}
