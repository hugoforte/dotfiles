#!/bin/sh

# Upgrades the npm tools marked Upgrade = $true in powershell/tools.psd1, here or in an overlay, and
# reports which declared Homebrew packages have an upgrade: powershell/upgrade-tools.ps1's contract
# in sh. A Homebrew upgrade is never installed here: the app may be open with unsaved work. Unless
# --check, the ones found are saved for macos/push-app-upgrades.sh, which tells the phone.
#
#   macos/upgrade-tools.sh          upgrade the marked npm tools; report Homebrew upgrades
#   macos/upgrade-tools.sh --check  report only; exit 1 if a marked tool is behind or a lookup failed
#   macos/upgrade-tools.sh --daily  do nothing if a run today already finished cleanly, and only
#                                   report a marked tool with Unattended = $false (macos/sync.sh)
#
# Only the npm of nvm's default Node is asked and changed, so a copy of the same tool under another
# Node, such as Homebrew's, is left alone. A marked tool that is not installed there is not
# installed: that is an overlay's macos/bootstrap.sh's to do.
#
# Each lookup has a time limit, and one that fails (an offline Mac) is a warning, not a failure, and
# is tried again on the next sync. So is a failed upgrade, which exits 1.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$SCRIPT_DIR/.." && pwd)"

. "$REPO/ai/helpers/output.sh"
. "$REPO/ai/helpers/overlays.sh"

MODE=upgrade
DAILY=false
case "${1:-}" in
    '') ;;
    --check) MODE=check ;;
    --daily) DAILY=true ;;
    *) die "Unknown option: $1 (usage: $0 [--check | --daily])" ;;
esac
# nvm.sh reads the arguments of the script that sources it.
set --

STATE="$HOME/Library/Application Support/dotfiles/upgrades"
TODAY="$(date '+%Y-%m-%d')"
if [ "$DAILY" = "true" ] && [ "$(cat "$STATE" 2> /dev/null)" = "$TODAY" ]; then exit 0; fi

command -v jq > /dev/null 2>&1 || die "jq not found; install it (brew install jq)"
overlays_load "$REPO" || exit 1

work="$(mktemp -d)" || die "could not make a temporary folder"
trap 'rm -rf "$work"' EXIT INT TERM

BEHIND=0
UNREAD=0
FAILED=0

# within <seconds> <command> [args...]: run the command, killed once it has run that long, and give
# its exit status. Its output goes to $work/out and $work/err: files, because a process it started
# and left behind would hold a pipe open, and the reader with it. macOS has no timeout(1).
within() {
    limit="$1"; shift
    "$@" > "$work/out" 2> "$work/err" < /dev/null &
    command_pid=$!
    ( sleep "$limit"; echo "no answer in $limit seconds" >> "$work/err"; kill -KILL "$command_pid" ) > /dev/null 2>&1 &
    watchdog_pid=$!
    { wait "$command_pid"; } 2> /dev/null
    command_status=$?
    { kill "$watchdog_pid"; wait "$watchdog_pid"; } > /dev/null 2>&1
    return "$command_status"
}

# reason: the first lines the last command run by within wrote to stderr, on one line
reason() { grep -v '^[[:space:]]*$' "$work/err" | head -n 3 | tr '\n' ' '; }

# version_lt <a> <b>: whether npm version a is older than b: by their release numbers, and with the
# same numbers when a is a pre-release (4.10.0-rc.1) and b is not, as in Test-NpmBehind
# (powershell/tool-selection.ps1).
version_lt() {
    awk -v a="$1" -v b="$2" 'BEGIN {
        sub(/\+.*/, "", a); sub(/\+.*/, "", b)
        to_release = index(a, "-") && !index(b, "-")
        sub(/-.*/, "", a); sub(/-.*/, "", b)
        n = split(a, x, "."); m = split(b, y, ".")
        for (i = 1; i <= (n > m ? n : m); i++) {
            p = x[i] + 0; q = y[i] + 0
            if (p < q) exit 0
            if (p > q) exit 1
        }
        exit !to_release
    }'
}

# --- npm tools marked Upgrade --------------------------------------------------------------------

