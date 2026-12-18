#!/bin/sh

# Fixture suite for macos/check-sign-ins.sh, the Mac's "sign-ins due" push: which logins it reads,
# which it calls due and why, the push it sends and when, and that the token never reaches a
# command line.
#
# It runs on any OS with jq. cswap, claude, curl and scutil are stubs: cswap and claude in the
# fixture home's ~/.local/bin, where the script looks first, curl and scutil on PATH. curl records
# its arguments and what it read on standard input instead of sending anything. The clock is
# SIGN_IN_CHECK_NOW, in UTC, and the overlay is a fixture.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

. "$SCRIPT_DIR/assert.sh"

command -v jq > /dev/null 2>&1 || { echo "  FAIL  jq not found, so check-sign-ins.sh cannot run"; exit 1; }

work="$(mktemp -d)" || exit 1
trap 'rm -rf "$work"' EXIT INT TERM
work="$(cd "$work" && pwd -P)"

repo="$work/repo"
home="$work/home dir"
stubs="$work/stubs"
overlay="$work/private/personal"
mkdir -p "$repo/ai/helpers" "$repo/ai/secrets" "$repo/macos" "$repo/powershell" "$home/.local/bin" "$stubs" \
         "$overlay/ai/claude" "$overlay/machines" "$home/.agent-secrets/box"
cp "$REPO_ROOT/macos/check-sign-ins.sh" "$repo/macos/"
cp "$REPO_ROOT"/ai/helpers/*.sh "$repo/ai/helpers/"
cp "$REPO_ROOT/powershell/tools.psd1" "$repo/powershell/"
min="$(sed -n "/Id = 'claude-swap'\$/,/}/s/.*MinVersion = '\([^']*\)'.*/\1/p" "$repo/powershell/tools.psd1")"

win() { if command -v cygpath > /dev/null 2>&1; then cygpath -w "$1"; else echo "$1"; fi; }
printf "@{\n    Overlays = @(\n        '%s'\n    )\n}\n" "$(win "$overlay")" > "$repo/ai/secrets/machine.local.psd1"

token="tk_$(printf 'a%.0s' 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29)"
printf 'OTHER=x\nNTFY_TOKEN=%s\n' "$token" > "$home/.agent-secrets/box/.secrets.env"
printf '# where the push goes\nurl=https://ntfy.example.net:8447/alerts\nsecrets=box/.secrets.env\ntoken-key=NTFY_TOKEN\n' > "$overlay/ai/claude/sign-in-alerts"

# cswap: its version, and list.json for `list --json`. claude: the status.json of the folder
# CLAUDE_CONFIG_DIR names, or home-status.json without it, and exit 1 for one not signed in, as
# Claude Code does. curl: records its arguments, its standard input and its body, and answers as
# curl-answer says, or with the HTTP status in curl-status (200 without it).
cat > "$home/.local/bin/cswap" <<EOF
#!/bin/sh
case "\$*" in
    --version) cat "$work/cswap-version" ;;
    'list --json') cat "$work/list.json" ;;
    *) exit 9 ;;
esac
EOF
cat > "$home/.local/bin/claude" <<EOF
#!/bin/sh
[ "\$*" = "auth status --json" ] || exit 9
file="\${CLAUDE_CONFIG_DIR:+\$CLAUDE_CONFIG_DIR/status.json}"
cat "\${file:-$work/home-status.json}"
grep -q '"loggedIn":false' "\${file:-$work/home-status.json}" && exit 1
exit 0
EOF
cat > "$stubs/curl" <<EOF
#!/bin/sh
printf '%s\n' "\$*" > "$work/curl-args"
cat > "$work/curl-stdin"
for a in "\$@"; do case "\$a" in @*) cp "\${a#@}" "$work/curl-body" ;; esac; done
[ ! -f "$work/curl-answer" ] || { cat "$work/curl-answer" >&2; exit 22; }
cat "$work/curl-status" 2> /dev/null || printf 200
EOF
printf '#!/bin/sh\necho MACBOOK\n' > "$stubs/scutil"
chmod +x "$home/.local/bin/cswap" "$home/.local/bin/claude" "$stubs/curl" "$stubs/scutil"

HOME="$home"; export HOME
PATH="$stubs:$PATH"; export PATH
TZ=UTC; export TZ
unset COMPUTERNAME CLAUDE_CONFIG_DIR

