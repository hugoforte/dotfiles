# The command the "Claude Swap Auto" scheduled task runs (install-cswap-task.ps1), built here so
# it can be tested. Dot-source it.
#
# Each tick runs one `cswap auto --once --json`, as the Mac's LaunchAgent does
# (macos/install-cswap-agent.sh): a fresh process each minute picks up an upgraded claude-swap,
# and cswap keeps its usage readings and backoff on disk, so ticks behave as one loop. The tick
# first moves a log over 1 MB to cswap-auto.log.1, replacing the one before, so the log stays near
# 1 MB plus one older log. A log that starts with the UTF-16 byte order mark, as one written by the
# task's earlier `>>` loop does, is moved whatever its size, so no log mixes two encodings. Output is appended as UTF-8 without a byte order mark, one JSON event a
# line, readable by jq; PowerShell's own redirection would write UTF-16.

# The version `cswap --version` prints ("cswap 1.3.0"): its first word that starts with a digit,
# or nothing when there is none, as when the tool is broken and prints only a traceback.
function Get-CswapVersion {
    param([AllowNull()][AllowEmptyString()][string]$VersionOutput)

    if (-not $VersionOutput) { return $null }
    $word = @($VersionOutput -split '\s+' | Where-Object { $_ -match '^v?\d' } | Select-Object -First 1)
    if (-not $word) { return $null }
    return ($word[0] -replace '^v', '')
}

# A PowerShell string literal: in single quotes, which the task's -Command "..." argument allows.
function ConvertTo-SingleQuoted {
    param([Parameter(Mandatory)][string]$Text)
    return "'" + ($Text -replace "'", "''") + "'"
}

# One tick, as PowerShell source with no double quote in it. The placeholders are in angle
# brackets, which no Windows path contains.
function Get-CswapTickCommand {
    param(
        [Parameter(Mandatory)][string]$Cswap,
        [Parameter(Mandatory)][string]$Log
    )

    $template = '$log = <LOG>; $dir = Split-Path -Parent $log; ' +
        'if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }; ' +
        'if ((Test-Path -LiteralPath $log) -and (((Get-Item -LiteralPath $log).Length -gt 1MB) -or ((@(Get-Content -LiteralPath $log -Encoding Byte -TotalCount 2) -join '','') -eq ''255,254''))) { Move-Item -LiteralPath $log -Destination ($log + ''.1'') -Force }; ' +
        '$out = @(try { & <CSWAP> auto --once --json 2>&1 } catch { $_ }) | ForEach-Object { [string]$_ + [Environment]::NewLine }; ' +
        '[IO.File]::AppendAllText($log, ($out -join ''''))'

    return $template.Replace('<LOG>', (ConvertTo-SingleQuoted $Log)).Replace('<CSWAP>', (ConvertTo-SingleQuoted $Cswap))
}

# The task's whole command: a tick, then a minute's wait, until the task stops.
function Get-CswapLoopCommand {
    param(
        [Parameter(Mandatory)][string]$Cswap,
        [Parameter(Mandatory)][string]$Log
    )

    return 'while ($true) { ' + (Get-CswapTickCommand -Cswap $Cswap -Log $Log) + '; Start-Sleep 60 }'
}
