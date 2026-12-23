# powershell/install-tools.ps1 as the sync runs it, from a fixture checkout under TestDrive: whose
# manifest holds one npm entry. npm is a stub that lists that package as installed and records its
# arguments, LOCALAPPDATA is a fixture, and PATH holds only the stub and Windows itself, so nothing
# real is asked or installed.

BeforeAll {
    $repoRoot = Split-Path $PSScriptRoot -Parent
}

Describe 'install-tools.ps1 -IfChanged' {

    It 'takes a state file a stopped run left empty for no clean run, and writes it again' {
        $dotfiles = Join-Path $TestDrive 'dotfiles'
        $stubs = Join-Path $TestDrive 'stubs'
        $state = Join-Path $TestDrive 'AppData\dotfiles\tools.state'
        $calls = Join-Path $TestDrive 'calls.txt'
        New-Item -ItemType Directory -Path (Join-Path $dotfiles 'powershell'), $stubs, (Split-Path $state) | Out-Null
        Copy-Item (Join-Path $repoRoot 'powershell\*.ps1') (Join-Path $dotfiles 'powershell')
        Set-Content -LiteralPath (Join-Path $dotfiles 'powershell\tools.psd1') -Value "@{ Tools = @( @{ Id = 'installed'; Source = 'npm' } ) }"
        Set-Content -LiteralPath (Join-Path $stubs 'npm.cmd') -Encoding ascii -Value @(
            '@echo off'
            ">>`"$calls`" echo npm %*"
            'echo { "dependencies": { "installed": { "version": "1.0.0" } } }'
        )
        [IO.File]::WriteAllText($state, '')

        $env:PATH, $savedPath = "$stubs;$env:SystemRoot\System32;$env:SystemRoot\System32\WindowsPowerShell\v1.0", $env:PATH
        $env:LOCALAPPDATA, $savedAppData = (Join-Path $TestDrive 'AppData'), $env:LOCALAPPDATA
        try {
            $out = & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $dotfiles 'powershell\install-tools.ps1') -IfChanged -Unattended 2>&1
            $code = $LASTEXITCODE
        } finally {
            $env:PATH = $savedPath
            $env:LOCALAPPDATA = $savedAppData
        }

        $code | Should -Be 0 -Because ($out -join "`n")
        Get-Content -LiteralPath $calls | Should -Be 'npm ls -g --depth=0 --json'
        Get-Content -LiteralPath $state | Should -Not -BeNullOrEmpty
    }
}
