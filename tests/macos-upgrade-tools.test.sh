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
printf 'brew "jq"\ncask "bruno"\ncask "someone/tap/tapped"\ncask "editor"\ncask "drive"\n' > "$personal/macos/Brewfile"
printf 'cask "vlc"\n' > "$personal/machines/MACBOOK.Brewfile"

# stub <path> <body>
stub() { printf '#!/bin/sh\n%s\n' "$2" > "$1"; chmod +x "$1"; }
stub "$stubs/uname" 'echo Darwin'
stub "$stubs/scutil" 'echo macbook'
stub "$stubs/npm" "echo \"other-npm \$*\" >> '$calls'"
stub "$node_bin/npm" "echo \"npm \$*\" >> '$calls'
case \"\$1\" in
    ls) cat '$work/globals.json' ;;
    root) echo '$home/.nvm/versions/node/v24.0.0/lib/node_modules' ;;
    view) if [ -e '$work/offline' ]; then echo 'npm error code ENOTFOUND' >&2; exit 1; fi; cat '$work/latest' ;;
    install) if [ -e '$work/install-fails' ]; then echo 'npm error code EACCES' >&2; exit 1; fi ;;
esac"
stub "$stubs/brew" "echo \"brew \$*\" >> '$calls'
echo \"\$1 no-auto-update=\$HOMEBREW_NO_AUTO_UPDATE api=\$HOMEBREW_FORCE_API_AUTO_UPDATE\" >> '$work/brew-env'
case \"\$*\" in
    'info --cask --json=v2 --installed') cat '$work/casks.json' ;;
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
    { "name": "editor", "installed_versions": ["1.142.0"], "current_version": "1.151.1", "pinned": false },
    { "name": "drive", "installed_versions": ["134.0.1"], "current_version": "135.0.1", "pinned": false },
    { "name": "vlc", "installed_versions": ["3.0"], "current_version": "3.1", "pinned": true }
  ]
}
EOF
# editor and drive update themselves, and Homebrew can read the version of editor's app alone.
cat > "$work/casks.json" <<'EOF'
{
  "formulae": [],
  "casks": [
    { "token": "bruno", "installed": "3.1.0", "auto_updates": null, "bundle_short_version": "3.1" },
    { "token": "editor", "installed": "1.142.0", "auto_updates": true, "bundle_short_version": "1.147.0" },
    { "token": "drive", "installed": "134.0.1", "auto_updates": true, "bundle_short_version": null }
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

installed 4.10.0
latest 4.10.0-rc.1
upgrade > /dev/null
assert_eq "a pre-release of the installed version is no upgrade" "0" "$(called '^npm install')"
latest 4.10.0
installed 4.10.0-rc.1
upgrade > /dev/null
assert_eq "the release of an installed pre-release is" "1" "$(called '^npm install -g @usebruno/cli@4.10.0 ')"
installed 4.10.0+build-1
upgrade > /dev/null
assert_eq "build metadata makes no pre-release" "0" "$(called '^npm install')"

# An overlay may write an entry any way PowerShell allows.
mkdir -p "$personal/powershell"
cat > "$personal/powershell/tools.psd1" <<'EOF'
@{ Tools = @(
    @{ Id = 'one-line'; Source = 'npm'; Upgrade = $true }
    @{ Id = "double-quoted"; Source = 'npm'; Upgrade = $true }
    @{ Upgrade=$true; Source='npm'
       Note = 'it''s # no comment'
       Id = 'id-last' }
    @{ Id = 'only-noted'; Source = 'npm'; Note = 'no Upgrade = $true here' }
    @{ Id = 'noted-double'; Source = 'npm'; Note = "no Upgrade = $true here" }
    @{ Id = 'only-commented'; Source = 'npm' } # Upgrade = $true
    <# @{ Id = 'block-commented'; Source = 'npm'
       Upgrade = $true } #>
    @{ Id = 'marked-off'; Source = 'npm'; Upgrade = $false }
) }
EOF
jq -n '[("one-line", "double-quoted", "id-last", "only-noted", "noted-double", "only-commented", "block-commented", "marked-off", "npm") | {key: ., value: {version: "4.9.0"}}] | {dependencies: from_entries}' > "$work/globals.json"
upgrade > /dev/null
assert_eq "a mark counts in any layout and either quote, and one in a note or a comment does not" \
    "npm install -g one-line@4.10.0
npm install -g double-quoted@4.10.0
npm install -g id-last@4.10.0" "$(grep '^npm install' "$calls" | sed 's/ --.*//')"

# Windows PowerShell needs a BOM to read non-ASCII text as UTF-8. A terminal has a UTF-8 locale, and
# the LaunchAgent has none.
{ printf '\357\273\277'; cat <<'EOF'; } > "$personal/powershell/tools.psd1"
# Outils… déclarés
@{ Tools = @(
    <# café #>
    @{ Note = 'naïve… Upgrade = $true'; Id = 'after-single'; Source = 'npm'; Upgrade = $true } # déjà
    @{ Id = "after-double"; Note = "日本語"; Source = 'npm'; Upgrade = $true }
    @{ Id = 'accented-off'; Source = 'npm'; Note = 'é' } # é Upgrade = $true
) }
EOF
jq -n '[("after-single", "after-double", "accented-off") | {key: ., value: {version: "4.9.0"}}] | {dependencies: from_entries}' > "$work/globals.json"
for locale in LC_ALL=en_US.UTF-8 LC_ALL=C none; do
    (
        unset LC_ALL LC_CTYPE LANG
        [ "$locale" = "none" ] || export "${locale?}"
        upgrade > /dev/null
    )
    assert_eq "a manifest with a BOM and non-ASCII text is read, locale $locale" \
        "npm install -g after-single@4.10.0
npm install -g after-double@4.10.0" "$(grep '^npm install' "$calls" | sed 's/ --.*//')"
done

printf "@{ Tools = @( @{ Id = 'attended'; Source = 'npm'; Unattended = \$false; Upgrade = \$true } ) }\n" > "$personal/powershell/tools.psd1"
printf '{"dependencies":{"attended":{"version":"4.9.0"}}}\n' > "$work/globals.json"
rm -f "$state"
out="$(upgrade --daily)"; rc=$?
assert_eq "a marked tool with Unattended = \$false is only reported in the sync's run" "00" "$rc$(called '^npm install')"
assert_eq "and the log says so" "y" "$(says "$out" "attended: upgrade available, 4.9.0 -> 4.10.0; not upgraded unattended")"
upgrade > /dev/null
assert_eq "and a run by hand upgrades it" "1" "$(called '^npm install -g attended@4.10.0')"

printf "@{ Tools = @( @{ Id = 'Vendor.App'; Source = 'winget'; Upgrade = \$true } ) }\n" > "$personal/powershell/tools.psd1"
installed 4.9.0
rm -f "$state"
out="$(upgrade --daily)"; rc=$?
assert_eq "a mark on an entry npm does not install fails the run" "1" "$rc"
assert_eq "naming the tool and the manifest" "y" "$(says "$out" "[XX] tool 'Vendor.App': only an npm entry can have Upgrade, declared in $personal/powershell/tools.psd1")"
assert_eq "before anything is upgraded" "0" "$(called '^npm ')"
assert_eq "and is no clean run" "n" "$([ -e "$state" ] && echo y || echo n)"

for quote in "'" '"'; do
    printf "@{ Tools = @(\n    @{ Id = 'noted'; Source = 'npm'; Note = @%s\nit's\n%s@ }\n    @{ Id = 'after'; Source = 'npm'; Upgrade = \$true }\n) }\n" "$quote" "$quote" > "$personal/powershell/tools.psd1"
    out="$(upgrade --daily)"; rc=$?
    assert_eq "a here-string (@$quote) in a manifest fails the run, naming the manifest and the line" "1y" \
        "$rc$(says "$out" "[XX] could not read the Upgrade marks in $personal/powershell/tools.psd1: line 2 opens a here-string (@$quote)")"
done
rm "$personal/powershell/tools.psd1"

printf '{"dependencies":{}}\n' > "$work/globals.json"
out="$(upgrade)"; rc=$?
assert_eq "a marked tool missing under nvm's Node is no failure" "0" "$rc"
assert_eq "and is not installed" "0" "$(called '^npm install')"
installed 4.9.0

touch "$work/no-default"
rm -f "$state"
out="$(upgrade --daily)"; rc=$?
assert_eq "with no default Node in nvm, the run still succeeds" "0" "$rc"
assert_eq "and says that no npm tool was checked" "y" "$(says "$out" "nvm has no default Node")"
assert_eq "and runs no npm at all" "0" "$(called 'npm ')"
rm "$work/no-default"
upgrade --daily > /dev/null
assert_eq "and the next sync that day checks them, once nvm has one" "1" "$(called '^npm install')"

# --- Homebrew packages -------------------------------------------------------------------------

rm -f "$work/brew-env"
out="$(upgrade)"
assert_eq "a declared app that is behind is reported with both versions" "y" "$(says "$out" "[!!] bruno: upgrade available, 3.1.0 -> 4.4.0")"
assert_eq "so is a formula" "y" "$(says "$out" "jq: upgrade available, 1.7 -> 1.8")"
assert_eq "and a cask its Brewfile names with its tap" "y" "$(says "$out" "tapped: upgrade available, 1.0 -> 1.1")"
assert_eq "one no Brewfile declares is not" "n" "$(says "$out" "undeclared")"
assert_eq "nor is a pinned one" "n" "$(says "$out" "vlc")"
assert_eq "casks that update themselves are asked for too" "1" "$(called '^brew outdated .*--greedy-auto-updates$')"
assert_eq "brew is only asked: nothing is installed or upgraded" "0" "$(grep '^brew ' "$calls" | grep -cv -e '^brew --prefix nvm$' -e '^brew bundle list ' -e '^brew info ' -e '^brew outdated ')"
assert_eq "and does not update itself, but does fetch the current versions" "outdated no-auto-update=1 api=1" "$(grep '^outdated' "$work/brew-env")"
assert_eq "an app that updated itself is reported at the version it is now" "y" "$(says "$out" "editor: upgrade available, 1.147.0 -> 1.151.1")"
assert_eq "one whose own version Homebrew cannot read is reported with that doubt" "y" \
    "$(says "$out" "drive: upgrade available, 134.0.1 -> 135.0.1, unless it has updated itself since Homebrew installed it")"
found="$(dirname "$state")/app-upgrades.found"
assert_eq "the ones reported are saved for the phone push, the doubt in a short form" "jq|1.7 -> 1.8|1.8
bruno|3.1.0 -> 4.4.0|4.4.0
tapped|1.0 -> 1.1|1.1
editor|1.147.0 -> 1.151.1|1.151.1
drive|134.0.1 -> 135.0.1 (unless self-updated)|135.0.1" "$(tr '\t' '|' < "$found")"
rm "$found"
upgrade --check > /dev/null
assert_eq "but not by --check" "n" "$([ -e "$found" ] && echo y || echo n)"
upgrade > /dev/null
cp "$found" "$work/found.saved"

# --- failures ----------------------------------------------------------------------------------

rm -f "$state"
touch "$work/offline"
out="$(upgrade --daily)"; rc=$?
assert_eq "an offline Mac is no failure" "0" "$rc"
assert_eq "and keeps what the last lookup that answered found" "$(cat "$work/found.saved")" "$(cat "$found")"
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

printf '{"error":{"code":"ENOENT","summary":"no such file or directory"}}\n' > "$work/globals.json"
out="$(upgrade --daily)"
assert_eq "an npm error with no packages is a failed lookup too" "y" "$(says "$out" "[!!] could not list the installed npm packages")"
assert_eq "and not a clean run" "n" "$([ -e "$state" ] && echo y || echo n)"
printf '{"error":{"code":"ELSPROBLEMS"},"dependencies":{"@usebruno/cli":{"version":"4.9.0"}}}\n' > "$work/globals.json"
upgrade > /dev/null
assert_eq "the packages of a list that names a problem too are still read" "1" "$(called '^npm install')"
rm -f "$state"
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

# --- An npm upgrade that is stopped --------------------------------------------------------------

# An npm install that never ends, and starts a process that would go on without it. The limit is cut
# to two seconds in a copy of the script.
unfinished="$home/Library/Application Support/dotfiles/upgrades.unfinished"
modules="$home/.nvm/versions/node/v24.0.0/lib/node_modules"
cp "$node_bin/npm" "$work/npm.saved"
stub "$node_bin/npm" "case \"\$1\" in
    install) echo \"npm \$*\" >> '$calls'; (sleep 6; touch '$work/survived') & sleep 30 ;;
    *) exec '$work/npm.saved' \"\$@\" ;;
