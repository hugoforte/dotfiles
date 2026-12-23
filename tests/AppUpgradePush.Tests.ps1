# powershell/app-upgrade-push.ps1, the phone push of the app upgrades upgrade-tools.ps1 found. The
# clock, the state and secrets files are arguments, and the push goes to a scriptblock that records
# it, so nothing sends a request or writes outside TestDrive:.

BeforeAll {
    $repo = Split-Path $PSScriptRoot -Parent
    . (Join-Path $repo 'powershell\app-upgrade-push.ps1')

    $script:token = 'tk_' + ('a' * 29)

    # A time on this machine's clock, so an hour never depends on the zone.
    function Get-LocalTime { param([string]$Time) [DateTimeOffset]::new([datetime]::ParseExact($Time, 'yyyy-MM-dd HH:mm', $null)) }
}

Describe 'Invoke-AppUpgradePush' {

    BeforeEach {
        $dir = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $secretsHome = Join-Path $dir 'secrets'
        New-Item -ItemType Directory -Force (Join-Path $secretsHome 'box') | Out-Null
        [IO.File]::WriteAllText((Join-Path $secretsHome 'box\.secrets.env'), "NTFY_TOKEN=$token`n")
        $config = [pscustomobject]@{ Url = 'https://ntfy.example.net/alerts'; Secrets = 'box\.secrets.env'; TokenKey = 'NTFY_TOKEN' }
        $found = Join-Path $dir 'app-upgrades.found'
        $told = Join-Path $dir 'app-upgrades.told'
        $noon = Get-LocalTime '2026-12-18 12:00'
        $script:sent = New-Object System.Collections.Generic.List[object]
        $send = { param($Url, $Token, $Push) $script:sent.Add([pscustomobject]@{ Url = $Url; Token = $Token; Push = $Push }) }

        # What upgrade-tools.ps1 last found: 'Id installed available', as it saves them.
        function Set-Found {
            param([string[]]$Upgrade)
            [IO.File]::WriteAllLines($found, [string[]]@($Upgrade | ForEach-Object { $id, $old, $new = $_ -split ' '; "$id`t$old -> $new`t$new" }))
        }
        function Invoke-Push {
            param($At = $noon, $AlertConfig = $config, [scriptblock]$Through = $send, [switch]$DryRun)
            Invoke-AppUpgradePush -Box 'DESK' -Now $At -FoundPath $found -ToldPath $told -AlertConfig $AlertConfig `
                -SecretsHome $secretsHome -Send $Through -DryRun:$DryRun
        }
        Set-Found 'Vendor.App 3.1.0 4.4.0', 'Vendor.Other 1.0 2.0'
    }

    It 'pushes every upgrade in one quiet push, with both versions' {
        $result = Invoke-Push

        $result.Pushed | Should -BeTrue
        $result.Lines | Should -Be 'pushed: 2 app upgrades on DESK'
        $sent.Count | Should -Be 1
        $sent[0].Url | Should -Be 'https://ntfy.example.net/alerts'
        $sent[0].Token | Should -Be $token
        $sent[0].Push.Title | Should -Be '2 app upgrades on DESK'
        $sent[0].Push.Body | Should -Be "Vendor.App: 3.1.0 -> 4.4.0`nVendor.Other: 1.0 -> 2.0"
        $sent[0].Push.Priority | Should -Be '2'
    }

    It 'never tells a version again, even after another one was current' {
        $null = Invoke-Push
        $null = Invoke-Push -At $noon.AddDays(30)
        $sent.Count | Should -Be 1

        Set-Found 'Vendor.App 3.1.0 4.5.0'
        $null = Invoke-Push -At $noon.AddDays(60)
        Set-Found 'Vendor.App 4.5.0 4.4.0'
        $result = Invoke-Push -At $noon.AddDays(90)

        $sent.Count | Should -Be 2
        $result.Lines | Should -Be 'no new app upgrades to push'
    }

    It 'collects new versions for 7 days, then pushes those alone' {
        $null = Invoke-Push
        Set-Found 'Vendor.App 3.1.0 4.5.0', 'Vendor.Other 1.0 2.0', 'Vendor.New 1 2'

        $early = Invoke-Push -At $noon.AddDays(7).AddMinutes(-1)
        $early.Pushed | Should -BeFalse
        $early.Lines | Should -Match '^2 new app upgrades to push; the last push was under 7 days ago'
        $null = Invoke-Push -At $noon.AddDays(7)

        $sent.Count | Should -Be 2
        $sent[1].Push.Body | Should -Be "Vendor.App: 3.1.0 -> 4.5.0`nVendor.New: 1 -> 2"
    }

    It 'does not wait for a push recorded in the future, while the clock was wrong' {
        [IO.File]::WriteAllText($told, "$($noon.AddDays(400).ToUnixTimeSeconds())`tVendor.Old`t1.0`n")

        (Invoke-Push).Pushed | Should -BeTrue
        Set-Found 'Vendor.App 3.1.0 4.5.0'
        (Invoke-Push -At $noon.AddDays(1)).Pushed | Should -BeFalse
    }

    It 'records a push on lines of its own after a last line with no line end' {
        [IO.File]::WriteAllText($told, "$($noon.AddDays(-30).ToUnixTimeSeconds())`tVendor.Old`t1.0")

        $null = Invoke-Push
        (Invoke-Push -At $noon.AddDays(30)).Lines | Should -Be 'no new app upgrades to push'
    }

    It 'does not send a push it could not record, since every sync would send it again' {
        New-Item -ItemType Directory "$told.new" | Out-Null

        { Invoke-Push } | Should -Throw
        $sent.Count | Should -Be 0
    }

    It 'pushes nothing before 08:00, and on a later sync that day' {
        (Invoke-Push -At (Get-LocalTime '2026-12-18 07:59')).Lines | Should -Match 'before 8:00$'
        $sent.Count | Should -Be 0

        (Invoke-Push -At (Get-LocalTime '2026-12-18 08:00')).Pushed | Should -BeTrue
    }

    It 'says nothing is new when nothing was found, or nothing was looked up yet' {
        Set-Found @()
        (Invoke-Push).Lines | Should -Be 'no new app upgrades to push'

        Remove-Item -LiteralPath $found
        (Invoke-Push).Lines | Should -Be 'no new app upgrades to push'
        $sent.Count | Should -Be 0
    }

    It 'records nothing when the push is refused, and tells it on the next sync' {
        $refused = Invoke-Push -Through { param($Url, $Token, $Push) throw '401 Unauthorized' }

        $refused.Pushed | Should -BeFalse
        $refused.Lines | Should -Be 'no push: https://ntfy.example.net/alerts answered 401 Unauthorized'
        Test-Path -LiteralPath $told, "$told.new" | Should -Be @($false, $false)
        (Invoke-Push -At $noon.AddHours(4)).Pushed | Should -BeTrue
    }

    It 'says so when no overlay names where to push, and records nothing' {
        (Invoke-Push -AlertConfig $null).Lines | Should -Be 'no push: no overlay ships ai/claude/sign-in-alerts'
        Test-Path -LiteralPath $told | Should -BeFalse
    }

    It 'only prints the push on a dry run' {
        $result = Invoke-Push -DryRun

        $result.Lines | Should -Be @('would push: 2 app upgrades on DESK', '  Vendor.App: 3.1.0 -> 4.4.0', '  Vendor.Other: 1.0 -> 2.0')
        $sent.Count | Should -Be 0
        Test-Path -LiteralPath $told | Should -BeFalse
    }

    It 'cuts a push too long for ntfy, says how many it left out, and does not tell those later' {
        Set-Found @(1..300 | ForEach-Object { "Vendor.Package$_ 1.0 2.0" })

        $null = Invoke-Push

        $body = $sent[0].Push.Body
        $lines = $body -split "`n"
        [Text.Encoding]::UTF8.GetByteCount($body) | Should -BeLessOrEqual 4096
        $lines[0] | Should -Be 'Vendor.Package1: 1.0 -> 2.0'
        $lines.Count | Should -BeGreaterThan 100
        $lines[-1] | Should -Be "and $(300 - ($lines.Count - 1)) more, see the sync log"
        (Invoke-Push -At $noon.AddDays(8)).Lines | Should -Be 'no new app upgrades to push'
    }
}

Describe 'Send-PhonePush' {

    It 'sends each push at its own priority, with the token in the Authorization header alone' {
        Mock Invoke-RestMethod { }
        $push = Format-AppUpgradePush -Box 'DESK' -Upgrade ([pscustomobject]@{ Id = 'Vendor.App'; Versions = '1 -> 2' })

        Send-PhonePush -Url 'https://ntfy.example.net/alerts' -Token $token -Push $push

        Should -Invoke Invoke-RestMethod -Times 1 -Exactly -ParameterFilter {
            $Headers.Priority -eq '2' -and $Headers.Title -eq '1 app upgrade on DESK' -and $Headers.Authorization -eq "Bearer $token" -and
            "$Uri" -eq 'https://ntfy.example.net/alerts' -and [Text.Encoding]::UTF8.GetString($Body) -eq 'Vendor.App: 1 -> 2'
        }
    }
}