# epoch <yyyy-mm-ddThh:mm:ssZ>: seconds since 1970, by jq, so BSD and GNU date do not differ.
epoch() { jq -rn --arg t "$1" '$t | fromdateiso8601'; }
NOON="$(epoch 2026-12-18T12:00:00Z)"
# check [option]: run the script at SIGN_IN_CHECK_NOW (noon on 2026-12-18 unless set).
check() { (cd "$work" && SIGN_IN_CHECK_NOW="${at:-$NOON}" sh "$repo/macos/check-sign-ins.sh" "$@" 2>&1); }
says() { case "$1" in *"$2"*) echo y ;; *) echo n ;; esac; }
reset() { rm -f "$work/curl-args" "$work/curl-stdin" "$work/curl-body" "$work/curl-answer" "$work/curl-status" "$home/Library/Application Support/dotfiles/sign-in-check"; at=""; }
state() { cat "$home/Library/Application Support/dotfiles/sign-in-check" 2> /dev/null; }

printf 'cswap %s\n' "$min" > "$work/cswap-version"
printf '{"accounts":[{"number":1,"email":"one@example.com","usageStatus":"ok","loginExpiresAt":"2027-01-10T13:33:16Z"},{"number":2,"email":"two@example.com","usageStatus":"ok","loginExpiresAt":"2026-12-20T09:00:00Z"},{"number":3,"email":"three@example.com","usageStatus":"relogin_required","disabled":true}]}\n' > "$work/list.json"
printf '{"loggedIn":true,"email":"One@example.com","loginExpiresAt":"2027-01-10T13:33:16.708Z"}\n' > "$work/home-status.json"

# --- Which logins, and which are due ------------------------------------------------------------

reset
out="$(check)"; rc=$?
assert_eq "a run with sign-ins due succeeds" "0" "$rc"
assert_eq "it logs a login that is not due with its end date" "y" "$(says "$out" "sign-in one@example.com: ends 2027-01-10")"
assert_eq "and a due one with why" "y" "$(says "$out" "sign-in two@example.com: ends 2026-12-20 (in 2 days)")"
assert_eq "it reads a disabled account too" "y" "$(says "$out" "sign-in three@example.com: refresh failed")"
assert_eq "and leaves out ~/.claude when it is one of cswap's accounts, in any case" "n" "$(says "$out" "One@example.com")"
assert_eq "it pushes" "y" "$(says "$out" "pushed: Sign-ins due on MACBOOK")"
assert_eq "the due logins only, with the Mac, the reason and the command" \
"MACBOOK: two@example.com, ends 2026-12-20 (in 2 days). Run: cswap login 2
MACBOOK: three@example.com, refresh failed. Run: cswap login 3" "$(cat "$work/curl-body")"
assert_eq "to the topic the overlay names" "y" "$(says "$(cat "$work/curl-args")" "https://ntfy.example.net:8447/alerts")"
assert_eq "with the title" "y" "$(says "$(cat "$work/curl-args")" "Title: Sign-ins due on MACBOOK")"
assert_eq "the token goes to curl on standard input" "header = \"Authorization: Bearer $token\"" "$(cat "$work/curl-stdin")"
assert_eq "and never on its command line" "n" "$(says "$(cat "$work/curl-args")" "tk_")"
assert_eq "nor in what is logged" "n" "$(says "$out" "tk_")"
assert_eq "it records the day" "2026-12-18" "$(state)"

out="$(at=$((NOON + 3600)); check)"
assert_eq "a second run that day sends nothing" "y" "$(says "$out" "today's push already sent")"
rm -f "$work/curl-body"
out="$(at=$((NOON + 86400)) check)"
assert_eq "the next day it pushes again" "y" "$(says "$out" "pushed:")"

reset
out="$(at="$(epoch 2026-12-18T07:30:00Z)" check)"
assert_eq "it pushes nothing before 08:00" "y" "$(says "$out" "before 8:00")"
assert_eq "and sends nothing" "n" "$([ -f "$work/curl-args" ] && echo y || echo n)"

reset
printf '{"accounts":[{"number":1,"email":"one@example.com","usageStatus":"ok","loginExpiresAt":"2027-01-10T13:33:16Z"}]}\n' > "$work/list.json"
out="$(check)"
assert_eq "with nothing due it says so" "y" "$(says "$out" "no sign-ins due")"
assert_eq "and sends nothing" "n" "$([ -f "$work/curl-args" ] && echo y || echo n)"
assert_eq "nor records anything" "" "$(state)"