esac"
sed 's/within 300 npm/within 2 npm/' "$REPO_ROOT/macos/upgrade-tools.sh" > "$repo/macos/upgrade-tools.sh"
rm -f "$state"
started="$(date +%s)"
out="$(upgrade --daily)"; rc=$?
took=$(($(date +%s) - started))
assert_eq "an npm upgrade that never ends is stopped at its limit, and fails the run" "y1" "$([ "$took" -lt 25 ] && echo y || echo "n ($took s)")$rc"
assert_eq "and the log says the tool may not run" "y" \
    "$(says "$out" "@usebruno/cli failed to upgrade, 4.9.0 -> 4.10.0: no answer in 2 seconds ; it may not run until the next sync has installed it again")"
assert_eq "and it is noted as unfinished" "@usebruno/cli" "$(cat "$unfinished" 2> /dev/null)"
sleep 7
assert_eq "and the processes it started are stopped too" "n" "$([ -e "$work/survived" ] && echo y || echo n)"

# The time limit's own processes must not outlive what they limit. Left behind, they would signal the
# command's process id once the limit is up, when that id can be another program's. The npm install
# here notes each TERM and goes on, and sleep notes its process id.
stub "$node_bin/npm" "case \"\$1\" in
    install) echo \"npm \$*\" >> '$calls'; trap \"echo stopped >> '$work/stops'\" TERM; for i in 1 2 3 4 5 6; do sleep 1; done ;;
    *) exec '$work/npm.saved' \"\$@\" ;;
