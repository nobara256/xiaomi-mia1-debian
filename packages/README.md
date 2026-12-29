# Our own packages

Programs that Debian does not have in the version, or with the changes, that we need. The `packages` workflow builds them
on GitHub as normal Debian packages. All of them are part of the root filesystem.

| Package | Version | Why not Debian's |
|---|---|---|
| `pipewire` | PipeWire 1.6.12 and WirePlumber 0.5.21 | receives LDAC over Bluetooth |
| `bluez` | BlueZ 5.88 | newer than Debian 13's 5.82 |

They have the same names as Debian's packages, and are updates to them. `-nobara` at the end of the version shows that a package
is ours: `apt list --installed | grep nobara`. Nothing in them is only for the Mi A1: they work on any arm64 board with Debian 13.

Debian's updates never replace them. The build puts the epoch `9:` in front of the version, as in `9:5.88-1-nobara`, and Debian
compares that first. It is not in the file name. On the images, `/etc/apt/preferences.d/keep-our-packages` also stops `apt` from
removing ours for a package that needs Debian's. On another board, copy that file yourself.

> [!WARNING]
> This also means that **Debian's security updates never reach them**. Watch for new versions of BlueZ and PipeWire.

## Build

**Actions → packages → Run workflow**

| Field `packages` | What it builds |
|---|---|
| empty | the packages whose version is not in the store yet |
| `bluez`, or `bluez pipewire` | only these, also if the store has them |
| `all` | everything |

The store is the release `packages` of this repository. It has the latest build of each package (and all releases of the kernel), and the `images`
workflow takes them from there. A package goes into the store as soon as it is finished.

The second field, `devel`, is for test builds: the number 1 makes version `1.6.12-2-nobara~devel1`. Test builds do not go into the
store, get them from the run's page.

## Install on a running board

```bash
sudo apt install ./bluez_5.88-1-nobara_arm64.deb ./pipewire_1.6.12-1-nobara_arm64.deb
```

Bluetooth pairings and changed settings stay. An older version of ours: add `--allow-downgrades`.

Back to Debian's:

```bash
sudo rm -f /etc/apt/preferences.d/keep-our-packages
sudo apt install --allow-downgrades bluez/trixie
sudo apt install --allow-downgrades pipewire/trixie pipewire-audio wireplumber
```

Debian splits PipeWire into several packages. Ours replaces them, and a few of their files stay behind. If you delete these
with `apt purge`, Debian also turns off parts of ours. Turn them on again afterwards:

```bash
sudo systemctl --global enable pipewire.socket pipewire pipewire-pulse.socket pipewire-pulse wireplumber
```

## Add a package

Every directory here with a file `BUILD` is a package:

```
packages/NAME/
├── BUILD                      the recipe
├── package/                   scripts for installing and removing (optional)
├── patches/SOURCE/*.patch     our changes to a source (optional)
└── files/                     files that are copied to / as they are (optional)
```

If Debian has a package with this name, or with a name in `replaces`, add it to `[blocked]` in
[debian/packages-list](../debian/packages-list). The images build stops if you forget it.

**`BUILD`** is a shell script. It sets:

| Name | What it is |
|---|---|
| `version` | the project's version, `-`, and our own number. Raise that number for every change of ours: `1.6.12-2`. The build adds `9:` and `-nobara` |
| `description` | one line |
| `sources` | one line for each: name, repository, full commit id |
| `licenses` | the license files, with the name of the source in front |
| `build_needs` | Debian packages for compiling. One that is in this directory too, such as `pipewire`, is built first |
| `needs` | packages that it needs on the board. Leave out libraries, they are found automatically |
| `replaces` | Debian's packages that it takes the place of |
| `build()` | compiles it and installs it into `$package_dir`. Starts in the directory with the sources |
| `check()` | tests the result (optional). `check_version "$project_version" PROGRAM --version` stops the build if the program has another version than the package |

`NAME`, the name of the directory, is the name of the package. If Debian has the same program, use Debian's name. The file is
always called `NAME_VERSION-nobara_arm64.deb`, such as `pipewire_1.6.12-1-nobara_arm64.deb`, or
`pipewire_1.6.12-1-nobara~devel1_arm64.deb` for a test build. The build stops if that is not what is inside, or if a program in it
is not for arm64.

**`package/`** has shell scripts that Debian runs as root, on the board and also while the root filesystem is built, where no
services run. A package that only has files needs none. They start with `#!/bin/sh` and `set -e`, and the build adds them by
their names:

| Script | When it runs | `$1`, and what to use it for |
|---|---|---|
| `preinst` | before the files are unpacked | `install` or `upgrade`. To stop if something is missing |
| `postinst` | when all files are there | `configure`. To turn on and start services. `$2` is the version from before: empty if there was none, without `-nobara` if it was Debian's |
| `prerm` | before the files are deleted | `remove` or `upgrade`. To stop services |
| `postrm` | after the files are deleted | `remove`, `upgrade` or `purge`. To clean up what `postinst` made, only with `purge` |

What our packages have, and why:

| Package | Scripts |
|---|---|
| `bluez` | `postinst` starts the service, `prerm` stops it, `postrm` tells systemd that it is gone and cleans up |
| `pipewire` | `postinst` makes the group `pipewire` and turns on sound for all users, `postrm` cleans up. No `prerm`: sound belongs to the users' sessions, and stops when they end |

Do not undo `systemctl enable` when a package is only removed. The next version, ours or Debian's, would then think that you
turned the service off, and not start it.

A version between two releases of a project: `1.6.12.0+git20261229.abc1234-1`. Debian sorts it after our 1.6.12 and before
1.6.13. The `.0` is needed for that.
