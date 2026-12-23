#!/bin/sh

# The phone push that says which declared Homebrew packages on this Mac have an upgrade, from what
# macos/upgrade-tools.sh last found: powershell/app-upgrade-push.ps1's contract in sh. macos/sync.sh
# runs it after that.
#
#   macos/push-app-upgrades.sh            push the upgrades not told yet, when a push may go
#   macos/push-app-upgrades.sh --dry-run  print what it would push; send and record nothing
#
# It is quiet: a version is told once per Mac and never again, new ones wait for one push at most
# every 7 days, not before 08:00, at a priority that makes no sound. It runs on every sync and not
# only after a lookup, because a Mac that is always on does the day's lookup before 08:00.
#
# Two files in ~/Library/Application Support/dotfiles, tab-separated:
#   app-upgrades.found  name, versions as shown, available version; written by upgrade-tools.sh
#   app-upgrades.told   when (seconds since 1970), name, available version; added to by a sent push
#
# Needs jq. APP_UPGRADES_NOW (seconds since 1970) stands in for the clock.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$SCRIPT_DIR/.." && pwd)"

. "$REPO/ai/helpers/output.sh"
. "$REPO/ai/helpers/overlays.sh"
. "$REPO/ai/helpers/phone-push.sh"

MODE=push
case "${1:-}" in
    '') ;;
    --dry-run) MODE=dry-run ;;
    *) die "Unknown option: $1 (usage: $0 [--dry-run])" ;;
esac

# Text is handled as bytes: ntfy's limit counts them, and macOS's awk stops on part of a non-ASCII
# character in a UTF-8 locale.
LC_ALL=C; export LC_ALL

PUSH_DAYS=7
# ntfy turns a message over 4096 bytes into an attachment.
MAX_BYTES=4000
FOUND="$HOME/Library/Application Support/dotfiles/app-upgrades.found"
TOLD="$HOME/Library/Application Support/dotfiles/app-upgrades.told"
NOW="${APP_UPGRADES_NOW:-$(date +%s)}"

command -v jq > /dev/null 2>&1 || die "jq not found; install it (brew install jq)"
overlays_load "$REPO" || exit 1
BOX="${OVERLAY_KEY:-$(hostname -s | tr '[:lower:]' '[:upper:]')}"

work="$(mktemp -d)" || die "could not make a temporary folder"
trap 'rm -rf "$work"' EXIT INT TERM

: > "$work/found"; : > "$work/told"
[ ! -f "$FOUND" ] || cat "$FOUND" > "$work/found" || die "could not read $FOUND"
[ ! -f "$TOLD" ] || cat "$TOLD" > "$work/told" || die "could not read $TOLD"

# The upgrades found and not told: by name and available version.
awk -F '\t' 'FILENAME == ARGV[1] { told[$2 FS $3] = 1; next } NF == 3 && !(($1 FS $3) in told)' \
    "$work/told" "$work/found" > "$work/new" || die "could not compare the upgrades with those told"
if [ ! -s "$work/new" ]; then
    echo "no new app upgrades to push"
    exit 0
fi
count="$(grep -c '' "$work/new")"

# A time after now is no push: the clock was wrong then, and it would hold every push back until it.
last_push="$(awk -F '\t' -v now="$NOW" '$1 ~ /^[0-9]+$/ && $1 + 0 > last && $1 + 0 <= now + 0 { last = $1 + 0 } END { printf "%.0f\n", last }' "$work/told")"
if phone_push_too_early "$NOW" || [ $((NOW - last_push)) -lt $((PUSH_DAYS * 86400)) ]; then
    echo "$count new app upgrades to push; the last push was under $PUSH_DAYS days ago, or it is before $PHONE_PUSH_NOT_BEFORE:00"
    exit 0
fi

# A line per upgrade, as many as fit in MAX_BYTES, then how many were left out, for which 40 bytes
# are kept.
awk -F '\t' -v max="$MAX_BYTES" '
    { line[NR] = $1 ": " $2; size += length(line[NR]) + 1 }
    END {
        room = size - 1 > max ? max - 40 : size
        for (i = 1; i <= NR; i++) {
            room -= length(line[i]) + 1
            if (room < 0) break
            print line[i]
        }
        if (i <= NR) print "and " (NR - i + 1) " more, see the sync log"
    }' "$work/new" > "$work/body"

# The count is in the title because a phone shows only the first lines of a long message until it is
# opened.
TITLE="$count app upgrades on $BOX"
[ "$count" -ne 1 ] || TITLE="1 app upgrade on $BOX"
if [ "$MODE" = "dry-run" ]; then
    phone_push_dry_run "$TITLE" "$work/body"
    exit 0
fi

# The record is written before the push, so that a disk or a folder that takes none stops the push:
# one sent and not recorded would go again on every sync. It holds all of them, the ones cut from a
# long push included, since the push pointed to the log for those. awk ends every line of the old one.
{
    awk 1 "$work/told" && awk -F '\t' -v now="$NOW" -v OFS='\t' '{ print now, $1, $3 }' "$work/new"
} > "$TOLD.new" || die "could not write $TOLD"

# Priority 2 is ntfy's low: no sound and no vibration.
phone_push "$TITLE" 2 package "$work/body" || { rm -f "$TOLD.new"; exit 0; }
mv -f "$TOLD.new" "$TOLD" || die "could not write $TOLD"
