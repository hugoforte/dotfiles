#!/bin/sh

# Installs the AI tooling in this repo into the agents' home directories by symlink.
# Components: CLAUDE.md, agents and rules (this repo's and the overlays'), skills, rig skills, overlay
# skills, Bruno collections, settings, MCP servers.
# The Claude ones apply to ~/.claude and to every extra Claude config folder (see CLAUDE_DIRS).
# See --help.

# Derive repo root from script location (works regardless of where repo is cloned)
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
export ZSH="$(cd "$SCRIPT_DIR/.." && pwd)"

# Source helper functions
. "$ZSH/ai/helpers/output.sh"
. "$ZSH/ai/helpers/settings-reconcile.sh"
. "$ZSH/ai/helpers/managed-link.sh"
. "$ZSH/ai/helpers/overlays.sh"

CLAUDE_DIR="$HOME/.claude"
SETTINGS_FILE="$CLAUDE_DIR/settings.json"
SETTINGS_FRAGMENT="$ZSH/ai/claude/settings.json"

# Where the settings' hooks find their scripts (see settings-reconcile.sh). An app started from
# the Dock has launchd's PATH, which lacks bin/, so a hook named bare would not be found. On
# Windows the C:/ form, which node there reads.
HOOK_BIN="$ZSH/bin"
if command -v cygpath > /dev/null 2>&1; then
    HOOK_BIN="$(cygpath -m "$HOOK_BIN")"
fi

# Overlays ship Bruno collections too, under <overlay>/bruno/<collection>/, each linked into
# this one home so Bruno opens them all from one place. No collection lives in this public repo;
# the content is private, the mechanism is not.
BRUNO_DIR="$HOME/bruno"

TAB="$(printf '\t')"

# The Claude config folders, one per line: ~/.claude, then each extra folder the overlays name in
# their ai/claude/config-dirs, or in this machine's machines/<KEY>.config-dirs. Each gets exactly what ~/.claude gets: CLAUDE.md, agents, rules, skills and
# the managed settings, but not the overlays' MCP servers (see MCP_FILE). Nothing else in a folder
# is touched, so its login (.credentials.json), history and projects stay Claude Code's, and so does
# its .claude.json, but for taking out a server an overlay retires. Set by resolve_claude_dirs; a path may
# hold spaces, so loop over it line by line, never with `for`.
CLAUDE_DIRS="$CLAUDE_DIR"