reset
printf '{"accounts":[{"number":1,"email":"one@example.com","usageStatus":"relogin_required","loginExpiresAt":"2027-01-10T13:33:16Z"},{"number":2,"email":"two@example.com","usageStatus":"ok","loginExpiresAt":"2026-12-18T11:00:00Z"},{"number":4,"email":"four@example.com","usageStatus":"ok","loginExpiresAt":"2026-12-23T12:00:00Z"},{"number":5,"email":"five@example.com","usageStatus":"ok","loginExpiresAt":"2026-12-24T12:00:00Z"}]}\n' > "$work/list.json"
check > /dev/null
assert_eq "a failed refresh, an end that passed and an end five days off are due; six days off is not" \
"MACBOOK: one@example.com, refresh failed. Run: cswap login 1
MACBOOK: two@example.com, ended 2026-12-18. Run: cswap login 2
MACBOOK: four@example.com, ends 2026-12-23 (in 5 days). Run: cswap login 4" "$(cat "$work/curl-body")"

reset
printf '{"accounts":[{"number":1,"email":"one@example.com","usageStatus":"no_credentials"},{"number":2,"email":"two@example.com","usageStatus":"token_expired","loginExpiresAt":"2027-01-10T13:33:16Z"}]}\n' > "$work/list.json"
check > /dev/null
assert_eq "an account with no stored login is due; an expired token alone is not" \
    "MACBOOK: one@example.com, no stored login. Run: cswap login 1" "$(cat "$work/curl-body")"

reset
printf '{"accounts":[{"number":1,"email":"one@example.com","usageStatus":"ok","loginExpiresAt":"unknown"},{"number":2,"email":"two@example.com","usageStatus":"ok","loginExpiresAt":"2026-12-20T09:00:00Z"}]}\n' > "$work/list.json"
check > /dev/null
assert_eq "an end date that does not parse is due on its own; the other accounts still count" \
"MACBOOK: one@example.com, unreadable end date. Run: cswap login 1
MACBOOK: two@example.com, ends 2026-12-20 (in 2 days). Run: cswap login 2" "$(cat "$work/curl-body")"

# The days count in the Mac's own zone: 23:30 UTC on the 23rd is the 24th at 00:30 in CET.
reset
printf '{"accounts":[{"number":1,"email":"one@example.com","usageStatus":"ok","loginExpiresAt":"2026-12-23T23:30:00Z"},{"number":2,"email":"two@example.com","usageStatus":"ok","loginExpiresAt":"2026-12-23T22:30:00Z"}]}\n' > "$work/list.json"
out="$(TZ=CET-1 check)"
assert_eq "an end past local midnight counts as the next local day" "y" "$(says "$out" "sign-in one@example.com: ends 2026-12-24")"
assert_eq "so only the end before it is due, five local days off" \
    "MACBOOK: two@example.com, ends 2026-12-23 (in 5 days). Run: cswap login 2" "$(cat "$work/curl-body")"

# --- ~/.claude and the extra folders ------------------------------------------------------------

reset
printf '{"accounts":[]}\n' > "$work/list.json"
printf '{"loggedIn":true,"email":"me@example.com","loginExpiresAt":"2026-12-19T12:00:00.5Z"}\n' > "$work/home-status.json"
mkdir -p "$home/.claude-extra" "$work/other dir"
printf '{"loggedIn":false,"loginExpiresAt":null}\n' > "$home/.claude-extra/status.json"
printf '{"loggedIn":true,"email":"other@example.com","loginExpiresAt":"2026-12-21T12:00:00Z"}\n' > "$work/other dir/status.json"
printf '# folders\r\n~/.claude-extra   # a comment\r\nrelative/.claude-x\r\n~/.claude\r\n' > "$overlay/ai/claude/config-dirs"
printf '%s\n~/.claude-extra' "$work/other dir" > "$overlay/machines/MACBOOK.config-dirs"
out="$(check)"; rc=$?
assert_eq "a run with folders not signed in succeeds" "0" "$rc"
assert_eq "~/.claude once, each named folder once, and a folder not signed in by its name, each with its command" \
"MACBOOK: me@example.com, ends 2026-12-19 (tomorrow). Run: (unset CLAUDE_CONFIG_DIR; claude auth login)
MACBOOK: ~/.claude-extra, not signed in. Run: CLAUDE_CONFIG_DIR=~/.claude-extra claude auth login
MACBOOK: other@example.com, ends 2026-12-21 (in 3 days). Run: CLAUDE_CONFIG_DIR='$work/other dir' claude auth login" "$(cat "$work/curl-body")"
rm -f "$overlay/ai/claude/config-dirs" "$overlay/machines/MACBOOK.config-dirs"
# The ~/.claude command, run as a shell would run it, from a shell with another folder set.
mkdir -p "$work/login-stub"
printf '#!/bin/sh\nprintf "%%s|%%s" "$*" "${CLAUDE_CONFIG_DIR-unset}"\n' > "$work/login-stub/claude"
chmod +x "$work/login-stub/claude"
home_command="$(sed -n '1s/.*Run: //p' "$work/curl-body")"
assert_eq "the ~/.claude command signs ~/.claude in whatever CLAUDE_CONFIG_DIR the shell has set" "auth login|unset" \
    "$(PATH="$work/login-stub:$PATH" CLAUDE_CONFIG_DIR="$work/other dir" sh -c "eval \"\$1\"" _ "$home_command")"

