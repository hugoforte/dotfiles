# Decrypt managed skill secrets from ai/secrets/ and symlink them into every matching checkout.
#
#   deploy-secrets.ps1            decrypt, discover, link; report each target
#   deploy-secrets.ps1 -Check     report only; exit 1 if anything would change
#   deploy-secrets.ps1 -PassThru  also return the result object, for a caller that reads it
#
# Reads ai/secrets/machine.local.psd1 (per machine, ignored) and the ai/secrets/registry.psd1 of this
# repo and of every overlay it lists (see overlays.ps1). Each skill decrypts from the root that registered it.
# Decrypted files live in %USERPROFILE%\.agent-secrets\<skill>\ and are shared by all checkouts via symlinks.
# An entry with no Marker belongs to a shipped skill, which reads its files from there and is never linked.
# Idempotent. Never overwrites a real file without backing it up. A failed decrypt leaves the previous
# decrypted copy in place. A decrypted copy is replaced only when it still matches the last decrypt this
# machine deployed, recorded in %USERPROFILE%\.agent-secrets\.deployed\; one with changes of its own is
# kept, with a warning on every run (decrypted-secret.ps1). A real file displaced from a checkout that
# differs from the decrypted copy is a warning too, naming its backup.

param(
    [switch]$Check,
    [switch]$Quiet,
    [switch]$PassThru
)

$ErrorActionPreference = "Stop"

. (Join-Path $PSScriptRoot "output.ps1")
. (Join-Path $PSScriptRoot "managed-link.ps1")
. (Join-Path $PSScriptRoot "decrypted-secret.ps1")
. (Join-Path $PSScriptRoot "native.ps1")
. (Join-Path $PSScriptRoot "overlays.ps1")

$repoRoot = Split-Path $PSScriptRoot -Parent
$secretsDir = Join-Path $repoRoot "ai\secrets"
$localPath = Join-Path $secretsDir "machine.local.psd1"
$secretsHome = Join-Path $env:USERPROFILE ".agent-secrets"

# What -Check found out of place. Counted at the sites that mean "this would change", which is
# not every warning: a failed decrypt or an origin mismatch is a problem to look at, not an
# item deploy-secrets.ps1 would fix on the next run.
$drift = 0

$result = New-ScriptResult -Name "deploy-secrets.ps1" -Quiet:$Quiet -PassThru:$PassThru

# --- Preconditions --------------------------------------------------------------------------------

if (-not (Get-Command sops -ErrorAction SilentlyContinue)) {
    Fail "sops not found. Install with: winget install SecretsOPerationS.SOPS"
    Exit-WithResult $result 1
}
if (-not (Test-Path $localPath)) {
    Fail "$localPath not found. Copy machine.local.psd1.example to machine.local.psd1 and set SearchRoots."
    Exit-WithResult $result 1
}

try {
    $registries = Get-OverlaySource -Set (Get-Overlays -RepoPath $repoRoot) -Path "ai/secrets/registry.psd1"
    $skills = @(Get-MergedSkillRegistry -Path $registries)
} catch {
    Fail $_.Exception.Message
    Exit-WithResult $result 1
}
$local = Import-PowerShellDataFile $localPath
$roots = @($local.SearchRoots | Where-Object { Test-Path $_ })
if ($roots.Count -eq 0) {
    Fail "none of the SearchRoots in machine.local.psd1 exist"
    Exit-WithResult $result 1
}

# --- Phase 1: decrypt to %USERPROFILE%\.agent-secrets\<skill>\ -------------------------------------