esac"
real_sleep="$(command -v sleep)"
stub "$stubs/sleep" "echo \$\$ >> '$work/sleeps'; exec '$real_sleep' \"\$@\""
sed 's/within 300 npm/within 3 npm/' "$REPO_ROOT/macos/upgrade-tools.sh" > "$repo/macos/upgrade-tools.sh"
rm -f "$unfinished"; : > "$calls"
(cd "$work" && exec sh "$repo/macos/upgrade-tools.sh") > /dev/null 2>&1 &
run_pid=$!
waited=0
while [ "$(called '^npm install')" = "0" ] && [ "$waited" -lt 20 ]; do "$real_sleep" 1; waited=$((waited + 1)); done
kill -TERM "$run_pid"
wait "$run_pid"
"$real_sleep" 5
assert_eq "a run that is stopped stops its npm upgrade, and once only" "stopped" "$(cat "$work/stops" 2> /dev/null)"
assert_eq "which stays noted as unfinished" "@usebruno/cli" "$(cat "$unfinished" 2> /dev/null)"

cp "$work/npm.saved" "$node_bin/npm"
cp "$REPO_ROOT/macos/upgrade-tools.sh" "$repo/macos/upgrade-tools.sh"
rm -f "$work/sleeps"
upgrade > /dev/null
"$real_sleep" 1
left=0
for pid in $(cat "$work/sleeps" 2> /dev/null); do
    if kill -0 "$pid" 2> /dev/null; then left=$((left + 1)); kill "$pid"; fi
