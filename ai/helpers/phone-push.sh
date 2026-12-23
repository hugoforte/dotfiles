#!/bin/sh

# A phone push through ntfy, for the Mac's two that send one: macos/check-sign-ins.sh and
# macos/push-app-upgrades.sh. powershell/phone-push.ps1's contract in sh. Both go to the topic an
# overlay's ai/claude/sign-in-alerts names, with the token it names from ~/.agent-secrets, which
# curl reads from its standard input, so it is never on a command line.
#
# Source it after output.sh and overlays.sh. phone_push needs overlays_load run and $work, the
# caller's temporary folder; the clock needs jq.

# The hour, machine time, before which no push goes.
PHONE_PUSH_NOT_BEFORE=8

# phone_push_too_early <seconds since 1970>: whether that is before the hour above.
phone_push_too_early() {
    [ "$(jq -rn --argjson now "$1" '$now | strflocaltime("%H") | tonumber')" -lt "$PHONE_PUSH_NOT_BEFORE" ]
}

# phone_push_dry_run <title> <body file>: say what would be pushed.
phone_push_dry_run() {
    echo "would push: $1"
    sed 's/^/  /' "$2"
}

# phone_push_lines <file>: its lines without a BOM or carriage returns. Bytewise (LC_ALL=C), so the
# caller's locale, or a LaunchAgent's lack of one, makes no difference to non-ASCII text.
phone_push_lines() {
    LC_ALL=C sed -e "1s/^$(printf '\357\273\277')//" -e "s/$(printf '\r')\$//" "$1"
}

# phone_push_value <key>: a key=value line's value in $config.
phone_push_value() {
    phone_push_lines "$config" | LC_ALL=C sed -n -e 's/[[:space:]]*$//' -e "s/^[[:space:]]*$1[[:space:]]*=[[:space:]]*//p" | head -n 1
}

# phone_push <title> <priority> <tag> <body file>: send it, and print a line that says it went, or
# why it did not. Returns 0 only when it went. An alerts file that is wrong ends the script.
phone_push() {
    config="$(overlay_sources ai/claude/sign-in-alerts)" || exit 1
    if [ -z "$config" ]; then
        echo "no push: no overlay ships ai/claude/sign-in-alerts"
        return 1
    fi
    url="$(phone_push_value url)"; secrets="$(phone_push_value secrets)"; token_key="$(phone_push_value token-key)"
    [ -n "$url" ] && [ -n "$secrets" ] && [ -n "$token_key" ] || die "$config: needs url, secrets and token-key"
    printf '%s\n' "$url" | grep -Eq '^https://[^/[:space:]]+/[A-Za-z0-9_-]{1,64}$' || die "$config: url '$url' is not https://<host>/<ntfy topic>"
    case "/$secrets/" in */../*|//*) die "$config: secrets '$secrets' is not a path under ~/.agent-secrets" ;; esac

    secrets_file="$HOME/.agent-secrets/$secrets"
    token="$(phone_push_lines "$secrets_file" 2> /dev/null | LC_ALL=C sed -n "s/^$token_key=//p" | head -n 1 | tr -d "\"'")"
    if ! printf '%s\n' "$token" | grep -Eqx 'tk_[a-z0-9]{29}'; then
        echo "no push: no ntfy token $token_key in $secrets_file"
        return 1
    fi

    # Only a 2xx answer is a delivery: --fail passes a redirect, which curl does not follow here.
    if ! status="$(printf 'header = "Authorization: Bearer %s"\n' "$token" |
            curl -sS --max-time 15 --fail -K - -H "Title: $1" -H "Priority: $2" -H "Tags: $3" \
                -H "Content-Type: text/plain; charset=utf-8" --data-binary "@$4" \
                -o /dev/null -w '%{http_code}' "$url" 2> "$work/curl-error")"; then
        answer="$(cat "$work/curl-error")"
        echo "no push: $url answered ${answer:-nothing}"
        return 1
    fi
    token=""
    case "$status" in
        2??) ;;
        *) echo "no push: $url answered HTTP ${status:-nothing}"; return 1 ;;
    esac
    echo "pushed: $1"
}
