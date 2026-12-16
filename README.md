# NomOS-Pakete

Paketquelle (pacman-Repo) für NomOS, eine Arch-basierte Distro mit niri und yami.
Enthält das Systempaket `nomos-base` sowie die Apps aus dem AUR, die NomOS mitbringt,
fertig gebaut und signiert.

## Einbinden

```bash
curl -fsSLO https://github.com/nomos-os/packages/raw/main/nomos.asc
sudo pacman-key --add nomos.asc
sudo pacman-key --lsign-key 725F2CC08F751AB93ADA2830B7639460FD216745
sudo pacman-key --lsign-key BA2989BBD75F91AC0B849464DAA3768F05B61E7B
```

Dann in `/etc/pacman.conf`:

```ini
[nomos]
SigLevel = Required
Server = https://github.com/nomos-os/packages/releases/download/$arch
```

Danach `sudo pacman -S nomos-keyring` installieren. Ein Schlüsselwechsel kommt dann mit einem
normalen Update.

Die Fingerabdrücke der Schlüssel „NomOS Packages“:

| Schlüssel | Fingerabdruck |
| --- | --- |
| bisher | `725F 2CC0 8F75 1AB9 3ADA  2830 B763 9460 FD21 6745` |
| neu, ab Dezember 2026 | `BA29 89BB D75F 91AC 0B84  9464 DAA3 768F 05B6 1E7B` |

Der Wechsel läuft gerade. Bis er fertig ist, gelten beide. Vom neuen Schlüssel liegt beim Bauen nur ein
Unterschlüssel zum Signieren, der Hauptschlüssel liegt nicht auf GitHub.

## Wie gebaut wird

Bauanleitungen aus dem AUR sind fremder Code. Deshalb laufen drei Schritte auf drei getrennten
Maschinen (`.github/workflows/build.yml`), täglich und bei jeder Änderung:

1. **Bauen** (`build.sh`), ohne Schlüssel und ohne Schreibrechte. Es baut jede App aus `lists/` mit der
   Quelle `aur`, samt der AUR-Pakete, von denen sie abhängt. Gebaut wird nur, was im Repo noch nicht in
   dieser Version liegt. Gibt es eine App der Listen nicht mehr, scheitert der Bau sofort mit einer Meldung.
2. **Signieren** (`sign.sh`), nur hier liegt der Schlüssel. Die Pakete aus Schritt 1 werden geprüft und
   signiert, aber nicht ausgeführt. Abgelehnt wird, was sich als NomOS- oder Arch-Paket ausgibt. Die eigenen
   Pakete aus `pkg/` entstehen ebenfalls hier, bevor der Schlüssel geladen wird.
3. **Veröffentlichen** (`publish.sh`), mit Schreibrechten, aber ohne Schlüssel. Es lädt das Ergebnis als
   Release `x86_64` hoch und entfernt veraltete Dateien.

Das schützt den Schlüssel. Es prüft nicht, ob ein Programm aus dem AUR selbst gutartig ist.

Lokal testen geht ohne root mit Podman, das Ergebnis ist dann unsigniert:

```bash
run() { podman run --rm -v "$PWD":/src:ro -v "$PWD/out":/out "$@"; }
img=docker.io/library/archlinux:base-devel
run -e OUT=/out/aur -e ONLY="waterfox-bin" $img /src/build.sh
run -e IN=/out/aur -e OUT=/out/repo $img /src/sign.sh
```

## Lizenzen und Quellcode

Die eigenen Dateien stehen unter der MIT-Lizenz. Ausnahme sind die angepassten Schriften NomOS Saira und
NomOS Martian Mono in `nomos-base`: Sie stehen wie ihre Originale unter der SIL Open Font License 1.1. Die Programme behalten ihre eigenen Lizenzen. Welche das
sind und wo der Quellcode liegt, steht für jedes Paket auf der
[Release-Seite](https://github.com/Nomos-Os/packages/releases/tag/x86_64). Die Liste entsteht bei jedem Bau
neu aus der Paketdatenbank und `lists/quellen.txt`.

## Sicherheitslücken

Bitte vertraulich melden, siehe [SECURITY.md](SECURITY.md).
