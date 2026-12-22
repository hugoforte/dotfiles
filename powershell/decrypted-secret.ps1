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
# "Matches" means holds the same data (Get-SecretDataHash): for a .json file, sops's key order,
# indentation and line endings do not count; for every other file each byte does. The record
# holds that data hash; one written by an earlier version, a byte hash, still counts as a match.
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

# One spelling of the data a JSON text holds: no whitespace, object keys in ordinal order, each
# string with every character outside printable ASCII, and " and \, written as \uXXXX, and each
# number as it was written. Two texts get the same spelling only when they hold the same data:
# numbers are never converted (a double would make two long integers one), and no character is
# re-encoded on the way (UTF-8 writes every lone surrogate as the same U+FFFD). Throws on
# anything that is not strict JSON (RFC 8259), on a key that appears twice in one object (readers
# disagree on which wins) and on nesting deeper than 64.
function ConvertTo-CanonicalJson {
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Text)
    $token = [regex]('\G[\t\n\r ]*(?:[{}\[\]:,]|"(?:[^"\\\x00-\x1F]|\\(?:["\\/bfnrt]|u[0-9A-Fa-f]{4}))*"' +
        '|-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?|true|false|null)')
    $tokens = [Collections.Generic.List[string]]::new()
    $at = 0
    for ($m = $token.Match($Text, 0); $m.Success; $m = $token.Match($Text, $at)) {
        $tokens.Add($m.Value.TrimStart("`t", "`n", "`r", ' '))
        $at = $m.Index + $m.Length
    }
    if ($Text.Substring($at).Trim("`t", "`n", "`r", ' ')) { throw "not JSON at character $at" }

    $state = @{ Tokens = $tokens; Next = 0 }
    $canonical = Read-CanonicalJsonValue $state 0
    if ($state.Next -ne $tokens.Count) { throw "more than one JSON value" }
    return $canonical
}

function Read-JsonToken {
    param([hashtable]$State)
    if ($State.Next -ge $State.Tokens.Count) { throw 'JSON ends too soon' }
    $t = $State.Tokens[$State.Next]
    $State.Next++
    return $t
}

function ConvertFrom-JsonStringToken {
    param([string]$Token)
    $escape = @{ 'b' = "`b"; 'f' = "`f"; 'n' = "`n"; 'r' = "`r"; 't' = "`t"; '"' = '"'; '\' = '\'; '/' = '/' }
    return [regex]::Replace($Token.Substring(1, $Token.Length - 2), '\\(u[0-9A-Fa-f]{4}|.)', {
        param($m)
        $e = $m.Groups[1].Value
        if ($e.Length -eq 5) { return [string][char][Convert]::ToInt32($e.Substring(1), 16) }
        return $escape[$e]
    })
}

function ConvertTo-CanonicalJsonString {
    param([string]$Value)
    $escaped = [regex]::Replace($Value, '[^\x20\x21\x23-\x5B\x5D-\x7E]', { param($m) '\u{0:x4}' -f [int][char]$m.Value })
    return '"' + $escaped + '"'
}

function Read-CanonicalJsonValue {
    param([hashtable]$State, [int]$Depth)
    if ($Depth -gt 64) { throw 'JSON nested deeper than 64 levels' }
    $t = Read-JsonToken $State
    if ($t -ceq '{') {
        $members = [Collections.Generic.SortedDictionary[string, string]]::new([StringComparer]::Ordinal)
        if ($State.Tokens[$State.Next] -ceq '}') { $State.Next++; return '{}' }
        do {
            $k = Read-JsonToken $State
            if (-not $k.StartsWith('"')) { throw "expected a key, found $k" }
            $key = ConvertFrom-JsonStringToken $k
            if ($members.ContainsKey($key)) { throw "key $k appears twice" }
            if ((Read-JsonToken $State) -cne ':') { throw "expected : after $k" }
            $members[$key] = Read-CanonicalJsonValue $State ($Depth + 1)
            $separator = Read-JsonToken $State
        } while ($separator -ceq ',')
        if ($separator -cne '}') { throw "expected , or } in an object, found $separator" }
        $pairs = foreach ($member in $members.GetEnumerator()) { (ConvertTo-CanonicalJsonString $member.Key) + ':' + $member.Value }
        return '{' + ($pairs -join ',') + '}'
    }
    if ($t -ceq '[') {
        if ($State.Tokens[$State.Next] -ceq ']') { $State.Next++; return '[]' }
        $items = [Collections.Generic.List[string]]::new()
        do {
            $items.Add((Read-CanonicalJsonValue $State ($Depth + 1)))
            $separator = Read-JsonToken $State
        } while ($separator -ceq ',')
        if ($separator -cne ']') { throw "expected , or ] in an array, found $separator" }
        return '[' + ($items -join ',') + ']'
    }
    if ($t.StartsWith('"')) { return ConvertTo-CanonicalJsonString (ConvertFrom-JsonStringToken $t) }
    if ($t -cin '}', ']', ':', ',') { throw "expected a value, found $t" }
    # A number or true, false or null, which the tokenizer matched exactly.
    return $t
}

# The SHA-256 of the data a secret holds. For a .json file that is the data in one spelling
# (ConvertTo-CanonicalJson), after an optional UTF-8 byte order mark, so the key order,
# indentation and line endings sops or a person writes do not count. Every other file, and a
# .json file that is not strict UTF-8 JSON, is hashed by its bytes, as Get-SecretHash does: a
# file it cannot read as data is never taken to hold the same data as another. $Name says which
# kind the file is, for a file whose own name does not (a decrypt's .tmp, a backup's suffix).
function Get-SecretDataHash {
    param(
        [Parameter(Mandatory)][string]$Path,
        [string]$Name = (Split-Path $Path -Leaf)
    )
    if ($Name -like '*.json') {
        $bytes = [IO.File]::ReadAllBytes($Path)
        $start = if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) { 3 } else { 0 }
        $canonical = $null
        try {
            $text = [Text.UTF8Encoding]::new($false, $true).GetString($bytes, $start, $bytes.Length - $start)
            $canonical = ConvertTo-CanonicalJson $text
        } catch {
            # Not JSON this can read: the byte hash below is the fail-safe answer, not an error.
            $canonical = $null
        }
        if ($null -ne $canonical) {
            $sha = [Security.Cryptography.SHA256]::Create()
            try { $hash = $sha.ComputeHash([Text.Encoding]::ASCII.GetBytes($canonical)) } finally { $sha.Dispose() }
            return [BitConverter]::ToString($hash).Replace('-', '')
        }
    }
    return Get-SecretHash $Path
}

