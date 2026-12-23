# powershell/upgrade-tools.ps1, run as the sync runs it, from a fixture checkout under TestDrive: with
# a manifest of its own. npm and winget are stubs that record their arguments, LOCALAPPDATA is a
# fixture, and PATH holds only the stubs and Windows itself, so no real package manager can run.

BeforeAll {
    $repoRoot = Split-Path $PSScriptRoot -Parent

    # An ASCII file with Windows line endings, which cmd reads reliably.
    function Set-StubFile {
        param([string]$Name, [string[]]$Lines)
        Set-Content -LiteralPath (Join-Path $stubs $Name) -Value $Lines -Encoding ascii
    }

    # What the stubs answer: each installed npm package's version, npm's latest for all of them, and
    # winget's table.
    function Set-Versions {
        param([hashtable]$Npm, [string]$Latest, [string[]]$Winget)
        $dependencies = @{}
        foreach ($id in $Npm.Keys) { $dependencies[$id] = @{ version = $Npm[$id] } }
        Set-StubFile 'globals.json' (@{ name = 'npm'; dependencies = $dependencies } | ConvertTo-Json -Depth 4)
        Set-StubFile 'latest.txt' $Latest
        Set-StubFile 'winget.txt' $Winget
    }

    function Invoke-Upgrade {
        param([string[]]$Arguments = @())
        Remove-Item -LiteralPath $calls -ErrorAction SilentlyContinue
        $env:PATH, $savedPath = "$stubs;$env:SystemRoot\System32;$env:SystemRoot\System32\WindowsPowerShell\v1.0", $env:PATH
        $env:LOCALAPPDATA, $savedAppData = $appData, $env:LOCALAPPDATA
        try {
            $out = & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $dotfiles 'powershell\upgrade-tools.ps1') @Arguments 2>&1
            $code = $LASTEXITCODE
        } finally {
            $env:PATH = $savedPath
            $env:LOCALAPPDATA = $savedAppData
        }
        [pscustomobject]@{
            Exit   = $code
            Output = ($out -join "`n")
            Calls  = @(if (Test-Path -LiteralPath $calls) { Get-Content -LiteralPath $calls })
        }
    }
}

