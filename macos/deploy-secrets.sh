#!/bin/sh

# Decrypts managed skill secrets from ai/secrets/, here and in every overlay, and symlinks them
# into every matching checkout: powershell/deploy-secrets.ps1's contract, in sh for a Mac.
#
#   macos/deploy-secrets.sh           decrypt, discover, link; report each target
#   macos/deploy-secrets.sh --check   report only; exit 1 if anything would change
#
# Reads ai/secrets/machine.local.psd1 (SearchRoots, Overlays) and the ai/secrets/registry.psd1 of
# this repo and of every overlay. Each skill decrypts from the root that registered it, into
# ~/.agent-secrets/<skill>/, readable by its owner alone. An entry with no Marker belongs to a
# shipped skill, which reads its files from there and is never linked. Idempotent. A real file
# where a link goes is moved to ~/.agent-secrets/backups/, never left in the checkout. A failed
# decrypt leaves the previous decrypted copy in place. A decrypted copy is replaced only when it
# still matches the last decrypt this machine deployed, recorded in ~/.agent-secrets/.deployed/;
# one with changes of its own is kept, with a warning on every run
# (powershell/decrypted-secret.ps1 says why). A real file displaced from a checkout that differs
# from the decrypted copy is a warning too. Any warning exits 1.
#
# The registries are read by awk, so an entry must put each key on a line of its own with a
# quoted value, Files as one @(...) on one line, as every registry here does, and a Remote beside
# every Marker. An entry it cannot read is an error. ai/helpers/overlays.sh reads them.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$SCRIPT_DIR/.." && pwd)"

. "$REPO/ai/helpers/output.sh"
. "$REPO/ai/helpers/managed-link.sh"
. "$REPO/ai/helpers/overlays.sh"

MODE=deploy
case "${1:-}" in
    '')        ;;
    --check)   MODE=check ;;
    -h|--help) echo "Usage: $0 [--check]"; exit 0 ;;
    *)         die "Unknown option: $1 (usage: $0 [--check])" ;;
esac

# Plaintext is written below; nobody but its owner reads it.
umask 077

LOCAL_PSD1="$REPO/ai/secrets/machine.local.psd1"
SECRETS_HOME="$HOME/.agent-secrets"
# The field separator of a skill line; see merged_skill_registry.
FS="$REGISTRY_FS"

# What --check found out of place, counted where it means "this would change". A failed decrypt
# or an origin mismatch is a warning too, but not one a deploy would fix.
WARNED=0
DRIFT=0
warn() { warning "$1"; WARNED=$((WARNED + 1)); }

# sha256_of <file>: its SHA-256 in hex. shasum on a Mac, sha256sum where there is no shasum.
sha256_of() {
    if command -v shasum > /dev/null 2>&1; then sha_line="$(shasum -a 256 < "$1")" || return 1
    else sha_line="$(sha256sum < "$1")" || return 1; fi
    printf '%s' "${sha_line%% *}"
}

# drop_tmp <file>: remove a decrypt's temporary file, plaintext, and warn by name when it stays.
# The next run removes any it finds before decrypting.
drop_tmp() {
    rm -f "$1" 2> /dev/null
    [ ! -e "$1" ] || warn "could not remove the decrypt at $1, which holds plaintext; the next run removes it"
}

# The decrypt in flight, removed if the run is stopped before it is moved into place.
tmp=""
trap '[ -z "$tmp" ] || rm -f "$tmp"' EXIT
trap 'exit 130' INT TERM

# --- Preconditions -------------------------------------------------------------------------------

command -v sops > /dev/null 2>&1 || die "sops not found. Install with: brew install sops"
[ -f "$LOCAL_PSD1" ] || die "$LOCAL_PSD1 not found. Copy machine.local.psd1.example to machine.local.psd1 and set SearchRoots."

overlays_load "$REPO" || exit 1
SKILLS="$(merged_skill_registry)" || exit 1

