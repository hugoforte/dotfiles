#!/bin/sh

# Fixture suite for macos/upgrade-tools.sh: it upgrades the npm tools marked Upgrade in
# powershell/tools.psd1 under nvm's Node, and only reports the declared Homebrew packages that have
# an upgrade.
#
# HOME and the overlay are fixtures. brew, nvm and npm are stubs that record their arguments: one npm
# is nvm's, and another, first on PATH, stands for the one Homebrew's Node brings, which must never
# run. The manifest is the repo's own, so the mark on it is read as it is written there.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

. "$SCRIPT_DIR/assert.sh"

work="$(mktemp -d)" || exit 1
trap 'rm -rf "$work"' EXIT INT TERM
work="$(cd "$work" && pwd -P)"

home="$work/home dir"
stubs="$work/stubs"
repo="$work/dotfiles"
personal="$work/private/personal"
node_bin="$home/.nvm/versions/node/v24.0.0/bin"
calls="$work/calls.log"
mkdir -p "$stubs" "$repo/macos" "$repo/ai/helpers" "$repo/ai/secrets" "$repo/powershell" \
    "$personal/macos" "$personal/machines" "$node_bin" "$work/nvm"
cp "$REPO_ROOT/macos/upgrade-tools.sh" "$repo/macos/"
cp "$REPO_ROOT"/ai/helpers/*.sh "$repo/ai/helpers/"
cp "$REPO_ROOT/powershell/tools.psd1" "$repo/powershell/"

win() { if command -v cygpath > /dev/null 2>&1; then cygpath -w "$1"; else echo "$1"; fi; }
printf "@{\n    Overlays = @(\n        '%s'\n    )\n}\n" "$(win "$personal")" > "$repo/ai/secrets/machine.local.psd1"
printf 'brew "jq"\ncask "bruno"\ncask "someone/tap/tapped"\n' > "$personal/macos/Brewfile"
printf 'cask "vlc"\n' > "$personal/machines/MACBOOK.Brewfile"

# stub <path> <body>
stub() { printf '#!/bin/sh\n%s\n' "$2" > "$1"; chmod +x "$1"; }
stub "$stubs/uname" 'echo Darwin'
stub "$stubs/scutil" 'echo macbook'
stub "$stubs/npm" "echo \"other-npm \$*\" >> '$calls'"
stub "$node_bin/npm" "echo \"npm \$*\" >> '$calls'
case \"\$1\" in
    ls) cat '$work/globals.json' ;;
    view) if [ -e '$work/offline' ]; then echo 'npm error code ENOTFOUND' >&2; exit 1; fi; cat '$work/latest' ;;
    install) if [ -e '$work/install-fails' ]; then echo 'npm error code EACCES' >&2; exit 1; fi ;;
esac"
stub "$stubs/brew" "echo \"brew \$*\" >> '$calls'
case \"\$*\" in
    '--prefix nvm') echo '$work/nvm' ;;
    'bundle list'*) for a in \"\$@\"; do case \"\$a\" in --file=*) sed -n 's/^[a-z]* \"\\([^\"]*\\)\".*/\\1/p' \"\${a#--file=}\" ;; esac; done ;;
    outdated*) if [ -e '$work/offline' ]; then echo 'Error: Failed to download' >&2; exit 1; fi; cat '$work/outdated.json' ;;
esac"
# nvm is a function its script defines. This one knows the one default Node, unless there is none.
cat > "$work/nvm/nvm.sh" <<EOF
nvm() { [ ! -e "$work/no-default" ] || return 3; PATH="$node_bin:\$PATH"; }
EOF

