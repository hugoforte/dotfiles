#!/bin/sh

# The Mac's "sign-ins due" check, powershell/sign-in-check.ps1's contract in sh: which Claude Code
# logins on this Mac end within five days or have a failed refresh, and one grouped phone push
# naming each with the command that signs it in again here. A Claude login lives about 30 days
# from its browser sign-in, whatever its refreshes do, so the push comes before it ends.
# macos/sync.sh runs it on every sync; it pushes at most once a day, and not before 08:00. It only
# reads logins: it never signs anything in or out.
#
#   macos/check-sign-ins.sh            check, and push when sign-ins are due and today's push is still to send
#   macos/check-sign-ins.sh --dry-run  print what it would push; send and record nothing
#   macos/check-sign-ins.sh --test     push every login now, due or not, recording nothing
#
# The logins: every account `cswap list --json` lists, disabled ones included, the login in ~/.claude
# when it is not one of those, and every extra Claude config folder an overlay names
# (ai/claude/config-dirs, machines/<KEY>.config-dirs), each through `claude auth status --json`. A
# claude-swap older than its MinVersion in powershell/tools.psd1 is not read, and the push says so;
# so is a login it could not read, naming what failed, and the others are still read.
# The push goes to the ntfy topic an overlay's ai/claude/sign-in-alerts names, with the token it
# names from ~/.agent-secrets, which curl reads from its standard input, so it is never on a
# command line. Needs jq. SIGN_IN_CHECK_NOW (seconds since 1970) stands in for the clock.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$SCRIPT_DIR/.." && pwd)"

. "$REPO/ai/helpers/output.sh"
. "$REPO/ai/helpers/overlays.sh"

MODE=check
case "${1:-}" in
    '') ;;
    --dry-run) MODE=dry-run ;;
    --test) MODE=test ;;
    *) die "Unknown option: $1 (usage: $0 [--dry-run | --test])" ;;
esac

WARN_DAYS=5
NOT_BEFORE=8
STATE="$HOME/Library/Application Support/dotfiles/sign-in-check"
NOW="${SIGN_IN_CHECK_NOW:-$(date +%s)}"

command -v jq > /dev/null 2>&1 || die "jq not found; install it (brew install jq)"
overlays_load "$REPO" || exit 1
BOX="${OVERLAY_KEY:-$(hostname -s | tr '[:lower:]' '[:upper:]')}"

work="$(mktemp -d)" || die "could not make a temporary folder"
trap 'rm -rf "$work"' EXIT INT TERM
LOGINS="$work/logins"
: > "$LOGINS"

