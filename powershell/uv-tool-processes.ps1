# The processes running from a uv tool's environment on this machine, which a reinstall would
# replace under them (Select-UvToolProcesses in tool-selection.ps1 does the matching). Throws when
# `uv tool dir` fails, so a caller can refuse to reinstall rather than assume nothing is running.
# Dot-source it after native.ps1 and tool-selection.ps1.

function Get-UvToolProcesses {
    param([Parameter(Mandatory)][string]$Id)

    $dir = Invoke-Native uv tool dir
    if (-not $dir.Ok) { throw "uv tool dir failed, so whether $Id is running is unknown: $($dir.Output)" }
    return @(Select-UvToolProcesses -ToolDir $dir.StdOut -Id $Id -Processes @(Get-CimInstance Win32_Process))
}
