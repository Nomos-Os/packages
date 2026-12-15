#!/usr/bin/env bash
# Build the NomOS package repository: every PKGBUILD in pkg/ and every AUR app in the app lists
# (lists/*.txt, source "aur"), plus the AUR packages they depend on. First it checks that every
# app in the lists still exists in Arch or the AUR, so a broken list fails the build early. Packages and database are signed. Only packages whose
# version is not in the repo yet get built, so a run without upstream changes is quick.
#
# Runs as root in a throwaway Arch container (archlinux:base-devel), locally or in CI. Env:
#   OUT      repo directory; may hold nomos.db and nomos.files of the last run (default ./out)
#   REMOTE   URL of the published repo, so packages not rebuilt now can still serve as build
#            dependencies (optional)
#   GPG_KEY  signing key id; its secret key must be in root's keyring (optional: unsigned test)
#   ONLY     space separated subset of the AUR apps to build, for quick local tests (optional)
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
out=$(realpath -m "${OUT:-$here/out}")
db="$out/nomos.db.tar.gz"
work=/home/builder/work
log() { echo "== $*"; }
die() { echo "!! $*" >&2; exit 1; }

log "container setup"
sed -i 's/^OPTIONS=(\(.*\)\bdebug\b/OPTIONS=(\1!debug/' /etc/makepkg.conf   # no -debug packages
echo "MAKEFLAGS=-j$(nproc)" >> /etc/makepkg.conf
# Steam (bloat list) lives in multilib, which the container image does not list at all
grep -q '^\[multilib\]' /etc/pacman.conf ||
  printf '\n[multilib]\nInclude = /etc/pacman.d/mirrorlist\n' >> /etc/pacman.conf
pacman -Syu --noconfirm --needed base-devel git jq
id builder >/dev/null 2>&1 || useradd -m builder
echo 'builder ALL=(ALL) NOPASSWD: /usr/bin/pacman' > /etc/sudoers.d/builder
install -d -o builder -g builder "$work" "$work/built"
# Some PKGBUILDs query api.github.com (theia-electron), which allows few anonymous requests per
# runner IP. A curl in front of /usr/bin/curl adds GH_TOKEN to those requests only. In CI that is
# the build job's read-only token, so AUR code that reads it cannot change anything.
if [ -n "${GH_TOKEN:-}" ]; then
  install -m 400 -o builder -g builder /dev/null /home/builder/.github-token
  printf '%s' "$GH_TOKEN" > /home/builder/.github-token
  cat > /usr/local/bin/curl <<'EOF'
#!/bin/sh
for a in "$@"; do
  case $a in https://api.github.com/*)
    [ -r /home/builder/.github-token ] &&
      exec /usr/bin/curl -H "Authorization: Bearer $(cat /home/builder/.github-token)" "$@" ;;
  esac
done
exec /usr/bin/curl "$@"
EOF
  chmod 755 /usr/local/bin/curl
fi
cp /etc/pacman.conf /etc/pacman-official.conf   # official repos only, to tell AUR deps apart

log "repo database"
mkdir -p "$out"
for d in db files; do   # a published (downloaded) database is a plain file, repo-add wants .tar.gz
  for s in "" .sig; do
    f=$out/nomos.$d$s
    if [ -f "$f" ] && [ ! -L "$f" ]; then mv "$f" "$out/nomos.$d.tar.gz$s"; fi
  done
  if [ ! -f "$out/nomos.$d.tar.gz" ]; then   # first run: empty database
    tar -czf "$out/nomos.$d.tar.gz" -T /dev/null
    if [ -n "${GPG_KEY:-}" ]; then gpg --batch --yes --detach-sign -u "$GPG_KEY" "$out/nomos.$d.tar.gz"; fi
  fi
  ln -sfn "nomos.$d.tar.gz" "$out/nomos.$d"
  if [ -f "$out/nomos.$d.tar.gz.sig" ]; then ln -sfn "nomos.$d.tar.gz.sig" "$out/nomos.$d.sig"; fi
done
siglevel="Optional TrustAll"
if [ -n "${GPG_KEY:-}" ]; then   # pacman checks our signatures like a user's system would
  siglevel=Required
  pacman-key --init
  gpg --batch --armor --export "$GPG_KEY" | pacman-key --add -
  pacman-key --lsign-key "$GPG_KEY"
fi
# Packages built in this run exist only in $out, the others only on $REMOTE. As a plain Server,
# $out is dropped after three misses in one transaction ("too many errors from disk") and a
# package built minutes ago is then looked for on $REMOTE (404). A CacheServer is never dropped
# for misses and is tried first; the Server line is still needed for the database.
{ echo; echo "[nomos]"; echo "SigLevel = $siglevel"; echo "CacheServer = file://$out"; echo "Server = file://$out"
  if [ -n "${REMOTE:-}" ]; then echo "Server = $REMOTE"; fi; } >> /etc/pacman.conf
