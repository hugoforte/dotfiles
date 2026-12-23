# A phone push through ntfy, for the two that send one: the "sign-ins due" check (sign-in-check.ps1)
# and the app upgrades (app-upgrade-push.ps1). Both go to the topic an overlay's
# ai/claude/sign-in-alerts names, with a token from the skill secrets, and nothing sent or logged
# carries the token. ai/helpers/phone-push.sh is the Mac's twin. Dot-source it.
#
# A push is { Title; Body; Priority; Tags }, the last two as ntfy takes them.

# The hour, machine time, before which no push goes.
$PhonePushNotBefore = 8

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

# The alert config of the overlays in Set (Get-Overlays), or $null when none ships one. Needs
# overlays.ps1.
function Get-SignInAlertConfig {
    param([Parameter(Mandatory)]$Set)

    $file = @(Get-OverlaySource -Set $Set -Path 'ai/claude/sign-in-alerts')
    if ($file) { Read-SignInAlertConfig -Path $file[0] } else { $null }
}

# One value from a KEY=value secrets file, or $null when it has none.
function Read-SecretValue {
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Key)

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $null }
    foreach ($raw in [IO.File]::ReadAllLines($Path)) {
        $line = $raw.Trim()
        if ($line.StartsWith("$Key=")) { return $line.Substring($Key.Length + 1).Trim().Trim('"', "'") }
    }
    return $null
}

# Posts one push to ntfy: the token in the Authorization header only.
function Send-PhonePush {
    param([Parameter(Mandatory)][string]$Url, [Parameter(Mandatory)][string]$Token, [Parameter(Mandatory)]$Push)

    $headers = @{ Authorization = "Bearer $Token"; Title = $Push.Title; Priority = $Push.Priority; Tags = $Push.Tags }
    Invoke-RestMethod -Method Post -Uri $Url -Headers $headers -Body ([Text.Encoding]::UTF8.GetBytes($Push.Body)) `
        -ContentType 'text/plain; charset=utf-8' -TimeoutSec 15 | Out-Null
}

# Sends a push through Send, or with -DryRun only says what it would send. Returns { Sent; Lines }:
# Lines is what to log. A push that cannot go is a line saying why, not an error, and the caller
# records a push only when Sent.
function Publish-PhonePush {
    param(
        [Parameter(Mandatory)]$Push,
        [AllowNull()]$AlertConfig,
        [Parameter(Mandatory)][string]$SecretsHome,
        [scriptblock]$Send = { param($Url, $Token, $Push) Send-PhonePush -Url $Url -Token $Token -Push $Push },
        [switch]$DryRun
    )

    $answer = { param([bool]$Sent, [string[]]$Lines) [pscustomobject]@{ Sent = $Sent; Lines = $Lines } }
    if ($DryRun) {
        return (& $answer $false (@("would push: $($Push.Title)") + @($Push.Body -split "`n" | ForEach-Object { "  $_" })))
    }
    if (-not $AlertConfig) { return (& $answer $false 'no push: no overlay ships ai/claude/sign-in-alerts') }
    $secretsPath = Join-Path $SecretsHome $AlertConfig.Secrets
    $token = Read-SecretValue -Path $secretsPath -Key $AlertConfig.TokenKey
    if ("$token" -cnotmatch '^tk_[a-z0-9]{29}$') {
        return (& $answer $false "no push: no ntfy token $($AlertConfig.TokenKey) in $secretsPath")
    }
    try {
        & $Send $AlertConfig.Url $token $Push | Out-Null
    } catch {
        return (& $answer $false "no push: $($AlertConfig.Url) answered $($_.Exception.Message)")
    } finally {
        $token = $null
    }
    return (& $answer $true "pushed: $($Push.Title)")
}
