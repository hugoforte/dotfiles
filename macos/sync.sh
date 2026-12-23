#!/bin/sh

# Pulls this repo and its overlay repos, runs rig update when there is a rig checkout, then brings
# the Mac in line with them: macos/setup.sh (the links, ~/.gitconfig-overlays, the Brewfiles only
# when one changed, ai/install.sh), then the skill secrets when machine.local.psd1 declares
# SearchRoots, then the "sign-ins due" push (macos/check-sign-ins.sh), then once a day the tool
# upgrades (macos/upgrade-tools.sh), then the app upgrades push (macos/push-app-upgrades.sh). The
# Mac's counterpart of powershell/sync.ps1, run by the LaunchAgent macos/install-sync-agent.sh
# installs (docs/adr/0009-a-launchagent-syncs-the-mac.md). Safe unattended: fast-forward only,
# never commits or pushes.
#
#   macos/sync.sh           log to ~/Library/Logs/dotfiles-sync.log and the terminal
#   macos/sync.sh --quiet   log to the file alone, as the LaunchAgent runs it

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$SCRIPT_DIR/.." && pwd)"

. "$REPO/ai/helpers/overlays.sh"

QUIET=false
case "${1:-}" in
    '')      ;;
    --quiet) QUIET=true ;;
    *)       echo "Usage: $0 [--quiet]"; exit 1 ;;
esac

LOG="$HOME/Library/Logs/dotfiles-sync.log"
LOCAL_PSD1="$REPO/ai/secrets/machine.local.psd1"
mkdir -p "$(dirname "$LOG")"

log() {
    line="$(date '+%Y-%m-%d %H:%M:%S') $1"
    printf '%s\n' "$line" >> "$LOG"
    [ "$QUIET" = "true" ] || printf '%s\n' "$line"
}

# log_result <ok|failed|all> <output>: a child script's output, without the colour codes. For ok, its
# warnings and errors; for all, every line, and for failed too, since the reason may be a line of
# brew's or git's with no prefix, as sync.ps1 logs a failed install.sh. The escape is made by
# printf because BSD sed has no \x1b, and sed runs bytewise (LC_ALL=C) because BSD sed in a UTF-8
# locale refuses input it cannot decode.
ESC="$(printf '\033')"
log_result() {
    if [ "$1" = "ok" ]; then keep='^\[(!!|XX)\]'; else keep='.'; fi
    printf '%s\n' "$2" | LC_ALL=C sed "s/$ESC\[[0-9;]*m//g" | grep -E "$keep" |
        while IFS= read -r line; do log "  $line"; done
}

# A LaunchAgent starts with PATH=/usr/bin:/bin:/usr/sbin:/sbin, without Homebrew's jq and sops.
# A PATH that already finds brew, as a terminal's does, is left as it is.
command -v brew > /dev/null 2>&1 || for brew in /opt/homebrew/bin/brew /usr/local/bin/brew; do
    if [ -x "$brew" ]; then
        eval "$("$brew" shellenv)"
        break
    fi
done

log "sync start ($REPO)"
failed=0

cd "$REPO" || exit 1
[ -z "$(git status --porcelain)" ] || log "working tree dirty; pulling anyway (ff-only) but local changes are yours to commit"
before="$(git rev-parse HEAD)"
if ! out="$(git pull --ff-only 2>&1)"; then
    log "git pull failed: $out"
    exit 1
fi
after="$(git rev-parse HEAD)"
if [ "$before" = "$after" ]; then
    log "already up to date at $(printf '%.7s' "$after")"
else
    log "updated $(printf '%.7s' "$before") -> $(printf '%.7s' "$after")"
fi

# A listed overlay that is gone stops the run: everything below would drop what it carries. Loaded
# in this shell, so OVERLAY_REPOS survives; a failure is loaded again in a subshell to log why.
if ! overlays_load "$REPO" 2> /dev/null; then
    log "$( (overlays_load "$REPO") 2>&1)"
    exit 1
fi

