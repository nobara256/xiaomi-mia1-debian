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