reset
mkdir -p "$work/it's here"
printf '{"loggedIn":false}\n' > "$work/it's here/status.json"
printf '%s\n' "$work/it's here" > "$overlay/ai/claude/config-dirs"
printf '{"loggedIn":true,"email":"me@example.com","loginExpiresAt":"2027-01-10T12:00:00Z"}\n' > "$work/home-status.json"
check > /dev/null
line="$(cat "$work/curl-body")"
assert_eq "a folder with an apostrophe gets a command that quotes it" \
    "MACBOOK: '$work/it'\\''s here', not signed in. Run: CLAUDE_CONFIG_DIR='$work/it'\\''s here' claude auth login" "$line"
assert_eq "and the command parses as one folder" "$work/it's here" \
    "$(sh -c "eval \"set -- \${1#*Run: CLAUDE_CONFIG_DIR=}\"; printf '%s' \"\$1\"" _ "$line")"
rm -f "$overlay/ai/claude/config-dirs"

# --- An old cswap -------------------------------------------------------------------------------

reset
printf 'cswap 0.28.0\n' > "$work/cswap-version"
printf '{"loggedIn":true,"email":"me@example.com","loginExpiresAt":"2027-01-10T12:00:00Z"}\n' > "$work/home-status.json"
out="$(check)"; rc=$?
assert_eq "a cswap older than MinVersion is no failure" "0" "$rc"
assert_eq "it is pushed, with the command that upgrades it" \
    "MACBOOK: claude-swap, cswap too old: 0.28.0 < $min, so its accounts were not read. Run: sh $repo/macos/install-cswap-agent.sh" "$(cat "$work/curl-body")"
printf 'cswap %s\n' "$min" > "$work/cswap-version"

# --- Modes --------------------------------------------------------------------------------------

reset
out="$(check --dry-run)"
assert_eq "--dry-run with nothing due says so" "y" "$(says "$out" "no sign-ins due")"
reset
printf '{"loggedIn":true,"email":"me@example.com","loginExpiresAt":"2026-12-20T12:00:00Z"}\n' > "$work/home-status.json"
out="$(check --dry-run)"
assert_eq "--dry-run prints the push" "y" "$(says "$out" "would push: Sign-ins due on MACBOOK")"
assert_eq "line by line" "y" "$(says "$out" "  MACBOOK: me@example.com, ends 2026-12-20 (in 2 days). Run: (unset CLAUDE_CONFIG_DIR; claude auth login)")"
assert_eq "and sends nothing" "n" "$([ -f "$work/curl-args" ] && echo y || echo n)"
assert_eq "nor records anything" "" "$(state)"

reset
printf '{"loggedIn":true,"email":"me@example.com","loginExpiresAt":"2027-01-10T12:00:00Z"}\n' > "$work/home-status.json"
out="$(check --test)"
assert_eq "--test pushes every login, due or not" "MACBOOK: me@example.com, ends 2027-01-10. Run: (unset CLAUDE_CONFIG_DIR; claude auth login)" "$(cat "$work/curl-body")"
assert_eq "titled as a test" "y" "$(says "$(cat "$work/curl-args")" "Title: Sign-in check test on MACBOOK")"
assert_eq "and records nothing" "" "$(state)"

# --- Pushes that cannot go ----------------------------------------------------------------------

printf '{"loggedIn":true,"email":"me@example.com","loginExpiresAt":"2026-12-20T12:00:00Z"}\n' > "$work/home-status.json"

