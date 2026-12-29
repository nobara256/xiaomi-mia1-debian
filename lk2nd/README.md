# lk2nd

[lk2nd](https://github.com/msm8916-mainline/lk2nd) is the bootloader that starts our kernel. The phone's own bootloader
starts it from the partition `boot_a`. The workflow `lk2nd-bootloader` builds release 23.1 with the patches in `patches/`, in two
images:

| Image | What it does |
|---|---|
| `lk2nd-msm8953-23.1-nobara.img` | starts the kernel named in `/extlinux/extlinux.conf` on `system_a`. This is `boot.img` |
| `lk2nd-msm8953-23.1-nobara-fastboot.img` | always stops in fastboot, for a board without our `/boot` |

With a display connected, set `LK2ND_STOP_SPLASH=0` in `scripts/build-lk2nd-bootloader.sh`: otherwise lk2nd's menu is not visible.

## Why we need patches

lk2nd is made for complete phones. It takes over the picture on the screen from the phone's own bootloader, and leaves it on
for the system that it starts. Our board has no screen, and that causes a problem which Linux cannot repair later:

| Patch | Without it |
|---|---|
| `stop-splash.patch` | The display controller goes on reading the splash from RAM, and the CPUs then read RAM about 30 times slower until the next restart |

Each patch says at its top what it does, why we need it, what it requires and how to check it.

Use a patch only for what has to happen before Linux starts. Before you write one, look for:

- an option of lk2nd's build. Ours are in `lk2nd_options` in `scripts/build-lk2nd-bootloader.sh`
- a way to do it in the device tree or the kernel, in `kernel/`. A bad kernel is easier to repair than a bad bootloader
- a newer release of lk2nd that has it already

## How patches are applied

`scripts/build-lk2nd-bootloader.sh fetch` downloads lk2nd and applies every `patches/*.patch`, in the order of their names.
There is no list to change: a file in that directory is used, and a deleted one is not. If a patch does not fit, the build
stops. The file `SOURCE` in the download names all patches of a build.

## Create a patch

1. Get the same source, and turn our patches into commits, so that yours comes on top. Start in the main directory of this
   repository:

   ```bash
   repo=$PWD
   git clone --depth 1 --branch 23.1 https://github.com/msm8916-mainline/lk2nd.git ~/lk2nd
   cd ~/lk2nd
   git am "$repo"/lk2nd/patches/*.patch
   ```

2. Change the source. One patch does one thing. If it is not useful for every phone, make it a build option that is off by
   default, as `stop-splash.patch` does.

3. Commit it, with this text:

   ```
   part of lk2nd: What the patch does in a few words

   What it does:
     ...

   Why we need it:
     What goes wrong without it, and how that was tested.

   Requires:
     - lk2nd 23.1 (commit e9c8b21735c1)
     - build options, other patches, hardware

   How to check:
     A line in lk2nd's log, or something else that shows that it works.
   ```

4. Save the commit as a file, with a short name in lowercase:

   ```bash
   git add --all
   git commit
   git format-patch -1 --zero-commit --stdout > "$repo/lk2nd/patches/short-name.patch"
   ```

   The file has the name and email address of your Git settings in it. If one patch needs another one first, put numbers in
   front of the names: `01-first.patch`, `02-second.patch`.

5. Check that all patches fit. This only downloads the source, and builds nothing:

   ```bash
   cd "$repo"
   OUTPUT_DIR=/tmp/lk2nd-test scripts/build-lk2nd-bootloader.sh fetch
   ```

6. In `scripts/build-lk2nd-bootloader.sh`, add the patch's build option to `lk2nd_options`. If it prints a line in the log,
   add that text to `texts_to_find`: the build then stops if the image does not have it. When you delete a patch, take both out
   again.

7. Build it with the workflow `lk2nd-bootloader`.

> [!WARNING]
> With a bad lk2nd, the board stops before Linux. Before you flash a new one, make sure that you can enter EDL mode, and
> keep the image that works now.

To read lk2nd's log, in its fastboot mode:

```bash
fastboot oem log
fastboot get_staged lk2nd.log
```

## Change to a newer lk2nd

Set `lk2nd_version` and `lk2nd_commit` in the script, then do step 5. If a patch does not fit any more, make it again with
steps 1 to 4 on the new release. If lk2nd has the change itself now, delete the patch.