# installed <version> / latest <version>: @usebruno/cli's, under nvm's Node and at npm.
# @playwright/cli, not marked, is always behind.
installed() { printf '{"dependencies":{"@usebruno/cli":{"version":"%s"},"@playwright/cli":{"version":"0.0.1"}}}\n' "$1" > "$work/globals.json"; }
latest() { printf '%s\n' "$1" > "$work/latest"; }
cat > "$work/outdated.json" <<'EOF'
{
  "formulae": [
    { "name": "jq", "installed_versions": ["1.7"], "current_version": "1.8", "pinned": false },
    { "name": "undeclared", "installed_versions": ["1"], "current_version": "2", "pinned": false }
  ],
  "casks": [
    { "name": "bruno", "installed_versions": ["3.1.0"], "current_version": "4.4.0", "pinned": false },
    { "name": "tapped", "installed_versions": ["1.0"], "current_version": "1.1", "pinned": false },
    { "name": "vlc", "installed_versions": ["3.0"], "current_version": "3.1", "pinned": true }
  ]
}
EOF
installed 4.9.0
latest 4.10.0

HOME="$home"; export HOME
PATH="$stubs:$PATH"; export PATH
unset NVM_DIR
state="$home/Library/Application Support/dotfiles/upgrades"

upgrade() { : > "$calls"; (cd "$work" && sh "$repo/macos/upgrade-tools.sh" "$@" 2>&1); }
says()    { case "$1" in *"$2"*) echo y ;; *) echo n ;; esac; }
called()  { grep -c -e "$1" "$calls"; }

# --- npm tools ---------------------------------------------------------------------------------

out="$(upgrade)"; rc=$?
assert_eq "a run that upgrades succeeds" "0" "$rc"
assert_eq "a marked tool that is behind is upgraded, to the version npm named" \
    "npm install -g @usebruno/cli@4.10.0 --fetch-retries=1 --fetch-timeout=60000" "$(grep '^npm install' "$calls")"
assert_eq "and the upgrade is reported" "y" "$(says "$out" "Upgraded @usebruno/cli 4.9.0 -> 4.10.0")"
assert_eq "a tool that is not marked is neither looked up nor upgraded" "0" "$(called '@playwright/cli')"
assert_eq "the npm of another Node is never run" "0" "$(called '^other-npm')"

for version in 4.10.0 4.11.0; do
    installed "$version"
    out="$(upgrade)"; rc=$?
    assert_eq "a marked tool at $version, no older than npm's 4.10.0, is no failure" "0" "$rc"
    assert_eq "and is not installed again" "0" "$(called '^npm install')"
done

printf '{"dependencies":{}}\n' > "$work/globals.json"
out="$(upgrade)"; rc=$?
assert_eq "a marked tool missing under nvm's Node is no failure" "0" "$rc"
assert_eq "and is not installed" "0" "$(called '^npm install')"
installed 4.9.0

touch "$work/no-default"
out="$(upgrade)"; rc=$?
assert_eq "with no default Node in nvm, the run still succeeds" "0" "$rc"
assert_eq "and says that no npm tool was checked" "y" "$(says "$out" "nvm has no default Node")"
assert_eq "and runs no npm at all" "0" "$(called 'npm ')"
rm "$work/no-default"

# --- Homebrew packages -------------------------------------------------------------------------

out="$(upgrade)"
assert_eq "a declared app that is behind is reported with both versions" "y" "$(says "$out" "[!!] bruno: upgrade available, 3.1.0 -> 4.4.0")"
assert_eq "so is a formula" "y" "$(says "$out" "jq: upgrade available, 1.7 -> 1.8")"
assert_eq "and a cask its Brewfile names with its tap" "y" "$(says "$out" "tapped: upgrade available, 1.0 -> 1.1")"
assert_eq "one no Brewfile declares is not" "n" "$(says "$out" "undeclared")"
assert_eq "nor is a pinned one" "n" "$(says "$out" "vlc")"
assert_eq "casks that update themselves are asked for too" "1" "$(called '^brew outdated .*--greedy-auto-updates$')"
assert_eq "brew is only asked: nothing is installed or upgraded" "0" "$(grep '^brew ' "$calls" | grep -cv -e '^brew --prefix nvm$' -e '^brew bundle list ' -e '^brew outdated ')"