# shown <path>: a path as a command line gives it, ~/ for one under the home folder, else in
# single quotes, each ' in it written '\''.
shown() {
    case "$1" in
        "$HOME"/*) short="~/${1#"$HOME"/}" ;;
        *) short="$1" ;;
    esac
    case "$short" in
        *[!A-Za-z0-9._/~-]*) printf "'%s'\n" "$(printf '%s' "$1" | sed 's/'\''/&\\&&/g')" ;;
        *) printf '%s\n' "$short" ;;
    esac
}

# blank <text>: whether text holds nothing but white space.
blank() { [ -z "$(printf '%s' "$1" | tr -d '[:space:]')" ]; }

# program <name>: the copy in ~/.local/bin, where uv and Claude Code's installer put theirs, else
# the one on PATH; nothing when there is none. A LaunchAgent's PATH lacks ~/.local/bin.
program() {
    if [ -x "$HOME/.local/bin/$1" ]; then printf '%s\n' "$HOME/.local/bin/$1"; else command -v "$1" 2> /dev/null; fi
}
CSWAP="$(program cswap)"
CLAUDE="$(program claude)"

# version_lt <a> <b>: whether release a is older than b, as macos/install-cswap-agent.sh compares.
version_lt() {
    awk -v a="$1" -v b="$2" 'BEGIN {
        n = split(a, x, "."); m = split(b, y, ".")
        for (i = 1; i <= (n > m ? n : m); i++) {
            p = x[i] + 0; q = y[i] + 0
            if (p < q) exit 0
            if (p > q) exit 1
        }
        exit 1
    }'
}

# --- The logins, one JSON object a line: email, ends, failed, signedOut, problem, command -------

# unread <name> <why> <command>: a login that could not be read, as a problem of its own, so the
# push names it rather than the whole check failing on it.
unread() {
    jq -nc --arg e "$1" --arg p "could not read it: $2" --arg c "$3" '{email: $e, problem: $p, command: $c}'
}

if [ -n "$CSWAP" ]; then
    MIN_VERSION="$(sed -n "/Id = 'claude-swap'\$/,/}/s/.*MinVersion = '\([^']*\)'.*/\1/p" "$REPO/powershell/tools.psd1")"
    [ -n "$MIN_VERSION" ] || die "no MinVersion on claude-swap's entry in $REPO/powershell/tools.psd1"
    version="$("$CSWAP" --version 2> /dev/null | awk '{ for (i = 1; i <= NF; i++) if ($i ~ /^v?[0-9]/) { sub(/^v/, "", $i); print $i; exit } }')"
    if [ -z "$version" ] || version_lt "$version" "$MIN_VERSION"; then
        jq -nc --arg p "cswap too old: ${version:-of unknown version} < $MIN_VERSION, so its accounts were not read" \
            --arg c "sh $(shown "$REPO/macos/install-cswap-agent.sh")" \
            '{email: "claude-swap", problem: $p, command: $c}' >> "$LOGINS"
    else
        # An account with no stored login (no_credentials) needs a sign-in too.
        list="$("$CSWAP" list --json 2> /dev/null < /dev/null)"
        rc=$?
        if [ "$rc" -ne 0 ]; then
            unread claude-swap "cswap list --json exited $rc" "cswap list" >> "$LOGINS"
        elif blank "$list"; then
            unread claude-swap "cswap list --json printed nothing" "cswap list" >> "$LOGINS"
        elif accounts="$(printf '%s\n' "$list" | jq -c '(.accounts // error("no accounts"))[]
                | {email: (.email // ""), ends: .loginExpiresAt, failed: (.usageStatus == "relogin_required"),
                   problem: (if .usageStatus == "no_credentials" then "no stored login" else null end),
                   command: ("cswap login " + (.number | tostring))}' 2> /dev/null)"; then
            [ -z "$accounts" ] || printf '%s\n' "$accounts" >> "$LOGINS"
        else
            unread claude-swap "cswap list --json printed no accounts list" "cswap list" >> "$LOGINS"
        fi
    fi
fi

# claude_login <folder or empty> <name> <command>: the login a Claude config folder holds,
# ~/.claude for none, named <name> when it has no email. `claude auth status` exits 1 for a folder
# that is not signed in, and still prints its JSON.
claude_login() {
    if [ -n "$1" ]; then
        out="$(CLAUDE_CONFIG_DIR="$1" "$CLAUDE" auth status --json 2> /dev/null < /dev/null)"
    else
        out="$(unset CLAUDE_CONFIG_DIR; "$CLAUDE" auth status --json 2> /dev/null < /dev/null)"
    fi
    rc=$?
    if [ "$rc" -gt 1 ]; then
        unread "$2" "claude auth status --json exited $rc" "$3"
    elif blank "$out"; then
        unread "$2" "claude auth status --json printed nothing" "$3"
    elif ! printf '%s\n' "$out" | jq -c --arg n "$2" --arg c "$3" 'if has("loggedIn") | not then error("no loggedIn field") else . end
            | {email: (if (.email // "") == "" then $n else .email end), ends: .loginExpiresAt, signedOut: (.loggedIn != true), command: $c}' 2> /dev/null; then
        unread "$2" "claude auth status --json printed no loggedIn field" "$3"
    fi
}

if [ -n "$CLAUDE" ]; then
    # The command clears CLAUDE_CONFIG_DIR, as the read above does, so it signs ~/.claude in
    # whatever the shell has set.
    home_login="$(claude_login "" "~/.claude" "(unset CLAUDE_CONFIG_DIR; claude auth login)")" || exit 1
    home_email="$(printf '%s\n' "$home_login" | jq -r '.email | ascii_downcase')"
    if ! jq -r 'select(.command | startswith("cswap login")) | .email | ascii_downcase' "$LOGINS" | grep -Fqx "$home_email"; then
        printf '%s\n' "$home_login" >> "$LOGINS"
    fi

    # Each folder an overlay names, once, as ai/install.sh reads the files: an absolute or ~/ path
    # a line, # starting a comment; install warns of any other line. ~/.claude itself is read above.
    seen="
$HOME/.claude"
    while IFS= read -r file; do
        [ -f "$file" ] || continue
        while IFS= read -r line || [ -n "$line" ]; do
            dir="$(printf '%s' "$line" | tr -d '\r' | sed -e 's/[[:space:]]#.*$//' -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')"
            case "$dir" in
                ''|'#'*) continue ;;
                '~/'*) dir="$HOME/${dir#??}" ;;
            esac
            case "$dir" in /*) ;; *) continue ;; esac
            dir="${dir%/}"
            case "
$seen
" in *"
$dir
"*) continue ;; esac
            seen="$seen
$dir"
            claude_login "$dir" "$(shown "$dir")" "CLAUDE_CONFIG_DIR=$(shown "$dir") claude auth login" >> "$LOGINS" || exit 1
        done < "$file"
    done <<EOF
$(overlay_sources ai/claude/config-dirs; overlay_sources "machines/{KEY}.config-dirs")
EOF
fi

# --- Which are due, and why ---------------------------------------------------------------------

# One line a login: due (1 or 0), then its email, reason and command, tab-separated. A login not
# due gets its end date as its reason, for the log and a test push.
REPORT="$work/report"
jq -rs --argjson now "$NOW" --argjson warn "$WARN_DAYS" '
    def instant: sub("\\.[0-9]+"; "") | sub("\\+00:00$"; "Z") | fromdateiso8601;
    def day: strflocaltime("%Y-%m-%d");
    def daynum: day | strptime("%Y-%m-%d") | mktime / 86400 | floor;
    .[] | . as $l
    | (if $l.problem then [1, $l.problem]
       elif $l.signedOut then [1, "not signed in"]
       elif $l.failed then [1, "refresh failed"]
       elif $l.ends == null then [0, "no end date"]
       else ($l.ends | try instant catch null) as $e
            | if $e == null then [1, "unreadable end date"]
              else (($e | daynum) - ($now | daynum)) as $d
                | if $e <= $now then [1, "ended " + ($e | day)]
                  elif $d > $warn then [0, "ends " + ($e | day)]
                  else [1, "ends " + ($e | day) + " (" + (if $d == 0 then "today" elif $d == 1 then "tomorrow" else "in \($d) days" end) + ")"]
                  end
              end
       end) as [$due, $reason]
    | [$due, $l.email, $reason, $l.command] | map(tostring | gsub("[\t\r\n]"; " ")) | join("\t")' "$LOGINS" > "$REPORT" ||
    die "could not read the logins"

awk -F '\t' '{ print "sign-in " $2 ": " $3 }' "$REPORT"

BODY="$work/body"
if [ "$MODE" = test ]; then
    TITLE="Sign-in check test on $BOX"
    awk -F '\t' -v box="$BOX" '{ print box ": " $2 ", " $3 ". Run: " $4 }' "$REPORT" > "$BODY"
    [ -s "$BODY" ] || printf '%s: no Claude logins found\n' "$BOX" > "$BODY"
else
    TITLE="Sign-ins due on $BOX"
    awk -F '\t' -v box="$BOX" '$1 == 1 { print box ": " $2 ", " $3 ". Run: " $4 }' "$REPORT" > "$BODY"
    if [ ! -s "$BODY" ]; then
        echo "no sign-ins due"
        exit 0
    fi
    today="$(jq -rn --argjson now "$NOW" '$now | strflocaltime("%Y-%m-%d")')"
    hour="$(jq -rn --argjson now "$NOW" '$now | strflocaltime("%H") | tonumber')"
    if [ "$hour" -lt "$NOT_BEFORE" ] || [ "$(cat "$STATE" 2> /dev/null)" = "$today" ]; then
        echo "sign-ins due; today's push already sent, or it is before $NOT_BEFORE:00"
        exit 0
    fi
fi

if [ "$MODE" = dry-run ]; then
    echo "would push: $TITLE"
    sed 's/^/  /' "$BODY"
    exit 0
fi

# --- The push -----------------------------------------------------------------------------------

config="$(overlay_sources ai/claude/sign-in-alerts)" || exit 1
if [ -z "$config" ]; then
    echo "no push: no overlay ships ai/claude/sign-in-alerts"
    exit 0
fi
# value <key>: a key=value line's value in the config.
value() { tr -d '\r' < "$config" | sed -n "s/^[[:space:]]*$1[[:space:]]*=[[:space:]]*//p" | sed 's/[[:space:]]*$//' | head -n 1; }
url="$(value url)"; secrets="$(value secrets)"; token_key="$(value token-key)"
[ -n "$url" ] && [ -n "$secrets" ] && [ -n "$token_key" ] || die "$config: needs url, secrets and token-key"
printf '%s\n' "$url" | grep -Eq '^https://[^/[:space:]]+/[A-Za-z0-9_-]{1,64}$' || die "$config: url '$url' is not https://<host>/<ntfy topic>"
case "/$secrets/" in */../*|//*) die "$config: secrets '$secrets' is not a path under ~/.agent-secrets" ;; esac

secrets_file="$HOME/.agent-secrets/$secrets"
token="$(tr -d '\r' < "$secrets_file" 2> /dev/null | sed -n "s/^$token_key=//p" | head -n 1 | tr -d "\"'")"
if ! printf '%s\n' "$token" | grep -Eqx 'tk_[a-z0-9]{29}'; then
    echo "no push: no ntfy token $token_key in $secrets_file"
    exit 0
fi

# Only a 2xx answer is a delivery: --fail passes a redirect, which curl does not follow here.
if ! status="$(printf 'header = "Authorization: Bearer %s"\n' "$token" |
        curl -sS --max-time 15 --fail -K - -H "Title: $TITLE" -H "Priority: 4" -H "Tags: key" \
            -H "Content-Type: text/plain; charset=utf-8" --data-binary "@$BODY" \
            -o /dev/null -w '%{http_code}' "$url" 2> "$work/curl-error")"; then
    answer="$(cat "$work/curl-error")"
    echo "no push: $url answered ${answer:-nothing}"
    exit 0
fi
token=""
case "$status" in
    2??) ;;
    *) echo "no push: $url answered HTTP ${status:-nothing}"; exit 0 ;;
esac
echo "pushed: $TITLE"
if [ "$MODE" = check ]; then
    mkdir -p "$(dirname "$STATE")" && printf '%s\n' "$today" > "$STATE" || die "could not write $STATE"
fi
