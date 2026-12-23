#!/bin/sh

# Fixture suite for macos/push-app-upgrades.sh, the phone push of the Homebrew upgrades
# macos/upgrade-tools.sh found: what it tells, when, that it tells a version once, and that the
# token never reaches a command line.
#
# It runs on any OS with jq. HOME and the overlay are fixtures, and the clock is APP_UPGRADES_NOW,
# in UTC. curl is a stub that records its arguments, its standard input and its body, and sends
# nothing.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

. "$SCRIPT_DIR/assert.sh"

command -v jq > /dev/null 2>&1 || { echo "  FAIL  jq not found, so push-app-upgrades.sh cannot run"; exit 1; }

work="$(mktemp -d)" || exit 1
trap 'rm -rf "$work"' EXIT INT TERM
work="$(cd "$work" && pwd -P)"

repo="$work/repo"
home="$work/home dir"
stubs="$work/stubs"
overlay="$work/private/personal"
state="$home/Library/Application Support/dotfiles"
mkdir -p "$repo/ai/helpers" "$repo/ai/secrets" "$repo/macos" "$stubs" "$overlay/ai/claude" \
    "$home/.agent-secrets/box" "$state"
cp "$REPO_ROOT/macos/push-app-upgrades.sh" "$repo/macos/"
cp "$REPO_ROOT"/ai/helpers/*.sh "$repo/ai/helpers/"

win() { if command -v cygpath > /dev/null 2>&1; then cygpath -w "$1"; else echo "$1"; fi; }
printf "@{\n    Overlays = @(\n        '%s'\n    )\n}\n" "$(win "$overlay")" > "$repo/ai/secrets/machine.local.psd1"
token="tk_$(printf 'a%.0s' 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29)"
printf 'NTFY_TOKEN=%s\n' "$token" > "$home/.agent-secrets/box/.secrets.env"
printf 'url=https://ntfy.example.net/alerts\nsecrets=box/.secrets.env\ntoken-key=NTFY_TOKEN\n' > "$overlay/ai/claude/sign-in-alerts"

# Answers as curl-answer says, or HTTP 200 without it.
cat > "$stubs/curl" <<EOF
#!/bin/sh
echo sent >> "$work/curl-count"
printf '%s\n' "\$*" > "$work/curl-args"
cat > "$work/curl-stdin"
for a in "\$@"; do case "\$a" in @*) cp "\${a#@}" "$work/curl-body" ;; esac; done
[ ! -f "$work/curl-answer" ] || { cat "$work/curl-answer" >&2; exit 22; }
printf 200
EOF
printf '#!/bin/sh\necho MACBOOK\n' > "$stubs/scutil"
chmod +x "$stubs/curl" "$stubs/scutil"

HOME="$home"; export HOME
PATH="$stubs:$PATH"; export PATH
TZ=UTC; export TZ
unset COMPUTERNAME

NOON="$(jq -rn '"2026-12-18T12:00:00Z" | fromdateiso8601')"
DAY=86400
# push <seconds since NOON> [option]: run the script at that time.
push() { at="$1"; shift; (cd "$work" && APP_UPGRADES_NOW=$((NOON + at)) sh "$repo/macos/push-app-upgrades.sh" "$@" 2>&1); }
# found <name installed available>...: what upgrade-tools.sh last found, as it saves it.
found() {
    for upgrade in "$@"; do
        printf '%s\n' "$upgrade" | awk -v OFS='\t' '{ print $1, $2 " -> " $3, $3 }'
    done > "$state/app-upgrades.found"
}
says() { case "$1" in *"$2"*) echo y ;; *) echo n ;; esac; }
sent() { grep -c '' "$work/curl-count" 2> /dev/null || echo 0; }
body() { cat "$work/curl-body"; }
reset() { rm -f "$work"/curl-* "$state/app-upgrades.told"; }

# --- The push -----------------------------------------------------------------------------------

found "bruno 3.1.0 4.4.0" "jq 1.7 1.8"
out="$(push 0)"; rc=$?
assert_eq "a run with new upgrades succeeds, and says it pushed" "0pushed: 2 app upgrades on MACBOOK" "$rc$out"
assert_eq "every upgrade is in the one push, with both versions" "bruno: 3.1.0 -> 4.4.0
jq: 1.7 -> 1.8" "$(body)"
args="$(cat "$work/curl-args")"
assert_eq "it goes to the topic the overlay names" "y" "$(says "$args" "https://ntfy.example.net/alerts")"
assert_eq "titled with how many and which Mac" "y" "$(says "$args" "Title: 2 app upgrades on MACBOOK")"
assert_eq "at the priority that makes no sound" "y" "$(says "$args" "Priority: 2")"
assert_eq "the token goes to curl on standard input" "header = \"Authorization: Bearer $token\"" "$(cat "$work/curl-stdin")"
assert_eq "and never on its command line, or in the log" "n" "$(says "$args$out" "tk_")"

# --- Once a version, once in 7 days -------------------------------------------------------------

out="$(push $((30 * DAY)))"
assert_eq "a version told is never told again" "1 no new app upgrades to push" "$(sent) $out"

found "bruno 3.1.0 4.5.0" "jq 1.7 1.8" "vlc 3.0 3.1"
out="$(push $((7 * DAY - 60)))"
assert_eq "new versions wait until 7 days after the last push" "1 y" "$(sent) $(says "$out" "2 new app upgrades to push; the last push was under 7 days ago")"
push $((7 * DAY)) > /dev/null
assert_eq "then go in one push, without the version told before" "bruno: 3.1.0 -> 4.5.0
vlc: 3.0 -> 3.1" "$(body)"
found "bruno 4.5.0 4.4.0"
push $((60 * DAY)) > /dev/null
assert_eq "an older version that comes back is not told again" "2" "$(sent)"

reset
found "bruno 3.1.0 4.4.0"
out="$(push $((-4 * 3600 - 60)))"
assert_eq "nothing goes before 08:00" "0 y" "$(sent) $(says "$out" "before 8:00")"
push $((-4 * 3600)) > /dev/null
assert_eq "and it goes on a later sync that day" "1" "$(sent)"

# A push recorded while the clock was wrong, and a line that a disk error made of another number.
reset
found "bruno 3.1.0 4.4.0"
printf '%s\tjq\t1.8\n99999999999999999999999\tvlc\t3.1\n' "$((NOON + 400 * DAY))" > "$state/app-upgrades.told"
push 0 > /dev/null
assert_eq "a push recorded in the future holds nothing back" "1" "$(sent)"
found "bruno 3.1.0 4.5.0"
push $DAY > /dev/null
assert_eq "and the 7 days count from the real one" "1" "$(sent)"

reset
found "bruno 3.1.0 4.4.0"
printf '%s\tjq\t1.8' "$((NOON - 30 * DAY))" > "$state/app-upgrades.told"
push 0 > /dev/null
push $((30 * DAY)) > /dev/null
assert_eq "a last line with no line end does not spoil the next record" "1" "$(sent)"

reset
mkdir "$state/app-upgrades.told.new"
out="$(push 0)"; rc=$?
assert_eq "a push that could not be recorded is not sent, since every sync would send it again" "0 1" "$(sent) $rc"
assert_eq "and the log says why" "y" "$(says "$out" "[XX] could not write $state/app-upgrades.told")"
rmdir "$state/app-upgrades.told.new"

# --- Nothing to push, and pushes that cannot go --------------------------------------------------

reset
found
assert_eq "with no upgrades it says so" "no new app upgrades to push" "$(push 0)"
rm "$state/app-upgrades.found"
out="$(push 0)"; rc=$?
assert_eq "and before the first lookup too, which is no failure" "0no new app upgrades to push" "$rc$out"
assert_eq "and sends nothing" "0" "$(sent)"

found "bruno 3.1.0 4.4.0"
printf 'curl: (22) The requested URL returned error: 401\n' > "$work/curl-answer"
out="$(push 0)"; rc=$?
assert_eq "a refused push is no failure, and is logged with the answer" \
    "0no push: https://ntfy.example.net/alerts answered curl: (22) The requested URL returned error: 401" "$rc$out"
assert_eq "and nothing is recorded, or left behind" "app-upgrades.found" "$(ls "$state")"
rm "$work/curl-answer"
assert_eq "so the next sync pushes it" "pushed: 1 app upgrade on MACBOOK" "$(push 14400)"

reset
mv "$overlay/ai/claude/sign-in-alerts" "$work/alerts"
assert_eq "with no overlay naming where to push it says so" "no push: no overlay ships ai/claude/sign-in-alerts" "$(push 0)"
mv "$work/alerts" "$overlay/ai/claude/sign-in-alerts"

out="$(push 0 --dry-run)"
assert_eq "--dry-run prints the push" "would push: 1 app upgrade on MACBOOK
  bruno: 3.1.0 -> 4.4.0" "$out"
assert_eq "and sends and records nothing" "0n" "$(sent)$([ -e "$state/app-upgrades.told" ] && echo y || echo n)"

# --- Non-ASCII text, and files with a BOM, in any locale -----------------------------------------

# Hand-edited files, so an editor may have added a BOM. A terminal has a UTF-8 locale, and the
# LaunchAgent has none.
cp "$overlay/ai/claude/sign-in-alerts" "$work/alerts"
cp "$home/.agent-secrets/box/.secrets.env" "$work/secrets"
{ printf '\357\273\277'; cat "$work/alerts"; printf '# téléphone… 日本\n'; } > "$overlay/ai/claude/sign-in-alerts"
{ printf '\357\273\277'; cat "$work/secrets"; printf '# clé… 日本\n'; } > "$home/.agent-secrets/box/.secrets.env"
for locale in LC_ALL=en_US.UTF-8 LC_ALL=C none; do
    reset
    found "café… 3.1.0 4.4.0β" "日本語 1.0 2.0"
    out="$(
        unset LC_ALL LC_CTYPE LANG
        [ "$locale" = "none" ] || export "${locale?}"
        push 0
        push $((30 * DAY))
    )"
    assert_eq "non-ASCII text and a BOM are read and pushed, once, locale $locale" \
        "pushed: 2 app upgrades on MACBOOK
no new app upgrades to push
café…: 3.1.0 -> 4.4.0β
日本語: 1.0 -> 2.0" "$out
$(body)"
done
mv "$work/alerts" "$overlay/ai/claude/sign-in-alerts"
mv "$work/secrets" "$home/.agent-secrets/box/.secrets.env"
reset

# --- A push too long for ntfy --------------------------------------------------------------------

awk -v OFS='\t' 'BEGIN { for (i = 1; i <= 300; i++) print "package" i, "1.0 -> 2.0", "2.0" }' > "$state/app-upgrades.found"
push 0 > /dev/null
shown=$(($(grep -c '' "$work/curl-body") - 1))
assert_eq "a long push stays within ntfy's 4096 bytes" "y" "$([ "$(wc -c < "$work/curl-body")" -le 4096 ] && [ "$shown" -gt 100 ] && echo y || echo n)"
assert_eq "and ends with how many it left out" "and $((300 - shown)) more, see the sync log" "$(tail -n 1 "$work/curl-body")"
assert_eq "which are not told later" "no new app upgrades to push" "$(push $((8 * DAY)))"

assert_summary "macos/push-app-upgrades.sh"
