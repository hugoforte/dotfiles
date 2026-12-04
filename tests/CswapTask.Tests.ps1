# Tests for powershell/cswap-task.ps1: the command the "Claude Swap Auto" scheduled task runs.
# Each tick runs one `cswap auto --once --json`, appending its output to the log as UTF-8 without a
# byte order mark, and first moves a log over 1 MB to cswap-auto.log.1, as the Mac's LaunchAgent
# does. The tick is run for real in a child powershell.exe, with a stub cswap, under TestDrive:.

BeforeAll {
    . (Join-Path (Split-Path $PSScriptRoot -Parent) 'powershell\cswap-task.ps1')
    . (Join-Path (Split-Path $PSScriptRoot -Parent) 'powershell\tool-selection.ps1')

    # A stub cswap: a .cmd that prints its arguments on stdout and a line on stderr.
    function New-StubCswap {
        param([string]$Directory)
        New-Item -ItemType Directory -Force $Directory | Out-Null
        $stub = Join-Path $Directory 'cswap.cmd'
        Set-Content -LiteralPath $stub -Encoding Ascii -Value "@echo off`r`necho ran %*`r`necho complained 1>&2"
        return $stub
    }

    # Runs one tick the way the task's powershell.exe would.
    function Invoke-Tick {
        param([string]$Cswap, [string]$Log)
        $command = Get-CswapTickCommand -Cswap $Cswap -Log $Log
        & powershell.exe -NoProfile -NonInteractive -Command $command | Out-Null
    }

    function Get-Lines { param([string]$Path) @([IO.File]::ReadAllLines($Path) | Where-Object { $_ }) }
}

Describe 'Get-CswapTickCommand' {

    BeforeEach {
        $dir = Join-Path $TestDrive ([guid]::NewGuid().ToString('N').Substring(0, 8))
        $cswap = New-StubCswap -Directory (Join-Path $dir 'bin')
        $log = Join-Path $dir 'logs\cswap-auto.log'
    }

    It 'runs one check-and-switch, with JSON events' {
        Invoke-Tick -Cswap $cswap -Log $log

        (Get-Lines $log)[0] | Should -Be 'ran auto --once --json'
    }

    It 'appends cswap''s stderr to the log too' {
        Invoke-Tick -Cswap $cswap -Log $log

        (Get-Lines $log) | Should -Contain 'complained '
    }

    It 'creates the log''s folder when it is missing' {
        Invoke-Tick -Cswap $cswap -Log $log

        Test-Path -LiteralPath $log | Should -BeTrue
    }

    It 'appends to the log rather than replacing it' {
        Invoke-Tick -Cswap $cswap -Log $log
        Invoke-Tick -Cswap $cswap -Log $log

        @(Get-Lines $log | Where-Object { $_ -eq 'ran auto --once --json' }).Count | Should -Be 2
    }

    It 'writes UTF-8 without a byte order mark, so every line is plain JSON to jq' {
        Invoke-Tick -Cswap $cswap -Log $log

        $bytes = [IO.File]::ReadAllBytes($log)
        [char]$bytes[0] | Should -Be 'r'
        [Text.Encoding]::UTF8.GetString($bytes) | Should -Match '^ran auto --once --json'
    }

    It 'moves a log over 1 MB to cswap-auto.log.1 first, and starts the log afresh' {
        New-Item -ItemType Directory -Force (Split-Path $log) | Out-Null
        [IO.File]::WriteAllText($log, ('x' * 1100000))

        Invoke-Tick -Cswap $cswap -Log $log

        (Get-Item -LiteralPath "$log.1").Length | Should -Be 1100000
        (Get-Lines $log)[0] | Should -Be 'ran auto --once --json'
        (Get-Item -LiteralPath $log).Length | Should -BeLessThan 100
    }

    It 'replaces an older cswap-auto.log.1, so at most one older log is kept' {
        New-Item -ItemType Directory -Force (Split-Path $log) | Out-Null
        [IO.File]::WriteAllText("$log.1", 'oldest')
        [IO.File]::WriteAllText($log, ('y' * 1100000))

        Invoke-Tick -Cswap $cswap -Log $log

        (Get-Item -LiteralPath "$log.1").Length | Should -Be 1100000
        @(Get-ChildItem -LiteralPath (Split-Path $log)).Count | Should -Be 2
    }

    It 'moves a UTF-16 log of any size to cswap-auto.log.1 first, so no log mixes two encodings' {
        New-Item -ItemType Directory -Force (Split-Path $log) | Out-Null
        [IO.File]::WriteAllText($log, "{`"event`": `"poll`"}`r`n", [Text.Encoding]::Unicode)

        Invoke-Tick -Cswap $cswap -Log $log

        [IO.File]::ReadAllBytes("$log.1")[0..1] | Should -Be @(0xFF, 0xFE)
        (Get-Lines $log)[0] | Should -Be 'ran auto --once --json'
        [IO.File]::ReadAllBytes($log)[0] | Should -Be ([byte][char]'r')
    }

    It 'leaves a log under 1 MB where it is' {
        New-Item -ItemType Directory -Force (Split-Path $log) | Out-Null
        [IO.File]::WriteAllText($log, "earlier`r`n")

        Invoke-Tick -Cswap $cswap -Log $log

        Test-Path -LiteralPath "$log.1" | Should -BeFalse
        (Get-Lines $log)[0] | Should -Be 'earlier'
    }

    It 'quotes paths with spaces and apostrophes' {
        $odd = Join-Path $TestDrive "it's a dir"
        $oddCswap = New-StubCswap -Directory (Join-Path $odd 'bin dir')
        $oddLog = Join-Path $odd 'log dir\cswap-auto.log'

        Invoke-Tick -Cswap $oddCswap -Log $oddLog

        (Get-Lines $oddLog)[0] | Should -Be 'ran auto --once --json'
    }

    It 'logs why cswap could not run, rather than nothing' {
        Invoke-Tick -Cswap (Join-Path $dir 'missing\cswap.exe') -Log $log

        (Get-Content -LiteralPath $log -Raw) | Should -Match 'missing\\cswap\.exe'
    }

    It 'never logs an earlier tick''s output again when cswap cannot run, across ticks in one process' {
        $tick = Get-CswapTickCommand -Cswap $cswap -Log $log
        $broken = Get-CswapTickCommand -Cswap (Join-Path $dir 'missing\cswap.exe') -Log $log
        & powershell.exe -NoProfile -NonInteractive -Command "$tick; $broken" | Out-Null

        @(Get-Lines $log | Where-Object { $_ -eq 'ran auto --once --json' }).Count | Should -Be 1
    }

    It 'has no double quote, so it fits inside the task''s -Command "..." argument' {
        Get-CswapTickCommand -Cswap $cswap -Log $log | Should -Not -Match '"'
    }
}