# config_dir_path <line>: print the folder one config-dirs line names. A line is one path,
# surrounding whitespace ignored: absolute (/..., C:\... or C:/...) or under the home directory
# (~/... or ~\...). A # at the start of a line, or after whitespace, starts a comment that
# runs to the end of the line. Returns 1 for a line naming no folder (blank or all comment), and
# 2, printing the path, for one that is not absolute, is the root or the home folder itself, or
# is a drive path with no cygpath to convert it.
config_dir_path() {
    path="${1#"${1%%[![:space:]]*}"}"
    path="${path%%[[:space:]]"#"*}"
    path="${path%"${path##*[![:space:]]}"}"
    case "$path" in
        ''|'#'*) return 1 ;;
        '~') path="$HOME" ;;
        '~/'*|'~\'*) path="$HOME/$(printf '%s' "${path#??}" | tr '\\' '/')" ;;
    esac
    case "$path" in
        /*) ;;
        [A-Za-z]:[\\/]*)
            command -v cygpath > /dev/null 2>&1 || { printf '%s\n' "$path"; return 2; }
            path="$(cygpath -u "$path")" ;;
        *) printf '%s\n' "$path"; return 2 ;;
    esac
    # Lexically: repeated slashes collapse, . segments go, and a trailing slash goes, so ~/. and //
    # cannot pass for something other than home or root. A .. segment is refused outright.
    path="$(printf '%s\n' "$path" | sed -e 's#//*#/#g' -e 's#/\./#/#g' -e 's#/\./#/#g' -e 's#/\.$##' -e 's#/$##')"
    # The root or the home folder itself is never a Claude config folder.
    case "$path" in ''|"${HOME%/}"|*/..|*/../*) printf '%s\n' "${1}"; return 2 ;; esac
    printf '%s\n' "$path"
}

# resolve_claude_dirs: add each folder the overlays name to CLAUDE_DIRS, once: a folder already
# there, ~/.claude included, is not added again. An overlay names them in ai/claude/config-dirs for
# every machine, and in machines/<KEY>.config-dirs for the one machine whose OVERLAY_KEY is KEY, in
# the same format. A path that is not absolute is warned about, never created, and is drift to
# --check.
resolve_claude_dirs() {
    while IFS= read -r file; do
        [ -z "$file" ] || add_config_dirs "$file"
    done <<EOF
$(overlay_sources ai/claude/config-dirs; overlay_sources "machines/{KEY}.config-dirs")
EOF
}

# add_config_dirs <file>: add each folder one config-dirs file names to CLAUDE_DIRS. No file adds
# nothing.
add_config_dirs() {
    [ -f "$1" ] || return 0
    # Through a here-document: the last line counts without a newline after it.
    lines="$(tr -d '\r' < "$1")"
    while IFS= read -r line; do
        dir="$(config_dir_path "$line")"
        case $? in
            1) continue ;;
            2) warning "$1: $dir is not an absolute path or ~/..., or is / or ~ itself - skipped"
               CHECK_FAILED=1
               continue ;;
        esac
        known=false
        while IFS= read -r claude_dir; do
            same_path "$claude_dir" "$dir" && known=true
        done <<EOF
$CLAUDE_DIRS
EOF
        [ "$known" = "true" ] || CLAUDE_DIRS="$CLAUDE_DIRS
$dir"
    done <<EOF
$lines
EOF
}

# Skill directories: every ai/skills/<name>/ is linked into each of these.
# Each Claude config folder's skills/ is always used; Codex's and Copilot's only when their tool
# directory exists.
skill_target_dirs() {
    while IFS= read -r dir; do
        echo "$dir/skills"
    done <<EOF
$CLAUDE_DIRS
EOF
    for target in "$HOME/.codex/skills" "$HOME/.copilot/skills"; do
        if [ -d "$(dirname "$target")" ]; then
            echo "$target"
        fi
    done
}

# The rig checkout this machine has, if any. RIG_ROOT names one outright and is
# not fallen through: a RIG_ROOT that points nowhere is a misconfiguration to
# report, not a reason to go looking. Otherwise the same places powershell/rig.ps1
# looks, in the same order. Prints the root and returns 0, or returns 1.
rig_root() {
    if [ -n "$RIG_ROOT" ]; then
        root="$RIG_ROOT"
        case "$root" in
            [A-Za-z]:*) command -v cygpath > /dev/null 2>&1 && root="$(cygpath -u "$root")" ;;
        esac
        # A trailing separator would never match what readlink reports; see _overlay_path.
        root="${root%/}"
        [ -f "$root/bin/rig.mjs" ] && { echo "$root"; return 0; }
        warning "RIG_ROOT=$RIG_ROOT has no bin/rig.mjs - no rig skills linked"
        return 1
    fi
    for root in /d/rig /c/rig "$HOME/rig"; do
        [ -f "$root/bin/rig.mjs" ] && { echo "$root"; return 0; }
    done
    return 1
}

# ---------------------------------------------------------------------------
# Components: each has install_<c>, uninstall_<c>, check_<c>
# ---------------------------------------------------------------------------

install_claude_md() {
    while IFS= read -r dir; do
        mkdir -p "$dir"
        link "$ZSH/ai/CLAUDE.md" "$dir/CLAUDE.md" && success "Linked CLAUDE.md into $dir"
    done <<EOF
$CLAUDE_DIRS
EOF
}
uninstall_claude_md() {
    while IFS= read -r dir; do
        unlink_managed "$ZSH/ai/CLAUDE.md" "$dir/CLAUDE.md" && success "Removed CLAUDE.md link from $dir"
    done <<EOF
$CLAUDE_DIRS
EOF
}
check_claude_md() {
    while IFS= read -r dir; do
        check_link "$ZSH/ai/CLAUDE.md" "$dir/CLAUDE.md"
    done <<EOF
$CLAUDE_DIRS
EOF
}

install_agents() {
    while IFS= read -r dir; do
        mkdir -p "$dir/agents"
        for agent in "$ZSH"/ai/agents/*.md; do
            link "$agent" "$dir/agents/$(basename "$agent")"
        done
        prune_orphans "$dir/agents" "$ZSH/ai/agents"
        success "Linked agents into $dir/agents"
    done <<EOF || FAILED=1
$CLAUDE_DIRS
EOF
    overlay_agents install
}
uninstall_agents() {
    while IFS= read -r dir; do
        for agent in "$ZSH"/ai/agents/*.md; do
            unlink_managed "$agent" "$dir/agents/$(basename "$agent")"
        done
        prune_orphans "$dir/agents" "$ZSH/ai/agents"
    done <<EOF
$CLAUDE_DIRS
EOF
    success "Removed agent links"
    overlay_agents uninstall
}
check_agents() {
    while IFS= read -r dir; do
        for agent in "$ZSH"/ai/agents/*.md; do
            check_link "$agent" "$dir/agents/$(basename "$agent")"
        done
        check_orphans "$dir/agents" "$ZSH/ai/agents"
    done <<EOF
$CLAUDE_DIRS
EOF
    overlay_agents check
}

# overlay_agents <mode>: the overlays' agents, beside this repo's, whose names this repo's claim first.
overlay_agents() {
    overlay_link "$1" 'ai/agents/*.md' agents "$(claude_subdirs agents)" "$ZSH/ai/agents"
}

install_skills() {
    while IFS= read -r target; do
        mkdir -p "$target"
        for skill in "$ZSH"/ai/skills/*/; do
            skill="${skill%/}"
            link "$skill" "$target/$(basename "$skill")"
        done
        prune_orphans "$target" "$ZSH/ai/skills"
        success "Linked skills into $target"
    done <<EOF
$(skill_target_dirs)
EOF
}
uninstall_skills() {
    while IFS= read -r target; do
        [ -d "$target" ] || continue
        for skill in "$ZSH"/ai/skills/*/; do
            skill="${skill%/}"
            unlink_managed "$skill" "$target/$(basename "$skill")"
        done
        prune_orphans "$target" "$ZSH/ai/skills"
    done <<EOF
$(skill_target_dirs)
EOF
    success "Removed skill links"
}
check_skills() {
    while IFS= read -r target; do
        for skill in "$ZSH"/ai/skills/*/; do
            skill="${skill%/}"
            check_link "$skill" "$target/$(basename "$skill")"
        done
        check_orphans "$target" "$ZSH/ai/skills"
    done <<EOF
$(skill_target_dirs)
EOF
}