pacman -Sy

sign=(); [ -n "${GPG_KEY:-}" ] && sign=(--sign --key "$GPG_KEY")
declare -A own=()
# Package bases already visited and package names the repo should keep. Files, not arrays, because
# every app is built in a subshell (see below).
seen=$work/seen wanted=$work/wanted; : > "$seen"; : > "$wanted"
for p in "$here"/pkg/*/; do own[$(basename "$p")]=1; done

in_repo() { pacman -Sl nomos | awk -v p="$1" '$2 == p {print $3}'; }
official() { pacman --config /etc/pacman-official.conf -Sddp "$1" >/dev/null 2>&1; }
deps() {  # all (make/check)depends of a .SRCINFO, without version constraints
  awk -F' = ' '/^\t(make|check)?depends(_x86_64)? = / {sub(/[<>=].*/, "", $2); print $2}' "$1" | sort -u
}
aur_base() {  # AUR package base that provides a dependency name
  local b
  b=$(curl -gfsS "https://aur.archlinux.org/rpc/v5/info?arg[]=$1" | jq -r '.results[0].PackageBase // empty')
  [ -n "$b" ] || b=$(curl -gfsS "https://aur.archlinux.org/rpc/v5/search/$1?by=provides" | jq -r '.results[0].PackageBase // empty')
  echo "$b"
}

aur_deps() {  # build the AUR packages a PKGBUILD directory depends on
  local d b
  while read -r d; do
    official "$d" && continue
    [ -z "${own[$d]:-}" ] || continue   # our own packages are built separately
    b=$(aur_base "$d"); [ -n "$b" ] || die "$1 braucht $d: weder in Arch noch im AUR"
    build_aur "$b"
  done < <(deps "$1/.SRCINFO")
}