# --- failures ----------------------------------------------------------------------------------

rm -f "$state"
touch "$work/offline"
out="$(upgrade --daily)"; rc=$?
assert_eq "an offline Mac is no failure" "0" "$rc"
assert_eq "npm's failed lookup is a warning with its reason" "y" "$(says "$out" "[!!] could not compare @usebruno/cli 4.9.0 with npm's latest: npm error code ENOTFOUND")"
assert_eq "and so is Homebrew's" "y" "$(says "$out" "[!!] could not ask Homebrew for upgrades: Error: Failed to download")"
assert_eq "and nothing is installed" "0" "$(called '^npm install')"
rm "$work/offline"
upgrade --daily > /dev/null
assert_eq "the next sync tries again" "1" "$(called '^npm install')"

rm -f "$state"
printf 'not json\n' > "$work/globals.json"
out="$(upgrade --daily)"; rc=$?
assert_eq "an npm that cannot list what is installed is no failure" "0" "$rc"
assert_eq "and is a warning" "y" "$(says "$out" "[!!] could not list the installed npm packages")"
assert_eq "and Homebrew's upgrades are still reported" "y" "$(says "$out" "bruno: upgrade available")"
installed 4.9.0

touch "$work/install-fails"
out="$(upgrade --daily)"; rc=$?
assert_eq "a failed upgrade fails the run" "1" "$rc"
assert_eq "and is reported with npm's reason" "y" "$(says "$out" "[XX] @usebruno/cli failed to upgrade, 4.9.0 -> 4.10.0: npm error code EACCES")"
assert_eq "and Homebrew's upgrades are still reported after it" "y" "$(says "$out" "bruno: upgrade available")"
rm "$work/install-fails"
upgrade --daily > /dev/null
assert_eq "and the next sync tries again" "1" "$(called '^npm install')"

# A brew that never answers, with the limit cut to a second in a copy of the script.
cp "$stubs/brew" "$work/brew.saved"
stub "$stubs/brew" "case \"\$*\" in '--prefix nvm') echo '$work/nvm' ;; outdated*) sleep 30 ;; esac"
sed 's/within 180 brew/within 1 brew/' "$REPO_ROOT/macos/upgrade-tools.sh" > "$repo/macos/upgrade-tools.sh"
started="$(date +%s)"
out="$(upgrade)"; rc=$?
took=$(($(date +%s) - started))
assert_eq "a lookup that never answers is stopped at its limit" "y" "$([ "$took" -lt 25 ] && echo y || echo "n ($took s)")"
assert_eq "and is a warning that says so, not a failure" "y0" "$(says "$out" "could not ask Homebrew for upgrades: no answer in 1 seconds")$rc"
cp "$work/brew.saved" "$stubs/brew"
cp "$REPO_ROOT/macos/upgrade-tools.sh" "$repo/macos/upgrade-tools.sh"

# --- --daily and --check -----------------------------------------------------------------------

rm -f "$state"
out="$(upgrade --check)"; rc=$?
assert_eq "--check exits 1 for a marked tool that is behind" "1" "$rc"
assert_eq "and reports it" "y" "$(says "$out" "@usebruno/cli: upgrade available, 4.9.0 -> 4.10.0")"
assert_eq "and does not upgrade it" "0" "$(called '^npm install')"
upgrade --daily > /dev/null
assert_eq "and leaves the daily run to do" "1" "$(called '^npm install')"

out="$(upgrade --daily)"; rc=$?
assert_eq "a second --daily run the same day succeeds" "0" "$rc"
assert_eq "and says and asks nothing" "" "$out$(cat "$calls")"
printf '2020-01-01\n' > "$state"
upgrade --daily > /dev/null
assert_eq "and the next day it asks again" "1" "$(called '^brew outdated')"

assert_summary "macos/upgrade-tools.sh"
