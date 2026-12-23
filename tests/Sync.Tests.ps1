# powershell/sync.ps1, run as the scheduled task runs it, against a dotfiles clone and an overlay
# repo clone whose origins are bare repos under TestDrive:, so the pulls are real. The steps that
# reach past the fixture (install-tools.ps1, upgrade-tools.ps1, app-upgrade-push.ps1,
# deploy-secrets.ps1, the user PATH) are stubs, and USERPROFILE and LOCALAPPDATA point into
# TestDrive:.

BeforeAll {
    $repoRoot = Split-Path $PSScriptRoot -Parent

    # The exit code decides, not stderr: under ErrorActionPreference Stop, 5.1 turns a line git
    # writes there, such as a line-ending warning, into a terminating error.
    function Invoke-Git {
        $ErrorActionPreference = 'Continue'
        git @args 2>&1 | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "git $args failed" }
    }

    # commit <dir> <message>: commit everything in <dir>
    function Save-Commit {
        param([string]$Dir, [string]$Message)
        Invoke-Git -C $Dir add -A
        Invoke-Git -C $Dir -c user.name=t -c user.email=t@example.com commit -q -m $Message
    }

    # A seed committed to a bare origin, and a clone of that origin: what a machine has.
    function New-ClonedRepo {
        param([string]$Seed, [string]$Name)
        Invoke-Git init -q $Seed
        Save-Commit $Seed 'seed'
        $origin = Join-Path $TestDrive "$Name.git"
        Invoke-Git clone -q --bare $Seed $origin
        $clone = Join-Path $TestDrive $Name
        Invoke-Git clone -q $origin $clone
        return $clone
    }
}

