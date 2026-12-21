# deploy-secrets.ps1's phase 1: a fresh decrypt meets the machine's copy in ~/.agent-secrets.
# The copy may hold something the repo does not yet, such as keys provisioned on this machine,
# so it is replaced only when the record of the last deploy shows the copy has not changed since.
# Everything happens under TestDrive:; no sops runs, since the decrypt is an argument.

BeforeAll {
    . (Join-Path (Split-Path $PSScriptRoot -Parent) 'powershell\decrypted-secret.ps1')

    function New-WorkDir {
        $d = Join-Path $TestDrive ([guid]::NewGuid().ToString('N').Substring(0, 8))
        New-Item -ItemType Directory -Path $d | Out-Null
        return $d
    }

    function New-TextFile {
        param([string]$Path, [string]$Content)
        [IO.File]::WriteAllText($Path, $Content)
        return $Path
    }

    function Get-TextHash {
        param([string]$Content)
        $sha = [Security.Cryptography.SHA256]::Create()
        $bytes = $sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($Content))
        return -join ($bytes | ForEach-Object { $_.ToString('X2') })
    }
}

Describe 'Remove-DecryptTemp' {

    BeforeEach {
        $work = New-WorkDir
        $tmp = New-TextFile (Join-Path $work '.secrets.env.tmp') 'DB=plaintext'
    }

    It 'removes a decrypt left behind and says so' {
        Remove-DecryptTemp $tmp | Should -BeTrue

        Test-Path -LiteralPath $tmp | Should -BeFalse
    }

    It 'says plaintext is left when the file stays locked, so the caller can warn' {
        $lock = [IO.File]::Open($tmp, 'Open', 'Read', 'Read')
        try {
            Remove-DecryptTemp $tmp | Should -BeFalse
            Test-Path -LiteralPath $tmp | Should -BeTrue
        } finally { $lock.Dispose() }
    }

    It 'removes it on the next run, once the lock is gone' {
        $lock = [IO.File]::Open($tmp, 'Open', 'Read', 'Read')
        try { Remove-DecryptTemp $tmp | Out-Null } finally { $lock.Dispose() }

        Remove-DecryptTemp $tmp | Should -BeTrue
        Test-Path -LiteralPath $tmp | Should -BeFalse
    }

    It 'is satisfied when there is nothing to remove' {
        Remove-Item -LiteralPath $tmp

        Remove-DecryptTemp $tmp | Should -BeTrue
    }
}

