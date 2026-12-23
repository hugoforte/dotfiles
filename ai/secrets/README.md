# Skill secrets

Credentials that project-level skills need (for example a database-query skill in an app repo) are stored here or in an overlay, encrypted, decrypted once per machine, and symlinked into every checkout that has the skill. Plaintext never enters git: not this repo, not the app repos.

## How it works

```
<root>/ai/secrets/<skill>/<file>       encrypted with SOPS + age, committed
                                       <root> is this repo or an overlay
        │  deploy-secrets.ps1 (sops decrypt)
        ▼
%USERPROFILE%\.agent-secrets\<skill>\<file>   plaintext, one copy per machine
        │  symlink
        ▼
C:\source\<checkout>\.claude\skills\<skill>\<file>   every matching checkout
```

- **Encryption**: SOPS with age recipients. Key names stay readable, values are encrypted, so diffs make sense.
- **Identity per machine**: its SSH key at `~/.ssh/id_ed25519`. SOPS finds it automatically. The private key never leaves the machine.
- **Recovery key**: a plain age key whose private half is kept offline, on no machine. Its public half is a recipient in every overlay's `.sops.yaml`; rotating it means replacing it there and running `sops updatekeys`. It bootstraps a new machine and survives the loss of every laptop.
- **Registry**: `registry.psd1` lists each managed skill, the marker path that identifies a checkout using it, the expected origin URL, and the files.
- **Per machine**: `machine.local.psd1` (git-ignored, copy the example) lists the directories whose children are checkouts, e.g. `C:\source`, the machine's overlays, and the optional tools it installs (`OptionalTools`, read by `install-tools.ps1`, which also reads them from an overlay's `machines/<KEY>.psd1`). It may also set or turn off the machine's `DataDrive`, read by `install-data-drive.ps1`.
- **Overlays**: private directories laid out like this repo's root, usually in a private repo. Each may carry its own `ai/secrets/registry.psd1`, `ai/secrets/<skill>/` and `.sops.yaml`. The registries of this repo and every overlay merge; a skill decrypts from the directory that registered it, and the same skill id in two registries is an error. No tracked file here names an overlay. The same overlays also supply `aws/config` (every one merged into `~/.aws/config`), `ssh/authorized_keys` (the keys that may log in over SSH, from at most one overlay) and git config fragments to `powershell/setup.ps1`, and skills, rules, agents and Bruno collections to `ai/install.sh`.
- **Deploy**: `powershell/deploy-secrets.ps1` merges the registries, decrypts, discovers checkouts one level under each search root, verifies each one's origin contains the registry's `Remote`, and links the files in. `sync.ps1` runs it after `install.sh` on machines whose `machine.local.psd1` declares `SearchRoots`. On a Mac, `macos/deploy-secrets.sh` does the same into `~/.agent-secrets/`, readable by its owner alone, and `macos/sync.sh` runs it on the same condition. It reads the registries with awk, so each entry must put each key on a line of its own with a quoted value, `Files` as one `@(...)` on one line, as they all do, and a `Remote` beside every `Marker`; an entry it cannot read is an error.

Safety properties of the deploy script:

- Idempotent. Re-running changes nothing when everything is in place.
- A real file found where a link should go is moved to `%USERPROFILE%\.agent-secrets\backups\<checkout>\<skill>\` (`~/.agent-secrets/backups/<checkout>/<skill>/` on a Mac), never left inside the checkout and never deleted.
- A failed decrypt leaves the previous decrypted copy untouched.
- A decrypted copy is never lost. Each deploy records the SHA-256 of the decrypt it put in place, or found already there, in `%USERPROFILE%\.agent-secrets\.deployed\<skill>\<file>.sha256` (`~/.agent-secrets/.deployed/` on a Mac). A copy that differs from the repo's decrypt is replaced only when it still matches that record, so only the repo changed (a rotation) and git history holds what it replaces. A copy with changes of its own (keys provisioned on this machine, say) is kept; so is one where both sides changed, and one with no record to tell by. Each of those warns on every run, `-Check` included, and exits 1 until the copy is re-encrypted into the repo ("Add or update a secret file") or deleted to take the repo's. They are not drift, since a deploy keeps them. On Windows a `.json` file is compared by the data it holds, so a copy that differs from the decrypt only in key order, indentation, line endings or a UTF-8 byte order mark is current; a `.json` file that is not valid JSON, and every other file, is compared byte for byte (on a Mac, every file is). File times play no part: re-encrypting for a new recipient, a fresh clone or a branch checkout rewrites an encrypted file without changing what it holds. Logs name files, never values.
- Each decrypt goes to a temporary file beside the copy first (`<file>.tmp`, `<file>.XXXXXX` from `mktemp` on a Mac), and it is plaintext. One that cannot be removed (held open by a scanner, say) is warned about by name, and the next run removes any it finds before decrypting.
- A real file where a checkout's link belongs that differs from the decrypted copy is backed up as above, and also warned about, naming the backup: a writer that replaces a file by rename (a temp file moved over it) turns the link into a real file and never reaches `.agent-secrets`, so the backup may hold new values.
- `-Check` reports what would change and exits 1 on drift.
- An overlay listed in `machine.local.psd1` that does not exist is an error on every run, not a skip.
- `ai/install.sh --check` runs `check-encrypted.sh` for this repo and for each overlay's `ai/secrets/`; it fails if any file under `<skill>/` lacks SOPS metadata. `check-encrypted.sh <dir>` audits one directory.

## Secrets in an overlay

Everything below works the same inside an overlay, with two differences: run the commands from the overlay directory so SOPS picks up the overlay's own `.sops.yaml` (this repo holds no secrets, so it ships no `.sops.yaml` of its own), and audit with `check-encrypted ai/secrets`, the `bin/` command on PATH that runs `check-encrypted.sh` from wherever dotfiles is checked out. Commit and push in the overlay's repo, not this one.

## Commands

```powershell
.\powershell\deploy-secrets.ps1           # decrypt, discover, link
.\powershell\deploy-secrets.ps1 -Check    # report only
```

On a Mac:

```sh
sh macos/deploy-secrets.sh                # decrypt, discover, link
sh macos/deploy-secrets.sh --check        # report only
```

## Add or update a secret file

Run in Git Bash from the root of the overlay that holds the secret, whose `.sops.yaml` has the creation rule. This repo ships no `.sops.yaml`, so a secret kept here needs one added first. SOPS matches the creation rule on the output path, hence `--filename-override`. The `tr` strips carriage returns, which the dotenv parser rejects.

```sh
tr -d '\r' < /path/to/plain/.secrets.env > /tmp/plain.env
sops encrypt --filename-override ai/secrets/<skill>/.secrets.env /tmp/plain.env > ai/secrets/<skill>/.secrets.env
rm /tmp/plain.env
sops decrypt ai/secrets/<skill>/.secrets.env | sed -n 's/=.*//p'     # sanity check: key names only
```

The sanity check prints key names, never values. An agent's tool call follows the same rule for every decrypt: it never goes to stdout, but into a variable or a child process inside a script, compared in memory, with only key names, lengths or true/false printed.

Edit an existing file in place without a plaintext copy on disk. In PowerShell, the profile sets `SOPS_EDITOR` to `code --wait`, so the file opens in VS Code and is re-encrypted when you close its tab:

```sh
sops edit ai/secrets/<skill>/.secrets.env
```

New skill: add an entry to `registry.psd1`, encrypt its files as above, run `deploy-secrets.ps1`, commit.

A secret written on a machine first, into `%USERPROFILE%\.agent-secrets\<skill>\`, goes into the repo the same way, in the same step that wrote it and before any other work: encrypt that copy as above (it is the `/path/to/plain` file), commit, push and open the PR. Provisioning is done only once that PR is open; until then the secret exists on this machine only. Meanwhile each deploy keeps the copy and warns that it has changes the repo does not, so the sync log shows it on every run; once re-encrypted, the deploy finds it current. When the deploy says both changed, the repo moved on too (another machine's change, a rotation): `sops edit` the repo's file to hold both, then delete the copy, and the next deploy takes the merged file.

A shipped skill (one under `ai/skills/`) has no checkout to link into. Give its entry only `Id` and `Files`; `deploy-secrets.ps1` decrypts the files to `%USERPROFILE%\.agent-secrets\<Id>\` and links nothing, and the skill reads them from there. Linking into `ai/skills/<name>/` instead would put plaintext inside this repo's checkout.

## Add a machine

On the new machine:

```sh
ssh-keygen -t ed25519 -N "" -C "$(whoami)@$(hostname) dotfiles" -f ~/.ssh/id_ed25519
gh auth refresh -h github.com -s admin:public_key      # once per gh login
gh ssh-key add ~/.ssh/id_ed25519.pub --title "$(hostname) dotfiles"
```

Then, from any machine that can already decrypt, add the new public key to the `.sops.yaml` of every overlay the machine should read (all your keys are listed at `https://github.com/hugoforte.keys`), and of this repo if it holds secrets. Re-encrypt from inside each one:

```sh
cd <overlay>
sops updatekeys -y ai/secrets/*/.secrets.env ai/secrets/*/keys.local.json
git commit -am "Add <hostname> as secrets recipient" && git push
```

Back on the new machine: `.\powershell\install-overlays.ps1 -Repo <owner>/<private-repo>`, which clones the overlays, lists them in `machine.local.psd1` and deploys. On a Mac, clone the overlay repo, list its overlays and `SearchRoots` in `machine.local.psd1` by hand, and run `sh macos/deploy-secrets.sh`.

**No other machine available?** Use the recovery key: paste it into `%APPDATA%\sops\age\keys.txt` on the new machine (`~/Library/Application Support/sops/age/keys.txt` on a Mac), do the `updatekeys` step there, push, then delete `keys.txt`.

## Remove a machine

Delete its line from each `.sops.yaml` it is in, run the same `sops updatekeys` command in each, commit, push. That machine can decrypt nothing committed after that point. If an overlay's `ssh/authorized_keys` lists the same key, delete it there too: the key logs in over SSH until it is gone.

## Rotate a credential

`sops edit` the file, commit, push. Every machine picks it up on its next sync and every checkout reads the new value through its link.