build_dir() {  # build one PKGBUILD directory (owned by builder) unless its version is in the repo
  local dir=$1 names ver n f
  (cd "$dir" && sudo -u builder makepkg --printsrcinfo > .SRCINFO)
  aur_deps "$dir"
  ver=$(awk -F' = ' '/^\tepoch = /{e=$2":"} /^\tpkgver = /{v=$2} /^\tpkgrel = /{r=$2} END{print e v "-" r}' "$dir/.SRCINFO")
  mapfile -t names < <(awk -F' = ' '/^pkgname = /{print $2}' "$dir/.SRCINFO")
  printf '%s\n' "${names[@]}" >> "$wanted"
  if [ "$(in_repo "${names[0]}")" = "$ver" ]; then log "${names[0]} $ver: aktuell"; return; fi
  log "${names[0]}: baue $ver (im Repo: $(in_repo "${names[0]}"))"
  # Source signatures (validpgpkeys): use keys shipped with the PKGBUILD, else a keyserver.
  for f in "$dir"/keys/pgp/*.asc; do
    if [ -f "$f" ]; then sudo -u builder gpg --batch --import "$f"; fi
  done
  awk -F' = ' '/^\tvalidpgpkeys = /{print $2}' "$dir/.SRCINFO" | while read -r k; do
    sudo -u builder gpg --batch --list-keys "$k" >/dev/null 2>&1 ||
      sudo -u builder gpg --batch --keyserver hkps://keyserver.ubuntu.com --recv-keys "$k" || true
  done
  # --rmdeps keeps the container clean between builds (CI disk space, no conflicting deps).
  # Own packages only ship files and need no dependencies to build (MKFLAGS=--nodeps).
  (cd "$dir" && sudo -u builder env PKGDEST="$work/built" makepkg ${MKFLAGS:---syncdeps --rmdeps} --noconfirm --force)
  rm -rf "$dir/src" "$dir/pkg"; pacman -Scc --noconfirm >/dev/null
  for f in "$work"/built/*.pkg.tar.zst; do
    # GitHub renames release files with characters like ':' (epoch) or '+', so pacman would
    # not find them. The name inside the repo database is what pacman downloads.
    n=$(basename "$f" | tr -c 'A-Za-z0-9._\n-' '.')
    mv "$f" "$out/$n"
    if [ -n "${GPG_KEY:-}" ]; then gpg --batch --yes --detach-sign -u "$GPG_KEY" "$out/$n"; fi
    repo-add -q -R "${sign[@]}" "$db" "$out/$n"
  done
  pacman -Sy
}

build_aur() {  # AUR package base, its AUR dependencies first
  local base=$1 dir=$work/$1
  ! grep -qxF "$base" "$seen" || return 0
  echo "$base" >> "$seen"
  [ -d "$dir" ] || sudo -u builder git clone -q --depth 1 "https://aur.archlinux.org/$base.git" "$dir"
  [ -f "$dir/PKGBUILD" ] || die "AUR-Paket $base gibt es nicht"
  # Empty MKFLAGS: an own package (MKFLAGS=--nodeps) must not pass that on to its AUR dependencies,
  # which do need their makedepends (limine-mkinitcpio-hook: gradle).
  MKFLAGS= build_dir "$dir"
}

log "app-listen und schlüssel prüfen"
cmp -s "$here/nomos.asc" "$here/pkg/nomos-keyring/files/usr/share/pacman/keyrings/nomos.gpg" ||
  die "nomos.asc und der Schlüssel in nomos-keyring sind verschieden"
bad=()
while read -r p src; do
  case $src in
    repo) official "$p" || bad+=("$p (nicht in Arch)") ;;
    aur)  [ -n "$(aur_base "$p")" ] || bad+=("$p (nicht im AUR)") ;;
    *)    bad+=("$p (Quelle '$src' unbekannt)") ;;
  esac
done < <(awk '!/^#/ && NF {print $1, $2}' "$here"/lists/*.txt)
[ ${#bad[@]} -eq 0 ] || die "App-Listen kaputt: ${bad[*]}"
log "app-listen ok: $(awk '!/^#/ && NF' "$here"/lists/*.txt | wc -l) Apps"

mapfile -t list < <(awk '!/^#/ && $2 == "aur" {print $1}' "$here"/lists/*.txt)
[ -z "${ONLY:-}" ] || read -ra list <<< "$ONLY"
# One broken AUR app (upstream bug, rate-limited download) must not hold back the whole repo:
# it is skipped and its last published version stays. The run still ends red (failed.txt).
# set -e only works inside the subshell when the subshell is not itself a condition.
failed=()
for a in "${list[@]}"; do
  b=$(aur_base "$a"); [ -n "$b" ] || die "$a nicht im AUR"
  set +e; (set -e; build_aur "$b"); rc=$?; set -e
  if [ $rc -ne 0 ]; then
    log "$a: Bau fehlgeschlagen, alte Version bleibt"; failed+=("$a")
    rm -f "$work"/built/*; pacman -Sy
  fi
done
for p in "$here"/pkg/*/; do   # own packages last: they may depend on AUR ones (nomos-base: limine hooks)
  name=$(basename "$p"); echo "$name" >> "$seen"
  rm -rf "${work:?}/$name"; cp -r "$p" "$work/$name"
  rm -rf "$work/$name"/{src,pkg} "$work/$name"/*.pkg.tar.*   # leftovers of local builds
  chown -R builder:builder "$work/$name"
  MKFLAGS=--nodeps build_dir "$work/$name"
done

# Drop packages that are no longer wanted; not after a failed app, whose packages were not listed
if [ -z "${ONLY:-}" ] && [ ${#failed[@]} -eq 0 ]; then
  for n in $(pacman -Sl nomos | awk '{print $2}'); do
    grep -qxF "$n" "$wanted" && continue
    log "entferne $n"; repo-remove -q "${sign[@]}" "$db" "$n"
  done
fi

log "dateien für die Veröffentlichung"
for d in db files; do   # GitHub cannot store symlinks: real copies under the names pacman asks for
  cp --remove-destination "$out/nomos.$d.tar.gz" "$out/nomos.$d"
  if [ -f "$out/nomos.$d.tar.gz.sig" ]; then cp --remove-destination "$out/nomos.$d.tar.gz.sig" "$out/nomos.$d.sig"; fi
done
# assets.txt: everything the published repo must contain (publish.sh deletes the rest)
{ tar -xOzf "$db" --wildcards '*/desc' 2>/dev/null || true; } | awk '/^%FILENAME%$/{getline; print; print $0 ".sig"}' > "$out/assets.txt"
printf '%s\n' nomos.db nomos.db.sig nomos.files nomos.files.sig >> "$out/assets.txt"
[ -n "${GPG_KEY:-}" ] || sed -i '/\.sig$/d' "$out/assets.txt"
pacman -Sl nomos
log "fertig: $(pacman -Sl nomos | wc -l) Pakete in $out"
rm -f "$out/failed.txt"
if [ ${#failed[@]} -gt 0 ]; then
  printf '%s\n' "${failed[@]}" > "$out/failed.txt"
  log "nicht gebaut (alte Version bleibt): ${failed[*]}"
fi
