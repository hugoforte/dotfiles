# AI tooling

Configuration for AI coding agents (Claude Code, Codex, Copilot). Everything is installed by symlink, so a `git pull` updates the live config. `powershell/sync.ps1` does the pull and re-link, on a schedule or via `dotfiles-sync`.

## What is in here

| Path | What it is |
|---|---|
| `skills/<name>/` | Agent skills. Each folder has a `SKILL.md`. Linked into every tool's skills directory. |
| `CLAUDE.md` | Global Claude Code instructions, linked to `~/.claude/CLAUDE.md`. |
| `agents/*.md` | Claude Code sub-agents: `implementation-planner`, `code-reviewer`, `unit-test-writer`, `bug-root-cause-analyzer`, `note-taker`, `prompt-optimizer`, `task-orchestrator`. Each is triggered by its own description. |
| `rules/*.md` | Claude Code rules for one kind of file, each path-scoped in its frontmatter; linked into `~/.claude/rules/`. |
| `claude/settings.json` | Fragment merged into `~/.claude/settings.json`: model, plugins, marketplaces, UI prefs, a read-only tool allowlist. |
| `install.sh` | Installer, checker and uninstaller for all of the above. |
| `validate-settings.sh` | Prints a summary of `~/.claude/settings.json` (needs `jq`). |
| `helpers/` | `output.sh` (colored output, same prefixes as `powershell/output.ps1`) and `settings-reconcile.sh` (the managed-key spec, and the merge, check and export directions over it). |
| `licenses/` | License and pinned version for vendored third-party skills. |
| `secrets/` | Encrypted credential files for project-level skills, deployed by `powershell/deploy-secrets.ps1`. See [secrets/README.md](secrets/README.md). |

## Installing

From Git Bash on Windows, or any POSIX shell:

```sh
./ai/install.sh              # install everything
./ai/install.sh --check      # report drift, change nothing (exit 1 on drift)
./ai/install.sh --uninstall  # remove the symlinks to what it links now, and dangling ones into its sources
./ai/install.sh --help       # component flags: --skills-only, --no-settings, ...
```

| Component | Source | Target | Needs |
|---|---|---|---|
| `CLAUDE.md` | `ai/CLAUDE.md` | `~/.claude/CLAUDE.md` | symlinks |
| Agents | `ai/agents/*.md`, then `<overlay>/ai/agents/*.md` | `~/.claude/agents/` | symlinks; an overlay agent whose name this repo or an earlier overlay already ships is not linked |
| Rules | `ai/rules/*.md`, then `<overlay>/ai/rules/*.md` for each overlay in `ai/secrets/machine.local.psd1` | `~/.claude/rules/`, which Claude Code reads beside `CLAUDE.md`; a rule with `paths:` in its frontmatter loads only for the files it matches | symlinks; an overlay rule whose name this repo or an earlier overlay already ships is not linked: install warns, `--check` fails |
| Skills | `ai/skills/*/` | `~/.claude/skills/`, `~/.codex/skills/`, `~/.copilot/skills/` (the last two only when the tool dir exists) | symlinks |
| Extra Claude config folders | `<overlay>/ai/claude/config-dirs`, one absolute or `~/…` path per line (`#` starts a comment), and `<overlay>/machines/<KEY>.config-dirs`, the same for the one machine whose key is `KEY` (`COMPUTERNAME` on Windows, the `HostName`, else `LocalHostName`, on a Mac; uppercased) | each folder named gets what `~/.claude` gets in the `CLAUDE.md`, agents, rules, skills, rig skills, overlay skills and settings rows, once however often it is named, but none of the MCP servers; its login, history and projects are never touched, nor its `.claude.json` beyond taking out a server an overlay retires; a path that is not absolute is skipped with a warning | the same as those rows, and a path that is not absolute fails |
| rig skills | `<rig checkout>/skills/*/`, the checkout being `RIG_ROOT`, else `D:\rig`, `C:\rig`, `~/rig` | the same three skills directories | symlinks; a machine without rig links nothing and is not drifted |
| Overlay skills | `<overlay>/ai/skills/*/`, for each overlay in `ai/secrets/machine.local.psd1` | the same three skills directories | symlinks; a name this repo, rig or an earlier overlay already ships is not linked: install warns, `--check` fails |
| Settings | `ai/claude/settings.json` | merged into `~/.claude/settings.json`, backup taken first | `jq` (`winget install jqlang.jq`) |
| MCP servers | `<overlay>/ai/claude/mcp.json`, shaped like a project's `.mcp.json`; none ships from this repo | each server set by name in `~/.claude.json`'s user scope, never in an extra Claude config folder, which is another account; servers added by hand and the rest of the file are left alone; each name under the file's `removedMcpServers` is taken out of `~/.claude.json`, every extra folder's `.claude.json` and each account and session copy claude-swap keeps | `jq`; a name an earlier overlay declares is not set, and one an overlay declares is not removed: install warns, `--check` fails, as it does on a server missing or changed, or a removed one still there |

