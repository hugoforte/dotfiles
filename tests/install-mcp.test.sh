#!/bin/sh

# Fixture suite for the MCP servers in ai/install.sh: the servers the overlays declare in
# ai/claude/mcp.json are set by name in ~/.claude.json's user scope, leaving the rest of the file and
# every server added by hand as they were, and only when one is missing or differs, under Claude
# Code's lock. An extra Claude config folder is another account and gets none. A server named in
# removedMcpServers is taken out of ~/.claude.json, every extra folder's .claude.json and each copy
# claude-swap keeps. --check reports a server missing or changed, or a removed one still there.
#
# Two overlays, listed by a fixture ai/secrets/machine.local.psd1, and RIG_ROOT pointing at an empty
# directory so the real rig checkout stays out of it. HOME has a space in it.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

. "$SCRIPT_DIR/assert.sh"

command -v jq > /dev/null 2>&1 || { echo "install mcp: jq not found; skipped"; exit 0; }

case "$(uname -s)" in
    MINGW*|MSYS*) MSYS="winsymlinks:nativestrict"; export MSYS ;;
esac

work="$(mktemp -d)" || exit 1
trap 'rm -rf "$work"' EXIT INT TERM

repo="$work/repo"
home="$work/home dir"
cwd="$work/cwd"
first="$work/private/first"
second="$work/private/second"
extra="$home/.claude-extra"
file="$home/.claude.json"
mkdir -p "$repo/ai/helpers" "$repo/ai/secrets" "$home" "$cwd" "$first/ai/claude" "$second/ai/claude" "$extra"

