# dotfiles

One repo that configures every development machine its owner uses, Windows through `powershell/` and macOS through `macos/`. Files live here once and reach each machine by symlink, so an edit in the checkout is live immediately and reaches the other machines through git.

## Language

### What the repo manages

**Managed**:
Declared by this repo, and therefore this repo's to set and to report on. The word is the same for a link, a settings key and a skill secret, and it always means the same thing.
_Avoid_: owned, controlled, tracked (that means "in git")

**Unmanaged**:
Present on a machine but not declared here, and therefore left alone in every direction. This is the property that lets the installers be non-destructive: `~/.claude/settings.json` keeps its machine-local keys, and the repo's fragment never acquires them.
_Avoid_: foreign, external, user-owned

**Source**:
The file in this repo that a managed path is pointed at, or merged from.
_Avoid_: origin (that is a git remote, and `registry.psd1` uses it that way)

**Target**:
The path on the machine that a source is installed to. Every interface here takes the target first and the source second.
_Avoid_: destination, link path, dest

**Fragment**:
`ai/claude/settings.json`: a partial settings document merged into the live file rather than replacing it. The only managed thing that is merged instead of linked, because Claude Code writes to the same file.
_Avoid_: settings file, config (both are ambiguous with the live file)

**Live file**:
The machine's copy of something the repo also has a source for. Named to be said out loud against "the fragment" or "the source".
_Avoid_: installed file, real file (that means "not a symlink")

### The two kinds of managed thing

**Managed link**:
A target that is a symlink to a source. Four of them are `setup.ps1`'s on Windows and three `macos/setup.sh`'s on a Mac; the rest are `ai/install.sh`'s. `powershell/managed-link.ps1` is the one implementation in PowerShell and `ai/helpers/managed-link.sh` the one in sh, with the same backup policy.
_Avoid_: symlink (that is the mechanism, not the concept), dotfile link

**Managed key**:
A leaf path of the fragment, where arrays count as leaves and objects do not. Nothing outside that set is read or written in any direction.
_Avoid_: setting, key (unqualified)

**Displace**:
To move a real file that is sitting where a managed link belongs. It is moved, never deleted, and the link is then made. One policy, both languages.
_Avoid_: overwrite, replace, clobber

### Being in sync, or not

**Drift**:
A difference between a machine and the repo that re-running the installer would fix. Deliberately narrower than "any difference": live-only additions under a managed key are not drift, and neither is a failed decrypt or a decrypted copy kept for changes of its own, because no amount of re-running corrects any of them.
_Avoid_: diff, delta, out of sync

**Check**:
A report-only run: it says what would change and changes nothing. Every installer has one. It answers "is this machine in sync with the repo?", never "is this code correct?" — that question is the test suite's.
_Avoid_: verify, validate, test

**Component**:
One unit `ai/install.sh` installs, checks and uninstalls: CLAUDE.md, agents and rules (this repo's and the overlays'), skills, rig skills, overlay skills, Bruno collections, settings, secrets. Each has an `install_`, `uninstall_` and `check_` of its own.
_Avoid_: module, feature, part

**Sync**:
The scheduled pull-and-relink: `git pull --ff-only`, then the installers. On Windows a scheduled task runs `powershell/sync.ps1`; on a Mac a LaunchAgent runs `macos/sync.sh` ([ADR 0009](docs/adr/0009-a-launchagent-syncs-the-mac.md)). A machine is synced by it; a machine that matches the repo is *in sync*, which is a state, not this.
_Avoid_: update, refresh

### Machines

**Machine**:
One Windows or macOS install with a checkout of this repo. Its identity is its SSH key, and it opts into skill secrets by declaring `SearchRoots` in its `machine.local.psd1`; the same file lists its overlays and options.
_Avoid_: host, box, device

**Machine key**:
The name a machine's own files in an overlay's `machines/` go by: the Windows computer name, or a Mac's `HostName` (else its `LocalHostName`), uppercased (`MACBOOK`). Set once, as the first step of rebuilding a machine.
_Avoid_: hostname (a Mac has three names), machine name

