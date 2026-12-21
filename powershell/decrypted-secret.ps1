# The machine's decrypted copy of one skill secret, against a fresh decrypt of the repo's file.
#
#   . (Join-Path $PSScriptRoot "decrypted-secret.ps1")
#   Update-DecryptedSecret -Path $copy -Fresh $tmp -Encrypted $encrypted -BackupDir $dir [-Check]
#
# The copy in %USERPROFILE%\.agent-secrets\<skill>\ is not only ever written by deploy-secrets:
# keys provisioned on this machine land there first (directly or through a checkout's link), and
# reach the repo only when someone re-encrypts them. So a copy that differs from the decrypt is
# one of two things, told apart by time:
#
#   older than the encrypted file   the repo moved on (a rotation, pulled since the copy was
#                                   written): take the decrypt, after moving the copy to BackupDir
#   newer than the encrypted file   the copy moved on: keep it, and say so until it is
#                                   re-encrypted into the repo or deleted
#
# "The encrypted file's time" is its LastWriteTime: git sets it when a pull or checkout writes the
# file, and sops encrypt or sops edit when the secret is re-encrypted here. A fresh clone makes
# every encrypted file newer than any copy, which takes the decrypt, still after a backup.
#
# Returns a result rather than printing one. Action is one of Current, Created, Updated,
# LocalNewer, WouldCreate, WouldUpdate; BackupPath is set on Updated. $Fresh is always consumed:
# moved into place or removed.

. (Join-Path $PSScriptRoot "managed-link.ps1")

function Update-DecryptedSecret {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Fresh,
        [Parameter(Mandatory)][string]$Encrypted,
        [Parameter(Mandatory)][string]$BackupDir,
        [switch]$Check
    )

    $result = { param($Action, $BackupPath = $null)
        [pscustomobject]@{ Path = $Path; Action = $Action; BackupPath = $BackupPath }
    }

    if (-not (Test-Path -LiteralPath $Path)) {
        if ($Check) {
            Remove-Item -LiteralPath $Fresh
            return & $result 'WouldCreate'
        }
        Move-Item -LiteralPath $Fresh -Destination $Path
        return & $result 'Created'
    }

    if ((Get-FileHash -LiteralPath $Fresh).Hash -eq (Get-FileHash -LiteralPath $Path).Hash) {
        Remove-Item -LiteralPath $Fresh
        return & $result 'Current'
    }

    $copyTime = (Get-Item -LiteralPath $Path).LastWriteTimeUtc
    $encryptedTime = (Get-Item -LiteralPath $Encrypted).LastWriteTimeUtc
    if ($copyTime -gt $encryptedTime) {
        Remove-Item -LiteralPath $Fresh
        return & $result 'LocalNewer'
    }

    if ($Check) {
        Remove-Item -LiteralPath $Fresh
        return & $result 'WouldUpdate'
    }

    # Moved, not copied, so the backup keeps the copy's own access rules and time.
    $backup = Move-DisplacedFile -Path $Path -BackupDir $BackupDir
    Move-Item -LiteralPath $Fresh -Destination $Path
    return & $result 'Updated' $backup
}
