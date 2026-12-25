#!/usr/bin/env bash
# Second half of the build: check the unsigned AUR packages from build.sh, build our own packages
# (pkg/), sign everything new and update the signed repo database.
#
# This is the only place that sees the signing key, so no code from the AUR may run here: packages
# from build.sh are only read and signed, never installed. Their build container counts as hostile,
# so a package from there must not carry the name of one of our own packages or of an Arch package,
# and must not claim to replace one. Our own packages are built before the key is loaded.
#
# Runs as root in a fresh Arch container (archlinux:base-devel). Env:
#   IN          what build.sh wrote: neu/*.pkg.tar.zst, wanted.txt, failed.txt (default ./out/aur)
#   DB          directory with nomos.db, nomos.files and their .sig of the published repo
#               (optional: without them the database starts empty)
#   OUT         new or empty directory for the result, read by publish.sh (default ./out/repo)
#   RESIGN      1: also sign all published packages again, after a key change (needs DB and REMOTE)
#   REMOTE      URL of the published repo, only for RESIGN
#   GPG_KEY     fingerprint of the signing key (optional: unsigned test)
#   GPG_SECRET, GPG_SECRET_NEU   armored secret keys to load; GPG_KEY picks the one that signs
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
in=$(realpath -m "${IN:-$here/out/aur}")
out=$(realpath -m "${OUT:-$here/out/repo}")
db="$out/nomos.db.tar.gz"
work=/home/builder/work
DB=${DB:+$(realpath -m "$DB")}
keys=$here/pkg/nomos-keyring/files/usr/share/pacman/keyrings
log() { echo "== $*"; }
die() { echo "!! $*" >&2; exit 1; }

# Keep the secret out of the environment of everything that runs before signing
secret=${GPG_SECRET:-}$'\n'${GPG_SECRET_NEU:-}
unset GPG_SECRET GPG_SECRET_NEU

mkdir -p "$out"
[ -z "$(ls -A "$out")" ] || die "$out is not empty"

log "container setup"
sed -i 's/^OPTIONS=(\(.*\)\bdebug\b/OPTIONS=(\1!debug/' /etc/makepkg.conf   # no -debug packages
grep -q '^\[multilib\]' /etc/pacman.conf ||
  printf '\n[multilib]\nInclude = /etc/pacman.d/mirrorlist\n' >> /etc/pacman.conf
pacman -Syu --noconfirm --needed base-devel
id builder >/dev/null 2>&1 || useradd -m builder   # no sudo here
install -d -o builder -g builder "$work" "$work/built"
pacman -Slq core extra multilib | sort -u > /tmp/arch-names

cmp -s "$here/nomos.asc" "$keys/nomos.gpg" || die "nomos.asc and the key in nomos-keyring differ"
# What a user's system trusts: our public keys and nothing else
trusted=$(mktemp -d); gpg --homedir "$trusted" --batch -q --import "$here/nomos.asc"
check_sig() { gpg --homedir "$trusted" --batch -q --verify "$1.sig" "$1" 2>/dev/null; }

log "repo database"
for d in db files; do
  if [ -n "${DB:-}" ] && [ -f "$DB/nomos.$d" ]; then
    check_sig "$DB/nomos.$d" || die "signature of nomos.$d is invalid"
    cp "$DB/nomos.$d" "$out/nomos.$d.tar.gz"
  else
    tar -czf "$out/nomos.$d.tar.gz" -T /dev/null   # first run: empty database
  fi
done
db_field() {  # one field of every package in the database, e.g. NAME
  { tar -xOzf "$db" --wildcards '*/desc' 2>/dev/null || true; } | awk -v k="%$1%" '$0 == k {getline; print}'
}
in_db() { tar -tzf "$db" | grep -xF "$1/" >/dev/null; }   # NAME-VERSION

