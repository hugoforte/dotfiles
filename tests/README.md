# Tests

Fixture tests for the parts of this repo that can be tested without touching the machine you
are on. CI runs all of it on every pull request (`.github/workflows/check.yml`).

## Running them

```sh
sh tests/run.sh                      # the POSIX sh suite
```

```powershell
.\tests\Run-Pester.ps1               # the PowerShell suite (needs Pester 5)
```

Both are runnable from any directory and both exit non-zero when something fails. Neither
reads or writes `~/.claude`, `$HOME` or `%USERPROFILE%`.

If `Run-Pester.ps1` says Pester 5 is missing:

```powershell
Install-PackageProvider NuGet -MinimumVersion 2.8.5.201 -Scope CurrentUser -Force
Install-Module Pester -MinimumVersion 5.0 -Scope CurrentUser -Force -SkipPublisherCheck
```

The first line installs the NuGet provider up front. Without it, `Install-Module` stops to ask for it, which a non-interactive shell, such as an agent's, cannot answer. `-SkipPublisherCheck` lets Pester 5 install beside the Pester 3 Windows ships, which is signed by a different publisher.

It will not install it for you. Nothing in this repo installs something behind your back.

## What is covered, and why only this

The interfaces that are functions of their arguments, which is the only reason any of this is
testable yet:

