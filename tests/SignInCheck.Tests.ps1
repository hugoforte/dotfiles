# Tests for powershell/sign-in-check.ps1, the daily "sign-ins due" push, and bin/claude-sign-in.cmd,
# the command it names. The logins come from stub cswap and claude .cmd files under TestDrive:, the
# push goes to a scriptblock that records it, and the state and secrets files are fixtures, so
# nothing reads a real login, sends a request or writes outside TestDrive:.

BeforeAll {
    $repo = Split-Path $PSScriptRoot -Parent
    . (Join-Path $repo 'powershell\sign-in-check.ps1')
    . (Join-Path $repo 'powershell\cswap-task.ps1')
    . (Join-Path $repo 'powershell\tool-selection.ps1')

    # Noon in this machine's zone on a given day, so a day count never depends on the zone.
    function Get-LocalNoon { param([string]$Day) [DateTimeOffset]::new([datetime]::ParseExact("$Day 12:00", 'yyyy-MM-dd HH:mm', $null)) }

    function New-Login {
        param([string]$Email = 'a@example.com', $EndsAt, [switch]$RefreshFailed, [switch]$SignedOut, [string]$Command = 'claude-sign-in 1')
        [pscustomobject]@{ Email = $Email; EndsAt = $EndsAt; RefreshFailed = [bool]$RefreshFailed; SignedOut = [bool]$SignedOut; Command = $Command }
    }

    function New-WorkDir {
        $dir = Join-Path $TestDrive ([guid]::NewGuid().ToString('N').Substring(0, 8))
        New-Item -ItemType Directory -Force $dir | Out-Null
        return $dir
    }

    $script:token = 'tk_' + ('a' * 29)

    # Tests set and clear CLAUDE_CONFIG_DIR; the shell that ran them gets its own back.
    $script:savedClaudeConfigDir = $env:CLAUDE_CONFIG_DIR
}

AfterAll {
    if ($null -eq $script:savedClaudeConfigDir) { Remove-Item Env:CLAUDE_CONFIG_DIR -ErrorAction SilentlyContinue }
    else { $env:CLAUDE_CONFIG_DIR = $script:savedClaudeConfigDir }
}

Describe 'ConvertFrom-CswapAccountList' {

    It 'reads each account''s number, email, end and failed refresh' {
        $json = '{"accounts":[{"number":1,"email":"one@example.com","usageStatus":"ok","loginExpiresAt":"2027-01-10T13:33:16Z"},' +
            '{"number":3,"email":"three@example.com","usageStatus":"relogin_required","loginExpiresAt":"2026-11-13T16:06:09Z"}]}'

        $accounts = @(ConvertFrom-CswapAccountList $json)

        $accounts.Count | Should -Be 2
        $accounts[0].Number | Should -Be 1
        $accounts[0].Email | Should -Be 'one@example.com'
        $accounts[0].EndsAt | Should -Be ([DateTimeOffset]::new(2027, 1, 10, 13, 33, 16, [TimeSpan]::Zero))
        $accounts[0].RefreshFailed | Should -BeFalse
        $accounts[1].Number | Should -Be 3
        $accounts[1].RefreshFailed | Should -BeTrue
    }

    It 'keeps a disabled account, whose login still ends' {
        $json = '{"accounts":[{"number":1,"email":"one@example.com","usageStatus":"ok"},{"number":2,"email":"two@example.com","usageStatus":"relogin_required","disabled":true}]}'

        @(ConvertFrom-CswapAccountList $json).Email | Should -Be @('one@example.com', 'two@example.com')
    }

    It 'takes an account with no end date' {
        (ConvertFrom-CswapAccountList '{"accounts":[{"number":1,"email":"one@example.com","usageStatus":"ok"}]}').EndsAt | Should -BeNullOrEmpty
    }

    It 'says an account with no stored login needs one' {
        $json = '{"accounts":[{"number":1,"email":"one@example.com","usageStatus":"no_credentials"},{"number":2,"email":"two@example.com","usageStatus":"token_expired"}]}'

        $accounts = @(ConvertFrom-CswapAccountList $json)

        $accounts[0].Problem | Should -Be 'no stored login'
        $accounts[1].Problem | Should -BeNullOrEmpty
    }

    It 'gives an end date that does not parse to its account alone' {
        $json = '{"accounts":[{"number":1,"email":"one@example.com","usageStatus":"ok","loginExpiresAt":"2027-01-10T13:33:16Z"},' +
            '{"number":2,"email":"two@example.com","usageStatus":"ok","loginExpiresAt":"unknown"},{"number":3,"email":"three@example.com","usageStatus":"ok"}]}'

        $accounts = @(ConvertFrom-CswapAccountList $json)

        $accounts.Email | Should -Be @('one@example.com', 'two@example.com', 'three@example.com')
        $accounts[1].Problem | Should -Be 'unreadable end date'
        $accounts[0].Problem | Should -BeNullOrEmpty
        $accounts[0].EndsAt | Should -Not -BeNullOrEmpty
    }

    It 'refuses output with no accounts list' {
        { ConvertFrom-CswapAccountList '{"error":"x"}' } | Should -Throw '*no accounts list*'
    }

    It 'refuses empty output and output that is not JSON, without quoting it' {
        { ConvertFrom-CswapAccountList '' } | Should -Throw 'cswap list --json printed nothing'
        { ConvertFrom-CswapAccountList 'secret-looking {text' } | Should -Throw 'cswap list --json printed something other than JSON'
    }
}