log "eigene Pakete"
as_builder() { runuser -u builder -- env HOME=/home/builder "$@"; }
new=(); own=()
for p in "$here"/pkg/*/; do
  dir=$work/$(basename "$p")
  mkdir "$dir"; cp -r "$p/PKGBUILD" "$dir/"   # not the leftovers of local builds
  for f in "$p"files "$p"*.install; do if [ -e "$f" ]; then cp -r "$f" "$dir/"; fi; done
  chown -R builder:builder "$dir"
  info=$(cd "$dir" && as_builder makepkg --printsrcinfo)
  ver=$(awk -F' = ' '/^\tepoch = /{e=$2":"} /^\tpkgver = /{v=$2} /^\tpkgrel = /{r=$2} END{print e v "-" r}' <<< "$info")
  mapfile -t names < <(awk -F' = ' '/^pkgname = /{print $2}' <<< "$info")
  own+=("${names[@]}")
  if in_db "${names[0]}-$ver"; then log "${names[0]} $ver: aktuell"; continue; fi
  log "${names[0]}: baue $ver"
  # Most own packages only ship files. Build tools (rust for agentmeter) come from Arch, never from
  # [nomos] or the AUR; crates are pinned by checksum in Cargo.lock and run as builder, without the key.
  mapfile -t tools < <(awk -F' = ' '/^\tmakedepends = /{print $2}' <<< "$info")
  [ ${#tools[@]} -eq 0 ] || pacman -S --noconfirm --needed --asdeps "${tools[@]}"
  (cd "$dir" && as_builder PKGDEST="$work/built" makepkg --nodeps --noconfirm --force)
done
pkill -KILL -u builder || true   # nothing of a build may still run when the key arrives
for f in "$work"/built/*.pkg.tar.zst; do
  [ -f "$f" ] || continue
  mv "$f" "$out/"; new+=("$(basename "$f")")
done

log "checking AUR packages"
: > "$out/failed.txt"
[ ! -f "$in/failed.txt" ] || tr -cd 'A-Za-z0-9@._+\n-' < "$in/failed.txt" > "$out/failed.txt"
is_own() { printf '%s\n' "${own[@]}" | grep -xF -- "$1" >/dev/null; }
is_arch() { grep -qxF -- "$1" /tmp/arch-names; }
problem() {  # prints why a package from the AUR build must not be signed
  local f=$1 info n r
  [ -f "$f" ] && [ ! -L "$f" ] || { echo "not a regular file"; return; }
  [[ ${f##*/} =~ ^[A-Za-z0-9][A-Za-z0-9._-]*\.pkg\.tar\.zst$ ]] || { echo "invalid file name"; return; }
  [ ! -e "$out/${f##*/}" ] || { echo "file name already taken"; return; }
  info=$(bsdtar -xOqf "$f" .PKGINFO 2>/dev/null) || { echo "not readable"; return; }
  n=$(awk -F' = ' '$1 == "pkgname" {print $2}' <<< "$info")
  [[ $n =~ ^[a-z0-9@_+][a-z0-9@._+-]*$ ]] || { echo "invalid package name"; return; }
  if is_own "$n"; then echo "uses the name of our package $n"; return; fi
  if is_arch "$n"; then echo "uses the name of the Arch package $n"; return; fi
  while read -r r; do
    if is_own "$r" || is_arch "$r"; then echo "wants to replace $r"; return; fi
  done < <(awk -F' = ' '$1 == "replaces" {sub(/[<>=].*/, "", $2); print $2}' <<< "$info")
}
for f in "$in"/neu/*; do
  [ -e "$f" ] || [ -L "$f" ] || continue
  why=$(problem "$f")
  if [ -n "$why" ]; then
    log "ABGELEHNT $(basename "$f" | tr -cd 'A-Za-z0-9._-'): $why"
    basename "$f" | tr -cd 'A-Za-z0-9._\n-' >> "$out/failed.txt"; continue
  fi
  cp "$f" "$out/"; new+=("$(basename "$f")")
done

# The packages stay the same: their checksums are in the database, whose signature was checked above
if [ "${RESIGN:-}" = 1 ]; then
  log "downloading published packages for re-signing"
  [ -n "${GPG_KEY:-}" ] && [ -n "${REMOTE:-}" ] || die "RESIGN needs GPG_KEY and REMOTE"
  old=$(mktemp -d)
  paste -d' ' <(db_field SHA256SUM) <(db_field FILENAME) > "$old/list"
  while read -r sum f; do
    curl -fsSL --retry 3 -o "$old/$f" "$REMOTE/$f"
    sha256sum --quiet -c - <<< "$sum  $old/$f" || die "$f: checksum does not match the database"
  done < "$old/list"
fi

sign=()
if [ -n "${GPG_KEY:-}" ]; then
  log "loading the key"
  gpg --batch -q --import <<< "$secret"
  sign=(--sign --key "$GPG_KEY")
fi
unset secret

if [ "${RESIGN:-}" = 1 ]; then
  while read -r _ f; do gpg --batch --yes --detach-sign -u "$GPG_KEY" -o "$out/$f.sig" "$old/$f"; done < "$old/list"
fi
log "signieren: ${#new[@]} neue Pakete"
for f in "${new[@]}"; do
  if [ -n "${GPG_KEY:-}" ]; then gpg --batch --yes --detach-sign -u "$GPG_KEY" "$out/$f"; fi
  repo-add -q -R "${sign[@]}" "$db" "$out/$f"
done
# Drop packages that are no longer wanted; not after a failed app, whose packages were not listed
if [ -f "$in/wanted.txt" ] && [ ! -s "$out/failed.txt" ]; then
  while read -r n; do
    if is_own "$n" || grep -qxF -- "$n" "$in/wanted.txt"; then continue; fi
    log "entferne $n"; repo-remove -q "${sign[@]}" "$db" "$n"
  done < <(db_field NAME)
fi
if [ -n "${GPG_KEY:-}" ]; then   # also when nothing changed: the key may have
  for d in db files; do gpg --batch --yes --detach-sign -u "$GPG_KEY" "$out/nomos.$d.tar.gz"; done
fi

log "files to publish"
for d in db files; do   # GitHub cannot store symlinks: real files under the names pacman asks for
  cp --remove-destination "$out/nomos.$d.tar.gz" "$out/nomos.$d"
  if [ -n "${GPG_KEY:-}" ]; then cp --remove-destination "$out/nomos.$d.tar.gz.sig" "$out/nomos.$d.sig"; fi
done
# Sign with a key that users do not have yet, and no system could update any more
if [ -n "${GPG_KEY:-}" ]; then
  for f in "${new[@]}" nomos.db nomos.files; do
    check_sig "$out/$f" || die "$f: signature does not match the keys in nomos-keyring"
  done
fi
# assets.txt: everything the published repo must contain (publish.sh deletes the rest)
db_field FILENAME | awk '{print; print $0 ".sig"}' > "$out/assets.txt"
printf '%s\n' nomos.db nomos.db.sig nomos.files nomos.files.sig >> "$out/assets.txt"
[ -n "${GPG_KEY:-}" ] || sed -i '/\.sig$/d' "$out/assets.txt"
"$here/quellen.sh" "$out/nomos.db" > "$out/release.md"
log "fertig: $(db_field NAME | wc -l) Pakete im Repo, ${#new[@]} davon neu"
