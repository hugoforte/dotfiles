# The tools and programs a machine of mine needs. Read by install-tools.ps1 and
# upgrade-tools.ps1.
#
# Every entry is a hashtable:
#
#   Id          winget package id, npm package name, uv tool (PyPI) name, GitHub owner/repo, or a
#               slug for a download or a manual step
#   Source      'winget' | 'npm' | 'uv' | 'github-release' | 'download' | 'manual'
#   Unattended  $false to keep the sync from installing it, or upgrading it, behind your back
#               (default $true)
#   Optional    the name of the option this entry belongs to; omit for every machine
#   Note        what it is, or - for manual entries - what you have to do
#   Url         optional, for manual entries that need a page
#   MinVersion  optional, on a uv entry: the oldest release it accepts. An older installed one
#               counts as missing and is reinstalled at this version or newer
#   Upgrade     optional, on an npm entry: $true to have the sync install npm's latest version
#               whenever it is newer than the installed one, on the Mac too
#   Configure   optional, not on a manual entry: a script, relative to the root of the repo whose
#               manifest declares it, run once the program is present to set it up, on every run,
#               the sync's included. It takes -Check, changes only what has drifted, and exits
#               non-zero on failure, or under -Check on drift
#
# A 'github-release' entry installs its repo's latest release. The release is read without signing
# in, so a public repo needs no gh; a private repo, which GitHub answers 404 without signing in, is
# read through the signed-in gh instead (the gh-auth step below), as is any repo while GitHub
# rate-limits anonymous calls. It also needs:
#   Asset        -like pattern naming the installer among the release's assets
#   InstallArgs  arguments for a silent install
#   Present      -like pattern for its display name under Installed apps, which is how it is found;
#                make it tell this build from any other of the same app
#
# A 'download' entry installs the installer at a fixed address, for a program with neither a
# winget package nor GitHub releases, and needs Url (here, an https address ending in the
# installer's file name), Sha256 (the installer's, which it must match before it runs),
# InstallArgs and Present as above.
#
# Entries install only when missing, and nothing is ever uninstalled. Two kinds are upgraded: a uv
# tool older than its entry's MinVersion, when no copy of it is running, and an npm entry marked
# Upgrade. For a winget entry the sync only reports an upgrade, once a day: the app may be open with
# unsaved work. Add a tool, push, and every machine picks it up on its next sync.
#
# Every machine gets every entry, except optional ones: a machine opts into an option by listing
# its name under OptionalTools in an overlay's machines/<KEY>.psd1 or in
# ai/secrets/machine.local.psd1, and then gets every entry of that option, manual steps included.
#
# An overlay may ship its own powershell/tools.psd1 in this format; install-tools.ps1 merges it
# with this one, and a tool id may be declared in only one of them.