Describe 'ConvertFrom-ClaudeAuthStatus' {

    It 'reads a signed-in folder''s email and end, fractional seconds included' {
        $login = ConvertFrom-ClaudeAuthStatus '{"loggedIn":true,"email":"me@example.com","loginExpiresAt":"2027-01-10T13:33:16.708Z"}'

        $login.Email | Should -Be 'me@example.com'
        $login.EndsAt.UtcDateTime | Should -Be ([datetime]::new(2027, 1, 10, 13, 33, 16, 708, 'Utc'))
        $login.SignedOut | Should -BeFalse
    }

    It 'reads a folder that is not signed in' {
        (ConvertFrom-ClaudeAuthStatus '{"loggedIn":false}').SignedOut | Should -BeTrue
    }

    It 'refuses output with no loggedIn field' {
        { ConvertFrom-ClaudeAuthStatus '{}' } | Should -Throw '*loggedIn*'
    }

    It 'refuses empty output' {
        { ConvertFrom-ClaudeAuthStatus '' } | Should -Throw 'claude auth status --json printed nothing'
    }

    It 'keeps the login when its end date does not parse, as a problem' {
        $login = ConvertFrom-ClaudeAuthStatus '{"loggedIn":true,"email":"me@example.com","loginExpiresAt":"soon"}'

        $login.Email | Should -Be 'me@example.com'
        $login.Problem | Should -Be 'unreadable end date'
    }
}

Describe 'Get-SignInReason' {

    BeforeAll { $now = Get-LocalNoon '2026-12-18' }

    It 'says nothing six days ahead' {
        Get-SignInReason -Login (New-Login -EndsAt (Get-LocalNoon '2026-12-24')) -Now $now | Should -BeNullOrEmpty
    }

    It 'warns five days ahead, with the date' {
        Get-SignInReason -Login (New-Login -EndsAt (Get-LocalNoon '2026-12-23')) -Now $now | Should -Be 'ends 2026-12-23 (in 5 days)'
    }

    It 'says tomorrow and today' {
        Get-SignInReason -Login (New-Login -EndsAt (Get-LocalNoon '2026-12-19')) -Now $now | Should -Be 'ends 2026-12-19 (tomorrow)'
        Get-SignInReason -Login (New-Login -EndsAt $now.AddHours(3)) -Now $now | Should -Be 'ends 2026-12-18 (today)'
    }

    It 'says a login that has ended has ended' {
        Get-SignInReason -Login (New-Login -EndsAt $now.AddHours(-1)) -Now $now | Should -Be 'ended 2026-12-18'
    }

    It 'puts a failed refresh before the date' {
        Get-SignInReason -Login (New-Login -EndsAt (Get-LocalNoon '2027-01-10') -RefreshFailed) -Now $now | Should -Be 'refresh failed'
    }

    It 'says a folder that is not signed in is not' {
        Get-SignInReason -Login (New-Login -SignedOut) -Now $now | Should -Be 'not signed in'
    }

    It 'says nothing of a login with no end date' {
        Get-SignInReason -Login (New-Login) -Now $now | Should -BeNullOrEmpty
    }
}

