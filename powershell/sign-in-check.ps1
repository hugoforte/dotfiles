# The daily "sign-ins due" check: which Claude Code logins on this machine end within five days or
# have a failed refresh, and one grouped phone push naming each with the command that signs it in
# again. A Claude login lives about 30 days from its browser sign-in, whatever its refreshes do, so
# the push comes before it ends. The sync runs it (sync.ps1); check-sign-ins.ps1 runs it by hand.
# macos/check-sign-ins.sh is the Mac's twin. Dot-source it.
#
# The logins it reads: every account `cswap list --json` lists, the login in
# ~/.claude when it is not one of those, and every extra Claude config folder an overlay names
# (ai/claude/config-dirs, machines/<KEY>.config-dirs), each through `claude auth status --json`.
# It only reads: it never signs anything in or out.
#
# The push goes to the ntfy topic an overlay's ai/claude/sign-in-alerts names, with a token from
# the skill secrets, at most once a day and not before 08:00. Nothing it sends carries a token or a
# sign-in link.

$SignInWarnDays = 5
$SignInPushNotBefore = 8

# A timestamp as an instant, or $null for none.
function ConvertTo-SignInInstant {
    param([AllowNull()]$Value)

    if ($null -eq $Value -or "$Value" -eq '') { return $null }
    if ($Value -is [DateTime]) { return [DateTimeOffset]::new($Value.ToUniversalTime()) }
    $styles = [Globalization.DateTimeStyles]::AssumeUniversal
    return [DateTimeOffset]::Parse("$Value", [Globalization.CultureInfo]::InvariantCulture, $styles)
}

# Text as JSON, or a throw naming what printed it. The parser's own message is not passed on, since
# it quotes the text.
function ConvertFrom-SignInJson {
    param([AllowEmptyString()][string]$Json, [Parameter(Mandatory)][string]$Source)

    if (-not $Json.Trim()) { throw "$Source printed nothing" }
    try { return ($Json | ConvertFrom-Json) } catch { throw "$Source printed something other than JSON" }
}

# The accounts `cswap list --json` lists, one login each, disabled ones included: an account held
# out of rotation is still one its owner signs in to. An account with no stored login
# (`no_credentials`) needs a sign-in too. Command is filled in by the caller.
function ConvertFrom-CswapAccountList {
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Json)

    $data = ConvertFrom-SignInJson -Json $Json -Source 'cswap list --json'
    if (-not $data -or -not $data.PSObject.Properties['accounts']) {
        throw "cswap list --json printed no accounts list"
    }
    foreach ($account in @($data.accounts)) {
        $ends = Read-SignInEnd $account.loginExpiresAt
        [pscustomobject]@{
            Number        = [int]$account.number
            Email         = "$($account.email)"
            EndsAt        = $ends.At
            RefreshFailed = ("$($account.usageStatus)" -eq 'relogin_required')
            SignedOut     = $false
            Problem       = if ("$($account.usageStatus)" -eq 'no_credentials') { 'no stored login' } else { $ends.Problem }
        }
    }
}

# An end date as { At; Problem }: one that does not parse is a problem of that login alone.
function Read-SignInEnd {
    param([AllowNull()]$Value)

    try { [pscustomobject]@{ At = (ConvertTo-SignInInstant $Value); Problem = $null } }
    catch { [pscustomobject]@{ At = $null; Problem = 'unreadable end date' } }
}

# The login one Claude config folder holds, from `claude auth status --json`.
function ConvertFrom-ClaudeAuthStatus {
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Json)

    $data = ConvertFrom-SignInJson -Json $Json -Source 'claude auth status --json'
    if (-not $data -or -not $data.PSObject.Properties['loggedIn']) {
        throw "claude auth status --json printed no loggedIn field"
    }
    $ends = Read-SignInEnd $data.loginExpiresAt
    [pscustomobject]@{
        Email         = "$($data.email)"
        EndsAt        = $ends.At
        RefreshFailed = $false
        SignedOut     = ($data.loggedIn -ne $true)
        Problem       = $ends.Problem
    }
}

