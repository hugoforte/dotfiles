# The machine's decrypted copy of one skill secret, against a fresh decrypt of the repo's file.
#
#   . (Join-Path $PSScriptRoot "decrypted-secret.ps1")
#   Update-DecryptedSecret -Path $copy -Fresh $tmp -RecordPath $record [-Check]
#
# The copy in %USERPROFILE%\.agent-secrets\<skill>\ is not only ever written by deploy-secrets:
# keys provisioned on this machine land there first (directly or through a checkout's link), and
# reach the repo only when someone re-encrypts them. So when the copy and the decrypt differ, the
# question is which side changed, and the record answers it: the SHA-256 of the last decrypt this
# machine put in place or found already there.
#
#   copy matches the record     only the repo changed (a rotation): take the decrypt. The copy
#                               is what the repo held before, so git history still has it.
#   decrypt matches the record  only the copy changed: keep it until it is re-encrypted or deleted
#   neither matches             both changed: keep it, since only a person can merge them
#   no record                   nothing to tell by (a copy made before records were kept): keep it
#
# Times are no use here: re-encrypting a file for a new recipient, a fresh clone or a branch
# checkout rewrites the encrypted file without changing what it holds for this copy.
#
# Returns a result rather than printing one. Action is one of Current, Created, Updated,
# LocalChanged, Conflict, Unrecorded, WouldCreate, WouldUpdate. $Fresh is moved into place or
# removed; when that fails the function throws, and $Fresh may still be there if it is locked.
# -Check writes nothing, the record included.

# Removes a decrypt's temporary file, plaintext, and returns whether it is gone. A file held open
# without FileShare.Delete (a scanner reading a new file, say) cannot be removed; the caller warns
# by name and the next run tries again, since it removes any it finds before decrypting.
function Remove-DecryptTemp {
    param([Parameter(Mandatory)][string]$Path)
    if (Test-Path -LiteralPath $Path) {
        Remove-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
    }
    return -not (Test-Path -LiteralPath $Path)
}

function Get-SecretHash {
    param([Parameter(Mandatory)][string]$Path)
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash
}

function Update-DecryptedSecret {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Fresh,
        [Parameter(Mandatory)][string]$RecordPath,
        [switch]$Check
    )
    # A failed step must stop here, whatever the caller's preference, or the record is written
    # for a decrypt that never went in.
    $ErrorActionPreference = 'Stop'

    $freshHash = Get-SecretHash $Fresh
    # A dangling link counts as no copy; Move-Item -Force then replaces it.
    $copyHash = if (Test-Path -LiteralPath $Path -PathType Leaf) { Get-SecretHash $Path } else { $null }
    $recorded = if (Test-Path -LiteralPath $RecordPath -PathType Leaf) {
        (Get-Content -LiteralPath $RecordPath -Raw).Trim()
    } else { $null }

    $action =
        if ($copyHash -eq $freshHash) { 'Current' }
        elseif (-not $copyHash) { if ($Check) { 'WouldCreate' } else { 'Created' } }
        elseif (-not $recorded) { 'Unrecorded' }
        elseif ($copyHash -eq $recorded) { if ($Check) { 'WouldUpdate' } else { 'Updated' } }
        elseif ($freshHash -eq $recorded) { 'LocalChanged' }
        else { 'Conflict' }

    try {
        if ($action -eq 'Updated') {
            # Not Move-Item -Force: on Windows PowerShell 5.1 it deletes the copy before the move,
            # and a move that then fails (the decrypt held open by a scanner, say) leaves no copy.
            # File.Replace (Win32 ReplaceFile) leaves the copy where it was when it fails.
            # [NullString]: PowerShell passes $null to a string parameter as "", which Replace rejects.
            [IO.File]::Replace($Fresh, $Path, [NullString]::Value)
        } elseif ($action -eq 'Created') {
            Move-Item -LiteralPath $Fresh -Destination $Path -Force
        } else {
            Remove-Item -LiteralPath $Fresh
        }
    } catch {
        # Whether it went is the caller's to check (Remove-DecryptTemp) and warn about.
        Remove-DecryptTemp $Fresh | Out-Null
        throw
    }
    if (-not $Check -and $action -in 'Current', 'Created', 'Updated' -and $recorded -ne $freshHash) {
        $recordDir = Split-Path $RecordPath -Parent
        if (-not (Test-Path -LiteralPath $recordDir)) { New-Item -ItemType Directory -Path $recordDir -Force | Out-Null }
        [IO.File]::WriteAllText($RecordPath, $freshHash)
    }

    return [pscustomobject]@{ Path = $Path; Action = $action }
}
