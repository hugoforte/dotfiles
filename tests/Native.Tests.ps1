# Invoke-Native judges a native command by its exit code, not by whether it wrote to stderr:
# under $ErrorActionPreference = 'Stop', Windows PowerShell 5.1 turns a stderr line into a
# terminating error, which is how sync.ps1 used to die on a git pull that fetched anything.

BeforeAll {
    . (Join-Path (Split-Path $PSScriptRoot -Parent) 'powershell\native.ps1')
}

Describe 'Invoke-Native' {
    BeforeEach { $ErrorActionPreference = 'Stop' }

    It 'is Ok when the command writes to stderr and exits 0' {
        (Invoke-Native cmd /c 'echo From https://example 1>&2').Ok | Should -BeTrue
    }

    It 'keeps what the command wrote to stderr' {
        (Invoke-Native cmd /c 'echo From https://example 1>&2').Output | Should -Be 'From https://example'
    }

    It 'keeps stdout apart from stderr, so a caller can parse what the command answered' {
        # The PowerShell running this test, as a native program both platforms have.
        $shell = (Get-Process -Id $PID).Path
        $run = Invoke-Native $shell -NoProfile -NonInteractive -Command "[Console]::Error.WriteLine('debug noise'); [Console]::Out.WriteLine('{}')"

        $run.StdOut | Should -Be '{}'
        $run.Output | Should -Match 'debug noise'
    }

    It 'is not Ok when the command exits non-zero' {
        (Invoke-Native cmd /c 'exit 3').Ok | Should -BeFalse
    }

    It 'reports the exit code' {
        (Invoke-Native cmd /c 'exit 3').ExitCode | Should -Be 3
    }

    It 'passes a lone argument whole, as sync.ps1 does with install.sh' {
        (Invoke-Native git --version).Ok | Should -BeTrue
    }

    It 'is not Ok when the command does not exist, whatever ran before it' {
        $null = Invoke-Native cmd /c 'exit 0'
        (Invoke-Native no-such-command-here arg).Ok | Should -BeFalse
    }

    It 'is not Ok for a function, which sets no exit code of its own' {
        function fake-native { 'fake' }
        $null = Invoke-Native cmd /c 'exit 0'
        (Invoke-Native fake-native).Ok | Should -BeFalse
    }

    It 'passes the command its own flags, -C included' {
        $repo = Join-Path $TestDrive 'repo'
        git init -q $repo
        (Invoke-Native git -C $repo rev-parse --is-inside-work-tree).Output | Should -Be 'true'
    }
}

Describe 'Invoke-NativeWithin' {
    BeforeEach { $ErrorActionPreference = 'Stop' }

    It 'gives the exit code, stdout alone, and both together' {
        $script = Join-Path $TestDrive 'both.cmd'
        Set-Content -LiteralPath $script -Value '@echo off', 'echo answer', 'echo noise 1>&2', 'exit /b 3' -Encoding ascii

        $run = Invoke-NativeWithin -Seconds 30 -Command $script -Arguments 'x'

        $run.Ok | Should -BeFalse
        $run.ExitCode | Should -Be 3
        $run.StdOut | Should -Be 'answer'
        $run.Output | Should -Match 'noise'
    }

    It 'stops a command that does not answer in time, with what it started' {
        # cmd starts ping, so stopping cmd alone would leave ping running.
        $script = Join-Path $TestDrive 'hang.cmd'
        Set-Content -LiteralPath $script -Value '@echo off', 'ping -n 60 127.0.0.77' -Encoding ascii
        $clock = [Diagnostics.Stopwatch]::StartNew()

        $run = Invoke-NativeWithin -Seconds 2 -Command $script -Arguments 'x'

        $clock.Elapsed.TotalSeconds | Should -BeLessThan 30
        $run.Ok | Should -BeFalse
        $run.Output | Should -Match 'gave no answer in 2 seconds'
        @(Get-CimInstance Win32_Process -Filter "Name = 'PING.EXE'" | Where-Object { $_.CommandLine -match '127\.0\.0\.77' }) | Should -HaveCount 0
    }

    It 'is not Ok when the command does not exist' {
        (Invoke-NativeWithin -Seconds 5 -Command no-such-command-here -Arguments 'x').Ok | Should -BeFalse
    }
}