Describe 'sync.ps1' {

    BeforeAll {
        $home_ = Join-Path $TestDrive 'home'
        New-Item -ItemType Directory -Path $home_, (Join-Path $home_ 'AppData') | Out-Null

        # The overlay repo: one overlay whose marker file ai/install.sh reports.
        $overlaySeed = Join-Path $TestDrive 'overlay-seed'
        New-Item -ItemType Directory -Path (Join-Path $overlaySeed 'personal') | Out-Null
        Set-Content -LiteralPath (Join-Path $overlaySeed 'personal\marker') -Value 'before'
        $private = New-ClonedRepo $overlaySeed 'private'

        # dotfiles: the real powershell/, with the steps that reach past the fixture stubbed, and an
        # ai/install.sh that writes down the overlay marker it sees.
        $seed = Join-Path $TestDrive 'dotfiles-seed'
        New-Item -ItemType Directory -Path (Join-Path $seed 'ai\secrets'), (Join-Path $seed 'powershell') | Out-Null
        Copy-Item (Join-Path $repoRoot 'powershell\*.ps1') (Join-Path $seed 'powershell')
        Set-Content -LiteralPath (Join-Path $seed 'powershell\install-tools.ps1') -Value '[pscustomobject]@{ Ok = 1 }; exit 0'
        Set-Content -LiteralPath (Join-Path $seed 'powershell\deploy-secrets.ps1') -Value '[pscustomobject]@{ Ok = 1 }; exit 0'
        # Exits as the file beside it says, so a test can have it fail.
        $upgradesExit = Join-Path $TestDrive 'upgrades-exit.txt'
        Set-Content -LiteralPath $upgradesExit -Value 0
        Set-Content -LiteralPath (Join-Path $seed 'powershell\upgrade-tools.ps1') -Value @(
            'param([switch]$Daily, [switch]$Quiet, [switch]$PassThru)'
            '[pscustomobject]@{ Name = "upgrade-tools.ps1"; Changed = 1; Messages = @([pscustomobject]@{ Kind = "Change"; Message = "upgraded a 1 -> 2, daily $Daily" }) }'
            "exit [int](Get-Content -LiteralPath '$upgradesExit')"
        )
        Set-Content -LiteralPath (Join-Path $seed 'powershell\sign-in-check.ps1') -Value 'function Invoke-SignInCheckHere { param($RepoPath) [pscustomobject]@{ Lines = @("sign-in me@example.com: ends 2027-01-10", "no sign-ins due") } }'
        # Throws what the file beside it says, so a test can have it fail.
        $pushError = Join-Path $TestDrive 'push-error.txt'
        Set-Content -LiteralPath (Join-Path $seed 'powershell\app-upgrade-push.ps1') -Value @(
            'function Invoke-AppUpgradePushHere { param($RepoPath)'
            "    if (Test-Path -LiteralPath '$pushError') { throw (Get-Content -LiteralPath '$pushError') }"
            '    [pscustomobject]@{ Lines = @("pushed: 2 app upgrades on DESK") } }'
        )
        Set-Content -LiteralPath (Join-Path $seed 'powershell\user-path.ps1') -Value @(
            'function Get-ManagedUserPathEntries { param($RepoPath, $UserProfile) @("$RepoPath\bin") }'
            'function Get-UserPathKeep { param($RepoPath, $UserProfile) @("$RepoPath\bin") }'
            'function Add-UserPathEntry { param($Directory) "AlreadyPresent" }'
            # Strict about its parameters, so a sync that asked it to -Apply would fail here.
            'function Invoke-UserPathPrune { [CmdletBinding()] param([string[]]$Keep, [switch]$NoDiskCheck)'
            "    Set-Content -LiteralPath '$(Join-Path $TestDrive 'prune-args.txt')' -Value (@(`$PSBoundParameters.Keys) -join ' ')"
            '    [pscustomobject]@{ Removed = @("a", "b") } }'
        )
        $seen = Join-Path $TestDrive 'seen.txt'
        $marker = Join-Path $private 'personal\marker'
        [IO.File]::WriteAllText((Join-Path $seed 'ai\install.sh'), "cat '$($marker -replace '\\', '/')' > '$($seen -replace '\\', '/')'`n")
        Set-Content -LiteralPath (Join-Path $seed '.gitignore') -Value '/ai/secrets/machine.local.psd1'
        $dotfiles = New-ClonedRepo $seed 'dotfiles'
        New-Item -ItemType Directory -Path (Join-Path $dotfiles 'ai\secrets') -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $dotfiles 'ai\secrets\machine.local.psd1') -Value "@{ Overlays = @('$private\personal') }"

        # A change pushed to the overlay repo since this machine last pulled.
        $pusher = Join-Path $TestDrive 'pusher'
        Invoke-Git clone -q (Join-Path $TestDrive 'private.git') $pusher
        Set-Content -LiteralPath (Join-Path $pusher 'personal\marker') -Value 'after'
        Save-Commit $pusher 'change the marker'
        Invoke-Git -C $pusher push -q origin HEAD

        # A rig checkout and a node ahead of the real one, exiting 1 as rig update does whenever its
        # doctor checks report anything.
        $rigRoot = Join-Path $TestDrive 'rig'
        New-Item -ItemType Directory -Path (Join-Path $rigRoot 'bin') | Out-Null
        Set-Content -LiteralPath (Join-Path $rigRoot 'bin\rig.mjs') -Value ''
        $stubs = Join-Path $TestDrive 'stubs'
        New-Item -ItemType Directory -Path $stubs | Out-Null
        $nodeArgs = Join-Path $TestDrive 'node-args.txt'
        $nodeSource = @"
using System;
using System.IO;
static class Program {
    static int Main(string[] args) {
        File.WriteAllText(@"$nodeArgs", string.Join(" ", args));
        char esc = (char)27;
        Console.WriteLine(esc + "[32m+" + esc + "[0m tool: fast-forwarded 1 commit(s)");
        Console.WriteLine("  abc1234 a commit that arrived");
        Console.WriteLine(esc + "[33m!" + esc + "[0m data root other: 2 uncommitted change(s)");
        Console.WriteLine(esc + "[32m+" + esc + "[0m personal: data root /somewhere");
        return 1;
    }
}
"@
        Add-Type -TypeDefinition $nodeSource -OutputAssembly (Join-Path $stubs 'node.exe') -OutputType ConsoleApplication

        $logPath = Join-Path $home_ 'AppData\dotfiles\sync.log'

        # One sync run as the task runs it; returns its exit, its output and what it added to the log.
        function Invoke-Sync {
            $before = if (Test-Path -LiteralPath $logPath) { (Get-Content -LiteralPath $logPath -Raw).Length } else { 0 }
            $env:RIG_ROOT, $savedRigRoot = $rigRoot, $env:RIG_ROOT
            $env:PATH, $savedPath = "$stubs;$env:PATH", $env:PATH
            $env:USERPROFILE, $savedProfile = $home_, $env:USERPROFILE
            $env:LOCALAPPDATA, $savedAppData = (Join-Path $home_ 'AppData'), $env:LOCALAPPDATA
            try {
                $out = & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $dotfiles 'powershell\sync.ps1') 2>&1
                $code = $LASTEXITCODE
            } finally {
                $env:USERPROFILE = $savedProfile
                $env:LOCALAPPDATA = $savedAppData
                $env:PATH = $savedPath
                $env:RIG_ROOT = $savedRigRoot
            }
            [pscustomobject]@{ Exit = $code; Output = $out; Log = (Get-Content -LiteralPath $logPath -Raw).Substring($before) }
        }

        # Pushes a secrets step and a sign-in check for the next sync to pull, and opts this
        # machine in to the secrets step. Each test that calls it sets up all it needs.
        function Publish-SyncSteps {
            param([string]$Secrets, [string]$SignInCheck, [string]$Message)
            $script:dotfilesPusher = Join-Path $TestDrive 'dotfiles-pusher'
            if (-not (Test-Path -LiteralPath $dotfilesPusher)) { Invoke-Git clone -q (Join-Path $TestDrive 'dotfiles.git') $dotfilesPusher }
            Set-Content -LiteralPath (Join-Path $dotfilesPusher 'powershell\deploy-secrets.ps1') -Value $Secrets
            Set-Content -LiteralPath (Join-Path $dotfilesPusher 'powershell\sign-in-check.ps1') -Value $SignInCheck
            Save-Commit $dotfilesPusher $Message
            Invoke-Git -C $dotfilesPusher push -q origin HEAD
            Set-Content -LiteralPath (Join-Path $dotfiles 'ai\secrets\machine.local.psd1') -Value "@{ Overlays = @('$private\personal'); SearchRoots = @('$($TestDrive -replace '''', '''''')') }"
        }

        $run = Invoke-Sync
        $output = $run.Output
        $exit = $run.Exit
        $syncLog = $run.Log
    }

    It 'succeeds' {
        $exit | Should -Be 0 -Because ($output -join "`n")
    }

    It 'only counts the stale user PATH entries, without looking on disk, and logs the count' {
        (Get-Content -LiteralPath (Join-Path $TestDrive 'prune-args.txt')) -split ' ' | Sort-Object | Should -Be @('Keep', 'NoDiskCheck')
        $syncLog | Should -Match 'user PATH has 2 stale entries; setup\.ps1 -PruneUserPath removes them'
    }

    It 'runs ai/install.sh after pulling the overlay repos, so it links what they now supply' {
        (Get-Content -LiteralPath $seen) | Should -Be 'after'
    }

    It 'runs rig update from the checkout, and its doctor findings do not fail the sync' {
        Get-Content -LiteralPath $nodeArgs -Raw | Should -Match 'bin\\rig\.mjs update$'
    }

    It 'logs what happened to the tool and each data root, without the doctor''s findings or colour' {
        $syncLog | Should -Match 'tool: fast-forwarded 1 commit'
        $syncLog | Should -Match 'data root other: 2 uncommitted'
        $syncLog | Should -Not -Match 'personal: data root /somewhere'
        $syncLog | Should -Not -Match ([regex]::Escape([string][char]27))
    }

    It 'runs rig update before ai/install.sh, which links the skills rig ships' {
        $syncLog.IndexOf('rig update ran') | Should -BeGreaterOrEqual 0
        $syncLog.IndexOf('rig update ran') | Should -BeLessThan $syncLog.IndexOf('ai/install.sh ok')
    }

    It 'runs the sign-in check after the secrets step, and logs what it says' {
        $syncLog | Should -Match 'sign-in me@example\.com: ends 2027-01-10'
        $syncLog | Should -Match 'no sign-ins due'
        $syncLog.IndexOf('deploy-secrets.ps1 skipped') | Should -BeLessThan $syncLog.IndexOf('no sign-ins due')
    }

    It 'runs the daily upgrades after the other steps, and logs the upgrade it made' {
        $syncLog | Should -Match ([regex]::Escape('[..] upgraded a 1 -> 2, daily True'))
        $syncLog.IndexOf('no sign-ins due') | Should -BeLessThan $syncLog.IndexOf('upgraded a')
    }

    It 'pushes the app upgrades after that step, which finds them, and logs what it says' {
        $syncLog | Should -Match 'pushed: 2 app upgrades on DESK'
        $syncLog.IndexOf('upgraded a') | Should -BeLessThan $syncLog.IndexOf('pushed: 2 app upgrades')
    }

    It 'fails the sync when the app upgrades push cannot run, and logs why' {
        Set-Content -LiteralPath $pushError -Value 'no token-key'
        try { $failed = Invoke-Sync } finally { Remove-Item -LiteralPath $pushError }

        $failed.Exit | Should -Be 1 -Because ($failed.Output -join "`n")
        $failed.Log | Should -Match 'app upgrades push failed: no token-key'
        $failed.Log | Should -Match 'sync finished, but the app upgrades push failed \(above\)'
    }

    It 'fails the sync when an upgrade fails, and logs which step it was' {
        Set-Content -LiteralPath $upgradesExit -Value 1
        try { $failed = Invoke-Sync } finally { Set-Content -LiteralPath $upgradesExit -Value 0 }

        $failed.Exit | Should -Be 1 -Because ($failed.Output -join "`n")
        $failed.Log | Should -Match 'sync finished, but upgrade-tools\.ps1 failed \(above\)'
    }

    It 'still runs the sign-in check when the secrets step fails, and a check that throws fails the sync' {
        Publish-SyncSteps -Message 'a failing secrets step and sign-in check' `
            -Secrets '[pscustomobject]@{ Ok = 0 }; exit 3' `
            -SignInCheck 'function Invoke-SignInCheckHere { param($RepoPath) throw "no overlays file" }'

        $failed = Invoke-Sync

        $failed.Exit | Should -Be 1 -Because ($failed.Output -join "`n")
        $failed.Log | Should -Match 'deploy-secrets\.ps1 exited 3'
        $failed.Log | Should -Match 'sign-in check failed: no overlays file'
        $failed.Log | Should -Not -Match 'sync done'
    }

    It 'still runs the sign-in check when the secrets step throws, and fails the sync' {
        Publish-SyncSteps -Message 'a secrets step that throws' `
            -Secrets 'throw "cannot write the secrets folder"' `
            -SignInCheck 'function Invoke-SignInCheckHere { param($RepoPath) [pscustomobject]@{ Lines = @("sign-in after a throw") } }'

        $thrown = Invoke-Sync

        $thrown.Exit | Should -Be 1 -Because ($thrown.Output -join "`n")
        $thrown.Log | Should -Match 'deploy-secrets\.ps1 failed: cannot write the secrets folder'
        $thrown.Log | Should -Match 'sign-in after a throw'
        $thrown.Log | Should -Not -Match 'sync done'
    }
}