Describe 'Get-ClaudeConfigDirFromFile' {

    It 'reads absolute and ~/ paths once each, skipping comments, blanks and relative paths' {
        $dir = New-WorkDir
        $first = Join-Path $dir 'config-dirs'
        $second = Join-Path $dir 'BOX.config-dirs'
        [IO.File]::WriteAllText($first, "# folders`r`n`r`n~/.claude-extra   # a comment`r`nrelative\.claude-x`r`nC:\Work\.claude-work`r`n")
        [IO.File]::WriteAllText($second, "~\.claude-extra`nC:\Other\.claude-other")

        $dirs = @(Get-ClaudeConfigDirFromFile -Path $first, $second, (Join-Path $dir 'missing') -HomePath 'C:\Users\me')

        $dirs | Should -Be @('C:\Users\me\.claude-extra', 'C:\Work\.claude-work', 'C:\Other\.claude-other')
    }

    It 'skips ~/.claude itself, which is read anyway' {
        $file = Join-Path (New-WorkDir) 'config-dirs'
        [IO.File]::WriteAllText($file, "~/.claude`nC:\Users\ME\.claude\`n~/.claude-extra`n")

        Get-ClaudeConfigDirFromFile -Path $file -HomePath 'C:\Users\me' | Should -Be 'C:\Users\me\.claude-extra'
    }

    It 'reads Git Bash''s /c/ form, as ai/install.sh does there, and still skips other rooted forms' {
        $file = Join-Path (New-WorkDir) 'config-dirs'
        [IO.File]::WriteAllText($file, "/c/Work/.claude-work`nC:/Other/.claude-other`n/home/x/.claude-y`n/d/Work/.claude-work`n")

        Get-ClaudeConfigDirFromFile -Path $file -HomePath 'C:\Users\me' | Should -Be @('C:\Work\.claude-work', 'C:\Other\.claude-other', 'D:\Work\.claude-work')
    }
}

Describe 'Read-SignInAlertConfig' {

    BeforeEach {
        $path = Join-Path (New-WorkDir) 'sign-in-alerts'
        function Write-Config { param([string]$Text) [IO.File]::WriteAllText($path, $Text) }
    }

    It 'reads the url, the secrets file and the token''s key' {
        Write-Config "# where the push goes`nurl=https://ntfy.example.net:8447/alerts`nsecrets=box/.secrets.env`ntoken-key=NTFY_TOKEN`n"

        $config = Read-SignInAlertConfig -Path $path

        $config.Url | Should -Be 'https://ntfy.example.net:8447/alerts'
        $config.Secrets | Should -Be 'box/.secrets.env'
        $config.TokenKey | Should -Be 'NTFY_TOKEN'
    }

    It 'refuses a file without a key, naming it' {
        Write-Config "url=https://ntfy.example.net/alerts`nsecrets=box/.secrets.env"
        { Read-SignInAlertConfig -Path $path } | Should -Throw '*no token-key*'
    }

    It 'refuses an address that is not https to a topic' {
        Write-Config "url=http://ntfy.example.net/alerts`nsecrets=box/.secrets.env`ntoken-key=T"
        { Read-SignInAlertConfig -Path $path } | Should -Throw '*is not https://*'
    }

    It 'refuses a secrets path that leaves ~/.agent-secrets' {
        Write-Config "url=https://ntfy.example.net/alerts`nsecrets=../.ssh/id_ed25519`ntoken-key=T"
        { Read-SignInAlertConfig -Path $path } | Should -Throw '*not a path under*'
    }
}

Describe 'Format-SignInPush' {

    It 'gives one line a login: machine, account, reason and command' {
        $due = @(
            (New-Login -Email 'one@example.com' -Command 'claude-sign-in 1' | Select-Object *, @{ n = 'Reason'; e = { 'ends 2026-12-23 (in 5 days)' } })
            (New-Login -Email 'two@example.com' -Command 'claude-sign-in 2' | Select-Object *, @{ n = 'Reason'; e = { 'refresh failed' } })
        )

        $push = Format-SignInPush -Box 'DESK' -Due $due

        $push.Title | Should -Be 'Sign-ins due on DESK'
        $push.Body | Should -Be ("DESK: one@example.com, ends 2026-12-23 (in 5 days). Run: claude-sign-in 1`n" +
            'DESK: two@example.com, refresh failed. Run: claude-sign-in 2')
    }

    It 'titles a test push as one' {
        (Format-SignInPush -Box 'DESK' -Due @() -Test).Title | Should -Be 'Sign-in check test on DESK'
    }
}

Describe 'Test-SignInPushDue' {

    It 'waits until 08:00' {
        Test-SignInPushDue -LastPush '' -Now ([DateTimeOffset]::new([datetime]'2026-12-18 07:59')) | Should -BeFalse
        Test-SignInPushDue -LastPush '' -Now ([DateTimeOffset]::new([datetime]'2026-12-18 08:00')) | Should -BeTrue
    }

    It 'sends once a day' {
        Test-SignInPushDue -LastPush '2026-12-18' -Now (Get-LocalNoon '2026-12-18') | Should -BeFalse
        Test-SignInPushDue -LastPush '2026-12-17' -Now (Get-LocalNoon '2026-12-18') | Should -BeTrue
    }
}

