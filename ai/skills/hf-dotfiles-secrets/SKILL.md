---
name: hf-dotfiles-secrets
description: Manage the encrypted skill secrets in the dotfiles repo. Use when a skill needs credentials on a new machine, a secret file must be added, updated or rotated, a machine must be added or removed as a recipient, or deploy-secrets.ps1 reports problems.
---

# Dotfiles secrets

The procedures live in `ai/secrets/README.md` of the dotfiles repo. Read it first, then follow the matching section. Do not improvise around SOPS.

## Ground rules

- Never print a decrypted value into the conversation. In an agent's tool call a decrypt never goes to stdout: read it into a variable or a child process inside a script, compare in memory, and print only key names, lengths or true/false.
- Never write plaintext into any git checkout. Temporary plaintext goes under `/tmp` and is removed in the same step.
- Never copy a private key between machines. Each machine generates its own SSH key; only public keys travel.
- Every change ends with `sh ai/secrets/check-encrypted.sh` passing and a commit.
- This repo is public. A secret that belongs to an employer, a customer or anything else private goes in a private overlay, never here: SOPS leaves file names and key names in plaintext, and so does the registry.
- A skill may be registered in an overlay rather than here: the machine's `machine.local.psd1` lists them. Work on an overlay's secret from inside that overlay, so its own `.sops.yaml` applies, and commit in the overlay's repo. The README's "Secrets in an overlay" has the details.

## Which section

| Situation | Section in the README |
|---|---|
| A checkout's skill lacks its secret files | run `deploy-secrets.ps1`; if the skill is unknown, "Add or update a secret file" |
| New laptop | "Add a machine" |
| Laptop lost or retired | "Remove a machine" |
| A credential changed | "Rotate a credential" |
| Decrypt fails on this machine | this machine is not a recipient: "Add a machine" |
| A stray real file was found where a link belongs | it was moved to `%USERPROFILE%\.agent-secrets\backups\`; compare before discarding |
| You wrote or provisioned a secret on this machine, in `%USERPROFILE%\.agent-secrets\<skill>\` | re-encrypt that copy into the repo in the same step, before any other work: "Add or update a secret file". Provisioning is done only once the PR that holds it is open; until then the secret exists on this machine only |
| Deploy says a copy "has changes the repo does not", or "differs … no earlier deploy recorded", and kept it | the same: re-encrypt it, or delete it only once you know the repo's is the one to keep |
| Deploy says a copy and the repo "have both changed" | merge both into the repo's file with `sops edit`, then delete the copy: "Add or update a secret file" |
| Deploy says a checkout's file "was a real file that differs" and names a backup | something replaced the link; move any new values from the backup into the decrypted copy and re-encrypt it |

## Verifying

```powershell
.\powershell\deploy-secrets.ps1 -Check
```

```sh
./ai/install.sh --check
```

Both must exit 0 when you are done.
