#!/usr/bin/env bash
# Text of the release page: which packages the repo holds, their licence and where their source is.
#   ./quellen.sh nomos.db > release.md
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
url=https://github.com/Nomos-Os/packages
cat <<EOF
pacman-Paketquelle für NomOS. Einbinden: siehe [README]($url#einbinden).

## Lizenzen und Quellcode

Die Programme stammen von den genannten Projekten und behalten deren Lizenz. NomOS verändert sie nicht.
Die Spalte „Quellcode“ führt zum Quellcode, „Bauanleitung“ zu dem Skript, mit dem das Paket entstanden ist
(bei Paketen aus dem AUR samt aller früheren Fassungen). Die Lizenztexte liegen auf dem installierten System
meist unter \`/usr/share/licenses\`. Ist ein Link tot oder fehlt eine Quelle, bitte [melden]($url/issues). Wir
besorgen dann den passenden Quellcode.

| Paket | Version | Lizenz | Quellcode | Bauanleitung |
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
    printf "| %s | %s | %s | [Quellcode](%s)%s | [%s](%s) |\n", cell(name), cell(ver), cell(lic), cell(src), rem, (base in mine) ? "NomOS" : "AUR", how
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
