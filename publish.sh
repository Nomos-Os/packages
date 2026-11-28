#!/usr/bin/env bash
# Publish the repo that build.sh wrote to $OUT as the GitHub release "x86_64" of this repository.
# New packages go up first and the database last, so pacman never sees a database that points
# at files that are not there yet. Files the database no longer lists are deleted afterwards.
# Needs gh with a token that may write releases (GH_TOKEN) and GITHUB_REPOSITORY (owner/name).
set -euo pipefail
cd "${OUT:-out}"
tag=x86_64 repo=$GITHUB_REPOSITORY
url="https://github.com/$repo/releases/download/$tag"

if ! gh release view "$tag" -R "$repo" >/dev/null 2>&1; then
  gh release create "$tag" -R "$repo" --title "NomOS-Pakete (x86_64)" --latest=false \
    --notes "pacman-Paketquelle. In /etc/pacman.conf: \`[nomos]\` und \`Server = $url\`"
fi
mapfile -t have < <(gh release view "$tag" -R "$repo" --json assets -q '.assets[].name')
is_published() { printf '%s\n' "${have[@]}" | grep -qxF "$1"; }

while read -r f; do
  case $f in nomos.db*|nomos.files*) continue ;; esac
  if [ -f "$f" ] && ! is_published "$f"; then echo "hoch: $f"; gh release upload "$tag" -R "$repo" "$f"; fi
done < assets.txt
db=(); for f in nomos.db nomos.db.sig nomos.files nomos.files.sig; do [ -f "$f" ] && db+=("$f"); done
gh release upload "$tag" -R "$repo" --clobber "${db[@]}"
for a in "${have[@]}"; do
  grep -qxF "$a" assets.txt || { echo "weg: $a"; gh release delete-asset "$tag" "$a" -R "$repo" -y; }
done
echo "veröffentlicht: $url"