# rig ships its own agent skills under <checkout>/skills/ and links none of them;
# this is the linker. Same targets and the same prune rules as the shipped skills,
# with rig's skills/ as the source dir, so each prune touches only its own links.
# A machine without rig has nothing to link and is not drifted.
install_rig_skills() {
    root="$(rig_root)" || { info "No rig checkout on this machine - no rig skills to link"; return 0; }
    [ -d "$root/skills" ] || { info "rig at $root ships no skills yet - run rig update"; return 0; }
    while IFS= read -r target; do
        mkdir -p "$target"
        for skill in "$root"/skills/*/; do
            skill="${skill%/}"
            [ -d "$skill" ] || continue
            link "$skill" "$target/$(basename "$skill")"
        done
        prune_orphans "$target" "$root/skills"
        success "Linked rig skills from $root into $target"
    done <<EOF
$(skill_target_dirs)
EOF
}
uninstall_rig_skills() {
    root="$(rig_root)" || return 0
    while IFS= read -r target; do
        [ -d "$target" ] || continue
        for skill in "$root"/skills/*/; do
            skill="${skill%/}"
            [ -d "$skill" ] || continue
            unlink_managed "$skill" "$target/$(basename "$skill")"
        done
        prune_orphans "$target" "$root/skills"
    done <<EOF
$(skill_target_dirs)
EOF
    success "Removed rig skill links"
}
check_rig_skills() {
    root="$(rig_root)" || { info "No rig checkout on this machine - no rig skills expected"; return 0; }
    [ -d "$root/skills" ] || return 0
    while IFS= read -r target; do
        for skill in "$root"/skills/*/; do
            skill="${skill%/}"
            [ -d "$skill" ] || continue
            check_link "$skill" "$target/$(basename "$skill")"
        done
        check_orphans "$target" "$root/skills"
    done <<EOF
$(skill_target_dirs)
EOF
}

# Overlays ship four kinds of entry, each linked by name: skills (ai/skills/*/, for a skill whose
# text names something private), Bruno collections (bruno/*/, into ~/bruno, so Bruno opens every
# overlay's from one home), rules (ai/rules/*.md, guidance Claude Code reads beside CLAUDE.md) and
# agents (ai/agents/*.md, beside this repo's). A link is named after its entry, so a name shipped
# from two places would have one silently replace the other: a name this repo, rig or an earlier
# overlay already ships is not linked. Install warns and carries on, so one clash cannot stop the
# sync that runs it; --check fails on it.

# overlay_link <install|uninstall|check> <pattern> <kind> <targets> [claimant...]: link the entries
# of an entries row (see overlay_entries) into each target folder, one per line, and prune the
# links into the overlays' folder of that pattern whose source is gone. <kind>, plural, names them
# in messages. Variables are prefixed ol_, since sh has no local.
overlay_link() {
    ol_mode="$1"; ol_pattern="$2"; ol_kind="$3"; ol_targets="$4"; shift 4
    if [ "$ol_mode" = "uninstall" ]; then
        # Past a gone overlay there are no entries to ask for, only links to prune, and the load
        # has already said which overlay is gone.
        ol_entries="$(overlay_entries "$ol_pattern" "$@" 2> /dev/null)"
    else
        ol_entries="$(overlay_entries "$ol_pattern" "$@")"
    fi
    ol_folder="${ol_pattern%/}"; ol_folder="${ol_folder%/*}"
    [ "$ol_mode" = "uninstall" ] || while IFS="$TAB" read -r ol_entry ol_clash; do
        [ -n "$ol_clash" ] || continue
        warning "$ol_entry not linked: $ol_clash already ships that name"
        [ "$ol_mode" = "install" ] || CHECK_FAILED=1
    done <<EOF
$ol_entries
EOF
    while IFS= read -r ol_target; do
        [ -n "$ol_target" ] || continue
        [ "$ol_mode" != "uninstall" ] || [ -d "$ol_target" ] || continue
        [ "$ol_mode" != "install" ] || [ -z "$ol_entries" ] || mkdir -p "$ol_target"
        while IFS="$TAB" read -r ol_entry ol_clash; do
            [ -n "$ol_entry" ] || continue
            ol_link="$ol_target/${ol_entry##*/}"
            case $ol_mode in
                install) [ -n "$ol_clash" ] || link "$ol_entry" "$ol_link" ;;
                check)   [ -n "$ol_clash" ] || check_link "$ol_entry" "$ol_link" ;;
                # A refused name may still hold a link install made before the overlays were
                # reordered; it is ours only if it points here.
                uninstall) if [ -z "$ol_clash" ] || is_link_to "$ol_entry" "$ol_link"; then unlink_managed "$ol_entry" "$ol_link"; fi ;;
            esac
        done <<EOF
$ol_entries
EOF
        if [ "$ol_mode" = "check" ]; then
            each_overlay_orphans "$ol_target" check_orphans "$ol_folder"
        else
            each_overlay_orphans "$ol_target" prune_orphans "$ol_folder"
        fi
        [ "$ol_mode" != "install" ] || [ -z "$ol_entries" ] || success "Linked overlay $ol_kind into $ol_target"
    done <<EOF
$ol_targets
EOF
    [ "$ol_mode" != "uninstall" ] || success "Removed overlay $ol_kind links"
}

# each_overlay_orphans <dir> <prune_orphans|check_orphans> <folder>: run it against <folder> in
# every overlay, including one that is gone, so the links into it are still found.
each_overlay_orphans() {
    [ -n "$OVERLAYS" ] || return 0
    while IFS= read -r overlay; do
        "$2" "$1" "$overlay/$3"
    done <<EOF
$OVERLAYS
EOF
}

# claude_subdirs <name>: <name> in every Claude config folder, one per line.
claude_subdirs() {
    while IFS= read -r dir; do
        echo "$dir/$1"
    done <<EOF
$CLAUDE_DIRS
EOF
}

# overlay_skills <mode>: the overlays' skills, whose names this repo's and rig's claim first.
overlay_skills() {
    rig_skills=""
    root="$(rig_root)" && rig_skills="$root/skills"
    overlay_link "$1" 'ai/skills/*/' skills "$(skill_target_dirs)" "$ZSH/ai/skills" ${rig_skills:+"$rig_skills"}
}
install_overlay_skills()   { overlay_skills install; }
uninstall_overlay_skills() { overlay_skills uninstall; }
check_overlay_skills()     { overlay_skills check; }