Describe 'Invoke-SignInCheck' {

    BeforeEach {
        $dir = New-WorkDir
        $secretsHome = Join-Path $dir 'secrets'
        New-Item -ItemType Directory -Force (Join-Path $secretsHome 'box') | Out-Null
        [IO.File]::WriteAllText((Join-Path $secretsHome 'box\.secrets.env'), "OTHER=x`nNTFY_TOKEN=$token`n")
        $config = [pscustomobject]@{ Url = 'https://ntfy.example.net/alerts'; Secrets = 'box\.secrets.env'; TokenKey = 'NTFY_TOKEN' }
        $state = Join-Path $dir 'state\sign-in-check.json'
        $now = Get-LocalNoon '2026-12-18'
        $script:sent = New-Object System.Collections.Generic.List[object]
        $send = { param($Url, $Token, $Push) $script:sent.Add([pscustomobject]@{ Url = $Url; Token = $Token; Push = $Push }) }
        $due = New-Login -Email 'due@example.com' -EndsAt (Get-LocalNoon '2026-12-20') -Command 'claude-sign-in 2'
        $fine = New-Login -Email 'fine@example.com' -EndsAt (Get-LocalNoon '2027-01-10') -Command 'claude-sign-in 1'

        function Invoke-Check {
            param([object[]]$Login, [switch]$Test, [switch]$DryRun, $AlertConfig = $config, $At = $now)
            Invoke-SignInCheck -Box 'DESK' -Now $At -StatePath $state -Login $Login -AlertConfig $AlertConfig `
                -SecretsHome $secretsHome -Send $send -Test:$Test -DryRun:$DryRun
        }
    }

    It 'sends nothing and records nothing when no sign-in is due' {
        $result = Invoke-Check -Login $fine

        $sent.Count | Should -Be 0
        $result.Pushed | Should -BeFalse
        $result.Lines | Should -Contain 'no sign-ins due'
        Test-Path $state | Should -BeFalse
    }

    It 'pushes the due logins only, with the token, and records the day' {
        $result = Invoke-Check -Login $fine, $due

        $sent.Count | Should -Be 1
        $sent[0].Url | Should -Be 'https://ntfy.example.net/alerts'
        $sent[0].Token | Should -Be $token
        $sent[0].Push.Body | Should -Be 'DESK: due@example.com, ends 2026-12-20 (in 2 days). Run: claude-sign-in 2'
        $result.Pushed | Should -BeTrue
        (Get-Content $state -Raw | ConvertFrom-Json).lastPush | Should -Be '2026-12-18'
    }

    It 'logs every login with its reason, and never the token' {
        $result = Invoke-Check -Login $fine, $due

        $result.Lines | Should -Contain 'sign-in fine@example.com: ends 2027-01-10'
        $result.Lines | Should -Contain 'sign-in due@example.com: ends 2026-12-20 (in 2 days)'
        ($result.Lines -join "`n") | Should -Not -Match 'tk_'
    }

    It 'pushes once a day' {
        Invoke-Check -Login $due | Out-Null
        $second = Invoke-Check -Login $due -At $now.AddHours(4)
        $next = Invoke-Check -Login $due -At $now.AddDays(1)

        $sent.Count | Should -Be 2
        $second.Pushed | Should -BeFalse
        $next.Pushed | Should -BeTrue
    }

    It 'sends nothing before 08:00' {
        $result = Invoke-Check -Login $due -At ([DateTimeOffset]::new([datetime]'2026-12-18 06:00'))

        $sent.Count | Should -Be 0
        $result.Lines -join "`n" | Should -Match 'before 8:00'
    }

    It 'starts again from a state file it cannot read' {
        New-Item -ItemType Directory -Force (Split-Path $state) | Out-Null
        [IO.File]::WriteAllText($state, 'not json')

        $result = Invoke-Check -Login $due

        $result.Pushed | Should -BeTrue
        $result.Lines -join "`n" | Should -Match 'unreadable'
    }

    It 'only prints the push on a dry run' {
        $result = Invoke-Check -Login $due -DryRun

        $sent.Count | Should -Be 0
        $result.Lines | Should -Contain 'would push: Sign-ins due on DESK'
        $result.Lines | Should -Contain '  DESK: due@example.com, ends 2026-12-20 (in 2 days). Run: claude-sign-in 2'
        Test-Path $state | Should -BeFalse
    }

    It 'pushes every login on a test, and records nothing' {
        $result = Invoke-Check -Login $fine -Test

        $sent.Count | Should -Be 1
        $sent[0].Push.Title | Should -Be 'Sign-in check test on DESK'
        $sent[0].Push.Body | Should -Be 'DESK: fine@example.com, ends 2027-01-10. Run: claude-sign-in 1'
        Test-Path $state | Should -BeFalse
    }

    It 'says so when no overlay names where to push' {
        $result = Invoke-Check -Login $due -AlertConfig $null

        $sent.Count | Should -Be 0
        $result.Lines | Should -Contain 'no push: no overlay ships ai/claude/sign-in-alerts'
    }

    It 'sends nothing without a token shaped like ntfy''s, and names where it looked' {
        foreach ($bad in 'CHANGE_ME', 'tk_short', ('tk_' + ('A' * 29))) {
            [IO.File]::WriteAllText((Join-Path $secretsHome 'box\.secrets.env'), "NTFY_TOKEN=$bad`n")

            $result = Invoke-Check -Login $due

            $sent.Count | Should -Be 0 -Because $bad
            $result.Lines -join "`n" | Should -Match 'no push: no ntfy token NTFY_TOKEN in .*box\\\.secrets\.env'
        }
        Test-Path $state | Should -BeFalse
    }

    It 'logs a refused push, records nothing, and tries again on the next run' {
        $failing = { param($Url, $Token, $Push) throw '401 Unauthorized' }

        $result = Invoke-SignInCheck -Box 'DESK' -Now $now -StatePath $state -Login $due -AlertConfig $config -SecretsHome $secretsHome -Send $failing

        $result.Pushed | Should -BeFalse
        $result.Lines -join "`n" | Should -Match 'no push: https://ntfy.example.net/alerts answered 401 Unauthorized'
        Test-Path $state | Should -BeFalse
        (Invoke-Check -Login $due).Pushed | Should -BeTrue
    }
}

Describe 'Get-SignInLogin' {

    BeforeAll {
        # Stub cswap and claude: cswap prints list.json; claude prints the status.json of the folder
        # CLAUDE_CONFIG_DIR names, or home-status.json without it.
        # A folder holding a file named signed-out makes claude exit 1, as Claude Code does for a
        # folder that is not signed in. cswap --version prints cswap <the version file>.
        function New-Stubs {
            param([string]$Dir, [string]$List, [string]$HomeStatus, [string]$Version = '1.7.0')
            [IO.File]::WriteAllText((Join-Path $Dir 'list.json'), $List)
            [IO.File]::WriteAllText((Join-Path $Dir 'home-status.json'), $HomeStatus)
            [IO.File]::WriteAllText((Join-Path $Dir 'version'), "cswap $Version")
            Set-Content -LiteralPath (Join-Path $Dir 'cswap.cmd') -Encoding Ascii -Value ("@echo off`r`nif ""%*""==""--version"" (type ""%~dp0version"" & exit /b 0)`r`n" +
                "if not ""%*""==""list --json"" exit /b 9`r`ntype ""%~dp0list.json""")
            Set-Content -LiteralPath (Join-Path $Dir 'claude.cmd') -Encoding Ascii -Value ("@echo off`r`nif not ""%*""==""auth status --json"" exit /b 9`r`n" +
                "if defined CLAUDE_CONFIG_DIR (type ""%CLAUDE_CONFIG_DIR%\status.json"") else (type ""%~dp0home-status.json"")`r`n" +
                "if defined CLAUDE_CONFIG_DIR if exist ""%CLAUDE_CONFIG_DIR%\signed-out"" exit /b 1`r`nexit /b 0")
        }
    }

    BeforeEach {
        $dir = New-WorkDir
        $extra = Join-Path $dir 'extra dir'
        New-Item -ItemType Directory -Force $extra | Out-Null
        [IO.File]::WriteAllText((Join-Path $extra 'status.json'), '{"loggedIn":false,"loginExpiresAt":null}')
        [IO.File]::WriteAllText((Join-Path $extra 'signed-out'), '')
    }

    It 'reads the accounts of a cswap at its MinVersion or newer' {
        New-Stubs -Dir $dir -List '{"accounts":[{"number":1,"email":"one@example.com","usageStatus":"ok"}]}' -HomeStatus '{"loggedIn":true,"email":"one@example.com"}' -Version '1.10.0'

        $logins = @(Get-SignInLogin -Cswap (Join-Path $dir 'cswap.cmd') -Claude (Join-Path $dir 'claude.cmd') -CswapMinVersion '1.7.0')

        $logins.Command | Should -Be @('claude-sign-in 1')
    }

    It 'does not read an older cswap, and gives it as a problem with the command that upgrades it' {
        New-Stubs -Dir $dir -List '{"accounts":[{"number":1,"email":"one@example.com","usageStatus":"ok"}]}' -HomeStatus '{"loggedIn":true,"email":"one@example.com"}' -Version '1.4.0'

        $logins = @(Get-SignInLogin -Cswap (Join-Path $dir 'cswap.cmd') -Claude (Join-Path $dir 'claude.cmd') -CswapMinVersion '1.7.0' -CswapFix 'fix-it')
        $due = @(Get-DueSignIn -Login $logins -Now (Get-LocalNoon '2026-12-18'))

        $logins.Email | Should -Be @('claude-swap', 'one@example.com')
        $due[0].Reason | Should -Be 'cswap too old: 1.4.0 < 1.7.0, so its accounts were not read'
        $due[0].Command | Should -Be 'fix-it'
        $logins[1].Command | Should -Be 'claude-sign-in'
    }

    It 'gives each cswap account its number, and leaves out ~/.claude when it is one of them' {
        New-Stubs -Dir $dir -List '{"accounts":[{"number":1,"email":"One@example.com","usageStatus":"ok"},{"number":2,"email":"two@example.com","usageStatus":"relogin_required"}]}' `
            -HomeStatus '{"loggedIn":true,"email":"one@example.com"}'

        $logins = @(Get-SignInLogin -Cswap (Join-Path $dir 'cswap.cmd') -Claude (Join-Path $dir 'claude.cmd'))

        $logins.Email | Should -Be @('One@example.com', 'two@example.com')
        $logins.Command | Should -Be @('claude-sign-in 1', 'claude-sign-in 2')
        $logins[1].RefreshFailed | Should -BeTrue
    }

    It 'reads ~/.claude itself without cswap, and each extra folder through CLAUDE_CONFIG_DIR' {
        New-Stubs -Dir $dir -List '' -HomeStatus '{"loggedIn":true,"email":"me@example.com","loginExpiresAt":"2027-01-10T13:33:16.708Z"}'
        $env:CLAUDE_CONFIG_DIR = 'C:\left\alone'

        try {
            $logins = @(Get-SignInLogin -Claude (Join-Path $dir 'claude.cmd') -ConfigDir $extra)
            $after = $env:CLAUDE_CONFIG_DIR
        } finally { Remove-Item Env:CLAUDE_CONFIG_DIR -ErrorAction SilentlyContinue }

        $logins.Email | Should -Be @('me@example.com', $extra)
        $logins[0].Command | Should -Be 'claude-sign-in'
        $logins[1].SignedOut | Should -BeTrue
        $logins[1].Command | Should -Be "claude-sign-in --config-dir `"$extra`""
        $after | Should -Be 'C:\left\alone'
    }

    It 'gives a cswap whose --version fails as a problem with its fix, and still reads ~/.claude' {
        New-Stubs -Dir $dir -List '' -HomeStatus '{"loggedIn":true,"email":"me@example.com"}'
        Set-Content -LiteralPath (Join-Path $dir 'cswap.cmd') -Encoding Ascii -Value "@echo off`r`nexit /b 4"

        $logins = @(Get-SignInLogin -Cswap (Join-Path $dir 'cswap.cmd') -Claude (Join-Path $dir 'claude.cmd') -CswapMinVersion '1.7.0' -CswapFix 'fix-it')

        $logins.Email | Should -Be @('claude-swap', 'me@example.com')
        $logins[0].Problem | Should -BeLike 'could not read it: *cswap.cmd --version exited 4'
        $logins[0].Command | Should -Be 'fix-it'
    }

    It 'gives a cswap it could not read as a problem naming the command, and still reads the rest' {
        New-Stubs -Dir $dir -List '' -HomeStatus '{"loggedIn":true,"email":"me@example.com"}'
        Set-Content -LiteralPath (Join-Path $dir 'cswap.cmd') -Encoding Ascii -Value "@echo off`r`nexit /b 4"

        $logins = @(Get-SignInLogin -Cswap (Join-Path $dir 'cswap.cmd') -Claude (Join-Path $dir 'claude.cmd'))
        $due = @(Get-DueSignIn -Login $logins -Now (Get-LocalNoon '2026-12-18'))

        $logins.Email | Should -Be @('claude-swap', 'me@example.com')
        $due.Count | Should -Be 1
        $due[0].Reason | Should -BeLike 'could not read it: *cswap.cmd list --json exited 4'
        $due[0].Command | Should -Be 'cswap list'
    }

    It 'gives a folder it could not read as a problem, and still reads the others' {
        New-Stubs -Dir $dir -List '' -HomeStatus ''
        $good = Join-Path $dir 'good'
        New-Item -ItemType Directory -Force $good | Out-Null
        [IO.File]::WriteAllText((Join-Path $good 'status.json'), '{"loggedIn":true,"email":"good@example.com"}')

        $logins = @(Get-SignInLogin -Claude (Join-Path $dir 'claude.cmd') -ConfigDir $extra, $good)

        $logins.Email | Should -Be @('~/.claude', $extra, 'good@example.com')
        $logins[0].Problem | Should -Be 'could not read it: claude auth status --json printed nothing'
        $logins[0].Command | Should -Be 'claude-sign-in'
        $logins[1].SignedOut | Should -BeTrue
    }
}

Describe 'Find-SignInProgram' {

    BeforeAll {
        $onPath = Join-Path $TestDrive 'find\on-path'
        $localBin = Join-Path $TestDrive 'find\local-bin'
        New-Item -ItemType Directory -Force $onPath, $localBin | Out-Null
        [IO.File]::WriteAllText((Join-Path $onPath 'claude.cmd'), "@echo off`r`n")
        [IO.File]::WriteAllText((Join-Path $localBin 'claude.exe'), '')
        [IO.File]::WriteAllText((Join-Path $localBin 'cswap.exe'), '')
        $sys32 = Join-Path $env:SystemRoot 'System32'
    }

    It 'takes the claude on PATH over a stray one in ~\.local\bin' {
        $saved = $env:PATH
        $env:PATH = "$onPath;$sys32"
        try { $found = Find-SignInProgram -Name 'claude' -LocalBin $localBin } finally { $env:PATH = $saved }

        $found | Should -Be (Join-Path $onPath 'claude.cmd')
    }

    It 'falls back to ~\.local\bin when PATH has none' {
        $saved = $env:PATH
        $env:PATH = $sys32
        try { $found = Find-SignInProgram -Name 'cswap' -LocalBin $localBin } finally { $env:PATH = $saved }

        $found | Should -Be (Join-Path $localBin 'cswap.exe')
    }

    It 'is empty when there is none' {
        $saved = $env:PATH
        $env:PATH = $sys32
        try { $found = Find-SignInProgram -Name 'no-such-program' -LocalBin $localBin } finally { $env:PATH = $saved }

        $found | Should -Be ''
    }
}

Describe 'claude-sign-in.cmd' {

    BeforeAll {
        # Each run gets a PATH of the stub folder and System32 alone, and USERPROFILE a fixture
        # home, so the real claude and cswap are never run.
        $command = Join-Path $repo 'bin\claude-sign-in.cmd'
        $fixtureHome = Join-Path $TestDrive 'sign-in-home'
        $localStubs = Join-Path $fixtureHome '.local\bin'
        $pathStubs = Join-Path $TestDrive 'sign-in-path'
        New-Item -ItemType Directory -Force $localStubs, $pathStubs | Out-Null
        Set-Content -LiteralPath (Join-Path $pathStubs 'claude.cmd') -Encoding Ascii -Value "@echo off`r`necho claude %*^|%BROWSER%^|%CLAUDE_CONFIG_DIR%"
        Set-Content -LiteralPath (Join-Path $pathStubs 'cswap.cmd') -Encoding Ascii -Value "@echo off`r`necho cswap %*^|%BROWSER%^|%CLAUDE_CONFIG_DIR%`r`nexit /b 3"
        Set-Content -LiteralPath (Join-Path $localStubs 'claude.cmd') -Encoding Ascii -Value "@echo off`r`necho the stray claude"
        Set-Content -LiteralPath (Join-Path $localStubs 'cswap.cmd') -Encoding Ascii -Value "@echo off`r`necho local cswap %*"
        $inPrivate = Join-Path $repo 'bin\open-inprivate.cmd'
        $sys32 = Join-Path $env:SystemRoot 'System32'

        # The exit code decides, not stderr: under ErrorActionPreference Stop, as -CI runs, 5.1
        # turns the usage line the command writes there into a terminating error.
        function Invoke-SignIn {
            param([string]$Path = "$pathStubs;$sys32", [string[]]$Arguments = @(), [string]$CallerConfigDir = '')
            $ErrorActionPreference = 'Continue'
            $savedHome = $env:USERPROFILE
            $savedPath = $env:PATH
            $env:USERPROFILE = $fixtureHome
            $env:PATH = $Path
            if ($CallerConfigDir) { $env:CLAUDE_CONFIG_DIR = $CallerConfigDir } else { Remove-Item Env:CLAUDE_CONFIG_DIR -ErrorAction SilentlyContinue }
            try {
                $out = & $command @Arguments 2>&1 | ForEach-Object { "$_" }
                [pscustomobject]@{ Out = ($out -join "`n"); Exit = $LASTEXITCODE }
            } finally {
                $env:USERPROFILE = $savedHome
                $env:PATH = $savedPath
                Remove-Item Env:CLAUDE_CONFIG_DIR -ErrorAction SilentlyContinue
            }
        }
    }

    It 'runs the claude on PATH, not a stray one in ~\.local\bin' {
        $run = Invoke-SignIn

        $run.Out | Should -Be "claude auth login|$inPrivate|"
    }

    It 'finds cswap in ~\.local\bin when PATH has none' {
        (Invoke-SignIn -Path $sys32 -Arguments 2).Out | Should -Be 'local cswap login 2 --browser'
    }

    It 'signs ~/.claude in, with the InPrivate browser' {
        $run = Invoke-SignIn

        $run.Out | Should -Be "claude auth login|$inPrivate|"
        $run.Exit | Should -Be 0
    }

    It 'signs a cswap account in through --browser, passing its exit on' {
        $run = Invoke-SignIn -Arguments 2

        $run.Out | Should -Be "cswap login 2 --browser|$inPrivate|"
        $run.Exit | Should -Be 3
    }

    It 'signs ~/.claude and cswap accounts in whatever CLAUDE_CONFIG_DIR the shell has set, as the check reads them' {
        (Invoke-SignIn -CallerConfigDir 'C:\route').Out | Should -Be "claude auth login|$inPrivate|"
        (Invoke-SignIn -CallerConfigDir 'C:\route' -Arguments 2).Out | Should -Be "cswap login 2 --browser|$inPrivate|"
    }

    It 'signs another config folder in, a space in its path included' {
        (Invoke-SignIn -Arguments '--config-dir', 'C:\Users\me\.claude extra').Out | Should -Be "claude auth login|$inPrivate|C:\Users\me\.claude extra"
    }

    It 'refuses --config-dir without a folder' {
        $run = Invoke-SignIn -Arguments '--config-dir'

        $run.Out | Should -Match 'usage: claude-sign-in'
        $run.Exit | Should -Be 2
    }

    It 'leaves BROWSER, CLAUDE_CONFIG_DIR and PATH as they were in the shell that called it' {
        $savedHome = $env:USERPROFILE
        $savedPath = $env:PATH
        $env:USERPROFILE = $fixtureHome
        $env:PATH = "$pathStubs;$sys32"
        try {
            $out = cmd.exe /d /v:on /c "set `"BROWSER=caller-browser`" & set `"CLAUDE_CONFIG_DIR=C:\caller`" & call `"$command`" --config-dir C:\x >nul & call `"$command`" 2 >nul & echo !BROWSER!^|!CLAUDE_CONFIG_DIR!^|!PATH!"
        } finally {
            $env:USERPROFILE = $savedHome
            $env:PATH = $savedPath
        }

        $out | Should -Be "caller-browser|C:\caller|$pathStubs;$sys32"
    }

    It 'keeps a ! in its own path when the calling shell has delayed expansion on' {
        # Run from a folder whose name has a !, so cmd's own command line has none to lose; .\
        # because NoDefaultCurrentDirectoryInExePath, which agent shells set, stops cmd looking there.
        $bangBin = Join-Path $TestDrive 'bang!bin'
        New-Item -ItemType Directory -Force $bangBin | Out-Null
        Copy-Item -LiteralPath $command, $inPrivate -Destination $bangBin
        $savedHome = $env:USERPROFILE
        $savedPath = $env:PATH
        $env:USERPROFILE = $fixtureHome
        $env:PATH = "$pathStubs;$sys32"
        Push-Location -LiteralPath $bangBin
        try {
            $out = cmd.exe /d /v:on /c '.\claude-sign-in.cmd'
        } finally {
            Pop-Location
            $env:USERPROFILE = $savedHome
            $env:PATH = $savedPath
        }

        $out | Should -Be ('claude auth login|{0}|' -f (Join-Path $bangBin 'open-inprivate.cmd'))
    }
}
