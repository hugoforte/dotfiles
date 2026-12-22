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

    Context 'when the copy differs from the decrypt only in line endings' {

        # Not JSON, so every byte counts.
        It 'is still a conflict' {
            Set-Record 'DB=from-repo'
            New-TextFile $copy "DB=one`r`n" | Out-Null

            (Invoke-Update "DB=one`n").Action | Should -Be 'Conflict'
        }

        It 'is still a conflict when a file that is not .json holds JSON' {
            Set-Record 'DB=from-repo'
            New-TextFile $copy '{"b":2,"a":1}' | Out-Null

            (Invoke-Update '{"a":1,"b":2}').Action | Should -Be 'Conflict'
        }
    }
}

# sops writes a JSON secret its own way (key order, indentation, line endings), and a copy written
# on this machine is spelled however its writer spells it. What counts there is the data.
Describe 'Update-DecryptedSecret on a JSON secret' {

    BeforeEach {
        $work = New-WorkDir
        $copy = Join-Path $work 'keys.json'
        $fresh = Join-Path $work 'keys.json.tmp'
        $record = Join-Path (Join-Path $work '.deployed') 'keys.json.sha256'
        function Invoke-Update { param([string]$Decrypt, [switch]$Check)
            New-TextFile $fresh $Decrypt | Out-Null
            Update-DecryptedSecret -Path $copy -Fresh $fresh -RecordPath $record -Check:$Check
        }
        function Set-Record { param([string]$Content)
            New-Item -ItemType Directory -Path (Split-Path $record -Parent) -Force | Out-Null
            New-TextFile $record (Get-TextHash $Content) | Out-Null
        }
        # What sops wrote: its own key order, two-space indent, LF.
        $sopsSpelling = "{`n  `"api`": {`n    `"url`": `"https://example.test`",`n    `"token`": `"t-1`"`n  },`n  `"ids`": [1, 2]`n}`n"
        # The same data as a person or another tool writes it: other order, CRLF, no indent.
        $handSpelling = "{`"ids`":[1,2],`r`n`"api`":{`"token`":`"t-1`",`"url`":`"https://example.test`"}}"
    }

    AfterEach {
        Test-Path -LiteralPath $fresh | Should -BeFalse -Because 'the fresh decrypt is always consumed'
    }

    Context 'when both sides hold the same data, spelled differently' {

        It 'is current, though neither side matches the record' {
            Set-Record 'an older decrypt'
            New-TextFile $copy $handSpelling | Out-Null

            (Invoke-Update $sopsSpelling).Action | Should -Be 'Current'

            [IO.File]::ReadAllText($copy) | Should -Be $handSpelling
        }

        It 'records the data, so a later rotation is taken' {
            Set-Record 'an older decrypt'
            New-TextFile $copy $handSpelling | Out-Null
            Invoke-Update $sopsSpelling | Out-Null

            (Invoke-Update $sopsSpelling.Replace('t-1', 't-2')).Action | Should -Be 'Updated'

            [IO.File]::ReadAllText($copy) | Should -Be $sopsSpelling.Replace('t-1', 't-2')
        }

        It 'is current with nothing recorded' {
            New-TextFile $copy $handSpelling | Out-Null

            (Invoke-Update $sopsSpelling).Action | Should -Be 'Current'
        }

        It 'with -Check, is current and records nothing' {
            New-TextFile $copy $handSpelling | Out-Null

            (Invoke-Update $sopsSpelling -Check).Action | Should -Be 'Current'

            Test-Path -LiteralPath $record | Should -BeFalse
        }

        It 'is current when only one side starts with a UTF-8 byte order mark' {
            Set-Record 'an older decrypt'
            [IO.File]::WriteAllText($copy, $handSpelling, [Text.UTF8Encoding]::new($true))

            (Invoke-Update $sopsSpelling).Action | Should -Be 'Current'
        }

        It 'is current when one side escapes a character the other writes as itself' {
            Set-Record 'an older decrypt'
            # [char]92 is a backslash: the copy holds the escapes, not the characters.
            $bs = [char]92
            New-TextFile $copy "{`"name`":`"${bs}u00e9t${bs}u00E9${bs}/x`"}" | Out-Null

            (Invoke-Update "{`"name`": `"$([char]0xE9)t$([char]0xE9)/x`"}").Action | Should -Be 'Current'
        }
    }

    Context 'when the data differs' {

        BeforeEach { Set-Record 'an older decrypt' }

        It 'is a conflict when a value changed, whatever the spelling' {
            New-TextFile $copy $handSpelling.Replace('t-1', 't-local') | Out-Null

            (Invoke-Update $sopsSpelling).Action | Should -Be 'Conflict'

            [IO.File]::ReadAllText($copy) | Should -Be $handSpelling.Replace('t-1', 't-local')
        }

        It 'is a conflict when a key was added' {
            New-TextFile $copy '{"a":"1","b":"2"}' | Out-Null

            (Invoke-Update '{"a":"1"}').Action | Should -Be 'Conflict'
        }

        It 'is a conflict when only the order of an array changed' {
            New-TextFile $copy '{"ids":[2,1]}' | Out-Null

            (Invoke-Update '{"ids":[1,2]}').Action | Should -Be 'Conflict'
        }

        It 'is a conflict when only the case of a key changed' {
            New-TextFile $copy '{"Token":"t-1"}' | Out-Null

            (Invoke-Update '{"token":"t-1"}').Action | Should -Be 'Conflict'
        }

        It 'is a conflict when a value changed type' {
            New-TextFile $copy '{"port":"8080"}' | Out-Null

            (Invoke-Update '{"port":8080}').Action | Should -Be 'Conflict'
        }

        It 'is a conflict between two long numbers a double cannot tell apart' {
            New-TextFile $copy '{"id":12345678901234567891}' | Out-Null

            (Invoke-Update '{"id":12345678901234567890}').Action | Should -Be 'Conflict'
        }

        It 'is a conflict between two lone surrogates, which UTF-8 would write alike' {
            New-TextFile $copy '{"k":"\ud800"}' | Out-Null

            (Invoke-Update '{"k":"\udbff"}').Action | Should -Be 'Conflict'
        }

        It 'is a conflict when an escaped line break became a space' {
            New-TextFile $copy '{"pem":"a b"}' | Out-Null

            (Invoke-Update '{"pem":"a\nb"}').Action | Should -Be 'Conflict'
        }
    }

    Context 'when a side is not JSON it can read' {

        BeforeEach { Set-Record 'an older decrypt' }

        It 'compares bytes, so a copy cut short is a conflict' {
            New-TextFile $copy '{"api":{"token":"t-1"' | Out-Null

            (Invoke-Update '{"api":{"token":"t-1"}}').Action | Should -Be 'Conflict'
        }

        It 'compares bytes, so two copies that differ only in spacing are a conflict' {
            New-TextFile $copy '{"a":1,}' | Out-Null

            (Invoke-Update '{"a":1 ,}').Action | Should -Be 'Conflict'
        }

        It 'compares bytes, so it is current when both are the same bytes' {
            New-TextFile $copy '{"a":1,}' | Out-Null

            (Invoke-Update '{"a":1,}').Action | Should -Be 'Current'
        }

        It 'compares bytes when a second value follows the first' {
            New-TextFile $copy '{"a":"1"} {"b":"2"}' | Out-Null

            (Invoke-Update '{"a":"1"}').Action | Should -Be 'Conflict'
        }

        It 'compares bytes when a key appears twice, as readers disagree on which wins' {
            New-TextFile $copy '{"a":"2"}' | Out-Null

            (Invoke-Update '{"a":"1","a":"2"}').Action | Should -Be 'Conflict'
        }

        It 'compares bytes when the file is not UTF-8' {
            [IO.File]::WriteAllText($copy, '{"a":"b"}', [Text.Encoding]::Unicode)

            (Invoke-Update '{"a":"b"}').Action | Should -Be 'Conflict'
        }
    }

    Context 'when the record was written before JSON was compared by its data' {

        # Records then held the SHA-256 of the decrypt's bytes.
        It 'takes a rotation the repo wrote in its own spelling' {
            New-TextFile $copy $handSpelling | Out-Null
            Set-Record $handSpelling

            (Invoke-Update $sopsSpelling.Replace('t-1', 't-2')).Action | Should -Be 'Updated'
        }

        It 'keeps a copy changed here' {
            New-TextFile $copy $handSpelling.Replace('t-1', 't-local') | Out-Null
            Set-Record $sopsSpelling

            (Invoke-Update $sopsSpelling).Action | Should -Be 'LocalChanged'
        }
    }
}

Describe 'Test-SameSecretData' {

    BeforeEach { $work = New-WorkDir }

    It 'reads a file by the name it is given, since a backup has a suffix after .json' {
        $backup = New-TextFile (Join-Path $work 'keys.json.backup.20261222_090000') '{"b":2,"a":1}'
        $source = New-TextFile (Join-Path $work 'keys.json') "{`"a`": 1, `"b`": 2}`n"

        Test-SameSecretData -Path $backup -Other $source -Name 'keys.json' | Should -BeTrue
    }

    It 'tells different data apart' {
        $backup = New-TextFile (Join-Path $work 'keys.json.backup.20261222_090000') '{"a":2}'
        $source = New-TextFile (Join-Path $work 'keys.json') '{"a":1}'

        Test-SameSecretData -Path $backup -Other $source -Name 'keys.json' | Should -BeFalse
    }

    It 'compares bytes for a file that is not .json' {
        $backup = New-TextFile (Join-Path $work '.secrets.env.backup.20261222_090000') "DB=one`r`n"
        $source = New-TextFile (Join-Path $work '.secrets.env') "DB=one`n"

        Test-SameSecretData -Path $backup -Other $source -Name '.secrets.env' | Should -BeFalse
    }
}