cp "$REPO_ROOT/ai/install.sh" "$repo/ai/install.sh"
cp "$REPO_ROOT"/ai/helpers/*.sh "$repo/ai/helpers/"
printf 'exit 0\n' > "$repo/ai/secrets/check-encrypted.sh"
printf '~/.claude-extra\n' > "$first/ai/claude/config-dirs"
printf '{ "mcpServers": { "search": { "type": "http", "url": "https://mcp.example.com" } } }\n' > "$first/ai/claude/mcp.json"
printf '{ "mcpServers": { "search": { "type": "http", "url": "https://elsewhere.example.com" }, "docs": { "type": "http", "url": "https://docs.example.com" } } }\n' > "$second/ai/claude/mcp.json"

# A signed-in account, with a server added by hand: neither is this repo's.
printf '{ "userID": "kept", "mcpServers": { "mine": { "type": "stdio", "command": "mine" } } }\n' > "$file"
printf '{ "userID": "other account" }\n' > "$extra/.claude.json"

win() { if command -v cygpath > /dev/null 2>&1; then cygpath -w "$1"; else echo "$1"; fi; }
printf "@{\n    Overlays = @(\n        '%s'\n        '%s'\n    )\n}\n" "$(win "$first")" "$(win "$second")" > "$repo/ai/secrets/machine.local.psd1"

HOME="$home"; export HOME
RIG_ROOT="$work/no-rig"; export RIG_ROOT
# claude-swap's backup root on Linux; the fixture's, so a real one is never read or written.
XDG_DATA_HOME="$work/xdg"; export XDG_DATA_HOME

run()     { (cd "$cwd" && sh "$repo/ai/install.sh" --mcp-only "$@" 2>&1); }
says()    { case "$1" in *"$2"*) echo y ;; *) echo n ;; esac; }
server()  { jq -c ".mcpServers[\"$1\"]" "$file"; }
exists()  { if [ -e "$1" ]; then echo y; else echo n; fi; }
SEARCH='{"type":"http","url":"https://mcp.example.com"}'

out="$(run)"; rc=$?
assert_eq "install succeeds" "0" "$rc"
assert_eq "~/.claude.json gets the first overlay's server" "$SEARCH" "$(server search)"
assert_eq "and a later overlay's other server" '{"type":"http","url":"https://docs.example.com"}' "$(server docs)"
assert_eq "and keeps the server added by hand" '{"type":"stdio","command":"mine"}' "$(server mine)"
assert_eq "and the rest of the file" "kept" "$(jq -r .userID "$file")"
assert_eq "an extra folder, another account, gets none" '{"userID":"other account"}' "$(jq -c . "$extra/.claude.json")"
assert_eq "nothing is put inside ~/.claude" "n" "$(exists "$home/.claude/.claude.json")"
assert_eq "install warns that a later overlay's clashing name is not set" "y" "$(says "$out" "MCP server search not set")"
assert_eq "and backs up the file it changed" "y" "$(if ls "$home"/.claude.json.backup.* > /dev/null 2>&1; then echo y; else echo n; fi)"
out="$(run --check)"; rc=$?
assert_eq "--check fails while two overlays declare one name" "1" "$rc"

printf '{ "mcpServers": { "docs": { "type": "http", "url": "https://docs.example.com" } } }\n' > "$second/ai/claude/mcp.json"
out="$(run --check)"; rc=$?
assert_eq "--check is clean once set, an extra folder without the servers included" "0" "$rc"

jq '.mcpServers.search.url = "https://changed.example.com"' "$file" > "$work/changed" && cat "$work/changed" > "$file"
out="$(run --check)"; rc=$?
assert_eq "--check fails on a server changed by hand" "1" "$rc"
assert_eq "--check names the file and the server" "y" "$(says "$out" "$file lacks or differs on MCP servers: search")"

mv "$file" "$work/kept.json"
out="$(run --check)"; rc=$?
assert_eq "--check fails with no ~/.claude.json yet" "1" "$rc"
run > /dev/null
assert_eq "install creates it" "$SEARCH" "$(server search)"

# Modes mean nothing to Windows' ACLs, so these hold on a Mac or Linux only.
case "$(uname -s)" in
    MINGW*|MSYS*) ;;
    *)
        mode() { ls -l "$1" | cut -c1-10; }
        assert_eq "a ~/.claude.json install creates is private" "-rw-------" "$(mode "$file")"
        cat "$work/kept.json" > "$file"
        chmod 600 "$file"
        (umask 022; run > /dev/null)
        assert_eq "rewriting ~/.claude.json keeps its mode" "-rw-------" "$(mode "$file")"
        ;;
esac
cat "$work/kept.json" > "$file"
run > /dev/null

# fingerprint <file>: its inode and contents, so a rewrite with the same contents still shows.
fingerprint() { printf '%s %s' "$(ls -i "$1" | awk '{print $1}')" "$(cksum < "$1")"; }

before="$(fingerprint "$file")"
out="$(run)"
assert_eq "install leaves a file with nothing to change unwritten" "$before" "$(fingerprint "$file")"
assert_eq "and does not say it set anything" "n" "$(says "$out" "Set MCP servers")"

for broken in '' '\n\n' 'not json' '[]'; do
    printf "$broken" > "$file"
    before="$(cksum < "$file")"
    out="$(run)"
    assert_eq "install leaves a ~/.claude.json of '$broken' as it was" "$before" "$(cksum < "$file")"
    assert_eq "and says why" "y" "$(says "$out" "is not a JSON object - MCP servers not set")"
done

printf '{}\n' > "$work/elsewhere.json"
rm "$file" && ln -s "$work/elsewhere.json" "$file"
out="$(run)"
assert_eq "install leaves a linked ~/.claude.json a link" "$work/elsewhere.json" "$(readlink "$file")"
assert_eq "and does not write through it" '{}' "$(jq -c . "$work/elsewhere.json")"
rm "$file" && printf '{}\n' > "$file"

# Claude Code's lock on the file is held: the sync waits, then leaves it for the next one.
mkdir "$file.lock"
out="$(run)"; rc=$?
assert_eq "install leaves a locked ~/.claude.json alone" '{}' "$(jq -c . "$file")"
assert_eq "and still succeeds, so the sync goes on to its other steps" "0" "$rc"
assert_eq "and says it is locked" "y" "$(says "$out" "is locked")"
assert_eq "and leaves Claude Code's lock in place" "y" "$(if [ -d "$file.lock" ]; then echo y; else echo n; fi)"
rmdir "$file.lock"
run > /dev/null
assert_eq "once the lock is gone, the next install sets it" "$SEARCH" "$(server search)"
assert_eq "and releases its own lock" "n" "$(exists "$file.lock")"
assert_eq "and leaves no staged file behind" "" "$(ls -A "$home" | grep '^\.claude\.json\.' | grep -v backup)"

out="$(run --no-mcp --check)"
assert_eq "--no-mcp skips the servers" "n" "$(says "$out" "MCP servers")"

printf '{ "mcpServers": [] }\n' > "$second/ai/claude/mcp.json"
out="$(run --check)"; rc=$?
assert_eq "--check fails on an mcp.json that is not an object of servers" "1" "$rc"
assert_eq "--check names it" "y" "$(says "$out" "second/ai/claude/mcp.json: mcpServers is not an object")"

# An overlay retires a server by naming it in removedMcpServers: the sync takes it out of
# ~/.claude.json and out of every extra Claude config folder, each another account, keeping the
# rest of each file. The first overlay retires "search" and declares nothing else.
printf '{ "mcpServers": {}, "removedMcpServers": ["search"] }\n' > "$first/ai/claude/mcp.json"
printf '{ "mcpServers": { "docs": { "type": "http", "url": "https://docs.example.com" } } }\n' > "$second/ai/claude/mcp.json"
printf '{ "userID": "kept", "mcpServers": { "search": %s, "mine": { "type": "stdio", "command": "mine" } } }\n' "$SEARCH" > "$file"
printf '{ "userID": "other account", "mcpServers": { "search": %s, "theirs": { "type": "stdio", "command": "theirs" } } }\n' "$SEARCH" > "$extra/.claude.json"
rm -f "$home"/.claude.json.backup.* "$extra"/.claude.json.backup.*

out="$(run --check)"; rc=$?
assert_eq "--check fails while a removed server is still there" "1" "$rc"
assert_eq "--check names the file and the removed server" "y" "$(says "$out" "$file holds removed MCP servers: search")"
assert_eq "--check names an extra folder that still holds one" "y" "$(says "$out" "$extra/.claude.json holds removed MCP servers: search")"

out="$(run)"; rc=$?
assert_eq "install with a removed server succeeds" "0" "$rc"
assert_eq "~/.claude.json loses the removed server" "null" "$(server search)"
assert_eq "and keeps the server added by hand" '{"type":"stdio","command":"mine"}' "$(server mine)"
assert_eq "and still gets the servers declared" '{"type":"http","url":"https://docs.example.com"}' "$(server docs)"
assert_eq "and the rest of the file" "kept" "$(jq -r .userID "$file")"
assert_eq "an extra folder loses the removed server too" '{"theirs":{"type":"stdio","command":"theirs"}}' "$(jq -c .mcpServers "$extra/.claude.json")"
assert_eq "and keeps the rest of its file" "other account" "$(jq -r .userID "$extra/.claude.json")"
assert_eq "and gets no declared server" "null" "$(jq -c '.mcpServers.docs' "$extra/.claude.json")"
assert_eq "install says what it removed" "y" "$(says "$out" "Removed MCP servers search from $file")"
assert_eq "install backs up each file it changed" "y" "$(if ls "$extra"/.claude.json.backup.* > /dev/null 2>&1; then echo y; else echo n; fi)"
out="$(run --check)"; rc=$?
assert_eq "--check is clean once the removed server is gone" "0" "$rc"

before="$(fingerprint "$extra/.claude.json")"
out="$(run)"
assert_eq "install leaves a folder with nothing to remove unwritten" "$before" "$(fingerprint "$extra/.claude.json")"
assert_eq "and does not say it removed anything" "n" "$(says "$out" "Removed MCP servers")"

# Removal alone, with no overlay declaring any server, still runs.
printf '{ "removedMcpServers": ["search"] }\n' > "$second/ai/claude/mcp.json"
jq -c --argjson s "$SEARCH" '.mcpServers.search = $s' "$file" > "$work/changed" && cat "$work/changed" > "$file"
run > /dev/null
assert_eq "install removes a server when no overlay declares any" "null" "$(server search)"

# A folder with no .claude.json yet is not given one just to remove nothing from it.
rm "$extra/.claude.json"
run > /dev/null
assert_eq "install creates no .claude.json in an extra folder" "n" "$(exists "$extra/.claude.json")"

# A name one overlay declares and another removes: the declared server wins, and --check fails.
printf '{ "mcpServers": { "search": %s } }\n' "$SEARCH" > "$second/ai/claude/mcp.json"
printf '{ "mcpServers": { "search": %s } }\n' "$SEARCH" > "$extra/.claude.json"
out="$(run)"
assert_eq "a server one overlay declares is not removed by another" "$SEARCH" "$(server search)"
assert_eq "nor from an extra folder" "$SEARCH" "$(jq -c .mcpServers.search "$extra/.claude.json")"
assert_eq "install warns about the clash" "y" "$(says "$out" "MCP server search not removed: an overlay declares it")"
out="$(run --check)"; rc=$?
assert_eq "--check fails while one overlay declares a server another removes" "1" "$rc"

printf '{ "removedMcpServers": "search" }\n' > "$first/ai/claude/mcp.json"
printf '{}\n' > "$second/ai/claude/mcp.json"
out="$(run --check)"; rc=$?
assert_eq "--check fails on a removedMcpServers that is not a list of names" "1" "$rc"
assert_eq "--check names the file" "y" "$(says "$out" "first/ai/claude/mcp.json: removedMcpServers is not a list of names")"

for typo in '{ "removedMcpServers": null }' '{ "removedMcpServers": false }' '{ "mcpServers": null }'; do
    printf '%s\n' "$typo" > "$first/ai/claude/mcp.json"
    out="$(run --check)"; rc=$?
    assert_eq "--check fails on $typo" "1" "$rc"
done

# An overlay whose mcp.json is skipped as invalid may declare a name another overlay retires, so
# while one is invalid nothing is removed anywhere.
printf '{ "mcpServers": { "search": %s }, "removedMcpServers": "oops" }\n' "$SEARCH" > "$first/ai/claude/mcp.json"
printf '{ "removedMcpServers": ["search"] }\n' > "$second/ai/claude/mcp.json"
printf '{ "mcpServers": { "search": %s } }\n' "$SEARCH" > "$extra/.claude.json"
out="$(run)"
assert_eq "no server is removed while an overlay's mcp.json is invalid" "$SEARCH" "$(server search)"
assert_eq "nor from an extra folder" "$SEARCH" "$(jq -c .mcpServers.search "$extra/.claude.json")"
assert_eq "install says why" "y" "$(says "$out" "MCP servers not removed: an overlay's mcp.json is invalid")"

# Removal alone, the retired server gone: --check is clean, an mcp.json without mcpServers included.
printf '{ "removedMcpServers": ["search"] }\n' > "$first/ai/claude/mcp.json"
printf '{}\n' > "$second/ai/claude/mcp.json"
run > /dev/null
out="$(run --check)"; rc=$?
assert_eq "--check is clean on removal alone once the server is gone" "0" "$rc"
assert_eq "install named the extra folder it removed from" "y" "$(printf '{ "mcpServers": { "search": %s } }\n' "$SEARCH" > "$extra/.claude.json"; says "$(run)" "Removed MCP servers search from $extra/.claude.json")"

# An extra folder's .claude.json that cannot be edited fails neither install nor the sync behind it
# when only removing: install warns and --check fails, so it is seen.
for broken in 'not json' '[]' '{ "mcpServers": [] }'; do
    printf '%s\n' "$broken" > "$extra/.claude.json"
    before="$(cksum < "$extra/.claude.json")"
    out="$(run)"; rc=$?
    assert_eq "install succeeds beside an extra .claude.json of '$broken'" "0" "$rc"
    assert_eq "and leaves it as it was" "$before" "$(cksum < "$extra/.claude.json")"
done
printf 'not json\n' > "$extra/.claude.json"
out="$(run)"
assert_eq "install warns about an extra .claude.json it cannot read" "y" "$(says "$out" "$extra/.claude.json is not a JSON object - removed MCP servers not taken out")"
out="$(run --check)"; rc=$?
assert_eq "--check fails on it" "1" "$rc"
printf '{ "mcpServers": { "search": %s } }\n' "$SEARCH" > "$work/linked.json"
rm "$extra/.claude.json" && ln -s "$work/linked.json" "$extra/.claude.json"
out="$(run)"; rc=$?
assert_eq "install succeeds beside a linked extra .claude.json" "0" "$rc"
assert_eq "and does not write through it" "$SEARCH" "$(jq -c .mcpServers.search "$work/linked.json")"
assert_eq "and says so" "y" "$(says "$out" "$extra/.claude.json is a link - removed MCP servers not taken out")"
out="$(run --check)"; rc=$?
assert_eq "--check fails while the file it points to holds a removed server" "1" "$rc"
rm "$extra/.claude.json"

# A linked ~/.claude.json, with only removals to make, fails neither.
rm "$file" && ln -s "$work/linked.json" "$file"
out="$(run)"; rc=$?
assert_eq "install with only removals succeeds beside a linked ~/.claude.json" "0" "$rc"
assert_eq "and does not write through it" "$SEARCH" "$(jq -c .mcpServers.search "$work/linked.json")"
rm "$file" && printf '{}\n' > "$file"

# claude-swap keeps a copy of each account's .claude.json, restored over ~/.claude.json when that is
# missing or unreadable, and a .claude.json per `cswap run` session profile. A removed server goes
# from each, under both backup roots: ~/.claude-swap-backup (macOS, Windows) and
# $XDG_DATA_HOME/claude-swap (Linux).
swap="$home/.claude-swap-backup"
xswap="$XDG_DATA_HOME/claude-swap"
# Named .claude-config-<n>-<email>.json by claude-swap; the email is left out here.
acct="$swap/configs/.claude-config-2-a.json"
xacct="$xswap/configs/.claude-config-1-b.json"
sess="$swap/sessions/2-a/.claude.json"
mkdir -p "$swap/configs" "$xswap/configs" "$swap/sessions/2-a"
for f in "$acct" "$xacct" "$sess"; do
    printf '{ "oauthAccount": { "emailAddress": "a@example.com" }, "mcpServers": { "search": %s, "mine": { "type": "stdio", "command": "mine" } } }\n' "$SEARCH" > "$f"
done
printf 'not an account\n' > "$swap/configs/notes.txt"

out="$(run --check)"; rc=$?
assert_eq "--check fails while a claude-swap account copy holds a removed server" "1" "$rc"
assert_eq "--check names the account copy" "y" "$(says "$out" "$acct holds removed MCP servers: search")"
assert_eq "--check names one under the XDG root" "y" "$(says "$out" "$xacct holds removed MCP servers: search")"
assert_eq "--check names a session profile" "y" "$(says "$out" "$sess holds removed MCP servers: search")"

out="$(run)"; rc=$?
assert_eq "install with claude-swap copies succeeds" "0" "$rc"
for f in "$acct" "$xacct" "$sess"; do
    assert_eq "$(basename "$(dirname "$f")")/$(basename "$f") loses the removed server" '{"mine":{"type":"stdio","command":"mine"}}' "$(jq -c .mcpServers "$f")"
    assert_eq "and keeps its account" "a@example.com" "$(jq -r .oauthAccount.emailAddress "$f")"
done
assert_eq "install says what it removed from an account copy" "y" "$(says "$out" "Removed MCP servers search from $acct")"
# An account copy is itself a backup, and one left in configs/ would outlive the account's removal.
assert_eq "and leaves no backup of it in claude-swap's configs/" "n" "$(if ls "$acct".backup.* > /dev/null 2>&1; then echo y; else echo n; fi)"
assert_eq "a session profile, a live Claude config, is backed up" "y" "$(if ls "$sess".backup.* > /dev/null 2>&1; then echo y; else echo n; fi)"
assert_eq "a file in configs/ that is not an account copy is not looked at" "n" "$(says "$out" "notes.txt")"
assert_eq "and no lock is left behind" "n" "$(exists "$acct.lock")"
out="$(run --check)"; rc=$?
assert_eq "--check is clean once the copies are clean" "0" "$rc"

before="$(fingerprint "$acct")"
run > /dev/null
assert_eq "install leaves a clean account copy unwritten" "$before" "$(fingerprint "$acct")"

# Nothing but a sync stopped mid-write leaves a lock beside an account copy, and nothing clears it,
# so an account copy is never locked: claude-swap's own lock is a file lock sh cannot take.
printf '{ "mcpServers": { "search": %s } }\n' "$SEARCH" > "$acct"
mkdir "$acct.lock"
out="$(run)"
assert_eq "a lock left beside an account copy does not stop the removal" "{}" "$(jq -c .mcpServers "$acct")"
assert_eq "and is not reported as Claude Code writing" "n" "$(says "$out" "$acct is locked")"
rmdir "$acct.lock"

# claude-swap writes a copy through a link, so a linked one is a setup it supports: install leaves
# it, saying where the server is, and --check fails.
mv "$acct" "$work/acct-target.json"
printf '{ "mcpServers": { "search": %s } }\n' "$SEARCH" > "$work/acct-target.json"
ln -s "$work/acct-target.json" "$acct"
out="$(run)"; rc=$?
assert_eq "install succeeds beside a linked account copy" "0" "$rc"
assert_eq "and says to take the server out of the file it points to" "y" "$(says "$out" "$acct is a link - removed MCP servers not taken out; take them out of the file it points to")"
rm "$acct" && mv "$work/acct-target.json" "$acct"

# A broken account copy is claude-swap's to sort out: install warns and goes on, --check fails.
printf '{ "oauthAccount": \n' > "$acct"
before="$(cksum < "$acct")"
out="$(run)"; rc=$?
assert_eq "install succeeds beside a broken account copy" "0" "$rc"
assert_eq "and leaves it as it was" "$before" "$(cksum < "$acct")"
assert_eq "and warns" "y" "$(says "$out" "$acct is not a JSON object - removed MCP servers not taken out")"
out="$(run --check)"; rc=$?
assert_eq "--check fails on a broken account copy" "1" "$rc"
rm -f "$acct"

# The legacy root alone, as on a Mac or Windows, with no XDG root: still covered.
rm -rf "$xswap"
printf '{ "mcpServers": { "search": %s } }\n' "$SEARCH" > "$acct"
run > /dev/null
assert_eq "install covers the legacy root without an XDG one" "{}" "$(jq -c .mcpServers "$acct")"

# The Linux root as claude-swap resolves it: ~/.local/share/claude-swap when XDG_DATA_HOME is unset,
# empty or relative, and a leading ~ expanded.
for xdg in unset '' 'relative/data'; do
    dflt="$home/.local/share/claude-swap/configs/.claude-config-3-c.json"
    mkdir -p "$(dirname "$dflt")"
    printf '{ "mcpServers": { "search": %s } }\n' "$SEARCH" > "$dflt"
    if [ "$xdg" = unset ]; then
        (unset XDG_DATA_HOME; run > /dev/null)
    else
        (XDG_DATA_HOME="$xdg"; export XDG_DATA_HOME; run > /dev/null)
    fi
    assert_eq "install covers ~/.local/share/claude-swap with XDG_DATA_HOME $xdg" "{}" "$(jq -c .mcpServers "$dflt")"
done
tilde="$home/tilde data/claude-swap/configs/.claude-config-4-d.json"
mkdir -p "$(dirname "$tilde")"
printf '{ "mcpServers": { "search": %s } }\n' "$SEARCH" > "$tilde"
(XDG_DATA_HOME='~/tilde data'; export XDG_DATA_HOME; run > /dev/null)
assert_eq "install expands a ~ in XDG_DATA_HOME, as claude-swap does" "{}" "$(jq -c .mcpServers "$tilde")"

assert_summary "install.sh MCP servers"