Describe 'Update-DecryptedSecret' {

    BeforeEach {
        $work = New-WorkDir
        $copy = Join-Path $work '.secrets.env'
        $fresh = Join-Path $work '.secrets.env.tmp'
        $record = Join-Path (Join-Path $work '.deployed') '.secrets.env.sha256'
        function Invoke-Update { param([string]$Decrypt, [switch]$Check)
            New-TextFile $fresh $Decrypt | Out-Null
            Update-DecryptedSecret -Path $copy -Fresh $fresh -RecordPath $record -Check:$Check
        }
        function Set-Record { param([string]$Content)
            New-Item -ItemType Directory -Path (Split-Path $record -Parent) -Force | Out-Null
            New-TextFile $record (Get-TextHash $Content) | Out-Null
        }
    }

    AfterEach {
        Test-Path -LiteralPath $fresh | Should -BeFalse -Because 'the fresh decrypt is always consumed'
    }

    Context 'when there is no copy yet' {

        It 'puts the decrypt in place and records it' {
            (Invoke-Update 'DB=one').Action | Should -Be 'Created'

            [IO.File]::ReadAllText($copy) | Should -Be 'DB=one'
            [IO.File]::ReadAllText($record) | Should -Be (Get-TextHash 'DB=one')
        }

        It 'with -Check, says so and writes nothing' {
            (Invoke-Update 'DB=one' -Check).Action | Should -Be 'WouldCreate'

            Test-Path -LiteralPath $copy | Should -BeFalse
            Test-Path -LiteralPath $record | Should -BeFalse
        }
    }

    Context 'when the copy matches the decrypt' {

        It 'leaves it, and records it when nothing was recorded' {
            New-TextFile $copy 'DB=one' | Out-Null

            (Invoke-Update 'DB=one').Action | Should -Be 'Current'

            [IO.File]::ReadAllText($record) | Should -Be (Get-TextHash 'DB=one')
        }

        It 'with -Check, records nothing' {
            New-TextFile $copy 'DB=one' | Out-Null

            (Invoke-Update 'DB=one' -Check).Action | Should -Be 'Current'

            Test-Path -LiteralPath $record | Should -BeFalse
        }
    }

    Context 'when only the repo changed since the last deploy' {

        BeforeEach {
            New-TextFile $copy 'DB=before-rotation' | Out-Null
            Set-Record 'DB=before-rotation'
        }

        It 'takes the decrypt and records it' {
            (Invoke-Update 'DB=rotated').Action | Should -Be 'Updated'

            [IO.File]::ReadAllText($copy) | Should -Be 'DB=rotated'
            [IO.File]::ReadAllText($record) | Should -Be (Get-TextHash 'DB=rotated')
        }

        It 'keeps the copy when the decrypt cannot be moved over it' {
            New-TextFile $fresh 'DB=rotated' | Out-Null
            # Open without FileShare.Delete, as a scanner may hold a new file: it cannot be renamed.
            $lock = [IO.File]::Open($fresh, 'Open', 'Read', 'Read')
            try {
                { Update-DecryptedSecret -Path $copy -Fresh $fresh -RecordPath $record } | Should -Throw
            } finally { $lock.Dispose() }

            [IO.File]::ReadAllText($copy) | Should -Be 'DB=before-rotation'
            [IO.File]::ReadAllText($record) | Should -Be (Get-TextHash 'DB=before-rotation')
            # Locked through the function's own cleanup, so it is the caller's to warn about and
            # sweep on the next run (Remove-DecryptTemp, above).
            Test-Path -LiteralPath $fresh | Should -BeTrue
            Remove-DecryptTemp $fresh | Should -BeTrue
        }

        It 'with -Check, says it would update and changes nothing' {
            (Invoke-Update 'DB=rotated' -Check).Action | Should -Be 'WouldUpdate'

            [IO.File]::ReadAllText($copy) | Should -Be 'DB=before-rotation'
            [IO.File]::ReadAllText($record) | Should -Be (Get-TextHash 'DB=before-rotation')
        }
    }

    Context 'when only the copy changed since the last deploy' {

        # Keys written on this machine that the repo does not have yet.
        BeforeEach {
            Set-Record 'DB=from-repo'
            New-TextFile $copy 'DB=provisioned-here' | Out-Null
        }

        It 'keeps the copy' {
            (Invoke-Update 'DB=from-repo').Action | Should -Be 'LocalChanged'

            [IO.File]::ReadAllText($copy) | Should -Be 'DB=provisioned-here'
            [IO.File]::ReadAllText($record) | Should -Be (Get-TextHash 'DB=from-repo')
        }

        It 'keeps it on every run, whatever happened to the encrypted file' {
            Invoke-Update 'DB=from-repo' | Out-Null

            (Invoke-Update 'DB=from-repo').Action | Should -Be 'LocalChanged'
            [IO.File]::ReadAllText($copy) | Should -Be 'DB=provisioned-here'
        }

        It 'with -Check, reports the same state' {
            (Invoke-Update 'DB=from-repo' -Check).Action | Should -Be 'LocalChanged'

            [IO.File]::ReadAllText($copy) | Should -Be 'DB=provisioned-here'
        }

        It 'is current once the copy is re-encrypted into the repo' {
            (Invoke-Update 'DB=provisioned-here').Action | Should -Be 'Current'

            [IO.File]::ReadAllText($record) | Should -Be (Get-TextHash 'DB=provisioned-here')
        }

        It 'takes the decrypt once the copy is deleted' {
            Remove-Item -LiteralPath $copy

            (Invoke-Update 'DB=from-repo').Action | Should -Be 'Created'
            [IO.File]::ReadAllText($copy) | Should -Be 'DB=from-repo'
        }
    }

    Context 'when both changed since the last deploy' {

        # The copy has keys added here, and the repo has a rotation, or the same file
        # re-encrypted for a new recipient with another machine's change in it.
        It 'keeps the copy and the record' {
            Set-Record 'DB=from-repo'
            New-TextFile $copy 'DB=provisioned-here' | Out-Null

            (Invoke-Update 'DB=rotated').Action | Should -Be 'Conflict'

            [IO.File]::ReadAllText($copy) | Should -Be 'DB=provisioned-here'
            [IO.File]::ReadAllText($record) | Should -Be (Get-TextHash 'DB=from-repo')
        }
    }

    Context 'when nothing was recorded and the copy differs' {

        It 'keeps the copy, since it cannot tell which side changed' {
            New-TextFile $copy 'DB=provisioned-here' | Out-Null

            (Invoke-Update 'DB=from-repo').Action | Should -Be 'Unrecorded'

            [IO.File]::ReadAllText($copy) | Should -Be 'DB=provisioned-here'
            Test-Path -LiteralPath $record | Should -BeFalse
        }
    }
}