# This repo's rules are guidance that holds for one kind of file only, path-scoped in their
# frontmatter so Claude Code loads them only there; what holds everywhere is CLAUDE.md.
install_rules() {
    while IFS= read -r dir; do
        mkdir -p "$dir/rules"
        for rule in "$ZSH"/ai/rules/*.md; do
            [ -f "$rule" ] || continue
            link "$rule" "$dir/rules/$(basename "$rule")"
        done
        prune_orphans "$dir/rules" "$ZSH/ai/rules"
        success "Linked rules into $dir/rules"
    done <<EOF || FAILED=1
$CLAUDE_DIRS
EOF
    overlay_rules install
}
uninstall_rules() {
    while IFS= read -r dir; do
        for rule in "$ZSH"/ai/rules/*.md; do
            [ -f "$rule" ] || continue
            unlink_managed "$rule" "$dir/rules/$(basename "$rule")"
        done
        prune_orphans "$dir/rules" "$ZSH/ai/rules"
    done <<EOF
$CLAUDE_DIRS
EOF
    success "Removed rule links"
    overlay_rules uninstall
}
check_rules() {
    while IFS= read -r dir; do
        for rule in "$ZSH"/ai/rules/*.md; do
            [ -f "$rule" ] || continue
            check_link "$rule" "$dir/rules/$(basename "$rule")"
        done
        check_orphans "$dir/rules" "$ZSH/ai/rules"
    done <<EOF
$CLAUDE_DIRS
EOF
    overlay_rules check
}

# overlay_rules <mode>: the overlays' rules, beside this repo's, whose names this repo's claim first.
overlay_rules() {
    overlay_link "$1" 'ai/rules/*.md' rules "$(claude_subdirs rules)" "$ZSH/ai/rules"
}

# No collection lives in this public repo, so nothing of this repo's own claims a name.
install_bruno()   { overlay_link install 'bruno/*/' "Bruno collections" "$BRUNO_DIR"; }
uninstall_bruno() { overlay_link uninstall 'bruno/*/' "Bruno collections" "$BRUNO_DIR"; }
check_bruno()     { overlay_link check 'bruno/*/' "Bruno collections" "$BRUNO_DIR"; }

# Settings are merged, not linked: each folder's settings.json also holds machine-local state.
install_settings() {
    while IFS= read -r dir; do
        mkdir -p "$dir"
        if [ -f "$dir/settings.json" ]; then
            cp "$dir/settings.json" "$dir/settings.json.backup.$(date +%Y%m%d_%H%M%S)" ||
                { error "Could not back up $dir/settings.json - not merged"; FAILED=1; continue; }
        fi
        if reconcile_settings merge "$dir/settings.json" "$SETTINGS_FRAGMENT" "$HOOK_BIN"; then
            success "Merged ai/claude/settings.json into $dir/settings.json"
        else
            error "Could not merge ai/claude/settings.json into $dir/settings.json"
            FAILED=1
        fi
    done <<EOF
$CLAUDE_DIRS
EOF
}
uninstall_settings() {
    info "Settings are merged, not linked; nothing to remove from any settings.json"
}
check_settings() {
    while IFS= read -r dir; do
        # The drift lines name keys, not files, so say which folder they were about.
        if ! reconcile_settings check "$dir/settings.json" "$SETTINGS_FRAGMENT" "$HOOK_BIN"; then
            warning "$dir/settings.json is out of line with ai/claude/settings.json"
            CHECK_FAILED=1
        fi
        check_hooks_run "$dir/settings.json"
    done <<EOF
$CLAUDE_DIRS
EOF
}

# check_hooks_run <settings file>: run each exec-form hook of ours there (see
# settings-reconcile.sh) that Claude Code would run before a Bash call, whichever checkout it
# points at, on a harmless one, as Claude Code would spawn it, and fail the check on one that
# does not exit 0: a script or a node that is not found blocks every call. Hooks for other events
# or tools are not run, since a harmless Bash call says nothing about what they would do. This
# runs with this shell's PATH, which may hold more than an app's.
check_hooks_run() {
    [ -f "$1" ] && jq empty "$1" > /dev/null 2>&1 || return 0
    hook_argvs="$(jq -r --argjson programs "$(settings_bin_programs "$HOOK_BIN")" "$SETTINGS_SPEC_JQ"'
        [(.hooks.PreToolUse // []) | arrays
         | map(select(type == "object"
             and ((.matcher // "" | if . == "" or . == "*" then ".*" else . end) as $m
                  | try ("Bash" | test("^(\($m))$")) catch false)))
         | ours_in($programs)[] | select((.args | type) == "array")
         | [.command] + .args | @sh] | unique[]' "$1")"
    [ -n "$hook_argvs" ] || return 0
    while IFS= read -r hook_argv; do
        if (eval "set -- $hook_argv"
            printf '%s' '{"tool_name":"Bash","tool_input":{"command":"true"}}' | "$@") > /dev/null 2>&1; then
            success "hook runs: $hook_argv"
        else
            error "hook does not run: $hook_argv (in $1)"
            CHECK_FAILED=1
        fi
    done <<EOF
$hook_argvs
EOF
}

# MCP servers are merged, not linked, into ~/.claude's user scope, MCP_FILE: .claude.json is
# Claude Code's own file, holding the login's state and every server added with `claude mcp add`.
# An overlay declares servers in ai/claude/mcp.json, shaped like a project's .mcp.json
# ({"mcpServers": {"<name>": {...}}}). Each is set by name, so a server added by hand stays; the
# first overlay to declare a name keeps it. A server no overlay declares any more is left in
# place, since a hand-added one looks the same. An overlay retires one by naming it in the same
# file's removedMcpServers (["<name>", ...]): the sync then takes it out of ~/.claude.json, out
# of every extra Claude config folder's .claude.json and out of each copy claude-swap keeps
# (mcp_cswap_copies, mcp_cswap_sessions), hand-added or not, on every sync. A name one overlay declares is never removed
# for another.
# No server ships from this repo: which a machine has is the overlays' choice.
#
# The extra Claude config folders get none of the servers declared. A server signs in as someone,
# and each extra folder is another account, kept for other work; one it needs is added there by
# hand, under its own login.
MCP_FILE="$HOME/.claude.json"

# load_mcp_servers: set MCP_SERVERS to every overlay's servers as one JSON object, and MCP_REMOVED
# to the names they retire as one JSON array, less any name an overlay declares. A name an earlier
# overlay declared, a name declared and retired, or a file whose mcpServers is not an object of
# objects or whose removedMcpServers is not a list of names, is warned about and fails --check.
# Sets globals rather than printing, so the warnings and CHECK_FAILED reach this shell.
load_mcp_servers() {
    MCP_SERVERS='{}'
    MCP_REMOVED='[]'
    mcp_invalid=false
    while IFS= read -r mcp_file; do
        [ -n "$mcp_file" ] || continue
        if ! mcp_these="$(jq -ce 'if has("mcpServers") then .mcpServers else {} end | objects | select(all(.[]; type == "object"))' "$mcp_file" 2> /dev/null)"; then
            warning "$mcp_file: mcpServers is not an object of server objects - skipped"
            CHECK_FAILED=1
            mcp_invalid=true
            continue
        fi
        if ! mcp_gone="$(jq -ce 'if has("removedMcpServers") then .removedMcpServers else [] end | arrays | select(all(.[]; type == "string"))' "$mcp_file" 2> /dev/null)"; then
            warning "$mcp_file: removedMcpServers is not a list of names - skipped"
            CHECK_FAILED=1
            mcp_invalid=true
            continue
        fi
        MCP_REMOVED="$(jq -cn --argjson have "$MCP_REMOVED" --argjson these "$mcp_gone" '$have + $these | unique')"
        while IFS= read -r mcp_name; do
            [ -n "$mcp_name" ] || continue
            warning "$mcp_file: MCP server $mcp_name not set: an earlier overlay declares that name"
            [ "$MODE" = "install" ] || CHECK_FAILED=1
        done <<EOF
$(jq -rn --argjson have "$MCP_SERVERS" --argjson these "$mcp_these" '$these | keys[] | select(in($have))')
EOF
        MCP_SERVERS="$(jq -cn --argjson have "$MCP_SERVERS" --argjson these "$mcp_these" '$these + $have')"
    done <<EOF
$(overlay_sources ai/claude/mcp.json)
EOF
    while IFS= read -r mcp_name; do
        [ -n "$mcp_name" ] || continue
        warning "MCP server $mcp_name not removed: an overlay declares it"
        [ "$MODE" = "install" ] || CHECK_FAILED=1
    done <<EOF
$(jq -rn --argjson have "$MCP_SERVERS" --argjson gone "$MCP_REMOVED" '$gone[] | select(in($have))')
EOF
    MCP_REMOVED="$(jq -cn --argjson have "$MCP_SERVERS" --argjson gone "$MCP_REMOVED" '[$gone[] | select(in($have) | not)]')"
    # A skipped file's servers are unknown, so any name retired elsewhere may be one it declares.
    if [ "$mcp_invalid" = "true" ] && [ "$MCP_REMOVED" != '[]' ]; then
        warning "MCP servers not removed: an overlay's mcp.json is invalid"
        MCP_REMOVED='[]'
    fi
}

# MCP_DRIFT_JQ: the names of the servers in $servers that the file's user scope lacks or holds
# differently. MCP_HELD_JQ: the names in $removed that it still holds; none when its mcpServers is
# not an object, which is Claude Code's to sort out.
MCP_DRIFT_JQ='(.mcpServers // {}) as $live | $servers | to_entries[] | select($live[.key] != .value) | .key'
MCP_HELD_JQ='(.mcpServers // {}) as $live | if ($live | type) == "object" then $removed[] | select(. as $name | $live | has($name)) else empty end'

# mcp_extra_files: print the .claude.json of each extra Claude config folder that has one. ~/.claude
# is skipped: its account's file is ~/.claude.json, beside it.
mcp_extra_files() {
    while IFS= read -r claude_dir; do
        [ -n "$claude_dir" ] || continue
        same_path "$claude_dir" "$CLAUDE_DIR" && continue
        if [ -e "$claude_dir/.claude.json" ] || [ -L "$claude_dir/.claude.json" ]; then
            printf '%s\n' "$claude_dir/.claude.json"
        fi
    done <<EOF
$CLAUDE_DIRS
EOF
}

# mcp_cswap_roots: print each of claude-swap's backup roots that exists: ~/.claude-swap-backup, as
# on macOS and Windows, and $XDG_DATA_HOME/claude-swap, as on Linux, resolved as claude-swap does
# (a leading ~ expanded; unset, empty or relative means ~/.local/share).
mcp_cswap_roots() {
    mcp_xdg="${XDG_DATA_HOME:-}"
    case "$mcp_xdg" in
        '~') mcp_xdg="$HOME" ;;
        '~/'*) mcp_xdg="$HOME/${mcp_xdg#??}" ;;
    esac
    case "$mcp_xdg" in /*) ;; *) mcp_xdg="$HOME/.local/share" ;; esac
    for mcp_swap in "$HOME/.claude-swap-backup" "$mcp_xdg/claude-swap"; do
        [ -d "$mcp_swap" ] && printf '%s\n' "$mcp_swap"
    done
}

# mcp_cswap_copies: print each account copy of .claude.json claude-swap keeps, under configs/ as a
# dot file (.claude-config-<n>-<email>.json), which it restores over ~/.claude.json when that is
# missing or unreadable. mcp_cswap_sessions: print each `cswap run` session profile's .claude.json,
# a live Claude config under sessions/.
mcp_cswap_copies() {
    while IFS= read -r mcp_swap; do
        [ -n "$mcp_swap" ] || continue
        for mcp_copy in "$mcp_swap"/configs/*.json "$mcp_swap"/configs/.*.json; do
            if [ -e "$mcp_copy" ] || [ -L "$mcp_copy" ]; then printf '%s\n' "$mcp_copy"; fi
        done
    done <<EOF
$(mcp_cswap_roots)
EOF
}
mcp_cswap_sessions() {
    while IFS= read -r mcp_swap; do
        [ -n "$mcp_swap" ] || continue
        for mcp_copy in "$mcp_swap"/sessions/*/.claude.json; do
            if [ -e "$mcp_copy" ] || [ -L "$mcp_copy" ]; then printf '%s\n' "$mcp_copy"; fi
        done
    done <<EOF
$(mcp_cswap_roots)
EOF
}

install_mcp() {
    command -v jq > /dev/null 2>&1 || return 0
    load_mcp_servers
    mcp_rc=0
    if [ "$MCP_SERVERS" != '{}' ] || [ "$MCP_REMOVED" != '[]' ]; then
        set_mcp_servers "$MCP_FILE" "$MCP_SERVERS" "$MCP_REMOVED" || mcp_rc=1
    fi
    [ "$MCP_REMOVED" != '[]' ] || return "$mcp_rc"
    while IFS= read -r mcp_extra; do
        [ -z "$mcp_extra" ] || set_mcp_servers "$mcp_extra" '{}' "$MCP_REMOVED" || mcp_rc=1
    done <<EOF
$(mcp_extra_files; mcp_cswap_sessions)
EOF
    while IFS= read -r mcp_extra; do
        [ -z "$mcp_extra" ] || set_mcp_servers "$mcp_extra" '{}' "$MCP_REMOVED" copy || mcp_rc=1
    done <<EOF
$(mcp_cswap_copies)
EOF
    return "$mcp_rc"
}

# set_mcp_servers <file> <servers> <removed> [copy]: set <servers>, a JSON object, in <file>, a
# .claude.json, when it lacks or differs on any, and take out each name in <removed>, a JSON array,
# that it holds. One with nothing to change is not written, so the sync seldom races Claude Code
# for it, and one that does not exist is created only to set servers in. A write happens under
# Claude Code's own lock on the file, a directory beside it, so neither side's read-modify-write
# loses the other's; a lock held past ten tries is left to the next sync. A file that changed while
# it was being edited is left to the next sync too, so a write it raced is never lost. A file that
# is not a JSON object, or is a link, is someone's to look at, never replaced: an error when there
# are servers to set, and only a warning when there are only names to remove, so a file the
# overlays have nothing to add to never fails the sync (--check still reports it).
#
# With copy, <file> is one of claude-swap's account copies: no lock, since claude-swap's is a file
# lock sh cannot take and nothing would clear one a stopped sync left, and no backup, since the
# copy is itself a backup and one left beside it would outlive the account's removal.
set_mcp_servers() {
    if [ -L "$1" ]; then
        if [ "$2" = '{}' ]; then
            warning "$1 is a link - removed MCP servers not taken out; take them out of the file it points to"
            return 0
        fi
        error "$1 is a link - MCP servers not set; set them where it points with claude mcp add -s user"
        return 1
    fi
    if [ ! -e "$1" ]; then
        [ "$2" != '{}' ] || return 0
        # Private, as Claude Code makes it: it holds the account's state.
        (umask 077; printf '{}\n' > "$1")
    fi
    if ! jq -e 'type == "object"' "$1" > /dev/null 2>&1; then
        if [ "$2" = '{}' ]; then
            warning "$1 is not a JSON object - removed MCP servers not taken out"
            return 0
        fi
        error "$1 is not a JSON object - MCP servers not set"
        return 1
    fi
    set_drift="$(jq -r --argjson servers "$2" "$MCP_DRIFT_JQ" "$1" 2> /dev/null || echo invalid)"
    set_held="$(jq -r --argjson removed "$3" "$MCP_HELD_JQ" "$1" 2> /dev/null || echo invalid)"
    [ -n "$set_drift$set_held" ] || return 0
    if [ "$4" != copy ]; then
        tries=0
        until mkdir "$1.lock" 2> /dev/null; do
            tries=$((tries + 1))
            if [ "$tries" -ge 10 ]; then
                # Not a failure: Claude Code is writing the file, and the next sync sets the servers.
                warning "$1 is locked ($1.lock) - MCP servers left for the next sync"
                return 0
            fi
            sleep 1
        done
    fi
    # Staged beside it under a name of this run's own and moved over, so Claude Code never reads half
    # a file. The copy gives the staged file the original's mode, which the write into it keeps. jq
    # on Windows writes CRLF, so the carriage returns go. The staged file is made from the snapshot
    # whose checksum is taken, and moved over only while the file still matches it.
    set_sum="$(cksum < "$1")"
    set_moved=false
    staged="$(mktemp "$(dirname "$1")/.claude.json.XXXXXX")" &&
        cp -p "$1" "$staged" &&
        [ "$(cksum < "$staged")" = "$set_sum" ] &&
        { [ "$4" = copy ] || cp -p "$1" "$1.backup.$(date +%Y%m%d_%H%M%S)"; } &&
        (umask 077; jq --argjson servers "$2" --argjson removed "$3" \
            '.mcpServers = ((.mcpServers // {}) + $servers | delpaths([$removed[] | [.]]))' "$staged" | tr -d '\r' > "$staged.new") &&
        cat "$staged.new" > "$staged" &&
        [ -s "$staged" ] &&
        [ -z "$(jq -r --argjson servers "$2" "$MCP_DRIFT_JQ" "$staged" 2> /dev/null || echo invalid)" ] &&
        [ -z "$(jq -r --argjson removed "$3" "$MCP_HELD_JQ" "$staged" 2> /dev/null || echo invalid)" ] &&
        if [ "$(cksum < "$1")" = "$set_sum" ]; then
            mv "$staged" "$1" && set_moved=true
        fi
    set_rc=$?
    rm -f "$staged.new"
    [ "$4" = copy ] || rmdir "$1.lock"
    if [ "$set_rc" -eq 0 ] && [ "$set_moved" = false ]; then
        # Not a failure: something wrote the file meanwhile, and the next sync looks at it again.
        rm -f "$staged"
        warning "$1 changed while MCP servers were being set - left for the next sync"
        return 0
    fi
    if [ "$set_rc" -eq 0 ]; then
        [ -z "$set_drift" ] || success "Set MCP servers $(printf '%s' "$set_drift" | tr '\n' ',' | sed 's/,/, /g') in $1"
        [ -z "$set_held" ] || success "Removed MCP servers $(printf '%s' "$set_held" | tr '\n' ',' | sed 's/,/, /g') from $1"
    else
        rm -f "$staged"
        error "Could not set MCP servers in $1"
    fi
    return "$set_rc"
}
uninstall_mcp() {
    info "MCP servers are merged, not linked; remove one with: claude mcp remove -s user <name>"
}
check_mcp() {
    command -v jq > /dev/null 2>&1 || { warning "jq not found - MCP servers not checked"; CHECK_FAILED=1; return 0; }
    load_mcp_servers
    if [ "$MCP_SERVERS" != '{}' ]; then
        drift="$(jq -r --argjson servers "$MCP_SERVERS" "$MCP_DRIFT_JQ" "$MCP_FILE" 2> /dev/null)" ||
            drift="$(jq -rn --argjson servers "$MCP_SERVERS" '$servers | keys[]')"
        if [ -n "$drift" ]; then
            warning "$MCP_FILE lacks or differs on MCP servers: $(printf '%s' "$drift" | tr '\n' ' ')"
            CHECK_FAILED=1
        fi
    fi
    [ "$MCP_REMOVED" != '[]' ] || return 0
    while IFS= read -r mcp_check; do
        [ -n "$mcp_check" ] && [ -e "$mcp_check" ] || continue
        if ! held="$(jq -r --argjson removed "$MCP_REMOVED" "$MCP_HELD_JQ" "$mcp_check" 2> /dev/null)" ||
            ! jq -e 'type == "object"' "$mcp_check" > /dev/null 2>&1; then
            warning "$mcp_check is not a JSON object - removed MCP servers not checked"
            CHECK_FAILED=1
            continue
        fi
        if [ -n "$held" ]; then
            warning "$mcp_check holds removed MCP servers: $(printf '%s' "$held" | tr '\n' ' ')"
            CHECK_FAILED=1
        fi
    done <<EOF
$MCP_FILE
$(mcp_extra_files; mcp_cswap_sessions; mcp_cswap_copies)
EOF
}

# Copy the managed keys from ~/.claude's live file back into the repo fragment. Only ~/.claude:
# the extra folders get the same keys from the fragment, so they are not a second source.
export_settings() {
    reconcile_settings export "$SETTINGS_FILE" "$SETTINGS_FRAGMENT" "$HOOK_BIN" || exit 1
    success "Wrote managed keys from $SETTINGS_FILE to ai/claude/settings.json (review with git diff)"
}

# ---------------------------------------------------------------------------
# Options
# ---------------------------------------------------------------------------

MODE=install
INSTALL_CLAUDE_MD=true
INSTALL_AGENTS=true
INSTALL_RULES=true
INSTALL_SKILLS=true
INSTALL_RIG_SKILLS=true
INSTALL_OVERLAY_SKILLS=true
INSTALL_BRUNO=true
INSTALL_SETTINGS=true
INSTALL_MCP=true

disable_all() {
    INSTALL_CLAUDE_MD=false
    INSTALL_AGENTS=false
    INSTALL_RULES=false
    INSTALL_SKILLS=false
    INSTALL_RIG_SKILLS=false
    INSTALL_OVERLAY_SKILLS=false
    INSTALL_BRUNO=false
    INSTALL_SETTINGS=false
    INSTALL_MCP=false
}

show_help() {
    echo "Usage: $0 [MODE] [COMPONENT FLAGS]"
    echo ""
    echo "Symlinks CLAUDE.md, agents, rules and skills from this repo into ~/.claude (and skills"
    echo "into ~/.codex and ~/.copilot when present), links the skills the rig checkout"
    echo "ships and the skills each overlay in ai/secrets/machine.local.psd1 ships the same way,"
    echo "links each overlay's agents and rules (<overlay>/ai/rules/*.md) beside this repo's,"
    echo "links each overlay's Bruno collections (<overlay>/bruno/) into ~/bruno, and merges"
    echo "ai/claude/settings.json into ~/.claude/settings.json, and sets the MCP servers each"
    echo "overlay declares in <overlay>/ai/claude/mcp.json in ~/.claude.json's user scope, taking"
    echo "out the ones it lists under removedMcpServers. Every extra Claude config folder an overlay"
    echo "names in <overlay>/ai/claude/config-dirs gets the same as ~/.claude, but for the MCP"
    echo "servers: it only loses the removed ones."
    echo ""
    echo "Modes:"
    echo "  (default)              Install"
    echo "  --check                Report link drift without changing anything (exit 1 on drift)"
    echo "  --uninstall            Remove the symlinks to what is listed now, and dangling ones into its"
    echo "                         sources; a link pointed elsewhere is left in place and named"
    echo "  --settings-export      Copy the managed settings keys from ~/.claude/settings.json back into the repo"
    echo ""
    echo "Component flags:"
    echo "  --claude-md-only       Only CLAUDE.md"
    echo "  --agents-only          Only agent files, this repo's and the overlays'"
    echo "  --rules-only           Only rule files, this repo's and the overlays'"
    echo "  --skills-only          Only skills"
    echo "  --rig-skills-only      Only the skills rig ships (RIG_ROOT, else D:/rig, C:/rig, ~/rig)"
    echo "  --overlay-skills-only  Only the skills overlays ship (<overlay>/ai/skills/)"
    echo "  --bruno-only           Only the Bruno collections overlays ship (<overlay>/bruno/)"
    echo "  --settings-only        Only settings merge"
    echo "  --mcp-only             Only the MCP servers overlays declare (<overlay>/ai/claude/mcp.json)"
    echo "  --no-claude-md         Skip CLAUDE.md"
    echo "  --no-agents            Skip agents"
    echo "  --no-rules             Skip rules"
    echo "  --no-skills            Skip skills"
    echo "  --no-rig-skills        Skip the skills rig ships"
    echo "  --no-overlay-skills    Skip the skills overlays ship"
    echo "  --no-bruno             Skip the Bruno collections overlays ship"
    echo "  --no-settings          Skip settings merge"
    echo "  --no-mcp               Skip the MCP servers overlays declare"
    echo "  -h, --help             Show this help"
    echo ""
    echo "Needs: Windows Developer Mode or an elevated shell for symlinks; jq for settings and MCP servers."
}

while [ $# -gt 0 ]; do
    case $1 in
        --uninstall)           MODE=uninstall ;;
        --check)               MODE=check ;;
        --settings-export)     MODE=export; disable_all; INSTALL_SETTINGS=true ;;
        --claude-md-only)      disable_all; INSTALL_CLAUDE_MD=true ;;
        --agents-only)         disable_all; INSTALL_AGENTS=true ;;
        --rules-only)          disable_all; INSTALL_RULES=true ;;
        --skills-only)         disable_all; INSTALL_SKILLS=true ;;
        --rig-skills-only)     disable_all; INSTALL_RIG_SKILLS=true ;;
        --overlay-skills-only) disable_all; INSTALL_OVERLAY_SKILLS=true ;;
        --bruno-only)          disable_all; INSTALL_BRUNO=true ;;
        --settings-only)       disable_all; INSTALL_SETTINGS=true ;;
        --mcp-only)            disable_all; INSTALL_MCP=true ;;
        --no-claude-md)        INSTALL_CLAUDE_MD=false ;;
        --no-agents)           INSTALL_AGENTS=false ;;
        --no-rules)            INSTALL_RULES=false ;;
        --no-skills)           INSTALL_SKILLS=false ;;
        --no-rig-skills)       INSTALL_RIG_SKILLS=false ;;
        --no-overlay-skills)   INSTALL_OVERLAY_SKILLS=false ;;
        --no-bruno)            INSTALL_BRUNO=false ;;
        --no-settings)         INSTALL_SETTINGS=false ;;
        --no-mcp)              INSTALL_MCP=false ;;
        -h|--help)             show_help; exit 0 ;;
        *)                     echo "Unknown option: $1"; show_help; exit 1 ;;
    esac
    shift
