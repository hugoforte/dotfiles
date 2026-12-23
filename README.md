# dotfiles

Personal, symlink-based setup for Windows and macOS development machines: shell profile, git and AWS CLI config, tools, and AI coding-agent configuration (Claude Code, Codex, Copilot). Clone it on every machine, run its setup, and edits made anywhere flow through git. A scheduled task keeps each Windows machine pulled and linked. Windows is set up by `powershell/`, a Mac by `macos/` ([ADR 0007](docs/adr/0007-a-parallel-macos-entry-point.md)).

## What is managed

| Area | Source in repo | Installed to | Installer |
|---|---|---|---|
| PowerShell profile + helper functions | `powershell/` | `$PROFILE` and the all-hosts profile (symlinks) | `powershell/setup.ps1` |
| AWS CLI profiles (SSO, no secrets) | each overlay's `aws/config` | `%USERPROFILE%\.aws\config`, `~/.aws/config` on a Mac (generated: every source merged) | `powershell/setup.ps1`, `powershell/sync.ps1`, `macos/setup.sh` |
| SSH client config on a Mac | each overlay's `ssh/config` | `~/.ssh/config` (generated: every source merged) | `macos/setup.sh` |
| The SSH keys that may log in | an overlay's `ssh/authorized_keys` | `~/.ssh/authorized_keys`: a copy on Windows, a symlink on a Mac | `powershell/setup.ps1`, `powershell/sync.ps1`, `macos/setup.sh` |
| Git identity | `git/`, and `macos/gitconfig` on a Mac | `~/.gitconfig` (symlink) | `powershell/setup.ps1`, `macos/setup.sh` |
| Per-org git identities and other overlay git config | an overlay's `git/gitconfig` | included by `~/.gitconfig-overlays` (generated) | `powershell/setup.ps1`, `powershell/sync.ps1`, `macos/setup.sh` |
| zsh profile on a Mac: Homebrew, `bin/` on PATH, `dotfiles-check` | `macos/zshrc` | `~/.zshrc` (symlink) | `macos/setup.sh` |
| A Mac's tools | an overlay's `macos/Brewfile` and `machines/<KEY>.Brewfile` | installed via `brew bundle` | `macos/setup.sh` |
| Agent skills | `ai/skills/<name>/`, here or in an overlay | `~/.claude/skills` and every extra Claude config folder's `skills`, `~/.codex/skills`, `~/.copilot/skills` (symlinks) | `ai/install.sh` |
| Bruno API collections | an overlay's `bruno/<collection>/` | `~/bruno/<collection>` (symlinks) | `ai/install.sh` |
| Claude Code global instructions | `ai/CLAUDE.md` | `~/.claude/CLAUDE.md` and each extra Claude config folder's (symlinks) | `ai/install.sh` |
| Claude Code rules, guidance for one kind of file (`paths:` in the frontmatter) | `ai/rules/*.md` | `~/.claude/rules/` and each extra Claude config folder's (symlinks) | `ai/install.sh` |
| Claude Code sub-agents | `ai/agents/*.md` | `~/.claude/agents/` and each extra Claude config folder's (symlinks) | `ai/install.sh` |
| Claude Code settings (model, plugins, skill listing, allowlist, the environment its shells get) | `ai/claude/settings.json` | merged into `~/.claude/settings.json` and each extra Claude config folder's | `ai/install.sh` |
| Claude Code MCP servers | an overlay's `ai/claude/mcp.json` | set by name in `~/.claude.json`'s user scope; extra Claude config folders get none; names under `removedMcpServers` taken out of every account's `.claude.json` | `ai/install.sh` |
| Extra Claude config folders, one login each | an overlay's `ai/claude/config-dirs`, and `machines/<KEY>.config-dirs` for one machine | the folders it names get the same as `~/.claude` | `ai/install.sh` |
| Skill secrets (encrypted with SOPS + age) | `ai/secrets/<skill>/`, here or in an overlay | `%USERPROFILE%\.agent-secrets\` (`~/.agent-secrets/` on a Mac), then symlinked into every checkout that has the skill (shipped skills read them in place) | `powershell/deploy-secrets.ps1`, `macos/deploy-secrets.sh` |
| Commands for every shell, agents' included (`md-lint`, `check-encrypted`, `leak-check`, and uv's and Claude Code's `cswap` and `claude`), and `claude-sign-in` for Windows shells (cmd, PowerShell) | `bin/`, and `~\.local\bin` | the user PATH, with stale entries pruned on request | `powershell/setup.ps1`, `powershell/sync.ps1` |
| Tools and programs a machine needs | `powershell/tools.psd1`, here or in an overlay | installed via winget, npm, uv and GitHub releases | `powershell/install-tools.ps1` |
| Tool upgrades: npm CLIs marked `Upgrade` upgraded, winget and Homebrew upgrades reported | `Upgrade = $true` in a `powershell/tools.psd1` | npm's latest version installed; the rest a line each in the sync log, once a day | `powershell/upgrade-tools.ps1` and `macos/upgrade-tools.sh`, run by `powershell/sync.ps1` and `macos/sync.sh` |
| Caches and tool stores off the system drive, on a machine with a data drive | `powershell/data-drive.ps1`, and `DataDrive` in an overlay's `machines/<KEY>.psd1` | each store moved to the same path on the data drive, a junction left behind, and the tool's location variable set (`npm_config_cache`, `HF_HOME`, …) | `powershell/install-data-drive.ps1`, run by `powershell/setup.ps1` and `powershell/sync.ps1` |
| Default markdownlint rules | `powershell/markdownlint.jsonc` | passed to `markdownlint-cli2` by `bin/md-lint` | none (used in place); `markdownlint-cli2` itself comes from `powershell/tools.psd1` on Windows and an overlay's `macos/Brewfile` on a Mac |
| Automatic pull-and-relink | `powershell/sync.ps1` | Windows scheduled task "Dotfiles Sync" | `powershell/install-sync-task.ps1` |
| Automatic pull-and-relink on a Mac | `macos/sync.sh` | LaunchAgent `local.dotfiles.sync`, logging to `~/Library/Logs/dotfiles-sync.log` | `macos/install-sync-agent.sh` |
| Claude account rotation (`cswap auto`), on machines with the `claude-swap` option | none | Windows scheduled task "Claude Swap Auto", at sign-in and every minute, logging to `%LOCALAPPDATA%\dotfiles\cswap-auto.log` | `powershell/install-cswap-task.ps1` |
| Claude account rotation (`cswap auto`) on a Mac that installs claude-swap | none | LaunchAgent `local.dotfiles.cswap-auto`, at login and every minute, logging to `~/Library/Logs/cswap-auto.log` | `macos/install-cswap-agent.sh` |
| "Sign-ins due" phone push, for Claude logins near their end ([Sign-in warnings](#sign-in-warnings)) | `powershell/sign-in-check.ps1`, `macos/check-sign-ins.sh`; where to push, in an overlay's `ai/claude/sign-in-alerts` | one ntfy push a day per machine at most | `powershell/sync.ps1`, `macos/sync.sh` |
| "App upgrades" phone push, for declared apps that are behind ([App upgrades](#app-upgrades)) | `powershell/push-app-upgrades.ps1`, `macos/push-app-upgrades.sh`; the same `ai/claude/sign-in-alerts` | one silent ntfy push every 7 days per machine at most | `powershell/sync.ps1`, `macos/sync.sh` |
| Copilot repo instructions and prompts | `.github/` | used in place by GitHub Copilot | none |
| Engineering-skill config for this repo | `AGENTS.md`, `docs/agents/` | used in place by Claude Code | none |

## Quick start (new Windows machine)

1. Turn on Developer Mode (Settings > System > For developers) so symlinks work without elevation.
2. Clone the repo anywhere, for example `C:\source\dotfiles`.
3. PowerShell profile and AWS config:

   ```powershell
   cd C:\source\dotfiles\powershell
   .\setup.ps1
   .\install-sync-task.ps1
   ```

   `setup.ps1` links both PowerShell profiles and `~/.gitconfig`, writes `~/.aws/config` (when a source exists), `~/.gitconfig-overlays` and, when an overlay ships `ssh/authorized_keys`, `~/.ssh/authorized_keys`, backs up any real file it displaces, installs everything in [powershell/tools.psd1](powershell/tools.psd1), and offers to reload the profile. `install-sync-task.ps1` registers the "Dotfiles Sync" task (at logon and every 4 hours). Both are safe to re-run.

   `setup.ps1` elevates itself, but **not for the symlinks** — those work unelevated once Developer Mode is on. It elevates so winget installs the manifest machine-wide; unelevated it would quietly fall back to `--scope user`. See [ADR 0002](docs/adr/0002-mklink-not-new-item.md).

   `setup.ps1` installs NVM for Windows but no Node, so it reports the npm tools as failed. Open a new elevated PowerShell and run `nvm install lts`, `nvm use lts`, `npm config set prefix "$env:APPDATA\npm" --location=user` and `dotfiles-tools`, which installs them. The prefix keeps global npm packages in one folder for every Node version NVM holds; without it each version has its own, and npm loses sight of the ones installed under another.

   To see what it would do without doing any of it:

   ```powershell
   .\setup.ps1 -Check
   ```

   **The user PATH.** `setup.ps1` and every sync keep the repo's `bin/` and `~\.local\bin` on the user PATH. `~\.local\bin` is where uv installs its tools, `cswap` among them, and where Claude Code's installer puts `claude`; a shell that says `cswap` or `claude` is "not recognized" was opened before it was added, or on a machine that has not run setup since. Agents leave entries behind too: a `dotnet` first run with `DOTNET_CLI_HOME` in a scratch folder adds `<that folder>\.dotnet\tools`, one more each time. `setup.ps1` lists the entries it would prune, each with its reason: in a temp folder (the user's and the machine's `TEMP` and `TMP`, `%LOCALAPPDATA%\Temp`, or a drive's top-level `Temp` or `tmp`), not a full path (`/tmp\…`, `D:Temp…`), pointing at a folder that no longer exists, or a duplicate. Run `.\setup.ps1 -PruneUserPath` to remove them. It does this before it asks for elevation, as the signed-in user, and saves the old value to `%LOCALAPPDATA%\dotfiles\user-path-<time>.<kind>.txt` first and prints the path. It never removes `bin/`, `~\.local\bin` or `~\.dotnet\tools` (the .NET SDK adds that one once per user and never again), and never touches the machine PATH. It does not count as missing a folder under your profile (an installer can put one on PATH before it creates it), one on a drive or share that is not there, or one it may not read; the temp-folder and full-path rules come first, so such a folder in a temp folder (`Z:\Temp\tool` on a disconnected drive) still goes. `-Check` reports stale entries and the sync logs how many, without removing them. Claude Code's shells get `DOTNET_ADD_GLOBAL_TOOLS_TO_PATH=false` from [ai/claude/settings.json](ai/claude/settings.json), so their `dotnet` first runs add no more. To put an old value back, from the repo: `. .\powershell\user-path.ps1; Restore-UserPathBackup <backup file>`.

4. AI tooling, from Git Bash:

   ```sh
   ./ai/install.sh
   ./ai/install.sh --check
   ```

5. Private configuration: register the machine as a SOPS recipient in each overlay (see [ai/secrets/README.md](ai/secrets/README.md), "Add a machine"), then add the overlay repo:

   ```powershell
   .\powershell\install-overlays.ps1 -Repo <owner>/<private-repo>
   ```

   It clones the repo beside this one, lists its overlays in `ai\secrets\machine.local.psd1` (created from the example if missing, with `SearchRoots` set to the folder this checkout is in), and runs `sync.ps1` to apply them.

## Quick start (new Mac)

One command, on a Mac with nothing installed:

```sh
sh -c "$(curl -fsSL https://raw.githubusercontent.com/hugoforte/dotfiles/main/macos/bootstrap.sh)" bootstrap --overlays <owner>/<private-repo> --name <NAME>
```

`macos/bootstrap.sh` asks for the password once, on its standard input, so run it as above rather than piping it into `sh`. It hands the password to Homebrew's sudo for the run, through `SUDO_ASKPASS`, because Homebrew forgets sudo's cached credentials before each cask's installer. It signs `gh` in through the browser if it is not signed in. `DOTFILES_BRANCH` and `OVERLAY_BRANCH` clone the two repos at those branches, to try a branch on a new Mac before it merges; a checkout already there is pulled as it stands. Then it does the steps below in order: it names the Mac, installs Homebrew (with the Xcode Command Line Tools), `gh`, `jq` and `node`, clones this repo and the overlay repo into `~/source` (`--dir` for elsewhere), and writes `ai/secrets/machine.local.psd1` listing every overlay in the repo (`--only` for some). It then runs `setup.sh`, the sync agent, each overlay's own `macos/bootstrap.sh`, and the secrets deploy, and ends with the check. It is safe to re-run. By hand, the steps are:

1. Name the Mac. Its files in an overlay's `machines/` are found by its `HostName` (else its `LocalHostName`), uppercased:

   ```sh
   sudo scutil --set ComputerName <NAME>
   sudo scutil --set LocalHostName <NAME>
   sudo scutil --set HostName <NAME>
   ```

2. Install the Xcode Command Line Tools (`xcode-select --install`) and [Homebrew](https://brew.sh), then `brew install gh jq node` and `gh auth login`. The `agent-guard` hook needs `node`, and `macos/setup.sh` fails without it.
3. Clone this repo and each overlay repo, for example under `~/source`, and list the overlays in `ai/secrets/machine.local.psd1` (copy the example; the paths are POSIX paths).
4. Run the setup, and check it:

   ```sh
   sh macos/setup.sh
   sh macos/setup.sh --check
   ```

   `setup.sh` links `~/.zshrc`, `~/.gitconfig` and `~/.ssh/authorized_keys` (each when a source exists), writes `~/.aws/config` and `~/.ssh/config` (each when a source exists) and `~/.gitconfig-overlays`, applies each overlay's Brewfile and this Mac's with `brew bundle`, then runs `ai/install.sh`. It backs up any real file it displaces and is safe to re-run. `--check` changes nothing and exits 1 if anything would change; `dotfiles-check` in a new terminal runs it. `~/.zshrc` is a link into this repo, so lines that are this Mac's alone, and what installers such as nvm want to append, go in `~/.zshrc.local`, which it sources.

5. Keep the Mac in sync:

   ```sh
   sh macos/install-sync-agent.sh
   ```

   It installs a LaunchAgent that runs `macos/sync.sh` at login and every 4 hours ([ADR 0009](docs/adr/0009-a-launchagent-syncs-the-mac.md)): pull this repo and each overlay repo, run `rig update` when there is a rig checkout, run `setup.sh` (with `brew bundle` only when a Brewfile changed), deploy the skill secrets, and once a day upgrade the npm CLIs marked `Upgrade` and report Homebrew's upgrades. `dotfiles-sync` runs it now. Safe to re-run; `--uninstall` removes it.

6. Skill secrets: add the Mac as a SOPS recipient in each overlay (see [ai/secrets/README.md](ai/secrets/README.md), "Add a machine"), set `SearchRoots` in `machine.local.psd1`, and run `sh macos/deploy-secrets.sh`. The sync deploys them from then on.

## Private configuration: overlays

This repo holds nothing private. Anything that is, such as employer AWS accounts, a work email, or skill secrets whose key names say too much, lives in an **overlay**: a directory in a private repo, laid out like this repo's root. A machine lists its overlays in the git-ignored `ai/secrets/machine.local.psd1`, so no tracked file here names one. One private repo may hold several overlays, one per audience, so an employer's overlay can later move to a repo the employer owns.

What an overlay can supply, and how:

- `ai/secrets/registry.psd1` and `ai/secrets/<skill>/`: merged with every other registry; a skill id may be registered only once.
- `ai/skills/<name>/`: linked beside this repo's skills by `ai/install.sh`, for a skill whose text names something private; a skill name may be shipped from only one place.
- `ai/rules/<name>.md`: guidance beside this repo's `CLAUDE.md` and rules, linked by `ai/install.sh` into `~/.claude/rules/` and every extra Claude config folder's `rules/`, which Claude Code reads with `CLAUDE.md`; a rule name may be shipped from only one place. `ai/install.sh` links only the folder's own `.md` files, not its subfolders', and every linked file is loaded, so keep notes about them elsewhere or in a block-level HTML comment, which Claude Code strips before loading. This is where one person's or one employer's working rules go.
- `ai/agents/<name>.md`: agents linked beside this repo's agents; a name this repo or an earlier overlay already ships is not linked.
- `bruno/<collection>/`: linked into `~/bruno` by `ai/install.sh`, so Bruno opens every overlay's collections from one home; a collection name may be shipped from only one place.
- `ai/claude/config-dirs`: extra Claude config folders, one absolute or `~/…` path per line (`#` starts a comment). `ai/install.sh` gives each the same as `~/.claude`; see [Claude accounts](#claude-accounts).
- `machines/<KEY>.config-dirs`: the same, for one machine only, found by its Windows computer name, or on a Mac by its `HostName` (else its `LocalHostName`), uppercased.
- `ai/claude/sign-in-alerts`: where the "sign-ins due" and [app upgrades](#app-upgrades) pushes go, and which secret holds their token; see [Sign-in warnings](#sign-in-warnings). Only one source across all overlays.
- `ai/claude/mcp.json`: MCP servers for Claude Code, shaped like a project's `.mcp.json` (`{"mcpServers": {"<name>": {…}}}`). `ai/install.sh` sets each by name in the user scope of `~/.claude.json`, leaving the rest of the file and any server added with `claude mcp add` alone; the first overlay to declare a name keeps it. It writes only when a server is missing or differs, under Claude Code's own lock on the file, after a backup; a `.claude.json` that is not a JSON object, or is a link, is reported and left alone. A server no overlay declares any more stays, since one added by hand looks the same, unless an overlay retires it: each name in its `removedMcpServers` (`{"removedMcpServers": ["<name>", …]}`, beside or instead of `mcpServers`) is taken out of `~/.claude.json` and out of every extra Claude config folder's `.claude.json`, hand-added or not, on every sync, with the same lock and backup, and `--check` fails while one is still there. claude-swap switches accounts inside the one `~/.claude.json`, so that reaches every account it switches between, and the copies it keeps lose the server too: each account's under `configs/` (restored over `~/.claude.json` when that is missing or unreadable) and each `cswap run` session profile's under `sessions/`, in `~/.claude-swap-backup` or, on Linux, `$XDG_DATA_HOME/claude-swap` (by default `~/.local/share/claude-swap`). An account copy is rewritten without a lock, since claude-swap's is a file lock `sh` cannot take, and without a backup, since it is one; a copy that changes while it is being rewritten is left for the next sync. A copy that is a link or not a JSON object is warned about and left, as in an extra folder. Only the user scope is touched, never a project's servers. A running Claude session keeps the server's tools until it restarts. A name one overlay declares is never removed for another, nor anything while an overlay's `mcp.json` is invalid: install warns and `--check` fails. In an extra folder, a `.claude.json` that is a link or not a JSON object is warned about and left, never failing the sync, and `--check` fails on it. The extra Claude config folders get none: a server signs in as someone, and each of those folders is another account, so one it needs is added there by hand with `claude mcp add`. A server that signs in with OAuth needs `/mcp` once per machine, since the token is kept in the machine's credential store; never put a token in this file.
- `aws/config`: AWS CLI profiles. Every one in this repo and the overlays is merged into a generated `~/.aws/config`, the repo first and then the overlays in the order listed; the same section in two of them is an error. Add a profile in its overlay: an edit to `~/.aws/config` is backed up and replaced on the next sync ([ADR 0010](docs/adr/0010-aws-config-is-generated.md)).
- `ssh/config`: ssh client configuration, on a Mac only, such as an `Include` of the host config an employer's installer drops in `~/.ssh/config.d/`. Every one in this repo and the overlays is merged into a generated `~/.ssh/config` (mode 600), in the same order as `aws/config`, each opening with `Match all` so it starts in global scope; ssh keeps the first value it finds for a single-value setting, so an earlier source wins, even where its block is broader: a `Host *` default in an earlier overlay beats a specific `Host` block in a later one. `IdentityFile`, `CertificateFile`, `LocalForward`, `RemoteForward`, `DynamicForward` and `SendEnv` add up across sources instead, so two overlays' `IdentityFile` for one host are both tried. Put `Host *` defaults in the last-listed overlay, or under a `Match` that leaves the other overlays' hosts out. A `~/.ssh/config` dotfiles did not write is backed up before it is replaced; with no `ssh/config` anywhere, one of your own is left alone ([ADR 0011](docs/adr/0011-ssh-config-is-generated.md)).
- `ssh/authorized_keys`: the public keys that may log in to the machine over SSH, put at `~/.ssh/authorized_keys` by setup and every sync; only one overlay may ship it, and this repo never does. A Mac links it. Windows gets a copy headed by a comment naming its source, which the unelevated sync rewrites whenever the source changes; a file it did not write is backed up first. Once no listed overlay ships it, setup and the sync remove the link or copy they made, so the keys stop working; `--check`/`-Check` report it until then. On a Mac, sshd follows the link and refuses the keys unless the overlay checkout and every directory above it up to your home are yours and not group- or world-writable. An administrator's account reads that file only once `sshd_config`'s `Match Group administrators` block is gone; turning the SSH server on is the overlay's to do.
- `git/gitconfig`: included, in overlay order, by the generated `~/.gitconfig-overlays`. This repo ships no name or email, so the git identity comes from here, and until one does git refuses to commit (`user.useConfigOnly`). The last setting git reads wins, so list an overlay that sets a default `[user]` before one whose `includeIf` sets another for its remotes.
- `powershell/tools.psd1`: merged with this repo's manifest by `install-tools.ps1`; a tool id may be declared only once. Its entries may be optional, so an overlay can declare its own options.
- `machines/<KEY>.psd1`: the machine's `OptionalTools`, found by its Windows computer name, uppercased, and added to those in `machine.local.psd1`, so a machine's options are tracked and survive the machine. It may also name the machine's `DataDrive` (`DataDrive = 'D:'`), where `install-data-drive.ps1` keeps the profile's caches and tool stores; `machine.local.psd1`'s wins when both name one, and `DataDrive = ''` there turns it off. Only one source across all overlays. The overlays themselves stay in `machine.local.psd1`, since this file is found through them.
- `macos/Brewfile`: applied on every Mac that lists the overlay, with `brew bundle`, in overlay order ([ADR 0008](docs/adr/0008-a-brewfile-per-overlay.md)).
- `machines/<KEY>.Brewfile`: one Mac's own tools, found by its `HostName` (else its `LocalHostName`) uppercased and applied after the overlays' Brewfiles. Only one source across all overlays.
- `leak-check/terms.txt`: what must never reach this public repo, one case-insensitive regular expression per line; every overlay's merge, and `leak-check` fails on a match without printing it. See [Leak check](#leak-check).
- `macos/bootstrap.sh`: run by `macos/bootstrap.sh` here, after setup and the sync agent, for the steps of a new Mac that are the overlay's to know. It must be safe to re-run; the sync never runs it.
- `machines/`: the files above that belong to one machine each, named by its key. `install-tools.ps1` warns when an overlay has this folder and no `<KEY>.psd1` in it, so a misnamed file is not silent.

The sync task pulls each overlay repo and re-applies all of these, so a change pushed to an overlay reaches every machine that lists it. Skills, rules, agents and Bruno collections are linked by `ai/install.sh`, which the sync runs before it pulls the overlays, so an overlay's change to them lands one sync later. Tools are installed after the pull, so an overlay's tool lands on the same sync. `install-overlays.ps1` is idempotent; re-run it when an overlay repo gains an overlay.

## Leak check

This repo is public, so nothing private may merge into it. `leak-check` (in `bin/`, on PATH like `check-encrypted`) checks the checkout you run it in. It fails on:

- a private term, in a file or in a file's path
- an email address outside the domains kept for examples and tests, GitHub's and Anthropic's noreply senders, and a public forge's `git@` remote
- a private key, a token, or a real SSH public key
- a UTF-16 file, which it cannot read

With `--pr <n>` it also checks that pull request's title, body, commit messages and commit authors, which are public too. A finding names the file and line (or the part of the pull request) and which rule, never what matched.

The private terms never live here. Locally they are every overlay's `leak-check/terms.txt`, from the overlays the dotfiles checkout that `leak-check` belongs to lists, so run it from a rig worktree before you push. In CI they are the `LEAK_CHECK_TERMS` repository secret, which `.github/workflows/leak-check.yml` gives the check on every pull request, and again whenever its title or body is edited. A fork's or Dependabot's pull request gets no secret, so there it runs the generic rules alone; anywhere else, an empty secret fails the run. A term that is not a valid regular expression, or matches every line, fails the check by its line number. After an overlay's terms change, refresh the secret from them:

```sh
leak-check --terms | gh secret set LEAK_CHECK_TERMS -R hugoforte/dotfiles
```

`--terms` always reads the overlays, never the secret, and refuses to print an empty list. It does print the terms, so pipe it straight into `gh` and never into a log. The overlay repo's own daily scan stays: it also covers this repo's history, every branch, and issue and pull request comments and their edit history, which a check on one pull request never sees.

## Claude accounts

Claude Code keeps its login, history and settings in one config folder, `~/.claude` unless `CLAUDE_CONFIG_DIR` names another. Two things here let work run on more than one Claude subscription without signing in and out by hand.

### Route folders: one login per kind of work

A **route folder** is an extra Claude config folder with its own login, for work that should bill a different subscription than `~/.claude` does. Which folders a machine has is private, since a folder's name usually says whose work it is for, so an overlay names them, one per line, in `ai/claude/config-dirs`:

```text
# route folders
~/.claude-client   # client work
```

A folder that only one machine should have goes in the overlay's `machines/<KEY>.config-dirs` instead, in the same format. `KEY` is the machine's Windows computer name, or on a Mac its `HostName` (else its `LocalHostName`), uppercased, the same key its other `machines/` files use. A machine reads its own file beside `ai/claude/config-dirs` and ignores every other machine's.

A line is one absolute path (`/…`, `C:\…` or `C:/…`) or one under the home directory (`~/…` or `~\…`); a path may hold spaces. A `#` at the start of a line, or after a space, starts a comment. A folder named twice, or `~/.claude` itself, is set up once. A path that is neither is skipped with a warning, and `--check` reports it as drift.

`ai/install.sh` makes each one a full Claude home: the same `CLAUDE.md`, agents, rules, skills and managed settings as `~/.claude`, and `--check` reports each folder's links and settings as it does `~/.claude`'s. The overlays' MCP servers are the exception: they sign in as someone, so they go to `~/.claude` alone, and a folder that needs one adds it under its own login. It never touches a folder's login (`.credentials.json`), history or projects, nor its `.claude.json` beyond taking out a server an overlay retires. A folder an overlay stops naming is left as it is.

Sign a folder in once, with the account it is for:

```sh
CLAUDE_CONFIG_DIR=~/.claude-client claude auth login
```

**In T3 Code**, the route is chosen per project. Under Settings → Providers, add a Claude provider instance for each route folder and set its "CLAUDE_CONFIG_DIR path" to the folder. Then, in each project that belongs to a route, use the project's provider switch to turn that route's instance on and the default Claude instance off, so no thread in it can start on another account. The switch is a T3 Code server setting, one click per project; nothing here writes it.

Outside T3 Code, a session uses `~/.claude` unless it is started with `CLAUDE_CONFIG_DIR` set.

### claude-swap: several accounts in `~/.claude`

[claude-swap](https://github.com/realiti4/claude-swap) (`cswap`) holds several logins for `~/.claude` and switches between them. `cswap auto` watches the active account's 5-hour and 7-day usage and moves to the account with the most left before the limit is reached; Claude Code picks up the new login on its next message. It is an option: list `claude-swap` under `OptionalTools` in `ai/secrets/machine.local.psd1` and run `dotfiles-tools`, which installs `uv` and then claude-swap with `uv tool install`. Then:

1. Sign each account into `~/.claude` in turn (`claude auth login`) and run `cswap add` after each. Do not `/logout` between them: that can revoke the login just added. From claude-swap 1.3.0, `cswap login` adds another account, and `cswap login <n>` signs a stored one in again, without touching the active login.
2. Run `.\powershell\install-cswap-task.ps1`. It registers the "Claude Swap Auto" scheduled task, which runs one `cswap auto --once` hidden at every sign-in and every minute after, and starts it now. It logs to `%LOCALAPPDATA%\dotfiles\cswap-auto.log` as UTF-8, moving a log over 1 MB to `cswap-auto.log.1` first, as the Mac does. Re-running it is safe; `-Uninstall` stops and removes it.
3. `cswap list` shows every account's usage and which one is active. uv installs `cswap` in `~\.local\bin`, which `setup.ps1` and the sync keep on the user PATH; if a new shell says it is "not recognized", see "The user PATH" under [Quick start (new Windows machine)](#quick-start-new-windows-machine). An account it marks "re-login needed" has a dead refresh token: sign it in again as step 1 says.

claude-swap's entry in `powershell/tools.psd1` has a `MinVersion`, the oldest release both kinds of machine accept: releases before 1.3.0 quarantined healthy logins as refresh-token-dead and stopped reading usage, so `cswap auto` never switched, and lack `cswap login`; 1.7.0 is the release the [sign-in warnings](#sign-in-warnings) were proven on. On Windows `dotfiles-tools` counts an older claude-swap as missing and reinstalls it at that version or newer, but never while `cswap` is running, since uv would leave it half removed; it says so and tries again on its next run. `install-cswap-task.ps1` stops the task, upgrades an older claude-swap and starts the task again, so re-running it is the quick way. On a Mac `macos/install-cswap-agent.sh` upgrades it through uv, and its `--check` reports it. A machine registered before the task ran `--once` keeps the old task until `install-cswap-task.ps1` is run again.

On a Mac, claude-swap is not an option but a Brewfile line: `uv "claude-swap"`, beside `brew "uv"`, in an overlay's `macos/Brewfile` or `machines/<KEY>.Brewfile`, and `brew bundle` installs it. Add the accounts as in step 1 and run `sh macos/install-cswap-agent.sh`, in either order: before any account is added, each run logs that the login is not one it manages. The script installs the LaunchAgent `local.dotfiles.cswap-auto`, which runs one `cswap auto --once` at login, now and every minute, and logs to `~/Library/Logs/cswap-auto.log`. Each run first moves a log over 1 MB to `cswap-auto.log.1`, and an upgraded claude-swap is picked up by the next run. Re-running the script with nothing changed leaves the agent alone; `--check` reports drift, and `--uninstall` removes it, which comes before uninstalling claude-swap, or the agent goes on trying to run it every minute. Keep the auto-switch in claude-swap's menu bar off: with both on, two engines poll the usage API. The Mac keeps the login in the Keychain, which Claude Code caches for about 30 seconds, so a running session moves to the new account within half a minute of a switch.

claude.ai connectors (Atlassian, Microsoft 365 and the like) belong to a claude.ai account, not to a machine, so after a switch new sessions get the other account's connectors. Set up the connectors you need on every account in the rotation.

claude-swap rotates `~/.claude` only. A route folder with one account needs no rotation.

### Sign-in warnings

A Claude Code login lasts about 30 days from its browser sign-in, and refreshes do not extend it. A setup-token lasts a year but drops the claude.ai connectors and Remote Control, so every login here is a normal one, and each machine warns before one ends.

On every sync, `powershell/sign-in-check.ps1` (Windows) and `macos/check-sign-ins.sh` (Mac) read each login on the machine: every account `cswap list --json` lists, the login in `~/.claude` when it is not one of those, and each extra Claude config folder. They only read, through `cswap list --json` and `claude auth status --json`, and never sign anything in or out. A login is due when it ends within 5 days, has ended, is not signed in, or, for a claude-swap account, its refresh failed (`relogin_required`) or it holds no stored login (`no_credentials`). A claude-swap older than its `MinVersion` is not read; that is due too, with the command that upgrades it. So is a login the check could not read (a command that failed or printed something other than its JSON), named with the command that failed, and one whose end date does not parse; the other logins are still read and pushed. On Windows `claude` is the one first on PATH, as a shell finds it, since Claude Code is installed through npm there; a stray `claude.exe` in `~\.local\bin` can be months older and print no end date.

When any login is due, the machine sends one push, at most once a day and not before 08:00 machine time, titled "Sign-ins due on MACHINE", with a line per login:

```text
DESK: me@example.com, ends 2027-01-10 (in 4 days). Run: claude-sign-in 1
DESK: other@example.com, refresh failed. Run: claude-sign-in 2
```

The push carries no sign-in link or code. Its command runs at that machine:

- **Windows:** `claude-sign-in` (in `bin/`, on the user PATH) opens the sign-in in an Edge InPrivate window. A private window holds no claude.ai session, so the page asks which account to sign in, rather than signing in the account the browser holds or landing on the chat start page. `claude-sign-in <n>` signs claude-swap's account n in again (`cswap login <n> --browser`), `claude-sign-in` alone the login in `~/.claude`, and `claude-sign-in --config-dir <folder>` another folder's. For that one command it points Claude Code's `BROWSER` at `bin/open-inprivate.cmd`, runs the `claude` first on PATH, and adds `~\.local\bin`, where uv puts `cswap`, at the end of PATH. Every InPrivate window shares one session until the last one closes, so close them all between two sign-ins, or the second signs in the first one's account.
- **Mac:** `cswap login <n>`, or `claude auth login`, with `CLAUDE_CONFIG_DIR` set for another folder and cleared for `~/.claude`. Each prints a link: open it in a private window, sign in as the account the line names, and paste the code back.

Where the push goes is private, so an overlay names it in `ai/claude/sign-in-alerts`, as `key=value` lines:

```text
url=https://ntfy.example.net/alerts
secrets=some-skill/.secrets.env
token-key=NTFY_TOKEN
```

`url` is the ntfy topic's https address, `secrets` the secrets file under `~/.agent-secrets` that holds an ntfy access token (`tk_…`), and `token-key` the token's name in it. The token goes only in the request's Authorization header; on a Mac curl reads it from standard input, so it is never on a command line. With no such file, no token, or a push the server refuses or cannot take, the sync logs why and tries again on its next run: the day is recorded only once a push has gone. The sync also logs each login with its end date.

`.\powershell\check-sign-ins.ps1` (on a Mac, `sh macos/check-sign-ins.sh`) runs the check now. `-DryRun` (`--dry-run`) prints what it would push and sends nothing; `-Test` (`--test`) pushes every login now, due or not, which proves a machine's pushes reach the phone. Neither records the day.

### App upgrades

The sync installs no upgrade of a winget or Homebrew package, since the app may be open with unsaved work. It tells the phone instead, in one push per machine titled "N app upgrades on MACHINE", with a line per declared package that is behind:

```text
Git.Git: 2.47.0.2 -> 2.56.1.2
astral-sh.uv: 0.10.7 -> 0.14.0
```

- **It is quiet.** A version is told once per machine, and never again. New ones are collected for one push at most every 7 days, not before 08:00 machine time, at ntfy's low priority, which makes no sound. Nothing new means no push.
- **It fits.** A push over ntfy's message limit is cut, and ends with "and N more, see the sync log". The ones left out count as told.
- On a Mac, "(unless self-updated)" marks a cask that updates itself and whose own version Homebrew cannot read.
- The npm CLIs the sync upgrades are not in it.

It goes where the [sign-in warnings](#sign-in-warnings) go, with the same token, and is recorded only once it has gone, so one that could not go is tried again on the next sync. `.\powershell\push-app-upgrades.ps1 -DryRun` (on a Mac, `sh macos/push-app-upgrades.sh --dry-run`) prints what would be pushed now and sends nothing.

## Keeping machines in sync

- Edit files in this repo, commit, push.
- Other machines pull and re-link automatically via the scheduled task, or the LaunchAgent on a Mac, or on demand with `dotfiles-sync` in PowerShell or zsh. Symlinked files pick up edits without re-running anything; new files need a re-link, which the sync does.
- Every installer has a report-only mode that changes nothing and exits non-zero if anything is out of sync: `./ai/install.sh --check`, `.\powershell\setup.ps1 -Check`, `.\powershell\deploy-secrets.ps1 -Check` and `dotfiles-tools -Check`, and on a Mac `sh macos/setup.sh --check` and `sh macos/deploy-secrets.sh --check`. Each reports links that are missing, replaced by a real file, or pointing elsewhere; `deploy-secrets` also reports decrypted copies the repo would update and ones it keeps for changes of their own. They answer "is this machine in sync with the repo?" — not "is this code correct?", which is what `tests/` is for.
- Tools are declared in [powershell/tools.psd1](powershell/tools.psd1). Add an entry, commit, push, and every machine installs it on its next sync — the sync only does this work when a manifest, or the machine's options, have actually changed. Entries marked `Unattended = $false` are skipped by the scheduled task and wait for `dotfiles-tools`; `dotfiles-tools -Check` reports what is missing without installing anything.
- An installed tool is not upgraded, with two exceptions: a uv tool older than its entry's `MinVersion`, and an npm entry marked `Upgrade = $true`, which the sync brings to npm's latest version on every machine that has it, the Mac's nvm Node included; with `Unattended = $false` too, the sync only logs that upgrade. An npm upgrade is stopped after 5 minutes, and one that did not finish is made again by the next sync. For winget and Homebrew packages the sync only writes `upgrade available` with both versions to its log, once a day, and [tells the phone](#app-upgrades), since an app may be open with unsaved work: upgrade those by hand with `winget upgrade --id <id>` or `brew upgrade <name>`. `.\powershell\upgrade-tools.ps1 -Check`, or `sh macos/upgrade-tools.sh --check`, reports all of it now and changes nothing; without the flag it makes the npm upgrades too.
- Optional tools install only on machines that ask for them. An entry with `Optional = 'openwhispr'` belongs to that option; list the name under `OptionalTools` in an overlay's `machines/<KEY>.psd1` (or in `ai/secrets/machine.local.psd1`) and run `dotfiles-tools` to install it, its first-run step included. Machines that don't list it are told it is available. A machine without skill secrets can write that file just for `OptionalTools`: the sync deploys secrets only when it also declares `SearchRoots`.

## Layout

- [powershell/](powershell/README.md): profile, setup, sync, AWS, Git and rig helper functions
- `macos/`: a Mac's setup and its check, sync and its LaunchAgent, secrets deploy, `zshrc` and `gitconfig`
- [aws/](aws/README.md): how the AWS CLI config is supplied
- [ai/](ai/README.md): agent skills, Claude Code config, installer
- [.github/](.github/instructions/README.md): Copilot instructions and reusable prompts
- [tests/](tests/README.md): fixture tests for the parts that can be tested without touching the machine you are on; CI runs them on every pull request
- [GLOSSARY.md](GLOSSARY.md): the glossary — what "managed", "drift", "checkout" and the rest mean here
- [docs/adr/](docs/adr/): the decisions a reader would otherwise try to undo, and why
- [docs/agents/](docs/agents/): issue tracker, triage labels and domain-doc conventions read by the engineering skills
- [RELEASES.md](RELEASES.md): change log