# Each overlay repo once, however many overlays it holds. A failed pull leaves that overlay as it
# was, which the steps below still apply; the run carries on and exits 1.
while IFS= read -r overlay_repo; do
    [ -n "$overlay_repo" ] || continue
    if out="$(git -C "$overlay_repo" pull --ff-only 2>&1)"; then
        log "pulled $overlay_repo"
    else
        log "git pull failed in $overlay_repo: $out"
        failed=1
    fi
done <<EOF
$OVERLAY_REPOS
EOF

# rig, so a release reaches this Mac on its next sync, before setup.sh links the skills it ships.
# rig update exits non-zero whenever its doctor checks report anything, which is a healthy update,
# so its exit says nothing here. What says it worked is its own line about the tool or a data
# root: a rig that printed neither never got that far. It only fast-forwards, and leaves a data
# root with changes in it alone.
rig_root="${RIG_ROOT:-$HOME/rig}"
if [ ! -f "$rig_root/bin/rig.mjs" ]; then
    log "rig update skipped (no checkout at $rig_root)"
else
    out="$(node "$rig_root/bin/rig.mjs" update 2>&1)"
    plain="$(printf '%s\n' "$out" | LC_ALL=C sed "s/$ESC\[[0-9;]*m//g")"
    said="$(printf '%s\n' "$plain" | LC_ALL=C grep -E '^[^ ]+ ((tool|data root( [^ :]+)?): |the update landed)')"
    if [ -n "$said" ]; then
        log "rig update ran"
        printf '%s\n' "$said" | while IFS= read -r line; do log "  $line"; done
    else
        log "rig update failed: it said nothing of the tool or a data root"
        printf '%s\n' "$plain" | while IFS= read -r line; do log "  $line"; done
        failed=1
    fi
fi

if out="$(sh "$REPO/macos/setup.sh" --brew-if-changed 2>&1)"; then
    log "macos/setup.sh ok"
    log_result ok "$out"
else
    log "macos/setup.sh failed"
    log_result failed "$out"
    failed=1
fi

# Skill secrets only on a Mac whose machine.local.psd1 declares SearchRoots, as on Windows.
if [ -f "$LOCAL_PSD1" ] && grep -q '^[[:space:]]*SearchRoots[[:space:]]*=' "$LOCAL_PSD1"; then
    if out="$(sh "$REPO/macos/deploy-secrets.sh" 2>&1)"; then
        log "deploy-secrets.sh ok"
        log_result ok "$out"
    else
        log "deploy-secrets.sh failed"
        log_result failed "$out"
        failed=1
    fi
else
    log "deploy-secrets.sh skipped (no SearchRoots in ai/secrets/machine.local.psd1)"
fi

# The "sign-ins due" push (macos/check-sign-ins.sh): at most once a day, from 08:00. Every line it
# prints is worth keeping, and none has a prefix. A push the server refuses or cannot take is only
# logged, and tried again on the next sync.
if out="$(sh "$REPO/macos/check-sign-ins.sh" 2>&1)"; then
    log "check-sign-ins.sh ok"
else
    log "check-sign-ins.sh failed"
    failed=1
fi
printf '%s\n' "$out" | LC_ALL=C sed "s/$ESC\[[0-9;]*m//g" | while IFS= read -r line; do [ -z "$line" ] || log "  $line"; done

# Upgrades: the npm tools marked Upgrade are upgraded, Homebrew's are only reported, once a day.
# Near the end, because its lookups wait on the network. Every line it prints is kept, an upgrade it
# made included, since nobody watched it.
if out="$(sh "$REPO/macos/upgrade-tools.sh" --daily 2>&1)"; then
    log "upgrade-tools.sh ok"
else
    log "upgrade-tools.sh failed"
    failed=1
fi
[ -z "$out" ] || log_result all "$out"

# The app upgrades push (macos/push-app-upgrades.sh): what the step above last found and the phone
# was not told, at most every 7 days, from 08:00. A push that cannot go is only logged, and tried
# again on the next sync.
if out="$(sh "$REPO/macos/push-app-upgrades.sh" 2>&1)"; then
    log "push-app-upgrades.sh ok"
else
    log "push-app-upgrades.sh failed"
    failed=1
fi
log_result all "$out"

if [ "$failed" = "1" ]; then
    log "sync finished with failures (above)"
    exit 1
fi
log "sync done"
