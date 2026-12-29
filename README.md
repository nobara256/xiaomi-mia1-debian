# Debian on the Xiaomi Mi A1

Kernel, bootloader and Debian root filesystem for a bare Xiaomi Mi A1 main board (tissot, Snapdragon 625 / MSM8953),
without a screen.

Work in progress: a clean rewrite of the Mi A1 parts of
[msm8916-debian](https://github.com/nobara256/msm8916-debian), added one by one.

## Kernel

Linux 7.3.10 for the MSM8953, with our device tree, configuration and patches. The workflow `kernel` builds it on GitHub
with `scripts/build-kernel.sh`: **Actions → kernel → Run workflow**. The result is a Debian package.

| | Release | Test kernel |
|---|---|---|
| Field `devel` | empty | a number, such as 1 |
| Package | `mia1-kernel-7.3.10-1` | `mia1-kernel-7.3.10-1-devel1` |
| `uname -r` | `7.3.10-1-mia1` | `7.3.10-1-mia1-devel1` |
| Where to get it | the release `packages` of this repository, older ones stay there | the run's page |
| When installed | becomes the default | the old default stays |

Every kernel is a package of its own, so installing one never removes another. Before a new release, raise
`kernel_revision` in `scripts/build-kernel.sh`.

```bash
sudo apt install ./mia1-kernel-7.3.10-1-devel1_*.deb
sudo mia1-boot list                            # which kernels are there, and which one starts
sudo mia1-boot default 7.3.10-1-mia1-devel1    # start this one from now on
sudo apt remove mia1-kernel-7.3.10-1-devel1    # not possible for the default or running one
```

> [!WARNING]
> The bootloader has no menu and does not fall back to another kernel. If the default one does not start, `/boot` has to be
> repaired over fastboot or EDL. So build and try every change as a test kernel first.

| Files | What they are |
|---|---|
| `kernel/config/linux-7.3.config` | the configuration |
| `kernel/dts/` | the board's device tree. All files in `overlays/` are merged into it |
| `kernel/patches/` | our changes. The folder `7.3.10/` holds a fix only for the update to that version |
| `kernel/stable/SHA256SUMS` | the kernel.org updates that the build accepts |
| `kernel/package/` | scripts that run when the package is installed or removed |

Each patch and overlay says at its top what it does, why, and what it requires. **Read `overlays/battery.dtso` before you
connect a battery:** its limits are for one kind of cell.

## Images

**Actions → images → Run workflow** installs Debian, our kernel and our own packages, and makes the images to flash:

| Image | Partition | Contents |
|---|---|---|
| `boot.img` | `boot_a` | the bootloader lk2nd |
| `system.img` | `system_a` | `/boot`: kernel, device tree, `extlinux.conf` |
| `userdata.img` | `userdata` | `/`: Debian and the kernel's modules. Grows to the whole partition on the first start |

The images are the download `images`. The download `rootfs` has `rootfs.tar.gz`, with the same files as `userdata.img`, and
lists of the packages and services. `scripts/build-images.sh` does the work.

Before the first time, run the workflows `packages`, `kernel` and `lk2nd-bootloader`. They put their results into the
store, the release `packages` of this repository, and the images are made from there. For a test kernel, give the number of its
run in the field `kernel_run`.

### Devel builds and releases

| | Devel | Release |
|---|---|---|
| What it is | every run of the workflow `images` | a run that you tested on the board |
| Name | the run's number, such as 7 | `mia1-images-1`, `mia1-images-2`, ... |
| Kept | 90 days | until you delete it |

After testing a devel build: **Actions → release-images → Run workflow**, with the number of its run. This copies the same
files into a release, and builds nothing.

### Your settings, and flashing

The images from GitHub are the same for everybody. They have no SSH key, so you can only log in over USB, and **all radios
are on**: connect the antennas, or turn them off in the settings. Run this on your computer. It needs no root, only
[gh](https://cli.github.com), logged in with `gh auth login`:

```bash
scripts/prepare-images.sh                       # the newest release
scripts/prepare-images.sh --download release=2  # release 2
scripts/prepare-images.sh --download devel      # the newest run of the images workflow
scripts/prepare-images.sh --download devel=7    # run number 7
```

1. The first time, it creates the file `~/xiaomi-mia1-images/mia1-config`. Fill it in, and run the script again.
2. It downloads the build into a directory of its own, such as `~/xiaomi-mia1-images/devel-7/`, if it is not there yet.
3. It makes a copy of the images with your settings, and shows the commands to flash them, with fastboot or over EDL. It never
   writes to a board itself.

| Variable | What it sets |
|---|---|
| `IMAGES_DIR` | another directory than `~/xiaomi-mia1-images`, for `mia1-config` and all builds |
| `EDL_COMMAND`, `EDL_LOADER` | the `edl` program and Xiaomi's loader, for the commands it shows |

The finished images hold your Wi-Fi password and keys: do not share them.

## Root filesystem

Minimal Debian 13 "trixie" with NetworkManager, SSH, Bluetooth and sound, without a desktop.

| Files | What they are |
|---|---|
| `debian/packages-list` | the packages to install from Debian, and the ones to never install, such as those that we build ourselves |
| `debian/rootfs/` | files that are copied to `/` as they are |
| `packages/` | recipes for our own packages. How to add, build and install them: [packages/README.md](packages/README.md) |

The firmware of Wi-Fi, Bluetooth and the modem is not in it. It is read from the board's own partitions when it
starts.

| Way in | User | Password |
|---|---|---|
| SSH, with the key that you add to the image | `debian` | none at first, the first login asks you to choose one. `sudo` needs none |
| USB serial port, `/dev/ttyACM0` on the computer | `root` | **none: anyone who plugs the board into a computer gets a root shell** |

The serial pads on the board show the kernel's messages, but have no login.

## Bootloader

The phone's own bootloader, unlocked, starts [lk2nd](https://github.com/msm8916-mainline/lk2nd), and lk2nd starts our kernel.
**Actions → lk2nd-bootloader → Run workflow** builds lk2nd 23.1 with our patches. Why we need them, and how to add one:
[lk2nd/README.md](lk2nd/README.md). The download has two images for the `boot_a` partition:

| Image | What it does |
|---|---|
| `lk2nd-msm8953-23.1-nobara.img` | starts the kernel named in `/extlinux/extlinux.conf`. Use this one once `/boot` is written |
| `lk2nd-msm8953-23.1-nobara-fastboot.img` | always stops in fastboot, and never starts a kernel |

> [!WARNING]
> Do not flash the normal image before `/boot` (`system_a`) has its files. Without them, lk2nd marks its own slot as
> unbootable, and the phone's bootloader no longer starts it. EDL mode is then the way back: test that you can enter it
> before you flash anything.

This lk2nd switches off the phone's splash, because Linux does not know about it without a display, and RAM then gets very
slow. With a display connected, set `LK2ND_STOP_SPLASH=0` in `scripts/build-lk2nd-bootloader.sh`: otherwise lk2nd's menu is not
visible.