done
assert_eq "a run that ends leaves no time limit waiting" "0" "$left"
rm "$stubs/sleep"

# What a stopped upgrade leaves: the tool gone, or npm listing the new version with no command there.
for left in gone listed; do
    printf '@usebruno/cli\nno-longer-marked\n' > "$unfinished"
    date '+%Y-%m-%d' > "$state"
    if [ "$left" = "gone" ]; then echo '{"dependencies":{}}' > "$work/globals.json"; else installed 4.10.0; fi
    mkdir -p "$modules/@usebruno/.cli-AbCd1234" "$modules/@usebruno/cli" "$modules/.bin-AbCd1234"
    out="$(upgrade --daily)"; rc=$?
    assert_eq "an unfinished upgrade is made again by the next sync, the tool $left" "01" "$rc$(called '^npm install -g @usebruno/cli@4.10.0')"
    assert_eq "and the log says why" "y" "$(says "$out" "the last upgrade of @usebruno/cli did not finish")"
    assert_eq "npm's leftover copy, which would fail it, is removed, and nothing else is" "ynn" \
        "$([ -e "$modules/@usebruno/.cli-AbCd1234" ] && echo n || echo y)$([ -e "$modules/@usebruno/cli" ] && echo n || echo y)$([ -e "$modules/.bin-AbCd1234" ] && echo n || echo y)"
    assert_eq "once it succeeds, nothing is unfinished" "n" "$([ -e "$unfinished" ] && echo y || echo n)"
done
installed 4.9.0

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