Describe 'upgrade-tools.ps1' {

    BeforeEach {
        # A folder a test, since TestDrive: is per file.
        $root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $dotfiles = Join-Path $root 'dotfiles'
        $stubs = Join-Path $root 'stubs'
        $appData = Join-Path $root 'AppData'
        $calls = Join-Path $root 'calls.txt'
        New-Item -ItemType Directory -Path (Join-Path $dotfiles 'powershell'), $stubs, $appData | Out-Null
        Copy-Item (Join-Path $repoRoot 'powershell\*.ps1') (Join-Path $dotfiles 'powershell')
        Set-Content -LiteralPath (Join-Path $dotfiles 'powershell\tools.psd1') -Value @'
@{ Tools = @(
    @{ Id = '@scope/marked'; Source = 'npm'; Upgrade = $true }
    @{ Id = '@scope/unmarked'; Source = 'npm' }
    @{ Id = 'Vendor.App'; Source = 'winget' }
    @{ Id = 'Vendor.Other'; Source = 'winget' }
    @{ Id = 'Vendor.NotHere'; Source = 'winget'; Optional = 'other-role' }
) }
'@
        Set-StubFile 'npm.cmd' @(
            '@echo off'
            # The redirect first: after a digit, as in retries=0>>, cmd reads it as that handle's.
            ">>`"$calls`" echo npm %*"
            'if "%1"=="ls" goto ls'
            'if exist "%~dp0offline" goto offline'
            'if "%1"=="view" type "%~dp0latest.txt" & exit /b 0'
            'if exist "%~dp0install-hangs" ping -n 40 127.0.0.1 >nul'
            'if exist "%~dp0install-fails" echo npm error code EPERM 1>&2& exit /b 1'
            'exit /b 0'
            ':ls'
            'type "%~dp0globals.json"'
            'exit /b 0'
            ':offline'
            'echo npm error code ENOTFOUND 1>&2'
            'exit /b 1'
        )
        Set-StubFile 'winget.cmd' @(
            '@echo off'
            ">>`"$calls`" echo winget %*"
            'if exist "%~dp0offline" echo Failed in attempting to update the source: winget& exit /b 1'
            'if exist "%~dp0none" echo No installed package found matching input criteria.& exit /b -1978335212'
            'type "%~dp0winget.txt"'
            'exit /b 0'
        )
        Set-Versions -Npm @{ '@scope/marked' = '4.9.0'; '@scope/unmarked' = '1.0.0' } -Latest '4.10.0' -Winget @(
            'Name           Id             Version Available'
            '-----------------------------------------------'
            'The App        Vendor.App     3.1.0   4.4.0'
            'Undeclared     Vendor.Extra   1.0     2.0'
            'Another role   Vendor.NotHere 1.0     2.0'
            '3 upgrades available.'
        )
    }

    It 'upgrades a marked entry that is behind, to the version npm named' {
        $run = Invoke-Upgrade

        $run.Exit | Should -Be 0 -Because $run.Output
        @($run.Calls -match '^npm install') | Should -Be @('npm install -g @scope/marked@4.10.0 --fetch-retries=1 --fetch-timeout=60000')
        $run.Output | Should -Match ([regex]::Escape('[..] upgraded @scope/marked 4.9.0 -> 4.10.0'))
    }

    It 'does not look up or upgrade an entry that is not marked, however far behind it is' {
        (Invoke-Upgrade).Calls -match '@scope/unmarked' | Should -BeNullOrEmpty
    }

    It 'leaves a marked entry alone at <Installed> when npm has 4.10.0' -TestCases @(@{ Installed = '4.10.0' }, @{ Installed = '4.11.0' }) {
        param($Installed)
        Set-Versions -Npm @{ '@scope/marked' = $Installed } -Latest '4.10.0' -Winget @()

        $run = Invoke-Upgrade

        $run.Exit | Should -Be 0 -Because $run.Output
        $run.Calls -match '^npm install' | Should -BeNullOrEmpty
        $run.Output | Should -Match ([regex]::Escape("[OK] @scope/marked $Installed"))
    }

    It 'upgrades an installed pre-release once its release is out' {
        Set-Versions -Npm @{ '@scope/marked' = '4.10.0-rc.1' } -Latest '4.10.0' -Winget @()

        (Invoke-Upgrade).Calls -match '^npm install -g @scope/marked@4\.10\.0 ' | Should -HaveCount 1
    }

    It 'warns when it cannot read winget''s table, and tries again on the next sync' {
        Set-Versions -Npm @{ '@scope/marked' = '4.10.0' } -Latest '4.10.0' -Winget @(
            'Name    Package ID Version Available'
            '------------------------------------'
            'The App Vendor.App 3.1.0   4.4.0'
        )

        $run = Invoke-Upgrade -Arguments '-Daily'

        $run.Exit | Should -Be 0 -Because $run.Output
        $run.Output | Should -Match '\[!!\] could not read winget''s upgrades, so none is reported: winget''s table has 5 words in its header'
        $run.Output | Should -Not -Match 'no declared winget package has an upgrade'
        (Invoke-Upgrade -Arguments '-Daily').Calls -match '^winget' | Should -HaveCount 1
    }

    It 'warns about a marked entry that is not installed, and does not install it' {
        Set-Versions -Npm @{ '@scope/unmarked' = '1.0.0' } -Latest '4.10.0' -Winget @()

        $run = Invoke-Upgrade

        $run.Output | Should -Match ([regex]::Escape('[!!] @scope/marked is not installed'))
        $run.Calls -match '^npm install' | Should -BeNullOrEmpty
    }

    It 'reports a declared app that is behind with both versions, and only lists through winget' {
        $run = Invoke-Upgrade

        $run.Output | Should -Match ([regex]::Escape('[->] Vendor.App: upgrade available, 3.1.0 -> 4.4.0'))
        @($run.Calls -match '^winget') | Should -HaveCount 1
        @($run.Calls -match '^winget')[0] | Should -BeLike 'winget list --upgrade-available *'
    }

    It 'does not report an app no manifest declares, or one of an option this machine did not take' {
        (Invoke-Upgrade).Output | Should -Not -Match 'Vendor\.(Extra|NotHere)'
    }

    It 'saves the declared apps it found for the phone push, and only a lookup that answered replaces them' {
        $found = Join-Path $appData 'dotfiles\app-upgrades.found'
        $null = Invoke-Upgrade -Arguments '-Check'
        Test-Path -LiteralPath $found | Should -BeFalse

        $null = Invoke-Upgrade
        Get-Content -LiteralPath $found | Should -Be "Vendor.App`t3.1.0 -> 4.4.0`t4.4.0"

        Set-StubFile 'offline' ''
        $null = Invoke-Upgrade
        Get-Content -LiteralPath $found | Should -Be "Vendor.App`t3.1.0 -> 4.4.0`t4.4.0"

        Remove-Item -LiteralPath (Join-Path $stubs 'offline')
        Set-StubFile 'none' ''
        $null = Invoke-Upgrade
        Test-Path -LiteralPath $found | Should -BeTrue
        Get-Content -LiteralPath $found | Should -BeNullOrEmpty
    }

    It 'takes winget finding nothing to upgrade for an answer, not a failure' {
        Set-StubFile 'none' ''

        $run = Invoke-Upgrade -Arguments '-Daily'

        $run.Exit | Should -Be 0 -Because $run.Output
        $run.Output | Should -Not -Match '\[!!\]'
        (Invoke-Upgrade -Arguments '-Daily').Calls | Should -BeNullOrEmpty
    }

    It 'warns when npm and winget cannot look anything up, does not fail, and tries again on the next sync' {
        Set-StubFile 'offline' ''

        $run = Invoke-Upgrade -Arguments '-Daily'

        $run.Exit | Should -Be 0 -Because $run.Output
        $run.Output | Should -Match ([regex]::Escape("[!!] could not compare @scope/marked 4.9.0 with npm's latest: npm error code ENOTFOUND"))
        $run.Output | Should -Match ([regex]::Escape('[!!] could not ask winget for upgrades: Failed in attempting to update the source'))
        $run.Calls -match '^npm install' | Should -BeNullOrEmpty

        Remove-Item -LiteralPath (Join-Path $stubs 'offline')
        (Invoke-Upgrade -Arguments '-Daily').Calls -match '^npm install' | Should -HaveCount 1
    }

    It 'warns when npm cannot list what is installed, and still reports winget''s' {
        Set-StubFile 'globals.json' 'npm error'

        $run = Invoke-Upgrade

        $run.Exit | Should -Be 0 -Because $run.Output
        $run.Output | Should -Match '\[!!\] could not list the installed npm packages'
        $run.Output | Should -Match 'Vendor\.App: upgrade available'
    }

    It 'takes an npm error with no packages for a failed lookup, and tries again on the next sync' {
        Set-StubFile 'globals.json' '{ "error": { "code": "ENOENT", "summary": "no such file or directory" } }'

        $run = Invoke-Upgrade -Arguments '-Daily'

        $run.Exit | Should -Be 0 -Because $run.Output
        $run.Output | Should -Match '\[!!\] could not list the installed npm packages'
        $run.Output | Should -Not -Match 'is not installed'
        (Invoke-Upgrade -Arguments '-Daily').Calls | Should -Not -BeNullOrEmpty
    }

    It 'still reads the packages of a list that names a problem too' {
        Set-StubFile 'globals.json' '{ "error": { "code": "ELSPROBLEMS" }, "dependencies": { "@scope/marked": { "version": "4.9.0" } } }'

        (Invoke-Upgrade).Calls -match '^npm install' | Should -HaveCount 1
    }

    It 'only reports a marked entry with Unattended = $false in the sync''s run, and upgrades it in a run by hand' {
        $manifest = Join-Path $dotfiles 'powershell\tools.psd1'
        Set-Content -LiteralPath $manifest -Value "@{ Tools = @( @{ Id = '@scope/marked'; Source = 'npm'; Upgrade = `$true; Unattended = `$false } ) }"

        $sync = Invoke-Upgrade -Arguments '-Daily'
        $sync.Exit | Should -Be 0 -Because $sync.Output
        $sync.Calls -match '^npm install' | Should -BeNullOrEmpty
        $sync.Output | Should -Match ([regex]::Escape('[->] @scope/marked: upgrade available, 4.9.0 -> 4.10.0; not upgraded unattended'))

        (Invoke-Upgrade).Calls -match '^npm install' | Should -HaveCount 1
    }

    It 'reports a failed upgrade with npm''s reason, fails, and tries again on the next sync' {
        Set-StubFile 'install-fails' ''

        $run = Invoke-Upgrade -Arguments '-Daily'

        $run.Exit | Should -Be 1
        $run.Output | Should -Match ([regex]::Escape('[!!] @scope/marked failed to upgrade, 4.9.0 -> 4.10.0: npm error code EPERM'))
        $run.Output | Should -Match 'Vendor\.App: upgrade available'
        (Invoke-Upgrade -Arguments '-Daily').Calls -match '^npm install' | Should -HaveCount 1
    }

    It 'stops an upgrade that never ends at its limit, fails, and notes it as unfinished' {
        Set-StubFile 'install-hangs' ''
        $script = Join-Path $dotfiles 'powershell\upgrade-tools.ps1'
        $source = Get-Content -LiteralPath $script -Raw
        # The limit cut to two seconds in the fixture's copy.
        Set-Content -LiteralPath $script -Value $source.Replace('-Seconds 300 -Command npm', '-Seconds 2 -Command npm') -Encoding utf8

        $watch = [Diagnostics.Stopwatch]::StartNew()
        $run = Invoke-Upgrade -Arguments '-Daily'

        $watch.Elapsed.TotalSeconds | Should -BeLessThan 30
        $run.Exit | Should -Be 1
        $run.Output | Should -Match ([regex]::Escape('[!!] @scope/marked failed to upgrade, 4.9.0 -> 4.10.0: npm gave no answer in 2 seconds; it may not run until the next sync has installed it again'))
        Get-Content -LiteralPath (Join-Path $appData 'dotfiles\upgrades.unfinished') | Should -Be '@scope/marked'
    }

    It 'makes an unfinished upgrade again on the next sync, whatever npm lists: <Listed>' -TestCases @(
        @{ Listed = 'the tool gone'; Npm = @{ '@scope/unmarked' = '1.0.0' } }
        @{ Listed = 'the new version'; Npm = @{ '@scope/marked' = '4.10.0' } }
    ) {
        param($Npm)
        Set-Versions -Npm $Npm -Latest '4.10.0' -Winget @()
        $state = Join-Path $appData 'dotfiles'
        New-Item -ItemType Directory -Path $state | Out-Null
        Set-Content -LiteralPath (Join-Path $state 'upgrades.unfinished') -Value '@scope/marked', '@scope/no-longer-marked'
        # A clean run earlier the same day.
        Set-Content -LiteralPath (Join-Path $state 'upgrades.state') -Value (Get-Date -Format 'yyyy-MM-dd')

        $run = Invoke-Upgrade -Arguments '-Daily'

        $run.Exit | Should -Be 0 -Because $run.Output
        $run.Output | Should -Match ([regex]::Escape('[!!] the last upgrade of @scope/marked did not finish'))
        $run.Calls -match '^npm install -g @scope/marked@4\.10\.0' | Should -HaveCount 1
        Join-Path $state 'upgrades.unfinished' | Should -Not -Exist
        (Invoke-Upgrade -Arguments '-Daily').Calls | Should -BeNullOrEmpty
    }

    It 'asks nothing more the same day under -Daily, and asks again without it' {
        $null = Invoke-Upgrade -Arguments '-Daily'

        $again = Invoke-Upgrade -Arguments '-Daily'

        $again.Exit | Should -Be 0
        $again.Calls | Should -BeNullOrEmpty
        (Invoke-Upgrade).Calls | Should -Not -BeNullOrEmpty
    }

    It 'takes a state file left empty for no clean run, and does not fail on it' {
        New-Item -ItemType Directory -Path (Join-Path $appData 'dotfiles') | Out-Null
        [IO.File]::WriteAllText((Join-Path $appData 'dotfiles\upgrades.state'), '')

        $run = Invoke-Upgrade -Arguments '-Daily'

        $run.Exit | Should -Be 0 -Because $run.Output
        $run.Calls | Should -Not -BeNullOrEmpty
    }

    It 'asks again under -Daily once the last clean run was on another day' {
        New-Item -ItemType Directory -Path (Join-Path $appData 'dotfiles') | Out-Null
        Set-Content -LiteralPath (Join-Path $appData 'dotfiles\upgrades.state') -Value '2020-01-01' -Encoding utf8

        (Invoke-Upgrade -Arguments '-Daily').Calls | Should -Not -BeNullOrEmpty
    }

    It 'only reports under -Check, exits 1 for a marked entry that is behind, and leaves the daily run to do' {
        $run = Invoke-Upgrade -Arguments '-Check'

        $run.Exit | Should -Be 1
        $run.Output | Should -Match ([regex]::Escape('[->] @scope/marked: upgrade available, 4.9.0 -> 4.10.0'))
        $run.Calls -match '^npm install' | Should -BeNullOrEmpty
        (Invoke-Upgrade -Arguments '-Daily').Calls -match '^npm install' | Should -HaveCount 1
    }
}
