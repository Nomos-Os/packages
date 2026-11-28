# NomOS-Pakete

Paketquelle (pacman-Repo) für NomOS, eine Arch-basierte Distro mit niri und yami.
Enthält das Systempaket `nomos-base` sowie die Apps aus dem AUR, die NomOS mitbringt,
fertig gebaut und signiert.

## Einbinden

```bash
curl -fsSLO https://github.com/nomos-os/packages/raw/main/nomos.asc
sudo pacman-key --add nomos.asc
sudo pacman-key --lsign-key 725F2CC08F751AB93ADA2830B7639460FD216745
```

Dann in `/etc/pacman.conf`:

```ini
[nomos]
SigLevel = Required
Server = https://github.com/nomos-os/packages/releases/download/$arch
```

Der Fingerabdruck des Schlüssels „NomOS Packages“ lautet
`725F 2CC0 8F75 1AB9 3ADA  2830 B763 9460 FD21 6745`.

Danach `sudo pacman -S nomos-keyring` installieren. Ein späterer Schlüsselwechsel kommt dann
mit einem normalen Update.

## Wie gebaut wird

- `build.sh` baut in einem frischen Arch-Container:
  - jedes PKGBUILD in `pkg/`,
  - jede App aus den App-Listen in `lists/` mit der Quelle `aur` direkt aus dem AUR, samt der AUR-Pakete, von denen sie abhängt.
- Vorher prüft es, ob jede App der Listen noch in Arch oder im AUR existiert. Fehlt eine, scheitert der Bau sofort mit einer Meldung.
- Gebaut wird nur, was im Repo noch nicht in dieser Version liegt.
- Pakete und Datenbank werden signiert.
- `publish.sh` lädt das Ergebnis als Release `x86_64` hoch und entfernt veraltete Dateien.
- GitHub Actions führt beides täglich aus (`.github/workflows/build.yml`). Geht etwas schief, kommt eine E-Mail von GitHub.

Lokal testen geht ohne root mit Podman:

```bash
podman run --rm -v "$PWD":/src:ro -v "$PWD/out":/out -e OUT=/out -e ONLY="waterfox-bin" \
  docker.io/library/archlinux:base-devel /src/build.sh
```

Lizenz der eigenen Dateien: MIT. Die gebauten AUR-Pakete behalten ihre eigenen Lizenzen.