| Under test | Seam | Shipped in |
| --- | --- | --- |
| `ai/helpers/settings-reconcile.sh` | `reconcile_settings <direction> <target> <fragment> [bin]` takes both paths, and the `bin/` its hooks point at | #13 |
| `powershell/output.ps1` | the result object is data, not console text | #14 |
| `ai/secrets/check-encrypted.sh` | a pure function of a directory tree | #12 |
| `powershell/managed-link.ps1` | three verbs, and both paths are arguments | #6 |
| `powershell/authorized-keys.ps1` | two verbs, and both paths are arguments | this change |
| `powershell/decrypted-secret.ps1` | `deploy-secrets.ps1`'s phase 1 verdict: the copy, the fresh decrypt and the record of the last deploy are arguments, so no sops runs | this change |
| `powershell/generated-file.ps1` | through `authorized-keys.ps1` and `aws-config.ps1`, whose tests drive it | #80 |
| `powershell/aws-config.ps1` | the target and the roots are arguments | #80 |
| `ai/helpers/aws-config.sh` | through `macos/setup.sh`, whose fixtures list the overlays | #80 |
| `ai/helpers/generated-file.sh` and `ai/helpers/ssh-config.sh` | through `macos/setup.sh`, whose fixtures list the overlays; `ssh -G` reads the merged file where ssh is installed | #86 |
| `powershell/git.ps1` | the merge verdict is a function of two refs, and `-Yes` opens the delete | #21 |
| `ai/helpers/managed-link.sh`'s `link` / `unlink_managed` / `check_link` | the same contract in sh, in a helper that only defines functions, so it is sourced as it is | #6 |
| `ai/skills/hf-t3-handoff/t3.mjs`'s `handoffTitles` and `matchingProject` | exported, and the script only acts when run directly | #14 |
| `ai/skills/hf-t3-handoff/t3.mjs`'s `destination`, `readFrom` and `title` | exported, or a command that reads no server; the other computer's projects and the `--from` file are fixtures | hugoforte/dotfiles#94 |
| `ai/skills/hf-t3-handoff/t3.mjs`'s `tokenName`, `tokenHost`, `tailscaleClis`, `tailscalePeerNames`, `doesNotResolve`, `unresolvedOrigin` and `probe` | exported; the `tailscale status --json` output and the fetch error are arguments and `fetch` is stubbed, so tailscale is never run and no request is made | hugoforte/dotfiles#58 |
| `ai/skills/*/*.schema.json` | each is read as data: it must be JSON, and every key an object schema requires must be one of its properties | this change |
| `powershell/native.ps1` | the command is an argument, and the verdict is the exit code | #15 |
| `bin/md-lint.mjs`'s `markdownlintArguments` and `hasOwnConfig` | exported, and the script only acts when run directly | this change |
| `powershell/user-path.ps1`'s `Add-PathEntry`, `Get-PathPrunePlan`, `Select-ScratchRoots`, the backup and `Invoke-UserPathPrune` | the PATH list, the scratch roots, the entries to keep and whether a folder exists are arguments, and the backup goes to `TestDrive:`; `Invoke-UserPathPrune` runs against Pester mocks of the registry reads and writes, and `Add-UserPathEntry` is not run | this change |
| `powershell/relaunch.ps1` | the bound parameters and both paths are arguments; the command it builds runs a stub script from a `TestDrive:` folder whose name holds an apostrophe | this change |
| `powershell/tool-selection.ps1` | which entries a machine gets, the release asset, the installed-program match, the reading of `uv tool list`, a uv tool's `MinVersion` check and picking the processes that run from a uv tool's environment are functions of their arguments; `install-tools.ps1` reads the registry, runs uv and downloads | this change |
| `powershell/install-tools.ps1 -IfChanged`'s state file | run from a fixture checkout whose manifest holds one npm entry, with a fixture `LOCALAPPDATA`; `npm` is a stub that lists the package as installed, on a `PATH` that holds only it and Windows itself | this change |
| `powershell/upgrade-tools.ps1` | run from a fixture checkout with a manifest of its own and a fixture `LOCALAPPDATA`; `npm` and `winget` are stubs that record their arguments, on a `PATH` that holds only them and Windows itself, so nothing real is asked or installed | this change |
| `powershell/cswap-task.ps1` | the scheduled task's command is built from the cswap and log paths it is given, and each test runs a tick in a child `powershell.exe` against a stub `cswap.cmd` under `TestDrive:` | this change |
| `powershell/sign-in-check.ps1` and `bin/claude-sign-in.cmd` | the logins, the clock, the state and secrets files and the push are arguments: `Invoke-SignInCheck` sends through a scriptblock the test records, and the logins come from stub `cswap.cmd` and `claude.cmd` under `TestDrive:`, so no login is read and no request is made; `claude-sign-in.cmd` runs with a PATH of stubs and System32 alone and a fixture `USERPROFILE`, so no real `claude` or `cswap` can run | this change |
| `powershell/app-upgrade-push.ps1` | the clock, the two state files, the alert config and the send are arguments, so the suite records each push and no request is made | this change |
| `powershell/github-release.ps1` | the repo, pattern and directory are arguments; GitHub and `gh` are Pester mocks of `Invoke-RestMethod`, `Invoke-WebRequest` and `Invoke-Native`, so no request reaches GitHub and `gh` is never run; `Get-HttpStatusCode` reads a real error from an `HttpListener` on localhost, and the test is skipped, saying why, where one cannot bind | this change |
| `ai/helpers/overlays.sh` and `powershell/overlays.ps1` | the machine.local.psd1, the overlays and the computer name are fixtures; each rule is asked through the interface, and `overlays-parity.test.sh` diffs what both languages read of one fixture, on Windows only | hugoforte/dotfiles#67 |
| `ai/helpers/leak-check.sh` | the repo is a fixture git repo, the terms are fake (from `LEAK_CHECK_TERMS` or a fixture overlay), and `gh` is a stub that prints a pull request's text | hugoforte/dotfiles#70 |
| `ai/install.sh`'s extra Claude config folders | `HOME` and the overlay list are fixtures, so the folders it fills are temp directories | this change |
| `ai/install.sh`'s failure reporting | `HOME` and the overlay list are fixtures; an unwritable directory, a settings fragment that is not JSON and a file size limit of zero (which makes bash's here-documents fail as a full disk does) are the failures | this change |
| `macos/setup.sh` | `HOME` and the overlay list are fixtures, and `uname`, `scutil` and `brew` are stubs on `PATH`, so it runs on any OS and installs nothing | this change |
| `macos/bootstrap.sh` | dotfiles and the overlay repo are fixture repos cloned with plain git, `gh`, `brew`, `scutil`, `jq` and `node` are stubs, and `sudo` is `macos-bootstrap-sudo-stub.sh`, which remembers a password until `sudo -k` as a tty timestamp does, so the suite can tell a run that asks once from one that asks again | hugoforte/dotfiles#106 |
| `macos/zshrc` | sourced by `zsh -f` through a fixture `~/.zshrc` link; skipped where zsh is missing | this change |
| `macos/deploy-secrets.sh` | `HOME`, the registries and the checkouts are fixtures, and `sops` is a stub that "decrypts" by dropping a prefix | this change |
| `macos/sync.sh` | the repo and the overlay repo are clones of fixture origins, so its pulls are real; `brew` and `sops` are stubs | this change |
| `macos/upgrade-tools.sh` | `HOME` and the overlay are fixtures; `brew`, `nvm` and its `npm` are stubs that record their arguments, and a second `npm`, first on `PATH`, stands for another Node's, so the suite can tell it never ran | this change |
| `macos/install-sync-agent.sh` | `HOME` is a fixture and `launchctl` a stub; where `plutil` exists the plist must pass its lint | this change |
| `macos/check-sign-ins.sh` | `HOME`, the overlay and the clock (`SIGN_IN_CHECK_NOW`, in UTC) are fixtures; `cswap` and `claude` are stubs in the fixture `~/.local/bin`, and `curl` a stub that records its arguments and standard input, so the suite can tell the token never reached a command line | this change |
| `macos/push-app-upgrades.sh` | `HOME`, the overlay and the clock (`APP_UPGRADES_NOW`, in UTC) are fixtures, and `curl` is a stub that records its arguments, standard input and body | this change |
| `macos/install-cswap-agent.sh` | `HOME` is a fixture, `launchctl` (which remembers what it loaded), `cswap` (which reports a version) and `uv` (which installs a current `cswap`) are stubs, and `PATH` holds only them and the system's tools; the agent's command is run through `/bin/sh` against the stub; where `plutil` exists the plist must pass its lint | this change |