reset
printf 'curl: (22) The requested URL returned error: 401\n' > "$work/curl-answer"
out="$(check)"; rc=$?
assert_eq "a refused push is no failure" "0" "$rc"
assert_eq "it is logged with the answer" "y" "$(says "$out" "no push: https://ntfy.example.net:8447/alerts answered curl: (22) The requested URL returned error: 401")"
assert_eq "and the day is not recorded, so the next run tries again" "" "$(state)"

reset
printf '302' > "$work/curl-status"
out="$(check)"; rc=$?
rm -f "$work/curl-status"
assert_eq "a redirect, which curl --fail passes, is no failure" "0" "$rc"
assert_eq "it is no delivery, logged with its status" "y" "$(says "$out" "no push: https://ntfy.example.net:8447/alerts answered HTTP 302")"
assert_eq "and never said to be pushed" "n" "$(says "$out" "pushed:")"
assert_eq "so the day is not recorded" "" "$(state)"

reset
printf 'NTFY_TOKEN=CHANGE_ME\n' > "$home/.agent-secrets/box/.secrets.env"
out="$(check)"
assert_eq "without a token shaped like ntfy's it sends nothing" "n" "$([ -f "$work/curl-args" ] && echo y || echo n)"
assert_eq "and names where it looked" "y" "$(says "$out" "no push: no ntfy token NTFY_TOKEN in $home/.agent-secrets/box/.secrets.env")"
printf 'NTFY_TOKEN=%s\n' "$token" > "$home/.agent-secrets/box/.secrets.env"

reset
mv "$overlay/ai/claude/sign-in-alerts" "$work/sign-in-alerts"
out="$(check)"
assert_eq "with no overlay naming where to push it says so" "y" "$(says "$out" "no push: no overlay ships ai/claude/sign-in-alerts")"

reset
printf 'url=http://ntfy.example.net/alerts\nsecrets=box/.secrets.env\ntoken-key=NTFY_TOKEN\n' > "$overlay/ai/claude/sign-in-alerts"
out="$(check)"; rc=$?
assert_eq "an address that is not https fails" "1" "$rc"
assert_eq "naming it" "y" "$(says "$out" "is not https://<host>/<ntfy topic>")"

reset
printf 'url=https://ntfy.example.net/alerts\nsecrets=../.ssh/id_ed25519\ntoken-key=NTFY_TOKEN\n' > "$overlay/ai/claude/sign-in-alerts"
out="$(check)"; rc=$?
assert_eq "a secrets path out of ~/.agent-secrets fails" "1" "$rc"
mv "$work/sign-in-alerts" "$overlay/ai/claude/sign-in-alerts"

# --- Failures -----------------------------------------------------------------------------------

# A read that fails is a line of the push, naming what failed; the other logins are still read.
reset
printf '{"error":"x"}\n' > "$work/list.json"
out="$(check)"; rc=$?
assert_eq "cswap output with no accounts list is no failure" "0" "$rc"
assert_eq "it is pushed with the rest, naming it" \
"MACBOOK: claude-swap, could not read it: cswap list --json printed no accounts list. Run: cswap list
MACBOOK: me@example.com, ends 2026-12-20 (in 2 days). Run: (unset CLAUDE_CONFIG_DIR; claude auth login)" "$(cat "$work/curl-body")"

reset
: > "$work/list.json"
out="$(check)"
assert_eq "so is cswap output that is empty" "y" "$(says "$out" "sign-in claude-swap: could not read it: cswap list --json printed nothing")"
reset
printf '  \n\t\n' > "$work/list.json"
out="$(check)"
assert_eq "or white space alone" "y" "$(says "$out" "sign-in claude-swap: could not read it: cswap list --json printed nothing")"
printf '{"accounts":[]}\n' > "$work/list.json"

reset
mv "$home/.local/bin/claude" "$work/claude"
printf '#!/bin/sh\nexit 4\n' > "$home/.local/bin/claude"
chmod +x "$home/.local/bin/claude"
out="$(check)"; rc=$?
assert_eq "a claude that fails is no failure" "0" "$rc"
assert_eq "it is pushed, naming its exit code" \
    "MACBOOK: ~/.claude, could not read it: claude auth status --json exited 4. Run: (unset CLAUDE_CONFIG_DIR; claude auth login)" "$(cat "$work/curl-body")"

reset
printf '#!/bin/sh\nexit 0\n' > "$home/.local/bin/claude"
out="$(check)"
assert_eq "and a claude that prints nothing" "y" "$(says "$out" "sign-in ~/.claude: could not read it: claude auth status --json printed nothing")"
mv "$work/claude" "$home/.local/bin/claude"

assert_summary "sign-in-check"
