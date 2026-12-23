#!/bin/sh

# Fixture suite for macos/sync.sh: it pulls this repo and each overlay repo, runs macos/setup.sh
# with --brew-if-changed, deploys secrets only when machine.local.psd1 declares SearchRoots, and
# logs each step to ~/Library/Logs/dotfiles-sync.log.
#
# The repo and the overlay repo are clones of fixture origins, so the pulls are real. uname,
# scutil and brew are stubs on PATH, as in macos-setup.test.sh, and so is sops.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

. "$SCRIPT_DIR/assert.sh"

case "$(uname -s)" in
    MINGW*|MSYS*) MSYS="winsymlinks:nativestrict"; export MSYS ;;
esac

# Physical, as setup.sh links its checkout (see macos-setup.test.sh).
work="$(mktemp -d)" || exit 1
trap 'rm -rf "$work"' EXIT INT TERM
work="$(cd "$work" && pwd -P)"

home="$work/home dir"
stubs="$work/stubs"
brew_log="$work/brew.log"
mkdir -p "$home" "$stubs"

GIT_AUTHOR_NAME=test; GIT_AUTHOR_EMAIL=test@example.com
GIT_COMMITTER_NAME=test; GIT_COMMITTER_EMAIL=test@example.com
export GIT_AUTHOR_NAME GIT_AUTHOR_EMAIL GIT_COMMITTER_NAME GIT_COMMITTER_EMAIL