SEARCH_ROOTS=""
while IFS= read -r search_root; do
    [ -n "$search_root" ] && [ -d "$search_root" ] && SEARCH_ROOTS="${SEARCH_ROOTS:+$SEARCH_ROOTS
}$search_root"
done <<EOF
$(psd1_paths "$LOCAL_PSD1" SearchRoots)
EOF
[ -n "$SEARCH_ROOTS" ] || die "none of the SearchRoots in machine.local.psd1 exist; set SearchRoots to the folders your checkouts are in"

# --- Phase 1: decrypt to ~/.agent-secrets/<skill>/ -----------------------------------------------

info "Decrypting to $SECRETS_HOME"
while IFS="$FS" read -r id marker remote files registry; do
    [ -n "$id" ] || continue
    secrets_dir="${registry%/registry.psd1}/$id"
    for file in $files; do
        encrypted="$secrets_dir/$file"
        decrypted="$SECRETS_HOME/$id/$file"
        if [ ! -f "$encrypted" ]; then warn "$id/$file missing from $secrets_dir"; continue; fi

        mkdir -p "$SECRETS_HOME/$id"
        # umask covers what is made now; a folder made by hand earlier is closed here too.
        [ "$MODE" = "check" ] || chmod 700 "$SECRETS_HOME" "$SECRETS_HOME/$id"
        # Decrypts an earlier run left behind: mktemp names, never a file the registry lists.
        for leftover in "$decrypted".??????; do
            [ -f "$leftover" ] || continue
            case " $files " in *" ${leftover##*/} "*) continue ;; esac
            drop_tmp "$leftover"
        done
        # A name of its own, so a sync and a deploy run by hand never write the same file.
        if ! tmp="$(mktemp "$decrypted.XXXXXX")"; then
            warn "$id/$file: could not make a temporary file in $SECRETS_HOME/$id"
            continue
        fi
        if ! sops decrypt --output "$tmp" "$encrypted" > /dev/null 2>&1 || [ ! -s "$tmp" ]; then
            drop_tmp "$tmp"
            warn "$id/$file failed to decrypt (is this machine a recipient in .sops.yaml?)"
            continue
        fi
        # Which side changed, told by the record of the last decrypt put in place or found there:
        # powershell/decrypted-secret.ps1 has the table and the reasons. Unlike it, this compares
        # every file by its bytes, a .json one included.
        record="$SECRETS_HOME/.deployed/$id/$file.sha256"
        recorded=""
        [ -f "$record" ] && recorded="$(cat "$record")"
        if ! fresh_hash="$(sha256_of "$tmp")" || [ -z "$fresh_hash" ]; then
            drop_tmp "$tmp"
            warn "$id/$file: could not hash the decrypt, so $decrypted was left as it was"
            continue
        fi
        if [ -f "$decrypted" ] && cmp -s "$tmp" "$decrypted"; then
            action=current
        elif [ ! -f "$decrypted" ]; then
            action=create
        elif [ -z "$recorded" ]; then
            action=unrecorded
        elif [ "$(sha256_of "$decrypted")" = "$recorded" ]; then
            action=update
        elif [ "$fresh_hash" = "$recorded" ]; then
            action=local
        else
            action=conflict
        fi

        # The three that keep the copy are not drift: a deploy keeps it too, and only a person
        # settles it, by re-encrypting the copy into the repo or deleting it.
        settle="re-encrypt it into $encrypted with hf-dotfiles-secrets, or delete it to take the repo's"
        # A copy written by hand may be readable by others; whatever this run keeps is closed
        # here. A decrypt it puts in place comes from mktemp, already its owner's alone.
        [ "$MODE" = "check" ] || [ ! -f "$decrypted" ] || chmod 600 "$decrypted"
        case "$action" in
            current)
                drop_tmp "$tmp"
                success "$id/$file current" ;;
            create|update)
                if [ "$MODE" = "check" ]; then
                    drop_tmp "$tmp"
                    DRIFT=$((DRIFT + 1))
                    warn "$id/$file would be updated"
                    continue
                fi
                if ! mv -f "$tmp" "$decrypted"; then
                    drop_tmp "$tmp"
                    warn "$id/$file: could not move the decrypt into $decrypted, left as it was"
                    continue
                fi
                success "$id/$file decrypted" ;;
            local)
                drop_tmp "$tmp"
                warn "$id/$file: $decrypted has changes the repo does not, so it was kept: $settle." ;;
            conflict)
                drop_tmp "$tmp"
                warn "$id/$file: $decrypted and the repo have both changed since the last deploy, so it was kept. Merge the two by hand: sops edit $encrypted with hf-dotfiles-secrets, or delete the copy to take the repo's." ;;
            unrecorded)
                drop_tmp "$tmp"
                warn "$id/$file: $decrypted differs from the repo, and no earlier deploy recorded which side changed, so it was kept. Compare them, then $settle." ;;
        esac
        if [ "$MODE" != "check" ] && [ "$recorded" != "$fresh_hash" ]; then
            case "$action" in
                current|create|update)
                    mkdir -p "$SECRETS_HOME/.deployed/$id"
                    printf '%s' "$fresh_hash" > "$record" || warn "$id/$file: could not write $record" ;;
            esac
        fi
    done