# Whether two files hold the same secret data (Get-SecretDataHash), both read as kind $Name.
function Test-SameSecretData {
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Other,
        [Parameter(Mandatory)][string]$Name
    )
    return (Get-SecretDataHash $Path -Name $Name) -eq (Get-SecretDataHash $Other -Name $Name)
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

    # The decrypt is <file>.tmp; it is read as the kind of file it becomes.
    $name = Split-Path $Path -Leaf
    $freshHash = @{ Data = Get-SecretDataHash $Fresh -Name $name; Bytes = Get-SecretHash $Fresh }
    # A dangling link counts as no copy; Move-Item -Force then replaces it.
    $copyHash = if (Test-Path -LiteralPath $Path -PathType Leaf) {
        @{ Data = Get-SecretDataHash $Path -Name $name; Bytes = Get-SecretHash $Path }
    } else { $null }
    $recorded = if (Test-Path -LiteralPath $RecordPath -PathType Leaf) {
        (Get-Content -LiteralPath $RecordPath -Raw).Trim()
    } else { $null }
    # A record holds a data hash, or a byte hash written before JSON was compared by its data;
    # for a file that is not JSON the two are the same.
    $copyMatchesRecord = $copyHash -and $recorded -and ($recorded -eq $copyHash.Data -or $recorded -eq $copyHash.Bytes)
    $freshMatchesRecord = $recorded -and ($recorded -eq $freshHash.Data -or $recorded -eq $freshHash.Bytes)

    $action =
        if ($copyHash -and $copyHash.Data -eq $freshHash.Data) { 'Current' }
        elseif (-not $copyHash) { if ($Check) { 'WouldCreate' } else { 'Created' } }
        elseif (-not $recorded) { 'Unrecorded' }
        elseif ($copyMatchesRecord) { if ($Check) { 'WouldUpdate' } else { 'Updated' } }
        elseif ($freshMatchesRecord) { 'LocalChanged' }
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
    if (-not $Check -and $action -in 'Current', 'Created', 'Updated' -and $recorded -ne $freshHash.Data) {
        $recordDir = Split-Path $RecordPath -Parent
        if (-not (Test-Path -LiteralPath $recordDir)) { New-Item -ItemType Directory -Path $recordDir -Force | Out-Null }
        [IO.File]::WriteAllText($RecordPath, $freshHash.Data)
    }

    return [pscustomobject]@{ Path = $Path; Action = $action }
}