Describe 'Get-CswapVersion' {

    It 'reads the version cswap --version prints' {
        Get-CswapVersion -VersionOutput 'cswap 1.3.0' | Should -Be '1.3.0'
    }

    It 'reads it whatever word comes before it' {
        Get-CswapVersion -VersionOutput 'cswap version v1.4.0' | Should -Be '1.4.0'
    }

    It 'has none for output with no version, such as a broken tool''s traceback' {
        Get-CswapVersion -VersionOutput 'Traceback (most recent call last):' | Should -BeNullOrEmpty
        Get-CswapVersion -VersionOutput '' | Should -BeNullOrEmpty
    }

    It 'has a version that an unknown one is never current against' {
        Test-UvToolCurrent -Installed (Get-CswapVersion -VersionOutput 'garbled') -MinVersion '1.3.0' | Should -BeFalse
    }
}

Describe 'Get-CswapLoopCommand' {

    It 'runs a tick, then waits a minute, for as long as the task runs' {
        $loop = Get-CswapLoopCommand -Cswap 'C:\bin\cswap.exe' -Log 'C:\logs\cswap-auto.log'

        $loop | Should -BeLike 'while ($true) { *; Start-Sleep 60 }'
        $loop.Contains((Get-CswapTickCommand -Cswap 'C:\bin\cswap.exe' -Log 'C:\logs\cswap-auto.log')) | Should -BeTrue
    }

    It 'names the log, which is how install-cswap-task.ps1 finds the running loop to stop it' {
        Get-CswapLoopCommand -Cswap 'C:\bin\cswap.exe' -Log 'C:\logs\cswap-auto.log' | Should -BeLike '*cswap-auto.log*'
    }
}