Symlinks on Windows need Developer Mode (Settings > System > For developers) or an elevated shell. On Git Bash the script sets `MSYS=winsymlinks:nativestrict` so `ln -s` makes real symlinks instead of silently copying.

An existing real file or directory at a target path is never overwritten; the script warns and skips it. Delete the local copy and re-run to let the repo own it.

A skill or agent deleted from the repo leaves a dangling symlink on every machine that had it linked, which the agents still list and then fail to read. An install prunes those, and `--check` reports them as drift. Only links pointing into this repo are touched.

## Skills

### Managed here

| Prefix | Count | Origin |
|---|---|---|
| `matt-*` | 25 | [mattpocock/skills](https://github.com/mattpocock/skills), engineering + productivity sets, MIT. Pinned commit in `licenses/mattpocock-skills-VERSION`. |
| `hf-*` | 4 | Own. One per row below. |

My own skills carry an `hf-` prefix, so a skill list says at a glance which ones this repo wrote and which came from somewhere else. A skill whose text names a person, a host or anything else private ships from an overlay instead (the "Overlay skills" row above), so a machine may list more `hf-*` skills than these.

| Skill | What it does |
|---|---|
| `hf-adversarial-review` | Sets a subagent on a PR to find what is wrong with it, verifies the findings, fixes the real ones and pushes. Takes a rig work's PRs, or a single PR outside one. |
| `hf-resolve-pr-comments` | Works through a PR's review comments: action and reply, resolving automated reviewers' threads and leaving a person's for them, then makes sure the PR is mergeable with its base, merging a moved base in. |
| `hf-dotfiles-secrets` | The procedures for the encrypted skill secrets under `secrets/`. |
| `hf-t3-handoff` | Hands the current T3 Code thread over to a fresh one, on this computer or another, in another project or on another provider instance, and archives this one. |

Matt's skills are prefixed `matt-` (folder and `name:`), and their `/slash` cross-references were rewritten to match, so `/matt-triage`, `/matt-grill-with-docs`, and so on. Backticked mentions like "the `research` skill" were left as-is because the same words also name wayfinder ticket types.

A few references were edited by hand. Two name a skill that is not vendored: `/handoff` reads `/rig-handoff`, and `/code-review` is Claude Code's built-in rather than Matt's. In `matt-setup-matt-pocock-skills`, the backticked `triage`, `to-tickets` and `to-spec` carry their `matt-` names, because that skill checks whether `matt-triage` is installed.

### Adding a skill

1. Put the folder under `ai/skills/<name>/` with a `SKILL.md` whose `name:` matches the folder. Own skills take an `hf-` prefix. This repo is public: a skill whose text names a person, a host or anything else private goes under an overlay's `ai/skills/<name>/` instead, and is committed in the overlay's repo.
2. `./ai/install.sh --skills-only`
3. Commit and push. Other machines pick it up on their next sync.

To adopt a skill that already lives in `~/.claude/skills/<name>`: move the folder into `ai/skills/`, or an overlay's if it names anything private, and run the installer.

### Updating Matt's skills

```sh
git clone --depth 1 https://github.com/mattpocock/skills /tmp/mattskills
```

Copy the wanted folders from `skills/engineering` and `skills/productivity` to `ai/skills/matt-<name>`, set `name: matt-<name>` in each `SKILL.md`, rewrite `/<name>` references to `/matt-<name>`, prefix `display_name` in each `agents/openai.yaml` with `Matt: `, and update `licenses/mattpocock-skills-VERSION`. Skills in `in-progress`, `misc` and `deprecated` were deliberately not vendored, and neither were `code-review` and `handoff`.

To refresh skills already vendored without losing the hand edits above, merge rather than copy: apply the same rewrite to upstream at the pinned commit (the base) and at the new one, then `git merge-file` each vendored file against the two.

### Not managed here

- `rig` and `rig-*` skills: shipped by [rig](https://github.com/hugoforte/rig) under its checkout's `skills/`, and linked from there by `ai/install.sh` on every install. They move with `rig update`, not with this repo; `sync.ps1` picks the change up on its next run.
- `twg` skills: installed by the TWG CLI installer next to its binary; per machine.
- Project skills that live in an app repo: the skill stays there; only its credential files are managed, under `secrets/` here or in an overlay (see `secrets/README.md`).

## Settings

`claude/settings.json` is the fragment. `helpers/settings-reconcile.sh` moves keys between it and `~/.claude/settings.json` in three directions — merge, check and export — over one spec of what "managed" means: a managed key is a leaf path of the fragment, where arrays count as leaves and objects do not. Nothing outside that set is read or written in any direction, so the live file keeps its machine-local or secret-bearing keys and the committed fragment never acquires them.

Both write directions union arrays and neither deletes, so:

- `./ai/install.sh --check` compares every managed key in both directions. `MISSING` (a key, or an array entry, that the fragment declares and the live file lacks) and `DIFF` (a scalar changed on the Claude side, e.g. via `/model`) count as drift. `EXTRA` lists live-only array entries, such as "always allow" answers, and is informational.
- `./ai/install.sh --settings-export` copies the managed leaf paths from the live file back into the repo fragment (live scalars win, arrays union) and leaves every unmanaged key, such as `permissions.ask`, where it is. `permissions.deny` is the exception: it is merged out but never exported, since a machine's own deny rules can name private paths and hosts, and this repo is public. Review with `git diff`, then commit. This is how a change made through Claude reaches other machines.
- To remove an `allow` or `deny` entry everywhere, delete it from the fragment and from each machine's live file; no direction deletes.

Every skill's description is in every session's context, so the fragment keeps that list short. `syncClaudeAiSkills: false` keeps the skills enabled on claude.ai (Office files, browsers, computer use) out of Claude Code; they stay on claude.ai and the desktop app. `skillOverrides` lists a rarely used skill as `name-only`, which keeps its name and drops its description, or `user-invocable-only`, which leaves it to `/name` alone. A skill used often enough that its description must trigger it stays off the list.

`permissions.deny` keeps Claude Code's file tools out of the elevated-runs runner's root, `C:\ProgramData\ElevatedRuns`, which the `agent-guard` hook guards from the shell tools. An `Edit(…)` rule covers Write and NotebookEdit as well. Claude Code matches a Windows path in POSIX form (`//c/…`), case-insensitively, and resolves junctions; a `\\?\` path matches only the `//**/…` rule, and a `\\.\` path matches neither (checked on Claude Code 2.1.332). A deny holds in every permission mode.

Hooks of this repo's are the one value written differently on each side. The fragment declares the `agent-guard` hook in exec form — `"command": "node"`, `"args": ["agent-guard.mjs"]` — with `"onFailure": "block"`, so a guard that cannot start blocks the call rather than letting it through, and no shell, Git Bash or PowerShell, is involved. Merge writes the script into the live file as this checkout's absolute path to `bin/agent-guard.mjs`, so the hook is found whatever PATH the agent was started with; an app started from the Dock gets launchd's PATH, which lacks `bin/`. The fragment owns these hooks: merge replaces each one already in the live file, whichever checkout's path it names, and the shell-form `agent-guard` entry this repo used to write; check reports one the fragment does not hold as `STALE` drift; export never carries one back, so no machine's path reaches the repo. `--check` also runs each one Claude Code would run before a Bash call (a `PreToolUse` hook whose matcher covers `Bash`) on a harmless one, and fails on one that does not exit 0, with this shell's PATH, which may hold more than an app's. `node` still comes from the agent's PATH.

The `ticket-link-guard` hook, `node ticket-link-guard.mjs`, is written the same way, twice: under `PreToolUse`, matching `send_to_user` and `t3_thread_send`, it refuses a message that names a ticket or pull request without its URL (`KTLO-123`, `VEC-42`, `#123`, `owner/repo#123`) before it is sent; under `UserPromptSubmit` it reads Claude's last reply from the transcript and, when that left references bare, adds a line of context to the next prompt naming them. What counts, what is let through, and which tools and fields are read live in `ai/claude/ticket-links.jsonc`, which documents each entry; `TICKET_LINK_GUARD_CONFIG` names another file in its place, which can change the patterns and the allowlist on one machine but not widen the tools, since the fragment owns the matcher. A message a relay must send unchanged, because it checks the text against a hash, is not read: the config's `verbatim` names it by the tool, the field and an anchored pattern for the header the text starts with (today the work overview's batch dispatcher, `WORK OVERVIEW BATCH <event id> | `, live or inside its shadow drill frame). A `TICKET_LINK_GUARD_CONFIG` file replaces `verbatim` too, so it copies those entries. A tool added to the config's `tools` also goes in the `PreToolUse` matcher here, for every machine, and `tests/ticket-link-guard.test.sh` fails until both agree. It declares no `onFailure` and a 10-second `timeout`, and fails open on any error, because a message it wrongly holds costs more than one bare key. `--check` runs it only when its matcher covers Bash.

## Agents and CLAUDE.md

Each agent's description says when to use it, so `CLAUDE.md` does not list them; it names only `bug-root-cause-analyzer`, for the hand-off after two failed attempts. Agents write plans, notes, reviews and scratch files under `~/ai-notes/`. Both are plain markdown; edit in the repo and the symlink makes it live.