@{
    Tools = @(

        # --- winget ------------------------------------------------------------------------

        @{ Id = 'jqlang.jq'
           Source = 'winget'
           Note = 'JSON processor; ai/install.sh needs it to merge Claude settings' }

        @{ Id = 'FiloSottile.age'
           Source = 'winget'
           Note = 'Encryption backend for the skill secrets' }

        @{ Id = 'SecretsOPerationS.SOPS'
           Source = 'winget'
           Note = 'Encrypts ai/secrets; deploy-secrets.ps1 refuses without it' }

        @{ Id = 'CoreyButler.NVMforWindows'
           Source = 'winget'
           Unattended = $false
           Note = 'Node version manager; the node it installs runs every npm entry below. Not unattended: it installs machine-wide and swaps the runtime under running node processes' }

        @{ Id = 'Git.Git'
           Source = 'winget'
           Unattended = $false
           Note = 'Git, and the Git Bash that ai/install.sh and the sync run in. Not unattended: machine-wide installer' }

        @{ Id = 'GitHub.cli'
           Source = 'winget'
           Unattended = $false
           Note = 'gh: clones private repos, and every GitHub operation here goes through it. Not unattended: machine-wide installer' }

        @{ Id = 'BurntSushi.ripgrep.MSVC'
           Source = 'winget'
           Note = 'rg: fast search, used by agents from a shell' }

        @{ Id = 'astral-sh.uv'
           Source = 'winget'
           Note = 'Python package and tool runner; every uv entry below needs it' }

        @{ Id = 'Python.Python.3.12'
           Source = 'winget'
           Unattended = $false
           Note = 'Python. Not unattended: a desktop runtime arriving should be watched' }

        @{ Id = 'Amazon.AWSCLI'
           Source = 'winget'
           Unattended = $false
           Note = 'AWS CLI; the profiles come from aws/config. Not unattended: machine-wide installer' }

        @{ Id = 'Microsoft.WindowsTerminal'
           Source = 'winget'
           Unattended = $false
           Note = 'Windows Terminal. Not unattended: a desktop app arriving should be watched' }

        @{ Id = 'Microsoft.VisualStudioCode'
           Source = 'winget'
           Unattended = $false
           Note = 'VS Code. Not unattended: a desktop app arriving should be watched' }

        # --- npm globals -------------------------------------------------------------------

        @{ Id = 'markdownlint-cli2'
           Source = 'npm'
           Note = 'Markdown linter. Use bin/md-lint, not the binary directly - it has no global config of its own' }

        @{ Id = '@anthropic-ai/claude-code'
           Source = 'npm'
           Note = 'Claude Code CLI' }

        @{ Id = '@openai/codex'
           Source = 'npm'
           Note = 'Codex CLI' }

        @{ Id = '@usebruno/cli'
           Source = 'npm'
           Upgrade = $true
           Note = 'Bruno API client CLI' }

        @{ Id = '@playwright/cli'
           Source = 'npm'
           Note = 'Browser automation any agent can drive from a shell (playwright-cli); skills that need a browser use it rather than one agent''s own browser tool' }

        # --- uv tools ---------------------------------------------------------------------

        # MinVersion: older releases quarantine healthy logins as refresh-token-dead and stop
        # reading usage, so cswap auto never switches. macos/install-cswap-agent.sh reads it too.
        @{ Id = 'claude-swap'
           Source = 'uv'
           MinVersion = '1.7.0'
           Optional = 'claude-swap'
           Note = 'Keeps several Claude logins for ~/.claude and switches between them (cswap); cswap auto moves to another account before the 5-hour or 7-day limit. See README, "Claude accounts"' }

        # --- github-release ---------------------------------------------------------------

        @{ Id = 'hugoforte/openwhispr'
           Source = 'github-release'
           Optional = 'openwhispr'
           Unattended = $false
           Asset = 'OpenWhispr-Setup-*.exe'
           InstallArgs = @('/S', '/currentuser')
           Present = 'OpenWhispr *-hf.*'
           Note = 'Voice dictation whose voice assistant runs through the logged-in Claude Code, on the Claude subscription. Matched by its -hf. version, so an upstream OpenWhispr already installed is replaced rather than taken for it. The fork updates itself from its own releases. Not unattended: a 250 MB download and a desktop app arriving should be watched' }

        # rig is deliberately absent: it is an `npm link` of a local checkout, not an install.
        # Installing it from the registry would silently replace the checkout you develop in.

        # --- manual: yours to do, reported every run, never installed ------------------------

        @{ Id = 'developer-mode'
           Source = 'manual'
           Note = 'Turn on Developer Mode so symlinks work without elevation - every installer here depends on it'
           Url = 'ms-settings:developers' }

        @{ Id = 'gh-auth'
           Source = 'manual'
           Note = 'Authenticate the GitHub CLI: gh auth login. Needed to clone private repos, by the git credential helper, and to install a github-release entry from a private repo' }

        @{ Id = 'node-via-nvm'
           Source = 'manual'
           Note = 'Install and select a Node.js once NVM for Windows is in, from an elevated terminal (nvm refuses to run without a console): nvm install lts, then nvm use lts. Then keep global npm packages in one place for every Node version: npm config set prefix "$env:APPDATA\npm" --location=user. From the dotfiles powershell directory, run: . .\user-path.ps1; Add-UserPathEntry -Directory (Join-Path $env:APPDATA "npm"). Open a new terminal from Start (restart existing terminal apps), then verify Get-Command npm.cmd before installing npm tools and Get-Command claude.cmd,codex.cmd after installation. The prefix and its user PATH entry are both required. A machine set up when this manifest declared OpenJS.NodeJS still has it, and its C:\Program Files\nodejs is where NVM puts its link: winget uninstall OpenJS.NodeJS first, elevated. Its MSI set that same prefix, so the npm entries it installed are still there once the prefix is set' }

        @{ Id = 'sops-recipient'
           Source = 'manual'
           Note = 'Register this machine as an age recipient before secrets will decrypt - see ai/secrets/README.md, "Add a machine"' }

        @{ Id = 'openwhispr-first-run'
           Source = 'manual'
           Optional = 'openwhispr'
           Note = 'Open OpenWhispr and set it up: pick the dictation hotkey and a local Whisper model; under cleanup choose a local model; under Voice Assistant choose Local CLI Agent > Claude Code. Needs `claude` logged in to the subscription' }

        @{ Id = 'claude-swap-accounts'
           Source = 'manual'
           Optional = 'claude-swap'
           Note = 'Sign each account into ~/.claude in turn (claude auth login) and run `cswap add` after each, then run powershell\install-cswap-task.ps1 so `cswap auto` rotates them from sign-in. If cswap is not found, run `uv tool update-shell` and open a new shell. See README, "Claude accounts"' }
    )
}