**Data drive**:
The drive a Windows machine keeps its profile's caches and tool stores on instead of the system drive, named as `DataDrive` in its `machines/<KEY>.psd1`, or in its `machine.local.psd1`, which can also turn it off with `''`. A store moves to the same path on it, with a junction left at the old one.
_Avoid_: D: (the letter is the machine's choice), cache drive

**Checkout**:
A working copy of *another* project's repo, found one level under a search root, which may host a project skill needing secrets. This repo's own working copy is "the repo" or "the dotfiles checkout" — never a bare "checkout".
_Avoid_: clone, workspace, project (unqualified)

**Search root**:
A directory on a machine whose immediate children are checkouts, listed in `machine.local.psd1`. Per machine and git-ignored, because it is a local layout, not a shared fact.
_Avoid_: source root, projects directory, workspace

**Overlay**:
A private directory laid out like this repo's root, which the tooling reads from as well as from the repo: registries merge, every `aws/config` merges into one generated `~/.aws/config` and, on a Mac, every `ssh/config` into `~/.ssh/config`, `ssh/authorized_keys` from at most one overlay, each overlay's `git/gitconfig` is included (the owner's identity comes from one, since this repo ships none), its `ai/skills/` and `ai/agents/` are linked beside this repo's, and its `ai/rules/` are linked into `~/.claude/rules/`, beside this repo's `CLAUDE.md` and rules. Its `leak-check/terms.txt` says what must never reach this public repo. What may come from where is one table per language, in `ai/helpers/overlays.sh` and `powershell/overlays.ps1`. Listed per machine in `machine.local.psd1`, so no tracked file names one. An overlay is cut by audience (one person, or one employer), and one private repo may hold several.
_Avoid_: private repo (a repo may hold several overlays), layer, plugin

**Route folder**:
An extra Claude config folder (a `CLAUDE_CONFIG_DIR`) with its own login, for work that bills a different Claude subscription than `~/.claude`. An overlay names it in `ai/claude/config-dirs`, or in `machines/<KEY>.config-dirs` for one machine; `ai/install.sh` gives it everything it gives `~/.claude` but the MCP servers, and touches nothing else in it but for taking out of its `.claude.json` a server an overlay retires.
_Avoid_: profile, account folder, claude home (unqualified)

### Skills

**Shipped skill**:
A skill this repo owns, under `ai/skills/<name>/`, linked *out* into each agent's skills directory on every machine.
_Avoid_: skill (unqualified), global skill

**Project skill**:
A skill owned by another repo, living in that checkout's `.claude/skills/<id>/`. This repo does not supply the skill, only its secrets.
_Avoid_: skill (unqualified), local skill, app skill

**rig skill**:
A skill the rig checkout ships under its `skills/`, linked *out* by this repo exactly as a shipped skill is, but owned and versioned by rig. Present only on a machine that has a rig checkout.
_Avoid_: skill (unqualified), external skill, vendored skill (that is `matt-*`, a copy this repo owns)

**Rule**:
A guidance file under `ai/rules/`, linked into every Claude config folder's `rules/`, where Claude Code reads it beside `CLAUDE.md`. This repo's are path-scoped: guidance for one kind of file, loaded only when a session works on one. An overlay's are how one person's or one employer's working rules reach a session without this repo naming them. A rule name is linked from one place only, this repo's first.
_Avoid_: rule for a row of the overlay table, which is a row

**Overlay skill**:
A skill an overlay ships under its `ai/skills/`, linked *out* exactly as a shipped skill is, for a skill whose text names something private. A skill name is linked from one place only: a name this repo, rig or an earlier overlay already ships is not linked.
_Avoid_: skill (unqualified), private skill

### Secrets

**Skill secret**:
A credential a skill needs, committed encrypted here or in an overlay. A project skill's is symlinked into every matching checkout; a shipped skill's is only decrypted, and the skill reads it from `%USERPROFILE%\.agent-secrets\<id>\`, or `~/.agent-secrets/<id>/` on a Mac. Plaintext never enters git, in this repo or the app repos.
_Avoid_: credential, env file, secret (unqualified)

**Recipient**:
An age public key that can decrypt the secrets. Every machine is one, via its SSH key, and so is the recovery key, kept offline.
_Avoid_: key holder, member

**Marker**:
The path, relative to a checkout root, whose presence identifies that checkout as using a given project skill. Paired with an expected origin so a same-named skill elsewhere is not matched. A shipped skill's entry has neither.
_Avoid_: detector, sentinel, probe

**Registry**:
`ai/secrets/registry.psd1`, in the repo or an overlay: the declaration of every managed skill secret — its id, files, and for a project skill its marker and expected origin. Registries merge; an id may appear in only one.
_Avoid_: manifest (that is the tools one), catalogue, index

### Tools

**Manifest**:
`powershell/tools.psd1`, in this repo and in any overlay that ships one: the tools and programs a machine needs, declared. The manifests merge, and a tool id may appear in only one. Entries install only when missing; nothing is ever uninstalled, because a program on the machine and not in the manifest was installed on purpose. Two kinds of entry are upgraded: a uv tool older than its entry's `MinVersion`, reinstalled at that version or newer, and an npm entry marked `Upgrade`, brought to npm's latest version by the sync, on a Mac too. A winget entry's upgrade is only reported.
_Avoid_: package list, registry (that is the secrets one), tools file

**Deferred entry**:
A manifest entry marked `Unattended = $false`: safe to install only on a watched run, so the scheduled task reports it and leaves it. Not a failure, and it does not hold back the manifest hash.
_Avoid_: skipped, blocked, manual (that is a `Source`, for entries nothing can install)

**Option**:
A named group of manifest entries (`Optional = '<name>'`) that only machines opting in get: the install and its manual steps together. A machine opts in by listing the name under `OptionalTools` in an overlay's `machines/<KEY>.psd1` or its `machine.local.psd1`; on any other machine the option is reported as available, never as missing.
_Avoid_: profile, feature flag, extra

**Install method**:
What an entry's `Source` field names: `winget`, `npm`, `uv` (a Python tool, `uv tool install`), `github-release` (a repo's latest release asset, run silently; a private repo's through the signed-in `gh`), `download` (an installer at a fixed `Url`, run silently) or `manual`. The field is called `Source` for history; in prose it is the install method, because a source is a file in this repo.
_Avoid_: source (that is the repo file a managed path points at), provider, package manager

**Overlay Brewfile**:
An overlay's `macos/Brewfile`, or its `machines/<KEY>.Brewfile` for one Mac: the Homebrew bundle a Mac applies with `brew bundle`, in overlay order and the machine's last. The macOS counterpart of a manifest, kept separate from it because the two share tool names and nothing else ([ADR 0008](docs/adr/0008-a-brewfile-per-overlay.md)). This repo ships none.
_Avoid_: manifest (that is `tools.psd1`), package list

### Reporting

**Outcome**:
One reported fact about a run, of exactly five kinds — ok, changed, warned, to do, error. Each prints a line and records it; anything that is not one of those is chatter and only prints.
_Avoid_: message, log line, status

**Result**:
What a script returns to a caller: the counts of each outcome, plus the messages. It exists because `Write-Host` does not survive a call boundary in Windows PowerShell 5.1, so a caller that reads printed output reads nothing.
_Avoid_: output, report, summary (that is the closing line, which is deliberately not recorded)