# The dotfiles seed: what sync.sh needs of this repo, committed and pushed to a bare origin.
seed="$work/seed"
mkdir -p "$seed/ai/helpers" "$seed/ai/claude" "$seed/ai/secrets" "$seed/ai/agents" "$seed/ai/skills/own" "$seed/macos" "$seed/powershell"
cp "$REPO_ROOT"/macos/* "$seed/macos/"
cp "$REPO_ROOT/powershell/tools.psd1" "$seed/powershell/"
cp "$REPO_ROOT/ai/install.sh" "$seed/ai/install.sh"
cp "$REPO_ROOT"/ai/helpers/*.sh "$seed/ai/helpers/"
printf 'exit 0\n' > "$seed/ai/secrets/check-encrypted.sh"
printf '# instructions\n' > "$seed/ai/CLAUDE.md"
printf -- '---\nname: helper\n---\n' > "$seed/ai/agents/helper.md"
printf -- '---\nname: own\n---\n' > "$seed/ai/skills/own/SKILL.md"
printf '{ "model": "sonnet" }\n' > "$seed/ai/claude/settings.json"
printf 'ai/secrets/machine.local.psd1\n' > "$seed/.gitignore"
git init -q "$seed" && git -C "$seed" add -A && git -C "$seed" commit -q -m seed
git clone -q --bare "$seed" "$work/dotfiles.git"
git clone -q "$work/dotfiles.git" "$work/dotfiles"
repo="$work/dotfiles"

# An overlay repo holding one overlay, with a Brewfile.
overlay_seed="$work/overlay-seed"
mkdir -p "$overlay_seed/personal/macos"
printf 'brew "jq"\n' > "$overlay_seed/personal/macos/Brewfile"
git init -q "$overlay_seed" && git -C "$overlay_seed" add -A && git -C "$overlay_seed" commit -q -m seed
git clone -q --bare "$overlay_seed" "$work/private.git"
git clone -q "$work/private.git" "$work/private"
personal="$work/private/personal"

win() { if command -v cygpath > /dev/null 2>&1; then cygpath -w "$1"; else echo "$1"; fi; }
printf "@{\n    Overlays = @(\n        '%s'\n    )\n}\n" "$(win "$personal")" > "$repo/ai/secrets/machine.local.psd1"

printf '#!/bin/sh\necho Darwin\n' > "$stubs/uname"
printf '#!/bin/sh\necho macbook\n' > "$stubs/scutil"
# brew has an upgrade for the Brewfile's jq, for the upgrade step to report.
cat > "$stubs/brew" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >> "$brew_log"
case "\$*" in
    "bundle list"*) echo jq ;;
    outdated*) echo '{"formulae":[{"name":"jq","installed_versions":["1.7"],"current_version":"1.8","pinned":false}],"casks":[]}' ;;
esac
EOF
printf '#!/bin/sh\necho "sops $*" >> "%s"\n' "$work/sops.log" > "$stubs/sops"
chmod +x "$stubs/uname" "$stubs/scutil" "$stubs/brew" "$stubs/sops"
# The sign-in check's cswap and claude, in ~/.local/bin where it looks first, so this machine's own
# are never run: one account-less cswap, and a ~/.claude login with no end date.
mkdir -p "$home/.local/bin"
printf '#!/bin/sh\ncase "$*" in --version) echo "cswap 99.0.0" ;; *) echo "{\\"accounts\\":[]}" ;; esac\n' > "$home/.local/bin/cswap"
printf '#!/bin/sh\necho "{\\"loggedIn\\":true,\\"email\\":\\"me@example.com\\"}"\n' > "$home/.local/bin/claude"
chmod +x "$home/.local/bin/cswap" "$home/.local/bin/claude"
# nvm's default Node, whose npm has nothing to upgrade, so the upgrade step's day ends clean.
node_bin="$home/.nvm/versions/node/v24.0.0/bin"
mkdir -p "$node_bin"
printf 'nvm() { PATH="%s:$PATH"; }\n' "$node_bin" > "$home/.nvm/nvm.sh"
printf '#!/bin/sh\necho "{\\"dependencies\\":{}}"\n' > "$node_bin/npm"
chmod +x "$node_bin/npm"

HOME="$home"; export HOME
RIG_ROOT="$work/no-rig"; export RIG_ROOT
# Noon UTC, a time of day at which macos/push-app-upgrades.sh pushes.
APP_UPGRADES_NOW=1797595200; export APP_UPGRADES_NOW
TZ=UTC; export TZ
PATH="$stubs:$PATH"; export PATH
# A set NVM_DIR would have the upgrade step run this machine's own npm.
unset NVM_DIR

log="$home/Library/Logs/dotfiles-sync.log"
sync()  { (cd "$work" && sh "$repo/macos/sync.sh" "$@" 2>&1); }
says()  { case "$1" in *"$2"*) echo y ;; *) echo n ;; esac; }

# --- a first run -----------------------------------------------------------------------------

# A real ~/.zshrc, so setup warns that it backed it up and the log has a warning to carry.
printf '# old\n' > "$home/.zshrc"
out="$(sync)"; rc=$?
assert_eq "sync succeeds" "0" "$rc"
assert_eq "it logs to ~/Library/Logs/dotfiles-sync.log" "y" "$(says "$(cat "$log")" "sync start")"
assert_eq "and to the terminal" "y" "$(says "$out" "sync start")"
assert_eq "it runs macos/setup.sh: ~/.zshrc is linked" "$repo/macos/zshrc" "$(readlink "$home/.zshrc")"
assert_eq "it applies the Brewfile the first time" "1" "$(grep -c '^bundle --no-upgrade --file=' "$brew_log")"
assert_eq "it skips the secrets with no SearchRoots" "y" "$(says "$(cat "$log")" "deploy-secrets.sh skipped")"
assert_eq "it logs setup's warnings" "y" "$(says "$(cat "$log")" "[!!] $home/.zshrc was not a symlink")"
assert_eq "without their colour codes" "n" "$(says "$(cat "$log")" "$(printf '\033')")"
assert_eq "it runs the sign-in check" "y" "$(says "$(cat "$log")" "check-sign-ins.sh ok")"
assert_eq "and logs what it found" "y" "$(says "$(cat "$log")" "  sign-in me@example.com: no end date")"
assert_eq "it runs the upgrade check" "y" "$(says "$(cat "$log")" "upgrade-tools.sh ok")"
assert_eq "and logs an upgrade it found" "y" "$(says "$(cat "$log")" "  [!!] jq: upgrade available, 1.7 -> 1.8")"
assert_eq "it then runs the phone push of that upgrade" "y" "$(says "$(cat "$log")" "push-app-upgrades.sh ok")"
assert_eq "and logs why none went, with no overlay naming where to push" "y" "$(says "$(cat "$log")" "  no push: no overlay ships ai/claude/sign-in-alerts")"

# --- what the pulls bring --------------------------------------------------------------------

branch="$(git -C "$seed" symbolic-ref --short HEAD)"
printf '# instructions, edited\n' > "$seed/ai/CLAUDE.md"
git -C "$seed" commit -q -am "edit CLAUDE.md" && git -C "$seed" push -q "$work/dotfiles.git" "HEAD:$branch"
printf 'brew "uv"\n' >> "$overlay_seed/personal/macos/Brewfile"
git -C "$overlay_seed" commit -q -am "add uv" && git -C "$overlay_seed" push -q "$work/private.git" "HEAD:$branch"
rm -f "$brew_log"

out="$(sync --quiet)"; rc=$?
assert_eq "a second sync succeeds" "0" "$rc"
assert_eq "--quiet writes nothing to the terminal" "" "$out"
assert_eq "it pulls this repo" "# instructions, edited" "$(cat "$repo/ai/CLAUDE.md")"
assert_eq "it pulls the overlay repo" "y" "$(says "$(cat "$personal/macos/Brewfile")" "uv")"
assert_eq "it applies the Brewfile that changed in the same run" "1" "$(grep -c '^bundle --no-upgrade --file=' "$brew_log")"
rm -f "$brew_log"
sync --quiet > /dev/null
assert_eq "and leaves brew alone once nothing changed" "" "$(cat "$brew_log" 2>/dev/null)"

# --- failures --------------------------------------------------------------------------------

printf 'echo "[XX] a failed to upgrade" >&2; exit 1\n' > "$repo/macos/upgrade-tools.sh"
out="$(sync)"; rc=$?
assert_eq "a failed upgrade fails the run" "1" "$rc"
assert_eq "and is logged with its reason" "y" "$(says "$(cat "$log")" "  [XX] a failed to upgrade")"
git -C "$repo" checkout -q -- macos/upgrade-tools.sh

printf 'echo "[XX] no token-key" >&2; exit 1\n' > "$repo/macos/push-app-upgrades.sh"
out="$(sync)"; rc=$?
assert_eq "an app upgrades push that cannot run fails the run" "1" "$rc"
assert_eq "and is logged with its reason" "y" "$(says "$(cat "$log")" "  [XX] no token-key")"
git -C "$repo" checkout -q -- macos/push-app-upgrades.sh

git -C "$work/private" remote set-url origin "$work/gone.git"
out="$(sync)"; rc=$?
assert_eq "an overlay repo that cannot be pulled fails the run" "1" "$rc"
assert_eq "and is logged" "y" "$(says "$(cat "$log")" "git pull failed in ")"
assert_eq "but the rest still runs" "y" "$(says "$out" "macos/setup.sh ok")"
git -C "$work/private" remote set-url origin "$work/private.git"

printf "@{\n    SearchRoots = @('%s')\n    Overlays = @(\n        '%s'\n    )\n}\n" "$(win "$work")" "$(win "$personal")" > "$repo/ai/secrets/machine.local.psd1"
out="$(sync)"; rc=$?
assert_eq "with SearchRoots it deploys the secrets" "y" "$(says "$(cat "$log")" "deploy-secrets.sh ok")"
assert_eq "and succeeds" "0" "$rc"

# A secret this Mac cannot decrypt: the stub sops writes nothing.
mkdir -p "$personal/ai/secrets/tool"
printf 'ENC:x\n' > "$personal/ai/secrets/tool/.secrets.env"
printf "@{\n    Skills = @(\n        @{\n            Id    = 'tool'\n            Files = @('.secrets.env')\n        }\n    )\n}\n" > "$personal/ai/secrets/registry.psd1"
: > "$log"
out="$(sync)"; rc=$?
assert_eq "a failed secrets deploy fails the run" "1" "$rc"
assert_eq "and is logged" "y" "$(says "$(cat "$log")" "deploy-secrets.sh failed")"
assert_eq "with the output that says why" "y" "$(says "$(cat "$log")" "is this machine a recipient")"
assert_eq "including the lines that are not warnings" "y" "$(says "$(cat "$log")" "Decrypting to")"
rm -r "$personal/ai/secrets"

# A listed overlay that is gone, as a machine.local.psd1 left behind by a moved checkout lists it.
printf "@{\n    Overlays = @(\n        '%s'\n    )\n}\n" "$(win "$work/private/gone")" > "$repo/ai/secrets/machine.local.psd1"
: > "$log"
out="$(sync)"; rc=$?
assert_eq "a listed overlay that does not exist fails the run" "1" "$rc"
assert_eq "and is logged, naming it" "y" "$(says "$(cat "$log")" "private/gone")"
assert_eq "before anything is applied without it" "n" "$(says "$(cat "$log")" "macos/setup.sh")"
printf "@{\n    Overlays = @(\n        '%s'\n    )\n}\n" "$(win "$personal")" > "$repo/ai/secrets/machine.local.psd1"

# This repo cannot be pulled, as at a login with no network yet.
git -C "$repo" remote set-url origin "$work/gone.git"
: > "$log"
out="$(sync)"; rc=$?
assert_eq "a failed pull of this repo fails the run" "1" "$rc"
assert_eq "and is logged" "y" "$(says "$(cat "$log")" "git pull failed")"
assert_eq "and nothing is applied from a repo it could not update" "n" "$(says "$(cat "$log")" "macos/setup.sh")"
git -C "$repo" remote set-url origin "$work/dotfiles.git"

# --- rig -------------------------------------------------------------------------------------

# stub_node <path> <exit> <line>...: a node that prints the lines, as rig update would, colours and all.
stub_node() {
    target="$1"; code="$2"; shift 2
    mkdir -p "$(dirname "$target")"
    {
        printf '#!/bin/sh\necho "$0 $*" >> "%s"\n' "$work/node.log"
        for line in "$@"; do printf "printf '%%b\\\\n' '%s'\n" "$line"; done
        printf 'exit %s\n' "$code"
    } > "$target"
    chmod +x "$target"
}

: > "$log"
out="$(sync)"; rc=$?
assert_eq "no rig checkout is no failure" "0" "$rc"
assert_eq "and is logged as skipped" "y" "$(says "$(cat "$log")" "rig update skipped")"

mkdir -p "$work/rig/bin"
: > "$work/rig/bin/rig.mjs"
RIG_ROOT="$work/rig"; export RIG_ROOT

# Exit 1, as rig update exits whenever its doctor checks report anything.
stub_node "$stubs/node" 1 \
    '\\033[32m✓\\033[0m tool: fast-forwarded 1 commit(s)' \
    '  abc1234 a commit that arrived' \
    '\\033[33m!\\033[0m data root other: 2 uncommitted change(s) — not updated' \
    '\\033[32m✓\\033[0m personal: data root /somewhere' \
    '76 thing(s) to look at'
: > "$log"; : > "$work/node.log"
out="$(sync)"; rc=$?
assert_eq "rig update reporting doctor findings is no failure" "0" "$rc"
assert_eq "it runs the checkout's rig update" "y" "$(says "$(cat "$work/node.log")" "$work/rig/bin/rig.mjs update")"
assert_eq "it logs what happened to the tool" "y" "$(says "$(cat "$log")" "tool: fast-forwarded 1 commit(s)")"
assert_eq "and to each data root" "y" "$(says "$(cat "$log")" "data root other: 2 uncommitted")"
assert_eq "and not the doctor's findings" "n" "$(says "$(cat "$log")" "personal: data root /somewhere")"
assert_eq "without their colour codes" "n" "$(says "$(cat "$log")" "$(printf '\033')")"
# setup.sh links the skills rig ships, so one a release adds is linked on this sync.
rig_line="$(grep -n 'rig update ran' "$log" | cut -d: -f1)"
setup_line="$(grep -n 'macos/setup.sh ok' "$log" | cut -d: -f1)"
assert_eq "it runs before setup.sh, which links what rig ships" "y" "$([ "${rig_line:-99}" -lt "${setup_line:-0}" ] && echo y || echo n)"

# A rig that never got as far as updating anything, whatever its exit says.
stub_node "$stubs/node" 1 'Error: Cannot find module rig.mjs'
: > "$log"
out="$(sync)"; rc=$?
assert_eq "a rig update that says nothing of the tool or a data root fails the run" "1" "$rc"
assert_eq "and is logged with what it did say" "y" "$(says "$(cat "$log")" "Cannot find module rig.mjs")"
assert_eq "and the sync still finishes" "y" "$(says "$(cat "$log")" "deploy-secrets.sh")"

# The phrase rig warns with, in a path in Node's error rather than as rig's own line.
stub_node "$stubs/node" 1 'Error: Cannot find module /tmp/update landed/rig.mjs'
: > "$log"
out="$(sync)"; rc=$?
assert_eq "the words of rig's warning in someone else's line are no status" "1" "$rc"

stub_node "$stubs/node" 1 '\\033[33m!\\033[0m the update landed, but the rig that arrived does not run'
: > "$log"
out="$(sync)"; rc=$?
assert_eq "rig's own warning that the update landed is kept" "y" "$(says "$(cat "$log")" "the update landed, but")"
rm "$stubs/node"

# The default checkout, with RIG_ROOT unset.
mkdir -p "$home/rig/bin"
: > "$home/rig/bin/rig.mjs"
stub_node "$stubs/node" 0 '\\033[32m✓\\033[0m tool: already up to date'
: > "$log"; : > "$work/node.log"
out="$(unset RIG_ROOT; sync)"; rc=$?
assert_eq "with no RIG_ROOT it looks in ~/rig" "y" "$(says "$(cat "$work/node.log")" "$home/rig/bin/rig.mjs update")"
rm "$stubs/node"

assert_summary "macos/sync.sh"
