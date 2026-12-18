# Get-RelaunchArguments, which builds the arguments setup.ps1 passes to its elevated copy.

BeforeAll {
    . (Join-Path (Split-Path $PSScriptRoot -Parent) 'powershell\relaunch.ps1')
}

Describe 'Get-RelaunchArguments' {
    It 'passes a switch that is on bare, and one that is off not at all' {
        $bound = [ordered]@{ Force = [switch]$true; Check = [switch]$false }
        Get-RelaunchArguments -BoundParameters $bound | Should -Be '-Force'
    }

    It 'quotes a value, doubling its single quotes' {
        $bound = [ordered]@{ RepoUrl = "https://example.com/o'brien.git" }
        Get-RelaunchArguments -BoundParameters $bound | Should -Be "-RepoUrl 'https://example.com/o''brien.git'"
    }

    It 'leaves out the parameters it is told to' {
        $bound = [ordered]@{ Force = [switch]$true; PruneUserPath = [switch]$true }
        Get-RelaunchArguments -BoundParameters $bound -Exclude 'PruneUserPath' | Should -Be '-Force'
    }

    It 'is empty with nothing bound' {
        Get-RelaunchArguments -BoundParameters @{} | Should -Be ''
    }
}

Describe 'Get-RelaunchCommand' {
    It "runs the script from its folder when both paths hold an apostrophe" {
        $dir = (New-Item -ItemType Directory -Path (Join-Path $TestDrive "o'brien's dir") -Force).FullName
        $script = Join-Path $dir "set'up.ps1"
        $out = Join-Path $TestDrive 'ran.txt'
        Set-Content -LiteralPath $script -Value "param([string]`$RepoUrl, [switch]`$UserPathDone) Set-Content -LiteralPath '$out' -Value ((Get-Location).Path + '|' + `$RepoUrl + '|' + `$UserPathDone)"
        $arguments = (Get-RelaunchArguments -BoundParameters ([ordered]@{ RepoUrl = "x'y" })) + ' -UserPathDone'
        $command = Get-RelaunchCommand -WorkingDirectory $dir -ScriptPath $script -Arguments $arguments
        & powershell -NoProfile -ExecutionPolicy Bypass -Command $command
        $LASTEXITCODE | Should -Be 0
        Get-Content -LiteralPath $out | Should -Be "$dir|x'y|True"
    }
}
