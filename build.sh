#!/usr/bin/env bash
# Build the AUR part of the NomOS package repository: every AUR app in the app lists (lists/*.txt,
# source "aur"), plus the AUR packages that these apps and our own packages depend on. First it
# checks that every app in the lists still exists in Arch or the AUR, so a broken list fails the
# build early. Only packages whose version is not in the repo yet get built, so a run without
# upstream changes is quick.
#
# PKGBUILDs from the AUR are other people's code and can become root in this container. So nothing
# here may be worth stealing or be trusted later: no signing key, no write token. The packages come
# out unsigned; sign.sh checks and signs them in another container and builds our own packages there.
#
# Runs as root in a throwaway Arch container (archlinux:base-devel), locally or in CI. Env:
#   DB       directory with nomos.db, nomos.files and their .sig of the published repo
#            (optional: without them everything gets built)
#   OUT      result: neu/*.pkg.tar.zst, wanted.txt (names the repo should keep), failed.txt
#            (default ./out/aur)
#   REMOTE   URL of the published repo, so packages not rebuilt now can still serve as build
#            dependencies (optional)
#   ONLY     space separated subset of the AUR apps to build, for quick local tests (optional)
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
out=$(realpath -m "${OUT:-$here/out/aur}")
work=/home/builder/work
DB=${DB:+$(realpath -m "$DB")}
repo=/var/lib/nomos-repo   # local repo of this run: the published database plus what gets built now
db="$repo/nomos.db.tar.gz"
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
rm -rf "${out:?}/neu"; mkdir -p "$out/neu" "$repo"; rm -f "$out/wanted.txt" "$out/failed.txt"
pacman-key --init
pacman-key --add "$here/nomos.asc"
cut -d: -f1 "$here/pkg/nomos-keyring/files/usr/share/pacman/keyrings/nomos-trusted" |
  while read -r k; do pacman-key --lsign-key "$k"; done
for d in db files; do   # the published database is a plain file, repo-add wants .tar.gz
  if [ -n "${DB:-}" ] && [ -f "$DB/nomos.$d" ]; then
    pacman-key --verify "$DB/nomos.$d.sig" "$DB/nomos.$d" || die "Signatur von nomos.$d ist ungültig"
    cp "$DB/nomos.$d" "$repo/nomos.$d.tar.gz"
  else
    tar -czf "$repo/nomos.$d.tar.gz" -T /dev/null   # first run: empty database
  fi
  ln -sfn "nomos.$d.tar.gz" "$repo/nomos.$d"
done
# Packages built in this run exist only in $repo, the others only on $REMOTE. As a plain Server,
# $repo is dropped after three misses in one transaction ("too many errors from disk") and a
# package built minutes ago is then looked for on $REMOTE (404). A CacheServer is never dropped
# for misses and is tried first; the Server line is still needed for the database.
# Optional: fresh packages are unsigned here. Published ones are still checked, against their
# signature and against the checksum in the database verified above.
{ echo; echo "[nomos]"; echo "SigLevel = Optional"; echo "CacheServer = file://$repo"; echo "Server = file://$repo"
  if [ -n "${REMOTE:-}" ]; then echo "Server = $REMOTE"; fi; } >> /etc/pacman.conf
pacman -Sy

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
  (cd "$dir" && sudo -u builder env PKGDEST="$work/built" makepkg --syncdeps --rmdeps --noconfirm --force)
  rm -rf "$dir/src" "$dir/pkg"; pacman -Scc --noconfirm >/dev/null
  for f in "$work"/built/*.pkg.tar.zst; do
    # GitHub renames release files with characters like ':' (epoch) or '+', so pacman would
    # not find them. The name inside the repo database is what pacman downloads.
    n=$(basename "$f" | tr -c 'A-Za-z0-9._\n-' '.')
    mv "$f" "$repo/$n"
    cp "$repo/$n" "$out/neu/$n"
    repo-add -q -R "$db" "$repo/$n"
  done
  pacman -Sy
}

build_aur() {  # AUR package base, its AUR dependencies first
  local base=$1 dir=$work/$1
  ! grep -qxF "$base" "$seen" || return 0
  echo "$base" >> "$seen"
  [ -d "$dir" ] || sudo -u builder git clone -q --depth 1 "https://aur.archlinux.org/$base.git" "$dir"
  [ -f "$dir/PKGBUILD" ] || die "AUR-Paket $base gibt es nicht"
  build_dir "$dir"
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
done < <(awk '!/^#/ && NF {print $1, $2}' "$here"/lists/apps-*.txt)
# Every app we hand out needs a line that says where its source code is (licences, see README)
while read -r p; do
  grep -q "^$p " "$here/lists/quellen.txt" || bad+=("$p (fehlt in lists/quellen.txt)")
done < <(awk '!/^#/ && $2 == "aur" {print $1}' "$here"/lists/apps-*.txt)
[ ${#bad[@]} -eq 0 ] || die "App-Listen kaputt: ${bad[*]}"
log "app-listen ok: $(awk '!/^#/ && NF' "$here"/lists/apps-*.txt | wc -l) Apps"

mapfile -t list < <(awk '!/^#/ && $2 == "aur" {print $1}' "$here"/lists/apps-*.txt)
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
log "AUR-Abhängigkeiten der eigenen Pakete"   # nomos-base: limine hooks
for p in "$here"/pkg/*/; do
  name=$(basename "$p")
  rm -rf "${work:?}/$name"; cp -r "$p" "$work/$name"; chown -R builder:builder "$work/$name"
  (cd "$work/$name" && sudo -u builder makepkg --printsrcinfo > .SRCINFO)
  aur_deps "$work/$name"
done

# Only a full run knows every package the repo should keep; without this file nothing is removed
if [ -z "${ONLY:-}" ]; then sort -u "$wanted" > "$out/wanted.txt"; fi
: > "$out/failed.txt"
if [ ${#failed[@]} -gt 0 ]; then
  printf '%s\n' "${failed[@]}" > "$out/failed.txt"
  log "nicht gebaut (alte Version bleibt): ${failed[*]}"
fi
log "fertig: $(find "$out/neu" -name '*.pkg.tar.zst' | wc -l) neue Pakete in $out/neu"