Say "Decrypting to $secretsHome" Cyan
foreach ($skill in $skills) {
    $outDir = Join-Path $secretsHome $skill.Id
    foreach ($file in $skill.Files) {
        $encrypted = Join-Path $skill.SecretsDir $file
        $decrypted = Join-Path $outDir $file
        if (-not (Test-Path $encrypted)) { Warn "$($skill.Id)/$file missing from $($skill.SecretsDir)"; continue }

        $label = "$($skill.Id)/$file"
        $tmp = "$decrypted.tmp"
        # Plaintext a decrypt left where nothing reads it, warned about by name, never silently.
        $tmpLeft = "$label`: could not remove the decrypt at $tmp, which holds plaintext; the next run removes it"
        if (-not (Test-Path $outDir)) { New-Item -ItemType Directory -Path $outDir | Out-Null }
        # One an earlier run could not remove goes first; while it stays, sops cannot write there.
        if (-not (Remove-DecryptTemp $tmp)) {
            Warn "$label`: an earlier run left a decrypt at $tmp, which holds plaintext, and it still cannot be removed; skipped"
            continue
        }
        $decrypt = Invoke-Native sops decrypt --output $tmp $encrypted
        if (-not $decrypt.Ok -or -not (Test-Path $tmp)) {
            if (-not (Remove-DecryptTemp $tmp)) { Warn $tmpLeft }
            Warn "$label failed to decrypt (is this machine a recipient in .sops.yaml?)"
            continue
        }
        $record = Join-Path (Join-Path $secretsHome ".deployed\$($skill.Id)") "$file.sha256"
        try {
            $copy = Update-DecryptedSecret -Path $decrypted -Fresh $tmp -RecordPath $record -Check:$Check
        } catch {
            Warn "$label`: could not update $decrypted, left as it was: $($_.Exception.Message)"
            if (-not (Remove-DecryptTemp $tmp)) { Warn $tmpLeft }
            continue
        }
        # The three that keep the copy are not drift: a deploy keeps it too, and only a person
        # settles it, by re-encrypting the copy into the repo or deleting it.
        $settle = "re-encrypt it into $encrypted with hf-dotfiles-secrets, or delete it to take the repo's"
        switch ($copy.Action) {
            'Current' { Ok "$label current" }
            { $_ -in 'Created', 'Updated' } { Change "$label decrypted" }
            { $_ -in 'WouldCreate', 'WouldUpdate' } { $drift++; Warn "$label would be updated" }
            'LocalChanged' { Warn "$label`: $decrypted has changes the repo does not, so it was kept: $settle." }
            'Conflict' {
                Warn ("$label`: $decrypted and the repo have both changed since the last deploy, so it was kept. " +
                    "Merge the two by hand: sops edit $encrypted with hf-dotfiles-secrets, or delete the copy to take the repo's.")
            }
            'Unrecorded' {
                Warn ("$label`: $decrypted differs from the repo, and no earlier deploy recorded which side changed, " +
                    "so it was kept. Compare them, then $settle.")
            }
            default { throw "Update-DecryptedSecret returned unknown action '$($copy.Action)' for $label" }
        }
    }
}

# --- Phase 2 + 3: discover checkouts and link -----------------------------------------------------

function Get-OriginUrl { param([string]$Dir)
    try { $u = git -C $Dir remote get-url origin 2>$null; if ($LASTEXITCODE -eq 0) { return $u } } catch {}
    return $null
}

Say "" ; Say "Checkouts under: $($roots -join ', ')" Cyan
foreach ($root in $roots) {
    foreach ($dir in Get-ChildItem -Path $root -Directory) {
        foreach ($skill in $skills) {
            if (-not $skill.Marker) { continue }
            $markerDir = Join-Path $dir.FullName $skill.Marker
            if (-not (Test-Path $markerDir -PathType Container)) { continue }

            $origin = Get-OriginUrl $dir.FullName
            if (-not $origin -or $origin -notmatch [regex]::Escape($skill.Remote)) {
                Warn "$($dir.Name): has $($skill.Id) but origin '$origin' does not match '$($skill.Remote)'; skipped"
                continue
            }

            foreach ($file in $skill.Files) {
                $source = Join-Path (Join-Path $secretsHome $skill.Id) $file
                $target = Join-Path $markerDir $file
                $label = "$($dir.Name)\$($skill.Marker)\$file"
                if (-not (Test-Path $source)) { Warn "$label`: no decrypted source"; continue }

                if ($Check) {
                    $state = Test-ManagedLink -Path $target -Source $source
                    if ($state.IsCorrect) { Ok $label; continue }
                    $drift++
                    if ($state.Reason -eq "Missing") { Warn "$label`: missing" } else { Warn "$label`: exists and is not the managed link" }
                    continue
                }

                # Back up outside the checkout so plaintext never risks being committed there.
                $backupDir = Join-Path $secretsHome "backups\$($dir.Name)\$($skill.Id)"
                $link = Set-ManagedLink -Path $target -Source $source -BackupDir $backupDir
                if ($link.Action -eq "AlreadyCorrect") { Ok $label; continue }
                # A writer that replaces the file by rename (write a temp file, then move it over)
                # turns the link into a real file and leaves the decrypted copy as it was. A backup
                # that differs from the copy may hold new values, so it is a warning, not a change.
                # A JSON file that differs only in spelling holds nothing new (Get-SecretDataHash).
                if ($link.BackupPath -and -not (Test-SameSecretData $link.BackupPath $source -Name $file)) {
                    Warn ("$label`: was a real file that differs from $source; moved it to $($link.BackupPath) and linked. " +
                        "If it held new values, copy them into $source and re-encrypt it with hf-dotfiles-secrets.")
                } elseif ($link.BackupPath) {
                    Change "$label`: moved existing file to $($link.BackupPath)"
                }
                Change "$label`: linked"
            }
        }
    }
}

# Anything warned about is a reason to exit 1. The summary reports through Summary, which does
# not record, so these counts mean the same before and after it.
Say ""
if ($result.Warned -eq 0) {
    Summary Ok $(if ($Check) { "Everything in place." } else { "Done." })
} else {
    if ($drift -gt 0) { Summary Warn "$drift item(s) would change. Run deploy-secrets.ps1 to apply." }
    $problems = $result.Warned - $drift
    if ($problems -gt 0) { Summary Warn "$problems warning(s) that deploying will not fix; see above." }
}

Exit-WithResult $result $(if ($result.Warned -gt 0) { 1 } else { 0 })