done

if [ "$MODE" = "install" ] && { [ "$INSTALL_SETTINGS" = "true" ] || [ "$INSTALL_MCP" = "true" ]; } && ! command -v jq > /dev/null 2>&1; then
    warning "jq not found - settings merge and MCP servers will be skipped (winget install jqlang.jq)"
fi

# A listed overlay that is gone fails an install or a check rather than dropping all it carries.
# Uninstall carries on, since its prune needs only the overlay's path to take the links into it.
# Export reads ~/.claude alone, so it has no use for the overlays or the extra folders.
if [ "$MODE" = "export" ]; then
    :
elif overlays_load "$ZSH"; then
    resolve_claude_dirs
elif [ "$MODE" != "uninstall" ]; then
    exit 1
fi

# ---------------------------------------------------------------------------
# Run
# ---------------------------------------------------------------------------

case $MODE in
    install)   info "Installing AI tooling from ${ZSH}…" ;;
    uninstall) info "Removing AI tooling links…" ;;
    check)     info "Checking AI tooling links…" ;;
    export)    info "Exporting settings…" ;;
esac

# What an install could not do. link sets it too, since a loop loses the status of each link it makes.
FAILED=0

# component <flag> <name>: run <mode>_<name> when <flag> is true. An install step that returns
# non-zero failed, which includes a loop whose here-document could not be created: the shell skips
# the loop and returns 1.
component() {
    [ "$1" = "true" ] || return 0
    "${MODE}_$2" && return 0
    [ "$MODE" != "install" ] || { error "Could not install: $2"; FAILED=1; }
}

