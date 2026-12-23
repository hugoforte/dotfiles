# Runs a native command and judges it by its exit code. Under $ErrorActionPreference = 'Stop',
# Windows PowerShell 5.1 turns any line a native command writes to stderr into a terminating
# error - and git writes its progress there - so the preference is relaxed for this call only.
#
#   $pull = Invoke-Native git -C $repo pull --ff-only
#   if (-not $pull.Ok) { ... $pull.Output ... }
#
# Output is stdout and stderr together, in the order they arrived, for a message; StdOut is stdout
# alone, for a caller that parses the command's answer while it logs to stderr (gh with GH_DEBUG).
#
# No param block, on purpose: a declared parameter would capture the command's own flags, so
# `git -C <path>` would bind -C to it. PowerShell still consumes a bare `--` before the
# command sees it, so a caller that needs one passes it quoted: '--'.
function Invoke-Native {
    $command = $args[0]
    # @(...) because a lone argument would otherwise be a string, which @splatting passes a
    # character at a time.
    $arguments = @($args | Select-Object -Skip 1)
    # Application only: a function, alias or script sets no $LASTEXITCODE, so the verdict would
    # be whatever the previous native command left behind.
    if (-not (Get-Command $command -CommandType Application -ErrorAction SilentlyContinue)) {
        return [pscustomobject]@{ Ok = $false; ExitCode = $null; Output = "$command is not a program on PATH"; StdOut = '' }
    }
    $ErrorActionPreference = "Continue"
    # A stderr line arrives as an ErrorRecord, which Out-String would render with its position
    # and category; the line itself is what is worth keeping. Its type is also what tells it from
    # a stdout line.
    $stdout = New-Object System.Collections.Generic.List[string]
    $lines = & $command @arguments 2>&1 | ForEach-Object {
        if ($_ -isnot [System.Management.Automation.ErrorRecord]) { $stdout.Add("$_") }
        "$_"
    }
    $exitCode = $LASTEXITCODE
    return [pscustomobject]@{
        Ok       = ($exitCode -eq 0)
        ExitCode = $exitCode
        Output   = ($lines -join "`n").Trim()
        StdOut   = ($stdout -join "`n").Trim()
    }
}

# Invoke-Native for a command that may never answer, such as a lookup on a network that drops
# packets: one still running after Seconds is stopped, with every process it started, and is not Ok.
# The result has Invoke-Native's shape, except that Output is stdout and then stderr. The arguments
# are joined with spaces and not quoted, so none may hold a space.
function Invoke-NativeWithin {
    param(
        [Parameter(Mandatory)][int]$Seconds,
        [Parameter(Mandatory)][string]$Command,
        [Parameter(Mandatory)][string[]]$Arguments
    )

    $program = Get-Command $Command -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $program) {
        return [pscustomobject]@{ Ok = $false; ExitCode = $null; Output = "$Command is not a program on PATH"; StdOut = '' }
    }
    # Files, not pipes: a pipe stays open while any process the command started holds it.
    $outFile = [IO.Path]::GetTempFileName()
    $errFile = [IO.Path]::GetTempFileName()
    try {
        $process = Start-Process -FilePath $program.Source -ArgumentList $Arguments -NoNewWindow -PassThru `
            -RedirectStandardOutput $outFile -RedirectStandardError $errFile
        # Without a handle taken while it runs, 5.1 has no ExitCode once it has exited.
        $null = $process.Handle
        if (-not $process.WaitForExit($Seconds * 1000)) {
            $null = Invoke-Native taskkill /T /F /PID $process.Id
            return [pscustomobject]@{ Ok = $false; ExitCode = $null; Output = "$Command gave no answer in $Seconds seconds"; StdOut = '' }
        }
        $stdout = "$(Get-Content -LiteralPath $outFile -Raw -Encoding UTF8)".Trim()
        $stderr = "$(Get-Content -LiteralPath $errFile -Raw -Encoding UTF8)".Trim()
        return [pscustomobject]@{
            Ok       = ($process.ExitCode -eq 0)
            ExitCode = $process.ExitCode
            Output   = "$stdout`n$stderr".Trim()
            StdOut   = $stdout
        }
    } finally {
        Remove-Item -LiteralPath $outFile, $errFile -Force -ErrorAction SilentlyContinue
    }
}
