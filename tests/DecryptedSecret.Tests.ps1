# deploy-secrets.ps1's phase 1: a fresh decrypt meets the machine's copy in ~/.agent-secrets.
# The copy may hold something the repo does not yet, such as keys provisioned on this machine,
# so it is never replaced without a backup, and never replaced at all when it is newer than the
# encrypted file. Everything happens under TestDrive:; no sops runs, since the decrypt is an
# argument.

BeforeAll {
    . (Join-Path (Split-Path $PSScriptRoot -Parent) 'powershell\decrypted-secret.ps1')

    function New-WorkDir {
        $d = Join-Path $TestDrive ([guid]::NewGuid().ToString('N').Substring(0, 8))
        New-Item -ItemType Directory -Path $d | Out-Null
        return $d
    }

    function New-TextFile {
        param([string]$Path, [string]$Content, [datetime]$WrittenUtc)
        [IO.File]::WriteAllText($Path, $Content)
        if ($WrittenUtc) { (Get-Item -LiteralPath $Path).LastWriteTimeUtc = $WrittenUtc }
        return $Path
    }

    $script:Old = [datetime]::new(2026, 1, 1, 0, 0, 0, [DateTimeKind]::Utc)
    $script:New = [datetime]::new(2026, 6, 1, 0, 0, 0, [DateTimeKind]::Utc)
}

Describe 'Update-DecryptedSecret' {

    BeforeEach {
        $work = New-WorkDir
        $copy = Join-Path $work '.secrets.env'
        $fresh = New-TextFile (Join-Path $work '.secrets.env.tmp') 'DB=from-repo'
        $encrypted = New-TextFile (Join-Path $work 'encrypted.env') 'ENC' $script:New
        $backups = Join-Path $work 'backups'
    }

    Context 'when there is no copy yet' {

        It 'puts the decrypt in place' {
            (Update-DecryptedSecret -Path $copy -Fresh $fresh -Encrypted $encrypted -BackupDir $backups).Action |
                Should -Be 'Created'

            [IO.File]::ReadAllText($copy) | Should -Be 'DB=from-repo'
            Test-Path -LiteralPath $fresh | Should -BeFalse
        }

        It 'with -Check, says so and writes nothing' {
            (Update-DecryptedSecret -Path $copy -Fresh $fresh -Encrypted $encrypted -BackupDir $backups -Check).Action |
                Should -Be 'WouldCreate'

            Test-Path -LiteralPath $copy | Should -BeFalse
            Test-Path -LiteralPath $fresh | Should -BeFalse
        }
    }

    Context 'when the copy matches the decrypt' {

        It 'leaves it and backs nothing up' {
            New-TextFile $copy 'DB=from-repo' $script:Old | Out-Null

            (Update-DecryptedSecret -Path $copy -Fresh $fresh -Encrypted $encrypted -BackupDir $backups).Action |
                Should -Be 'Current'

            Test-Path -LiteralPath $fresh | Should -BeFalse
            Test-Path -LiteralPath $backups | Should -BeFalse
        }
    }

    Context 'when the copy differs and is older than the encrypted file' {

        BeforeEach { New-TextFile $copy 'DB=before-rotation' $script:Old | Out-Null }

        It 'takes the decrypt' {
            (Update-DecryptedSecret -Path $copy -Fresh $fresh -Encrypted $encrypted -BackupDir $backups).Action |
                Should -Be 'Updated'

            [IO.File]::ReadAllText($copy) | Should -Be 'DB=from-repo'
            Test-Path -LiteralPath $fresh | Should -BeFalse
        }

        It 'backs the old copy up first, into the backup folder' {
            $result = Update-DecryptedSecret -Path $copy -Fresh $fresh -Encrypted $encrypted -BackupDir $backups

            $result.BackupPath | Should -BeLike "$backups\.secrets.env.backup.*"
            [IO.File]::ReadAllText($result.BackupPath) | Should -Be 'DB=before-rotation'
        }

        It 'with -Check, says it would update and changes nothing' {
            (Update-DecryptedSecret -Path $copy -Fresh $fresh -Encrypted $encrypted -BackupDir $backups -Check).Action |
                Should -Be 'WouldUpdate'

            [IO.File]::ReadAllText($copy) | Should -Be 'DB=before-rotation'
            Test-Path -LiteralPath $fresh | Should -BeFalse
            Test-Path -LiteralPath $backups | Should -BeFalse
        }
    }

    Context 'when the copy differs and is newer than the encrypted file' {

        # Keys written on this machine after the repo's copy was last encrypted or pulled: the
        # repo is the stale side, so taking its decrypt would lose them.
        BeforeEach {
            (Get-Item -LiteralPath $encrypted).LastWriteTimeUtc = $script:Old
            New-TextFile $copy 'DB=provisioned-here' $script:New | Out-Null
        }

        It 'keeps the copy and says why' {
            (Update-DecryptedSecret -Path $copy -Fresh $fresh -Encrypted $encrypted -BackupDir $backups).Action |
                Should -Be 'LocalNewer'

            [IO.File]::ReadAllText($copy) | Should -Be 'DB=provisioned-here'
            Test-Path -LiteralPath $fresh | Should -BeFalse
        }

        It 'leaves its time alone, so the next run keeps it too' {
            Update-DecryptedSecret -Path $copy -Fresh $fresh -Encrypted $encrypted -BackupDir $backups | Out-Null

            (Get-Item -LiteralPath $copy).LastWriteTimeUtc | Should -Be $script:New
        }

        It 'with -Check, reports the same state' {
            (Update-DecryptedSecret -Path $copy -Fresh $fresh -Encrypted $encrypted -BackupDir $backups -Check).Action |
                Should -Be 'LocalNewer'

            [IO.File]::ReadAllText($copy) | Should -Be 'DB=provisioned-here'
            Test-Path -LiteralPath $fresh | Should -BeFalse
        }

        It 'takes the decrypt once the repo has the copy re-encrypted, which makes it newer' {
            Update-DecryptedSecret -Path $copy -Fresh $fresh -Encrypted $encrypted -BackupDir $backups | Out-Null
            (Get-Item -LiteralPath $encrypted).LastWriteTimeUtc = $script:New.AddDays(1)
            $again = New-TextFile (Join-Path $work '.secrets.env.tmp') 'DB=provisioned-here'

            (Update-DecryptedSecret -Path $copy -Fresh $again -Encrypted $encrypted -BackupDir $backups).Action |
                Should -Be 'Current'
        }
    }
}