# upgrade_marks <manifest>: the Id, Source and Unattended of every entry with Upgrade = $true,
# tab-separated. It reads PowerShell's data syntax as far as a manifest uses it: comments, strings in
# either quote, and nested @{ } and @( ), so neither the layout nor the order of the keys matters. It
# does not read a here-string, and fails on one: the quotes in it would hide the entries after it.
# awk runs bytewise (LC_ALL=C) because macOS's substr gives single bytes, and in a UTF-8 locale a
# match against one byte of a longer character, such as the BOM a manifest starts with, stops it.
upgrade_marks() {
    LC_ALL=C awk -v single="'" '
        function token(value) {
            if (expecting) field[depth, key] = value
            expecting = 0
            last = value
        }
        {
            line = $0 "\n"
            n = length(line)
            for (i = 1; i <= n; i++) {
                c = substr(line, i, 1)
                after = substr(line, i + 1, 1)
                if (block) {
                    if (c == "#" && after == ">") { block = 0; i++ }
                    continue
                }
                if (open != "") {
                    if (c != open) {
                        if (c == "`" && open == "\"") c = substr(line, ++i, 1)
                        value = value c
                    } else if (after == open) { value = value c; i++ }
                    else { open = ""; token(value) }
                    continue
                }
                if (c ~ /[A-Za-z0-9_$.-]/) { word = word c; continue }
                if (word != "") { token(word); word = "" }
                if (c == "<" && after == "#") { block = 1; i++ }
                else if (c == "#") break
                else if (c == single || c == "\"") { open = c; value = "" }
                else if (c == "=") { key = tolower(last); expecting = 1 }
                else if (c == "@") {
                    expecting = 0
                    if (after == single || after == "\"") {
                        print "line " NR " opens a here-string (@" after "), which cannot be read here; use a quoted string" > "/dev/stderr"
                        exit 1
                    }
                    if (after == "{") {
                        depth++; i++
                        field[depth, "id"] = field[depth, "source"] = field[depth, "upgrade"] = field[depth, "unattended"] = ""
                    }
                } else if (c == "}") {
                    if (tolower(field[depth, "upgrade"]) == "$true")
                        print field[depth, "id"] "\t" tolower(field[depth, "source"]) "\t" tolower(field[depth, "unattended"])
                    depth--
                }
            }
        }' "$1"
}

# Every marked entry, its Id and Unattended. A mark on an entry npm does not install stops the run,
# as Get-MergedToolManifest (powershell/tool-selection.ps1) does.
overlay_sources powershell/tools.psd1 | while IFS= read -r manifest; do
    upgrade_marks "$manifest" > "$work/entries" 2> "$work/err" ||
        die "could not read the Upgrade marks in $manifest: $(reason)"
    while IFS="$(printf '\t')" read -r id source unattended; do
        [ "$source" = "npm" ] || die "tool '$id': only an npm entry can have Upgrade, declared in $manifest"
        printf '%s\t%s\n' "$id" "$unattended"
    done < "$work/entries"
done > "$work/marked" || exit 1

