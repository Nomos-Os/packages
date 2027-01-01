# NomOS packages

pacman repository for NomOS, an Arch-based distribution with niri and yami.
It holds the system package `nomos-base`, NomOS's own tools and the AUR apps that NomOS ships, built and
signed.

## Setup

```bash
curl -fsSLO https://github.com/Project-Sanguine/packages/raw/main/nomos.asc
sudo pacman-key --add nomos.asc
sudo pacman-key --lsign-key BA2989BBD75F91AC0B849464DAA3768F05B61E7B
```

Then add to `/etc/pacman.conf`:

```ini
[nomos]
SigLevel = Required
Server = https://github.com/Project-Sanguine/packages/releases/download/$arch
```

Then install `sudo pacman -S nomos-keyring`. A future key change then arrives with a normal update.

Fingerprint of the key "NomOS Packages":

`BA29 89BB D75F 91AC 0B84  9464 DAA3 768F 05B6 1E7B`

The build machines only hold a signing subkey; the primary key is not on GitHub.

Until December 2026 a different key was used: `725F 2CC0 8F75 1AB9 3ADA  2830 B763 9460 FD21 6745`.
`nomos-keyring` revokes it from version 20261217 on. If an older system now rejects this repository,
import the new key with the commands above.

## How packages are built

Build recipes from the AUR are third-party code. That is why three steps run on three separate
machines (`.github/workflows/build.yml`), daily and on every change:

1. **Build** (`build.sh`), without a key and without write access. It builds every app from `lists/`
   whose source is `aur`, including the AUR packages it depends on. Only what is not yet in the
   repository in this version gets built. If an app from the lists no longer exists, the build stops
   right away with a message.
2. **Sign** (`sign.sh`), the only place that holds the key. The packages from step 1 are checked and
   signed, but never run. Anything posing as a NomOS or Arch package is rejected. The own packages from
   `pkg/` are built here too, before the key is loaded. Tools written in Rust (`agentmeter`, two patched programs of yami) are compiled
   in this step, with the compiler from Arch and the exact library versions from their `Cargo.lock`.
3. **Publish** (`publish.sh`), with write access but without the key. It uploads the result as the
   release `x86_64` and removes outdated files.

This protects the key. It does not check whether an AUR program itself is benign.

Testing locally works without root using Podman; the result is unsigned then:

```bash
run() { podman run --rm -v "$PWD":/src:ro -v "$PWD/out":/out "$@"; }
img=docker.io/library/archlinux:base-devel
run -e OUT=/out/aur -e ONLY="waterfox-bin" $img /src/build.sh
run -e IN=/out/aur -e OUT=/out/repo $img /src/sign.sh
```

## Licences and source code

The files of this repository are under the MIT licence. The exception is the adapted font NomOS Kontor
in `nomos-base`, built from TeX Gyre Heros: like the original it is under the GUST Font License. The
packaged programs keep their own licences. Which ones, and where their source code lives, is listed per
package on the [release page](https://github.com/Project-Sanguine/packages/releases/tag/x86_64). The list is
regenerated on every build from the package database and `lists/quellen.txt`.

## Security issues

Please report them privately, see [SECURITY.md](SECURITY.md).