done <<EOF
$SKILLS
EOF

# --- Phase 2 + 3: discover checkouts and link ----------------------------------------------------

echo ""
info "Checkouts under: $(printf '%s' "$SEARCH_ROOTS" | tr '\n' ',' | sed 's/,/, /g')"
while IFS= read -r search_root; do
    for dir in "$search_root"/*/; do
        dir="${dir%/}"
        [ -d "$dir" ] || continue
        name="${dir##*/}"
        while IFS="$FS" read -r id marker remote files registry; do
            [ -n "$marker" ] && [ -d "$dir/$marker" ] || continue

            # Without case, as deploy-secrets.ps1's -notmatch compares.
            origin="$(git -C "$dir" remote get-url origin 2>/dev/null)"
            origin_lower="$(printf '%s' "$origin" | tr '[:upper:]' '[:lower:]')"
            remote_lower="$(printf '%s' "$remote" | tr '[:upper:]' '[:lower:]')"
            case "$origin_lower" in
                '')                matches=false ;;
                *"$remote_lower"*) matches=true ;;
                *)                 matches=false ;;
            esac
            if [ "$matches" = "false" ]; then
                warn "$name: has $id but origin '$origin' does not match '$remote'; skipped"
                continue
            fi

            for file in $files; do
                plain="$SECRETS_HOME/$id/$file"
                target="$dir/$marker/$file"
                label="$name/$marker/$file"
                if [ ! -f "$plain" ]; then warn "$label: no decrypted source"; continue; fi

                if is_link_to "$plain" "$target"; then
                    success "$label"
                elif [ "$MODE" = "check" ]; then
                    DRIFT=$((DRIFT + 1))
                    if [ -e "$target" ] || [ -L "$target" ]; then
                        warn "$label: exists and is not the managed link"
                    else
                        warn "$label: missing"
                    fi
                elif backup="" && link "$plain" "$target" "$SECRETS_HOME/backups/$name/$id"; then
                    # A writer that replaces the file by rename turns the link into a real file
                    # and leaves the decrypted copy as it was; one that differs may hold new values.
                    if [ -n "$backup" ] && ! cmp -s "$backup" "$plain"; then
                        warn "$label: was a real file that differs from $plain; moved it to $backup and linked. If it held new values, copy them into $plain and re-encrypt it with hf-dotfiles-secrets."
                    fi
                    success "$label: linked"
                else
                    warn "$label: could not be linked"
                fi
            done
        done <<EOF
$SKILLS
EOF
    done
done <<EOF
$SEARCH_ROOTS
EOF

# --- Summary -------------------------------------------------------------------------------------

echo ""
if [ "$WARNED" -eq 0 ]; then
    if [ "$MODE" = "check" ]; then success "Everything in place."; else success "Done."; fi
    exit 0
fi
[ "$DRIFT" -eq 0 ] || warning "$DRIFT item(s) would change. Run macos/deploy-secrets.sh to apply."
problems=$((WARNED - DRIFT))
[ "$problems" -eq 0 ] || warning "$problems warning(s) that deploying will not fix; see above."
exit 1
