# The arguments a script passes to its own elevated copy, built from its bound parameters.

# One string of arguments for a "& '<script>' <arguments>" command line. A switch that is on goes
# over bare, one that is off not at all: "-Name True" would hand "True" to the first positional
# parameter. Any other value goes in single quotes, its own single quotes doubled. Parameters
# named in $Exclude are left out, for a step the first copy has already done.
function Get-RelaunchArguments {
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][System.Collections.IDictionary]$BoundParameters,
        [string[]]$Exclude = @()
    )
    $arguments = foreach ($name in @($BoundParameters.Keys)) {
        if ($Exclude -icontains $name) { continue }
        $value = $BoundParameters[$name]
        if ($value -is [switch]) {
            if ($value.IsPresent) { "-$name" }
        } else {
            "-$name", "'$(([string]$value) -replace "'", "''")'"
        }
    }
    return @($arguments) -join ' '
}

# The -Command text that runs $ScriptPath from $WorkingDirectory with $Arguments (from
# Get-RelaunchArguments). Both paths go in single quotes, their own single quotes doubled, so a
# folder such as C:\Users\o'brien still starts the script.
function Get-RelaunchCommand {
    param(
        [Parameter(Mandatory)][string]$WorkingDirectory,
        [Parameter(Mandatory)][string]$ScriptPath,
        [AllowEmptyString()][string]$Arguments = ''
    )
    $dir = $WorkingDirectory -replace "'", "''"
    $script = $ScriptPath -replace "'", "''"
    return "& { Set-Location -LiteralPath '$dir'; & '$script' $Arguments }"
}