**Everything else is untestable on purpose, not by oversight.** `setup.ps1`, `sync.ps1`,
`install-sync-task.ps1`, `install-cswap-task.ps1`, and `install-tools.ps1` / `deploy-secrets.ps1` without `-Check` read
their targets from globals at the point of use and mutate the real machine. The seam that
would fix that is [#11](https://github.com/hugoforte/dotfiles/issues/11). Until it lands, do
not add a test that runs any of them — add the seam first.

## Why plain `sh` and not `bats`

`bats` is the better-known tool and the argument for it is real. It lost on two counts: it
would need an entry in `powershell/tools.psd1` and an install on every machine, and
bats-on-Git-Bash is a known source of friction on exactly the platform this repo targets. The
suite is around thirty assertions of "did this equal that", so `assert.sh` carries it.

If the suite outgrows a helper — setup/teardown hooks, tagging, parallelism — `bats` is the
upgrade path and this is the note saying so.

## CI runs windows-latest and macos-latest, and only those

Not a default anyone forgot to change ([ADR 0006](../docs/adr/0006-ci-adds-macos-for-the-mac.md)).
Each job is the evidence for the machines on its OS. The macOS job runs the sh suite under
`/bin/sh` with BSD tools and plain `ln -s`, which is what a Mac runs; it runs no Pester, since
the PowerShell scripts configure Windows. A sh test whose input is spelled
differently per OS, such as a path separator, spells it the way that OS does.

The Windows job stays as it was. Both defects this repo has actually shipped were invisible on
any other platform:

- `Write-Host` writes to the information stream, which **Windows PowerShell 5.1** does not
  capture through `| Out-String`. The scheduled task logged a hardcoded `"ok"` for runs that
  warned, for as long as that went unnoticed.
- **jq on Windows emits CRLF**, and `.gitattributes` here is `* text=auto eol=lf`.
  `settings_write_json` strips `\r` for that reason alone.

A Linux or macOS runner passes both vacuously. That is worse than not testing them, because it looks
like coverage. For the same reason the workflow's PowerShell steps use `shell: powershell`
(5.1), never `pwsh` (7.x) — 5.1 is what the scheduled task runs.

The markdown step lints an **allowlist** of the docs this repo writes, not the whole tree:
`.github/prompts`, `ai/agents` and `ai/skills` are generated or vendored, carry a few hundred
findings between them, and are not ours to fix. That is the same reasoning
`powershell/markdownlint.jsonc` gives for being an allowlist of rules rather than the stock
set minus exceptions — a linter that is always red gets ignored.

## Adding a test

- Shell: a new `tests/<thing>.test.sh`. `tests/run.sh` finds it; nothing needs registering.
  Source `assert.sh`, work in a temp directory you create and remove.
- PowerShell: a new `tests/<Thing>.Tests.ps1`. Pester discovers it.

One behaviour per assertion, named so a failure reads as a sentence. If a test needs the real
machine to pass, it is the wrong test.

Two traps that have already cost time here:

- **Pester's `TestDrive` is per file, not per test.** Without a `BeforeEach` handing each test
  its own directory, a test sees the links the previous one left behind. `ManagedLink.Tests.ps1`
  calls `New-WorkDir` for exactly this reason.
- **POSIX sh has no `local`.** `ai/helpers/managed-link.sh`'s `link()` and `check_link()` assign `src`, `dst`,
  `backup` and `actual` in the *caller's* shell, so a test using those names as its own
  variables gets silently corrupted. `managed-link.test.sh` uses `repo` and `saved`.

And check your suite can fail before you trust it. Break the thing under test in a scratch copy,
confirm the right assertions go red, restore. Every suite here has been through that.