# use_nvm_node: put the npm of nvm's default Node first on PATH, or return 1. nvm is a shell
# function, from Homebrew's copy or its own installer's.
use_nvm_node() {
    NVM_DIR="${NVM_DIR:-$HOME/.nvm}"; export NVM_DIR
    nvm_sh="$(brew --prefix nvm 2> /dev/null)/nvm.sh"
    [ -s "$nvm_sh" ] || nvm_sh="$NVM_DIR/nvm.sh"
    [ -s "$nvm_sh" ] || return 1
    # Its status is not read: it is non-zero when there is no default Node, which nvm use says too.
    . "$nvm_sh" > /dev/null 2>&1
    nvm use --silent default > /dev/null 2>&1 || return 1
    case "$(command -v npm)" in "$NVM_DIR"/*) return 0 ;; *) return 1 ;; esac
}

if [ ! -s "$work/marked" ]; then
    :
elif ! use_nvm_node; then
    warning "nvm has no default Node, so no npm tool was checked"
    UNREAD=1
else
    # The exit status is not read: npm ls exits 1 over any problem in the tree, and still answers. An
    # error with no packages is no answer: npm could not read the folder.
    within 60 npm ls -g --depth=0 --json
    if ! jq -e 'type == "object" and (has("dependencies") or (has("error") | not))' "$work/out" > /dev/null 2>&1; then
        warning "could not list the installed npm packages, so none was upgraded: $(reason)"
        UNREAD=1
        : > "$work/marked"
    fi
    mv "$work/out" "$work/globals"
    # Read from fd 3, not stdin, which npm may read.
    while IFS="$(printf '\t')" read -r id unattended <&3; do
        installed="$(jq -r --arg id "$id" '.dependencies[$id].version // empty' "$work/globals" | tr -d '\r')"
        if [ -z "$installed" ]; then
            info "$id is not installed under nvm's Node; skipped"
            continue
        fi
        latest=""
        within 60 npm view "$id" version --fetch-retries=0 && latest="$(tr -d '\r' < "$work/out")"
        case "$latest" in
            [0-9]*.[0-9]*.[0-9]*) ;;
            *) warning "could not compare $id $installed with npm's latest: $(reason)"; UNREAD=1; continue ;;
        esac
        if ! version_lt "$installed" "$latest"; then
            success "$id $installed"
        elif [ "$unattended" = "\$false" ] && { [ "$MODE" = "check" ] || [ "$DAILY" = "true" ]; }; then
            warning "$id: upgrade available, $installed -> $latest; not upgraded unattended: run macos/upgrade-tools.sh yourself"
            BEHIND=1
        elif [ "$MODE" = "check" ]; then
            warning "$id: upgrade available, $installed -> $latest; the sync installs it"
            BEHIND=1
        # Not under a time limit of its own: stopped halfway, npm leaves the package half replaced.
        elif npm install -g "$id@$latest" --fetch-retries=1 --fetch-timeout=60000 < /dev/null > "$work/out" 2> "$work/err"; then
            success "Upgraded $id $installed -> $latest"
        else
            error "$id failed to upgrade, $installed -> $latest: $(reason)"
            FAILED=1
        fi
    done 3< "$work/marked"
fi

# --- Homebrew packages: reported, never installed ------------------------------------------------

machine_brewfile="$(overlay_sources "machines/{KEY}.Brewfile")" || exit 1
{ overlay_sources macos/Brewfile; printf '%s\n' "$machine_brewfile"; } | grep . > "$work/brewfiles"

if [ -s "$work/brewfiles" ] && command -v brew > /dev/null 2>&1; then
    # brew updates itself before bundle and outdated, unless told not to; then it also stops fetching
    # the current versions, unless told to go on.
    export HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_FORCE_API_AUTO_UPDATE=1
    : > "$work/declared"
    # Compared without the tap, which a Brewfile may name and brew outdated leaves off a cask.
    while IFS= read -r brewfile <&3; do
        if within 60 brew bundle list --formula --cask --file="$brewfile"; then
            sed 's|.*/||' "$work/out" >> "$work/declared"
        else
            warning "could not read $brewfile: $(reason)"
            UNREAD=1
        fi
    done 3< "$work/brewfiles"

    # --greedy-auto-updates adds the casks that update themselves, which brew leaves out; for most it
    # compares the app's own version. Not --greedy, which also downloads each version :latest cask
    # to compare it, and has no version to report for one.
    # The installed version brew outdated gives is the one Homebrew installed. For a cask that updates
    # itself, brew info has the app's own, except where the cask is an installer package.
    if within 60 brew info --cask --json=v2 --installed && mv "$work/out" "$work/casks" &&
        within 180 brew outdated --json=v2 --greedy-auto-updates &&
        jq -r --slurpfile info "$work/casks" '
            ([$info[].casks[] | select(.auto_updates) | { key: .token, value: . }] | from_entries) as $self_updating |
            .formulae[], (.casks[] | $self_updating[.name] as $app |
                if $app.bundle_short_version then .installed_versions = [$app.bundle_short_version]
                elif $app then .doubt = ", unless it has updated itself since Homebrew installed it"
                else . end) |
            select(.pinned != true) | [.name, (.installed_versions | join(", ")), .current_version, .doubt] | @tsv' \
            "$work/out" 2>> "$work/err" | tr -d '\r' > "$work/outdated" && jq -e '.casks' "$work/out" > /dev/null 2>&1; then
        : > "$work/found"
        while IFS="$(printf '\t')" read -r name installed available doubt; do
            grep -Fxq -e "${name##*/}" "$work/declared" || continue
            warning "$name: upgrade available, $installed -> $available$doubt"
            printf '%s\t%s\t%s\n' "$name" "$installed -> $available${doubt:+ (unless self-updated)}" "$available" >> "$work/found"
        done < "$work/outdated"
        if [ "$MODE" != "check" ]; then
            mkdir -p "$(dirname "$STATE")"
            cp "$work/found" "$(dirname "$STATE")/app-upgrades.found"
        fi
    else
        warning "could not ask Homebrew for upgrades: $(reason)"
        UNREAD=1
    fi
fi

if [ "$MODE" = "check" ]; then
    [ "$BEHIND$UNREAD" = "00" ]
    exit
fi
if [ "$UNREAD$FAILED" = "00" ]; then
    mkdir -p "$(dirname "$STATE")"
    printf '%s\n' "$TODAY" > "$STATE"
fi
[ "$FAILED" = "0" ]
