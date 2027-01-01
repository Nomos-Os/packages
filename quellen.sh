#!/usr/bin/env bash
# Text of the release page: which packages the repo holds, their licence and where their source is.
#   ./quellen.sh nomos.db > release.md
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
url=https://github.com/Project-Sanguine/packages
cat <<EOF
pacman repository for NomOS. Setup: see the [README]($url#setup).

## Licences and source code

The programs come from the projects named below and keep their licences. NomOS does not modify them.
"Source" links to the source code, "Recipe" to the script the package was built with (for AUR packages
including all earlier versions). On an installed system the licence texts are usually in
\`/usr/share/licenses\`. If a link is dead or a source is missing, please [tell us]($url/issues) and we
will provide the matching source code.

| Package | Version | Licence | Source | Recipe |
| --- | --- | --- | --- | --- |
EOF
tar -xOzf "$1" --wildcards '*/desc' | awk -v own="$(cd "$here/pkg" && echo *)" -v url="$url" -v list="$here/lists/quellen.txt" '
  function cell(s) { gsub(/[|<>`\r]/, "", s); return s }
  function row(   v, src, how, rem) {
    if (name == "") return
    v = ver; sub(/^[0-9]+:/, "", v); sub(/-[^-]*$/, "", v)
    src = (base in from) ? from[base] : home; gsub(/\{ver\}/, v, src)
    how = (base in mine) ? url "/tree/main/pkg/" base : "https://aur.archlinux.org/cgit/aur.git/log/?h=" base
    if (src == "") src = how
    rem = (base in remark) ? " (" remark[base] ")" : ""
    gsub(/LicenseRef-|LICENSE-|\.txt/, "", lic)
    printf "| %s | %s | %s | [Source](%s)%s | [%s](%s) |\n", cell(name), cell(ver), cell(lic), cell(src), rem, (base in mine) ? "NomOS" : "AUR", how
  }
  BEGIN {
    n = split(own, o, " "); for (i = 1; i <= n; i++) mine[o[i]]
    while ((getline line < list) > 0) {
      if (line ~ /^#/ || line == "") continue
      if (match(line, /  # /)) { r = substr(line, RSTART + 4); line = substr(line, 1, RSTART - 1) } else r = ""
      split(line, p, /[ ]+/); from[p[1]] = p[2]; if (r != "") remark[p[1]] = r
    }
  }
  /^%.*%$/ { key = $0; if (key == "%FILENAME%") { row(); name = base = ver = lic = home = "" } next }
  $0 == "" { next }
  key == "%NAME%" { name = $0 }
  key == "%BASE%" { base = $0 }
  key == "%VERSION%" { ver = $0 }
  key == "%URL%" { home = $0 }
  key == "%LICENSE%" { lic = lic (lic == "" ? "" : ", ") $0 }
  END { row() }'