# The folders an overlay's config-dirs files name, as ai/install.sh reads them: one absolute or
# ~/ path a line, # starting a comment; any other line is skipped here, since install warns of it,
# and so is ~/.claude itself, which the check reads anyway.
function Get-ClaudeConfigDirFromFile {
    param(
        [AllowEmptyCollection()][string[]]$Path = @(),
        [Parameter(Mandatory)][string]$HomePath
    )

    $seen = @{ ([IO.Path]::GetFullPath((Join-Path $HomePath '.claude')).TrimEnd('\', '/').ToLowerInvariant()) = $true }
    foreach ($file in $Path) {
        if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { continue }
        foreach ($raw in [IO.File]::ReadAllLines($file)) {
            $line = ($raw -replace '\s+#.*$', '').Trim()
            if (-not $line -or $line.StartsWith('#')) { continue }
            if ($line -match '^~[\\/]') { $line = Join-Path $HomePath $line.Substring(2) }
            # Git Bash's /c/... form, which ai/install.sh takes there.
            if ($line -match '^/([A-Za-z])(/.*)?$') { $line = "$($Matches[1].ToUpperInvariant()):$(if ($Matches[2]) { $Matches[2] } else { '/' })" }
            if (-not [IO.Path]::IsPathRooted($line) -or $line -match '^[\\/][^\\/]') { continue }
            $full = [IO.Path]::GetFullPath($line).TrimEnd('\', '/')
            if (-not $seen.ContainsKey($full.ToLowerInvariant())) {
                $seen[$full.ToLowerInvariant()] = $true
                $full
            }
        }
    }
}

# What an overlay's ai/claude/sign-in-alerts says, as key=value lines (# starts a comment):
#   url        the ntfy topic's https address
#   secrets    the secrets file under ~/.agent-secrets that holds the token
#   token-key  the token's name in that file
function Read-SignInAlertConfig {
    param([Parameter(Mandatory)][string]$Path)

    $values = @{}
    foreach ($raw in [IO.File]::ReadAllLines($Path)) {
        $line = $raw.Trim()
        if (-not $line -or $line.StartsWith('#')) { continue }
        $at = $line.IndexOf('=')
        if ($at -lt 1) { throw "${Path}: '$line' is not key=value" }
        $values[$line.Substring(0, $at).Trim()] = $line.Substring($at + 1).Trim()
    }
    foreach ($key in 'url', 'secrets', 'token-key') {
        if (-not $values[$key]) { throw "${Path}: no $key" }
    }
    if ($values['url'] -notmatch '^https://[^/\s]+/[A-Za-z0-9_-]{1,64}$') {
        throw "${Path}: url '$($values['url'])' is not https://<host>/<ntfy topic>"
    }
    if ($values['secrets'] -match '(^|[\\/])\.\.([\\/]|$)' -or [IO.Path]::IsPathRooted($values['secrets'])) {
        throw "${Path}: secrets '$($values['secrets'])' is not a path under ~/.agent-secrets"
    }
    [pscustomobject]@{ Url = $values['url']; Secrets = $values['secrets']; TokenKey = $values['token-key'] }
}

# One value from a KEY=value secrets file, or $null when it has none.
function Read-SignInSecret {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Key)

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $null }
    foreach ($raw in [IO.File]::ReadAllLines($Path)) {
        $line = $raw.Trim()
        if ($line.StartsWith("$Key=")) { return $line.Substring($Key.Length + 1).Trim().Trim('"', "'") }
    }
    return $null
}

# Why a login needs signing in again, or $null when it does not yet: a failed refresh, being
# signed out, or an end within WarnDays days, counted in this machine's calendar days.
function Get-SignInReason {
    param(
        [Parameter(Mandatory)]$Login,
        [Parameter(Mandatory)][DateTimeOffset]$Now,
        [int]$WarnDays = $SignInWarnDays
    )

    if ($Login.PSObject.Properties['Problem'] -and $Login.Problem) { return $Login.Problem }
    if ($Login.SignedOut) { return 'not signed in' }
    if ($Login.RefreshFailed) { return 'refresh failed' }
    if ($null -eq $Login.EndsAt) { return $null }
    $endDay = $Login.EndsAt.ToLocalTime().Date
    $days = ($endDay - $Now.ToLocalTime().Date).Days
    $date = $endDay.ToString('yyyy-MM-dd')
    if ($Login.EndsAt -le $Now) { return "ended $date" }
    if ($days -gt $WarnDays) { return $null }
    $when = switch ($days) { 0 { 'today' } 1 { 'tomorrow' } default { "in $days days" } }
    return "ends $date ($when)"
}

# Every login with its reason, the due ones only unless -All.
function Get-DueSignIn {
    param(
        [AllowEmptyCollection()][object[]]$Login = @(),
        [Parameter(Mandatory)][DateTimeOffset]$Now,
        [int]$WarnDays = $SignInWarnDays,
        [switch]$All
    )

    foreach ($entry in $Login) {
        $reason = Get-SignInReason -Login $entry -Now $Now -WarnDays $WarnDays
        if (-not $reason -and $All) {
            $reason = if ($entry.EndsAt) { "ends $($entry.EndsAt.ToLocalTime().ToString('yyyy-MM-dd'))" } else { 'no end date' }
        }
        if ($reason) { $entry | Select-Object *, @{ Name = 'Reason'; Expression = { $reason } } }
    }
}

# The push: a title naming the machine, and one line a login with the machine, the account, why,
# and the command to run at that machine.
function Format-SignInPush {
    param(
        [Parameter(Mandatory)][string]$Box,
        [AllowEmptyCollection()][object[]]$Due = @(),
        [switch]$Test
    )

    $title = if ($Test) { "Sign-in check test on $Box" } else { "Sign-ins due on $Box" }
    $lines = foreach ($entry in $Due) { "${Box}: $($entry.Email), $($entry.Reason). Run: $($entry.Command)" }
    if (-not $lines) { $lines = @("${Box}: no Claude logins found") }
    [pscustomobject]@{ Title = $title; Body = ($lines -join "`n") }
}

# Whether today's push is still to send: not before NotBefore o'clock, and not when one was sent
# today already (LastPush, a yyyy-MM-dd local date).
function Test-SignInPushDue {
    param(
        [AllowNull()][AllowEmptyString()][string]$LastPush,
        [Parameter(Mandatory)][DateTimeOffset]$Now,
        [int]$NotBefore = $SignInPushNotBefore
    )

    $local = $Now.ToLocalTime()
    if ($local.Hour -lt $NotBefore) { return $false }
    return ($LastPush -ne $local.ToString('yyyy-MM-dd'))
}

# Posts one push to ntfy: the token in the Authorization header only.
function Send-SignInPush {
    param([Parameter(Mandatory)][string]$Url, [Parameter(Mandatory)][string]$Token, [Parameter(Mandatory)]$Push)

    $headers = @{ Authorization = "Bearer $Token"; Title = $Push.Title; Priority = '4'; Tags = 'key' }
    Invoke-RestMethod -Method Post -Uri $Url -Headers $headers -Body ([Text.Encoding]::UTF8.GetBytes($Push.Body)) `
        -ContentType 'text/plain; charset=utf-8' -TimeoutSec 15 | Out-Null
}

# Runs a program with CLAUDE_CONFIG_DIR set for it alone, or unset when ConfigDir is empty, and
# returns its standard output. An exit code outside AllowedExit throws, naming the command:
# `claude auth status` exits 1 for a folder that is not signed in, and still prints its JSON.
function Invoke-SignInRead {
    param(
        [Parameter(Mandatory)][string]$Program,
        [Parameter(Mandatory)][string[]]$Arguments,
        [AllowEmptyString()][string]$ConfigDir = '',
        [int[]]$AllowedExit = @(0)
    )

    $saved = $env:CLAUDE_CONFIG_DIR
    try {
        if ($ConfigDir) { $env:CLAUDE_CONFIG_DIR = $ConfigDir } else { Remove-Item Env:CLAUDE_CONFIG_DIR -ErrorAction SilentlyContinue }
        $ErrorActionPreference = 'Continue'
        $out = & $Program @Arguments 2> $null
        $code = $LASTEXITCODE
    } finally {
        if ($null -eq $saved) { Remove-Item Env:CLAUDE_CONFIG_DIR -ErrorAction SilentlyContinue } else { $env:CLAUDE_CONFIG_DIR = $saved }
    }
    if ($AllowedExit -notcontains $code) { throw "$Program $($Arguments -join ' ') exited $code" }
    return (@($out) -join "`n")
}

# A login that could not be read, as a problem of its own, so the push names it rather than the
# whole check failing on it.
function New-SignInReadProblem {
    param([Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][string]$Why, [Parameter(Mandatory)][string]$Command)

    [pscustomobject]@{
        Email = $Name; EndsAt = $null; RefreshFailed = $false; SignedOut = $false
        Problem = "could not read it: $Why"; Command = $Command
    }
}

# Every login on this machine, each with the command that signs it in again here. Cswap and
# Claude are the programs' paths, or empty when the machine lacks one. A cswap older than
# CswapMinVersion is not read, since its accounts' fields and `cswap login` may be missing: it
# comes back as a problem of its own, with CswapFix as its command, so the push says so. A read
# that fails comes back as a problem too, and the other logins are still read.
function Get-SignInLogin {
    param(
        [AllowEmptyString()][string]$Cswap = '',
        [AllowEmptyString()][string]$Claude = '',
        [AllowEmptyCollection()][string[]]$ConfigDir = @(),
        [AllowEmptyString()][string]$CswapMinVersion = '',
        [string]$CswapFix = 'dotfiles-tools'
    )

    $emails = @{}
    if ($Cswap) {
        $version = $null
        $versionProblem = $null
        if ($CswapMinVersion) {
            try { $version = Get-CswapVersion -VersionOutput (Invoke-SignInRead -Program $Cswap -Arguments '--version' -AllowedExit 0, 1, 2) }
            catch { $versionProblem = $_.Exception.Message }
        }
        if ($versionProblem) {
            New-SignInReadProblem -Name 'claude-swap' -Why $versionProblem -Command $CswapFix
        } elseif ($CswapMinVersion -and -not (Test-UvToolCurrent -Installed $version -MinVersion $CswapMinVersion)) {
            $shown = if ($version) { $version } else { 'of unknown version' }
            [pscustomobject]@{
                Email = 'claude-swap'; EndsAt = $null; RefreshFailed = $false; SignedOut = $false
                Problem = "cswap too old: $shown < $CswapMinVersion, so its accounts were not read"; Command = $CswapFix
            }
        } else {
            $accounts = try {
                @(ConvertFrom-CswapAccountList (Invoke-SignInRead -Program $Cswap -Arguments 'list', '--json'))
            } catch {
                New-SignInReadProblem -Name 'claude-swap' -Why $_.Exception.Message -Command 'cswap list'
            }
            foreach ($account in @($accounts)) {
                if ($account.PSObject.Properties['Command']) { $account; continue }
                $emails[$account.Email.ToLowerInvariant()] = $true
                $account | Add-Member -NotePropertyName Command -NotePropertyValue "claude-sign-in $($account.Number)" -PassThru
            }
        }
    }
    if (-not $Claude) { return }
    $read = {
        param($dir, $name, $command)
        try {
            $login = ConvertFrom-ClaudeAuthStatus (Invoke-SignInRead -Program $Claude -Arguments 'auth', 'status', '--json' -ConfigDir $dir -AllowedExit 0, 1)
            if (-not $login.Email) { $login.Email = $name }
            $login | Add-Member -NotePropertyName Command -NotePropertyValue $command -PassThru
        } catch {
            New-SignInReadProblem -Name $name -Why $_.Exception.Message -Command $command
        }
    }
    $homeLogin = & $read '' '~/.claude' 'claude-sign-in'
    if (-not ($homeLogin.Email -and $emails.ContainsKey($homeLogin.Email.ToLowerInvariant()))) { $homeLogin }
    foreach ($dir in $ConfigDir) {
        & $read $dir $dir "claude-sign-in --config-dir `"$dir`""
    }
}

# The whole check. Reads the logins, and pushes the due ones when today's push is still to send,
# then records the day in StatePath. -Test pushes now, every login, and records nothing; -DryRun
# sends nothing and records nothing. Returns { Lines; Pushed; Due }: Lines is what to log.
function Invoke-SignInCheck {
    param(
        [Parameter(Mandatory)][string]$Box,
        [Parameter(Mandatory)][DateTimeOffset]$Now,
        [Parameter(Mandatory)][string]$StatePath,
        [AllowEmptyCollection()][object[]]$Login = @(),
        [AllowNull()]$AlertConfig,
        [Parameter(Mandatory)][string]$SecretsHome,
        [scriptblock]$Send = { param($Url, $Token, $Push) Send-SignInPush -Url $Url -Token $Token -Push $Push },
        [switch]$Test,
        [switch]$DryRun
    )

    $lines = New-Object System.Collections.Generic.List[string]
    $due = @(Get-DueSignIn -Login $Login -Now $Now -All:$Test)
    foreach ($entry in @(Get-DueSignIn -Login $Login -Now $Now -All)) {
        $lines.Add("sign-in $($entry.Email): $($entry.Reason)")
    }
    $result = { param($pushed) [pscustomobject]@{ Lines = $lines.ToArray(); Pushed = $pushed; Due = $due } }

    if (-not $Test -and -not $due) { $lines.Add('no sign-ins due'); return (& $result $false) }
    $state = $null
    if (Test-Path -LiteralPath $StatePath -PathType Leaf) {
        try { $state = Get-Content -LiteralPath $StatePath -Raw -Encoding UTF8 | ConvertFrom-Json }
        catch { $lines.Add("$StatePath was unreadable and starts again") }
    }
    $lastPush = if ($state) { "$($state.lastPush)" } else { '' }
    if (-not $Test -and -not (Test-SignInPushDue -LastPush $lastPush -Now $Now)) {
        $lines.Add("sign-ins due; today's push already sent, or it is before $($SignInPushNotBefore):00")
        return (& $result $false)
    }

    $push = Format-SignInPush -Box $Box -Due $due -Test:$Test
    if ($DryRun) {
        $lines.Add("would push: $($push.Title)")
        foreach ($line in $push.Body -split "`n") { $lines.Add("  $line") }
        return (& $result $false)
    }
    if (-not $AlertConfig) {
        $lines.Add('no push: no overlay ships ai/claude/sign-in-alerts')
        return (& $result $false)
    }
    $secretsPath = Join-Path $SecretsHome $AlertConfig.Secrets
    $token = Read-SignInSecret -Path $secretsPath -Key $AlertConfig.TokenKey
    if ("$token" -cnotmatch '^tk_[a-z0-9]{29}$') {
        $lines.Add("no push: no ntfy token $($AlertConfig.TokenKey) in $secretsPath")
        return (& $result $false)
    }
    try {
        & $Send $AlertConfig.Url $token $push
    } catch {
        $lines.Add("no push: $($AlertConfig.Url) answered $($_.Exception.Message)")
        return (& $result $false)
    } finally {
        $token = $null
    }
    $lines.Add("pushed: $($push.Title)")
    if (-not $Test) {
        $dir = Split-Path -Parent $StatePath
        if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
        $json = [pscustomobject]@{ lastPush = $Now.ToLocalTime().ToString('yyyy-MM-dd') } | ConvertTo-Json
        [IO.File]::WriteAllText($StatePath, $json, (New-Object Text.UTF8Encoding $false))
    }
    return (& $result $true)
}

# The program a shell runs for Name: the first on PATH, as Claude Code is installed through npm
# here; else the copy in LocalBin (~\.local\bin, where uv puts cswap), which a sync's PATH may
# lack; empty when there is none. A stray claude.exe in ~\.local\bin from Claude Code's own
# installer can be months older than the npm one, and too old to print loginExpiresAt.
function Find-SignInProgram {
    param(
        [Parameter(Mandatory)][string]$Name,
        [string]$LocalBin = (Join-Path $env:USERPROFILE '.local\bin')
    )

    $found = Get-Command $Name -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($found) { return $found.Source }
    $local = Join-Path $LocalBin "$Name.exe"
    if (Test-Path -LiteralPath $local -PathType Leaf) { return $local }
    return ''
}

# Invoke-SignInCheck on this machine: its cswap and claude, the overlays' config folders and
# alert config, ~/.agent-secrets, and the state in %LOCALAPPDATA%\dotfiles. Needs overlays.ps1.
function Invoke-SignInCheckHere {
    param(
        [Parameter(Mandatory)][string]$RepoPath,
        [switch]$Test,
        [switch]$DryRun
    )

    . (Join-Path $PSScriptRoot 'cswap-task.ps1')
    . (Join-Path $PSScriptRoot 'tool-selection.ps1')
    $set = Get-Overlays -RepoPath $RepoPath
    $configFiles = @(Get-OverlaySource -Set $set -Path 'ai/claude/config-dirs') + @(Get-OverlaySource -Set $set -Path 'machines/{KEY}.config-dirs')
    $dirs = @(Get-ClaudeConfigDirFromFile -Path $configFiles -HomePath $env:USERPROFILE)
    $alertFile = @(Get-OverlaySource -Set $set -Path 'ai/claude/sign-in-alerts')
    $alert = if ($alertFile) { Read-SignInAlertConfig -Path $alertFile[0] } else { $null }
    $minVersion = ((Import-PowerShellDataFile (Join-Path $PSScriptRoot 'tools.psd1')).Tools | Where-Object { $_.Id -eq 'claude-swap' }).MinVersion
    $fix = 'powershell -File "{0}"' -f (Join-Path $RepoPath 'powershell\install-cswap-task.ps1')
    $logins = @(Get-SignInLogin -Cswap (Find-SignInProgram 'cswap') -Claude (Find-SignInProgram 'claude') -ConfigDir $dirs `
        -CswapMinVersion $minVersion -CswapFix $fix)

    Invoke-SignInCheck -Box $env:COMPUTERNAME -Now ([DateTimeOffset]::Now) -Login $logins -AlertConfig $alert `
        -StatePath (Join-Path $env:LOCALAPPDATA 'dotfiles\sign-in-check.json') `
        -SecretsHome (Join-Path $env:USERPROFILE '.agent-secrets') -Test:$Test -DryRun:$DryRun
}