component "$INSTALL_CLAUDE_MD" claude_md
component "$INSTALL_AGENTS" agents
component "$INSTALL_RULES" rules
component "$INSTALL_SKILLS" skills
component "$INSTALL_RIG_SKILLS" rig_skills
component "$INSTALL_OVERLAY_SKILLS" overlay_skills
component "$INSTALL_BRUNO" bruno
component "$INSTALL_SETTINGS" settings
component "$INSTALL_MCP" mcp

# Secrets under ai/secrets/, here and in every overlay, must never be committed in plaintext;
# verify on every check.
if [ "$MODE" = "check" ]; then
    if sh "$ZSH/ai/secrets/check-encrypted.sh"; then
        success "ai/secrets: all files encrypted"
    else
        CHECK_FAILED=1
    fi
    # A here-document rather than a pipe, so CHECK_FAILED is set in this shell, not a subshell.
    [ -n "$OVERLAYS" ] && while IFS= read -r overlay; do
        if sh "$ZSH/ai/secrets/check-encrypted.sh" "$overlay/ai/secrets"; then
            success "$overlay/ai/secrets: all files encrypted"
        else
            CHECK_FAILED=1
        fi
    done <<EOF
$OVERLAYS
EOF
fi

echo ""
case $MODE in
    install)
        if [ "$FAILED" = "1" ]; then
            error "Install finished with failures (above)"
            exit 1
        fi
        success "Done"
        ;;
    uninstall) success "Done" ;;
    export)    success "Done" ;;
    check)
        if [ "$CHECK_FAILED" = "1" ]; then
            warning "Drift found - run $0 to fix"
            exit 1
        fi
        success "Everything in place"
        ;;
esac
