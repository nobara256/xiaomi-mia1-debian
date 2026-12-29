# Debian on the Xiaomi Mi A1

Kernel, bootloader and a headless Debian 13 for the Xiaomi Mi A1 (tissot, Qualcomm Snapdragon 625 / MSM8953). Made for the bare
main board, without a display. The phone's bootloader must be unlocked.

Boot chain: stock bootloader → lk2nd (`boot_a`) → kernel (`system_a`) → Debian (`userdata`).

## Workflows

| Workflow | Builds | Fields |
|---|---|---|
| `kernel` | Linux 7.3.10: `mia1-kernel-7.3.10-1_7.3.10-1_arm64.deb` | `devel`, `kernel_ref`, `stable_version` |
| `packages` | PipeWire 1.6.12 with LDAC receiving, BlueZ 5.88 | `packages`, `devel` |
| `lk2nd-bootloader` | lk2nd 23.1, normal and fastboot-only | |
| `images` | `boot.img`, `system.img`, `userdata.img`, and `rootfs.tar.gz` | `kernel_run` |
| `release-images` | nothing: turns a tested `images` run into the release `mia1-images-N` | `images_run` |

The first three put their results into the store, the release `packages` of this repository. `images` takes them from there, so
run it last.

`devel=1` makes a test build: it is not stored, and a test kernel does not become the default. To put one into images, give
`kernel_run` the number in the address of its run.

## Prepare the images

Needs `gh` (logged in), `debugfs`, `e2fsck`, `ssh-keygen` and `zstd`, but no root.

```bash
scripts/prepare-images.sh                       # newest release
scripts/prepare-images.sh --download release=2  # mia1-images-2
scripts/prepare-images.sh --download devel      # newest run of the images workflow
scripts/prepare-images.sh --download devel=7    # run 7
```

The first run creates `~/xiaomi-mia1-images/mia1-config` for SSH keys, Wi-Fi, time zone and radios. Fill it in and run the script
again. The finished images are in `~/xiaomi-mia1-images/release-N/` or `devel-N/`, with the fastboot and EDL commands in
`how-to-flash.txt`. `IMAGES_DIR` sets another directory.

> [!WARNING]
> - Back up `persist`, `modemst1`, `modemst2`, `fsg`, `fsc` and `sec` first: they are unique to each board.
> - Flash `boot.img` last. Without `/boot`, lk2nd marks its slot as unbootable, and EDL is the way back.
> - `battery.dtso` has charging limits for a Samsung INR21700-50S. Change them for any other cell.
> - The prepared images hold your Wi-Fi password and keys. Do not share them.

## On the board

| Access | User | Password |
|---|---|---|
| SSH | `debian` | your key. The first login asks for a new password |
| USB serial, `/dev/ttyACM0` | `root` | **none** |

```bash
sudo apt install ./mia1-kernel-*.deb    # kernels are installed side by side
sudo mia1-boot list
sudo mia1-boot default 7.3.10-1-mia1    # lk2nd has no menu and no fallback
```

## What is where

| Path | Contents |
|---|---|
| `kernel/` | config, device tree and overlays, patches, package scripts |
| `lk2nd/` | patches, and [why and how](lk2nd/README.md) |
| `packages/` | recipes for our own packages, and [how to add one](packages/README.md) |
| `debian/packages-list` | Debian packages to install, and to block |
| `debian/rootfs/` | files copied to `/` |
| `scripts/` | `build-*.sh` and `release-images.sh` for the workflows, `prepare-images.sh` for you |

Patches and overlays say at their top what they do, why, and what they need. Before a new release, raise `kernel_revision` in
`scripts/build-kernel.sh`, or `version` in the package's `BUILD`.

Wi-Fi, Bluetooth and modem firmware is not included: it is read from the board's own partitions.
