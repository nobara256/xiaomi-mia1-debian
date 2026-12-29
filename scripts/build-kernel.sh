#!/bin/bash
#
# Build the Linux kernel for the Xiaomi Mi A1 (xiaomi-mia1).
#
# Usage: scripts/build-kernel.sh STEP
#
# The steps, in the order to run them:
#
#   fetch       Download the kernel source.
#   patch       Update the source to a kernel.org stable release, then apply our
#               own changes.
#   configure   Create the kernel configuration and check it.
#   dtb         Build the device tree, with our overlays merged in.
#   compile     Build the kernel and its modules.
#   package     Put everything into one Debian package.
#
#   check-store   Stop if this release is in the store already. Do this first.
#   store         Put the finished release into the store.
#
# The kernel workflow on GitHub runs these steps. The results are in
# $OUTPUT_DIR/dist.
#
# Our files for the kernel:
#
#   kernel/config/linux-X.Y.config           the configuration
#   kernel/dts/msm8953-xiaomi-mia1-nobara.dts   the board
#   kernel/dts/overlays/*.dtso               changes to the board, all merged in
#   kernel/patches/*.patch                   our changes to the source
#   kernel/patches/<stable version>/*.patch  fixes for that stable release only
#   kernel/stable/SHA256SUMS                 stable releases that we accept
#   kernel/package/                          scripts that run when it is installed
#
# Each patch and overlay says at its top what it does, why, and what it requires.

# Stop at the first error, also inside functions and pipes, and treat unset
# variables as errors.
set -Eeuo pipefail

# When a command fails, say which one and where.
trap 'echo "ERROR: line $LINENO failed: $BASH_COMMAND" >&2' ERR


# ------------------------------------------------------------------------------
# Settings
#
# Each one can be set as an environment variable of the same name. The workflow
# does that. The value after ":-" is the default, also for an empty variable.
# ------------------------------------------------------------------------------

# The commit, tag or branch to build. The default is version 7.3.0 with the
# patches for MSM8953, from the branch barni2000/7.3/develop. That branch is
# rebased now and then, so we name a commit.
default_kernel_ref=9e921a3c1eeba9c9826824c8aad6b288227c2682
KERNEL_REF=${KERNEL_REF:-$default_kernel_ref}

# The kernel.org stable release to update the source to.
# "none" means: build the source as it is.
default_stable_version=7.3.10
STABLE_VERSION=${STABLE_VERSION:-$default_stable_version}

# Our own number, the 1 in 7.3.10-1-mia1. Raise it for every release with a change of
# ours, and start at 1 again with a new kernel.org version.
kernel_revision=1

# For a test kernel: a number. 1 gives 7.3.10-1-mia1-devel1. It does not become the
# default when it is installed, and does not go into the store. Empty for a release.
DEVEL=${DEVEL:-}

# Where everything is created, outside of the repository
OUTPUT_DIR=${OUTPUT_DIR:-$HOME/msm8953-debian-tissot/build/kernel}


# ------------------------------------------------------------------------------
# What we build
# ------------------------------------------------------------------------------

# postmarketOS builds its kernel for this chip from the same repository.
kernel_repo=https://github.com/msm8953-mainline/linux.git

# The name of our device tree
board=msm8953-xiaomi-mia1-nobara

# The end of the kernel's version name, as in 7.3.10-1-mia1. Every release and every
# test kernel has another name, so they can be installed next to each other.
version_suffix=-$kernel_revision-mia1${DEVEL:+-devel$DEVEL}

maintainer="nobara256 <37484578+nobara256@users.noreply.github.com>"
homepage=https://github.com/nobara256/xiaomi-mia1-debian

# These options must be built into the kernel (=y), not be modules (=m). There is
# no initramfs, so the kernel has to find and mount the root filesystem on its
# own, before it can load any module.
options_built_in=(
	# Storage: the eMMC chip and the filesystem on it
	MMC_BLOCK
	MMC_SDHCI_MSM
	EXT4_FS

	# Power, clocks and pins, which the eMMC depends on
	MSM_GCC_8953
	PINCTRL_MSM8953
	INTERCONNECT_QCOM_MSM8953
	SPMI_MSM_PMIC_ARB
	HWSPINLOCK_QCOM
	QCOM_SMEM
	RPMSG_QCOM_SMD
	QCOM_SMD_RPM
	QCOM_CLK_SMD_RPM
	REGULATOR_QCOM_SMD_RPM

	# The CPU clock and its voltage control. Without them the processor stays at
	# its slowest.
	QCOM_CLK_APCS_MSM8953
	QCOM_CPR4PD

	# The /dev directory and the serial console
	DEVTMPFS
	DEVTMPFS_MOUNT
	SERIAL_MSM_CONSOLE
)

# These may be built in or be modules.
options_enabled=(
	# USB, with the network card and serial port that the board offers to a
	# computer. It learns from the charger whether a cable is plugged in.
	USB_DWC3
	USB_DWC3_QCOM
	PHY_QCOM_QUSB2
	USB_CONFIGFS
	USB_CONFIGFS_NCM
	USB_CONFIGFS_ACM

	# The charger. It also sets the limits from overlays/battery.dtso.
	CHARGER_QCOM_SMBCHG

	# Wi-Fi and Bluetooth
	QCOM_WCNSS_PIL
	QCOM_WCNSS_CTRL
	WCN36XX
	BT_QCOMSMD

	# Sound, for overlays/headphones.dtso: the audio processor, the sound card,
	# the codec and the headphone amplifier
	QCOM_Q6V5_PAS
	QCOM_APR
	SND_SOC_QDSP6
	SND_SOC_APQ8016_SBC
	SND_SOC_MSM8916_WCD_ANALOG
	SND_SOC_MSM8916_WCD_DIGITAL
	SND_SOC_SIMPLE_AMPLIFIER

	# The LED, for overlays/heartbeat.dtso
	LEDS_AW2013
	LEDS_TRIGGER_HEARTBEAT
)

# lk2nd unpacks the kernel into 50 MB of memory, together with the device tree.
max_unpacked_kernel_bytes=$((48 * 1024 * 1024))


# ------------------------------------------------------------------------------
# Directories
# ------------------------------------------------------------------------------

repo_dir=$(cd "$(dirname "$0")/.." && pwd)
our_files_dir=$repo_dir/kernel

output_dir=$(realpath --canonicalize-missing "$OUTPUT_DIR")
source_dir=$output_dir/linux                # the downloaded kernel source
build_dir=$output_dir/build                 # compiled files
staged_modules_dir=$output_dir/stage        # modules, as "make modules_install" leaves them
package_dir=$output_dir/root                # the contents of the package
results_dir=$output_dir/dist                # the finished files

# Where the kernel keeps the device trees of Qualcomm boards. This path is the
# same in source_dir (sources) and in build_dir (results).
qualcomm_dts_path=arch/arm64/boot/dts/qcom


# ------------------------------------------------------------------------------
# Helper functions
# ------------------------------------------------------------------------------

# Print an error message and stop.
die() {
	echo "ERROR: $*" >&2
	exit 1
}

# Stop if a setting has a value we do not expect.
# Usage: check_setting NAME PATTERN       (the pattern is a regular expression)
check_setting() {
	local name=$1
	local pattern=$2
	local value=${!name}        # the value of the variable whose name is in $name

	if [[ ! $value =~ ^($pattern)$ ]]; then
		die "bad $name: '$value'"
	fi
}

# Run the kernel's own "make" for the board's processor.
# The results go to build_dir, so the source directory stays clean.
make_kernel() {
	# LOCALVERSION is empty on purpose: otherwise the build may add a "+" to the
	# version name. The user and host names end up in the kernel's version text.
	make \
		-C "$source_dir" \
		-j "$(nproc)" \
		O="$build_dir" \
		ARCH=arm64 \
		CROSS_COMPILE=aarch64-linux-gnu- \
		LOCALVERSION= \
		KBUILD_BUILD_USER=build \
		KBUILD_BUILD_HOST=xiaomi-mia1-debian \
		"$@"
}

# Print the source's version, such as 7.3.0. The kernel's Makefile starts with
# the lines "VERSION = 7", "PATCHLEVEL = 3" and "SUBLEVEL = 0".
source_version() {
	awk '/^(VERSION|PATCHLEVEL|SUBLEVEL) = / { printf "%s%s", dot, $3; dot = "." }' \
		"$source_dir/Makefile"
}

# Apply a patch of ours to the source, and say so.
# Usage: apply_our_patch FILE
apply_our_patch() {
	echo "Our patch: ${1#"$repo_dir"/}"
	git -C "$source_dir" apply --whitespace=nowarn "$1"
}


# list_store, is_in_store and upload_to_store
# shellcheck source=scripts/store.sh
source "$repo_dir/scripts/store.sh"

# check_package
# shellcheck source=scripts/package-utils.sh
source "$repo_dir/scripts/package-utils.sh"

# Print the name of the Debian package, such as mia1-kernel-7.3.10-1 or
# mia1-kernel-7.3.10-1-devel1.
# Usage: package_name VERSION             (kernel.org's, such as 7.3.10)
package_name() {
	echo "mia1-kernel-$1-$kernel_revision${DEVEL:+-devel$DEVEL}"
}

# Print the version of the Debian package. Debian sorts "~devel1" before the release.
# Usage: package_version VERSION
package_version() {
	echo "$1-$kernel_revision${DEVEL:+~devel$DEVEL}"
}

# Usage: package_file VERSION
package_file() {
	echo "$(package_name "$1")_$(package_version "$1")_arm64.deb"
}


# ------------------------------------------------------------------------------
# Step: fetch
# ------------------------------------------------------------------------------

# Download one revision of the kernel source, without its history.
# Unlike "git clone", this works for tags, branches and commit ids alike.
fetch() {
	git init --quiet "$source_dir"
	git -C "$source_dir" fetch --quiet --depth 1 "$kernel_repo" "$KERNEL_REF"
	git -C "$source_dir" checkout --quiet --detach FETCH_HEAD

	git -C "$source_dir" log -1 --format='Source: %H %s'
}


# ------------------------------------------------------------------------------
# Step: patch
# ------------------------------------------------------------------------------

patch() {
	local our_patch

	if [ "$STABLE_VERSION" = none ]; then
		echo "No stable release requested, the source stays as it is"
	else
		update_to_stable
	fi

	for our_patch in "$our_files_dir"/patches/*.patch; do
		[ -e "$our_patch" ] || continue
		apply_our_patch "$our_patch"
	done
}

# Update the source to the stable release in STABLE_VERSION. kernel.org's patch
# for X.Y.Z contains all changes since X.Y.0, so it only fits an X.Y.0 source.
#
# Our source has changes of its own, and a few of kernel.org's changes may not
# fit them. For those, kernel/patches/<stable version>/ has fixes of ours. The
# files that a fix touches are left out of kernel.org's patch, and the fix is
# applied instead.
update_to_stable() {
	local stable_patch=$output_dir/patch-$STABLE_VERSION
	local fixes=()
	local skipped_files=()
	local fix
	local file

	if [ "$(source_version)" != "${STABLE_VERSION%.*}.0" ]; then
		die "cannot update a $(source_version) source to $STABLE_VERSION"
	fi

	download_stable_patch "$stable_patch"

	# The directory of fixes may be missing: then every change must fit.
	for fix in "$our_files_dir/patches/$STABLE_VERSION"/*.patch; do
		[ -e "$fix" ] || continue
		fixes+=("$fix")

		# "--numstat" prints one line for each file: added, removed, name.
		while read -r _ _ file; do
			if ! grep --quiet --line-regexp --fixed-strings \
				"diff --git a/$file b/$file" "$stable_patch"; then
				die "${fix#"$repo_dir"/} changes $file, which $STABLE_VERSION does not touch"
			fi
			skipped_files+=("--exclude=$file")
		done < <(git -C "$source_dir" apply --numstat "$fix")
	done

	git -C "$source_dir" apply --whitespace=nowarn "${skipped_files[@]}" "$stable_patch"

	for fix in "${fixes[@]}"; do
		apply_our_patch "$fix"
	done

	if [ "$(source_version)" != "$STABLE_VERSION" ]; then
		die "the source is $(source_version) after the update to $STABLE_VERSION"
	fi
	echo "The source is now $STABLE_VERSION"
}

# Download kernel.org's patch for STABLE_VERSION, check it, and unpack it.
# Usage: download_stable_patch FILE
download_stable_patch() {
	local stable_patch=$1
	local name=patch-$STABLE_VERSION.xz
	local expected_checksum

	# Only accept patches whose checksum is in our repository.
	expected_checksum=$(awk -v name="$name" '$2 == name { print $1 }' \
		"$our_files_dir/stable/SHA256SUMS")
	if [ -z "$expected_checksum" ]; then
		die "no checksum for $name in kernel/stable/SHA256SUMS"
	fi

	# 7.3.10 is in the directory v7.x.
	curl --fail --silent --show-error --location --retry 3 \
		--output "$stable_patch.xz" \
		"https://cdn.kernel.org/pub/linux/kernel/v${STABLE_VERSION%%.*}.x/$name"
	echo "$expected_checksum  $stable_patch.xz" | sha256sum --check
	xz --decompress --keep --force "$stable_patch.xz"
}


# ------------------------------------------------------------------------------
# Step: configure
# ------------------------------------------------------------------------------

# Create the kernel configuration from ours. There is one for each X.Y version,
# which is used for all of its stable releases.
configure() {
	local version
	local our_config
	local final_config=$build_dir/.config
	local option

	version=$(source_version)
	our_config=$our_files_dir/config/linux-${version%.*}.config
	if [ ! -s "$our_config" ]; then
		die "there is no ${our_config#"$repo_dir"/}, add one for this kernel version first"
	fi

	mkdir -p "$build_dir" "$results_dir"
	cp "$our_config" "$final_config"

	# Set the end of the version name, and stop the build from adding the commit id.
	"$source_dir/scripts/config" --file "$final_config" \
		--set-str LOCALVERSION "$version_suffix" \
		--disable LOCALVERSION_AUTO

	# Give every option that our configuration does not mention its default value.
	make_kernel olddefconfig

	echo "Differences from ${our_config#"$repo_dir"/}:"
	"$source_dir/scripts/diffconfig" "$our_config" "$final_config" | tee "$results_dir/config.diff"

	# Is everything there that the board needs?
	for option in "${options_built_in[@]}"; do
		if ! grep --quiet --line-regexp "CONFIG_$option=y" "$final_config"; then
			die "CONFIG_$option must be built in (=y)"
		fi
	done
	for option in "${options_enabled[@]}"; do
		if ! grep --quiet --line-regexp "CONFIG_$option=[ym]" "$final_config"; then
			die "CONFIG_$option must be enabled (=y or =m)"
		fi
	done
}


# ------------------------------------------------------------------------------
# Step: dtb
# ------------------------------------------------------------------------------

# Build the device tree. It tells the kernel what hardware there is. An overlay
# is a small change to it. We merge all of them here, so the bootloader gets one
# ordinary file and needs no overlay support.
dtb() {
	local kernel_dts_dir=$source_dir/$qualcomm_dts_path
	local parts=$board.dtb
	local overlay
	local name
	local merge_rule

	cp "$our_files_dir/dts/$board.dts" "$kernel_dts_dir/"

	# The kernel keeps all boards in one directory, so there an overlay gets the
	# board's name in front.
	for overlay in "$our_files_dir"/dts/overlays/*.dtso; do
		name=$(basename "$overlay" .dtso)
		echo "Overlay: $name"
		cp "$overlay" "$kernel_dts_dir/$board-$name.dtso"
		parts+=" $board-$name.dtbo"
	done

	# In the kernel's Makefiles, "NAME-dtbs := A.dtb B.dtbo" means: make NAME.dtb
	# by applying overlay B to A. Add the rule once, even if this step runs again.
	merge_rule="$board-merged-dtbs := $parts"
	if ! grep --quiet --line-regexp --fixed-strings "$merge_rule" "$kernel_dts_dir/Makefile"; then
		printf '\n%s\n%s\n' "dtb-\$(CONFIG_ARCH_QCOM) += $board-merged.dtb" "$merge_rule" \
			>> "$kernel_dts_dir/Makefile"
	fi

	make_kernel "qcom/$board-merged.dtb"
	sha256sum "$build_dir/$qualcomm_dts_path/$board-merged.dtb"
}


# ------------------------------------------------------------------------------
# Step: compile
# ------------------------------------------------------------------------------

# Build the kernel and its modules. This is the step that takes long.
compile() {
	make_kernel Image.gz modules

	# Collect the modules in one place. Stripping removes their debugging
	# information, which makes them much smaller.
	rm -rf "$staged_modules_dir"
	make_kernel \
		INSTALL_MOD_PATH="$staged_modules_dir" \
		INSTALL_MOD_STRIP=1 \
		modules_install
}


# ------------------------------------------------------------------------------
# Step: package
# ------------------------------------------------------------------------------

# Create the package. Everything is in /usr/lib/modules/<kernel version>/:
#
#   vmlinuz      the kernel
#   board.dtb    the device tree
#   config       the configuration
#   ...          the modules
#
# The bootloader needs the first two in /boot. The package's install script copies
# them, because only the board knows if /boot is there.
package() {
	local kernel_version
	local version
	local files_dir

	version=$(source_version)
	kernel_version=$(cat "$build_dir/include/config/kernel.release")
	if [ "$kernel_version" != "$version$version_suffix" ]; then
		die "unexpected kernel version: $kernel_version"
	fi
	files_dir=$package_dir/usr/lib/modules/$kernel_version

	rm -rf "$package_dir"
	mkdir -p "$files_dir" "$results_dir"

	package_kernel "$files_dir/vmlinuz" "$kernel_version"
	cp "$build_dir/$qualcomm_dts_path/$board-merged.dtb" "$files_dir/board.dtb"
	cp "$build_dir/.config" "$files_dir/config"
	package_modules "$kernel_version" "$files_dir"

	write_source > "$results_dir/SOURCE"
	write_copyright "$package_dir/usr/share/doc/$(package_name "$version")"

	# Directories can be entered and files read by everyone, changed by root only.
	find "$package_dir" -type d -exec chmod 755 {} +
	find "$package_dir" -type f -exec chmod 644 {} +

	create_package "$version" "$kernel_version"
	add_build_information "$kernel_version"
}

# Usage: package_kernel FILE KERNEL_VERSION
package_kernel() {
	local kernel_file=$1
	local kernel_version=$2
	local unpacked_bytes

	cp "$build_dir/arch/arm64/boot/Image.gz" "$kernel_file"

	# This also stops the build if the compressed file is damaged.
	unpacked_bytes=$(gzip --decompress --stdout "$kernel_file" | wc --bytes)
	if [ "$unpacked_bytes" -ge "$max_unpacked_kernel_bytes" ]; then
		die "the unpacked kernel has $unpacked_bytes bytes, too large for lk2nd"
	fi

	# What "uname -r" will show on the board
	if [ "$(gzip --decompress --stdout "$kernel_file" |
		grep --count --text --fixed-strings "Linux version $kernel_version ")" = 0 ]; then
		die "the kernel does not say that it is version $kernel_version"
	fi
}

# Usage: package_modules KERNEL_VERSION DIRECTORY
package_modules() {
	local kernel_version=$1
	local packaged_modules=$2
	local wifi_dependencies

	# Write the index that says which module needs which other modules.
	depmod -b "$staged_modules_dir" "$kernel_version"

	# Wi-Fi does not start without a correct index, so check one entry that must
	# be in there: the Wi-Fi chip's driver needs the firmware loader mdt_loader.
	wifi_dependencies=$(modprobe \
		--dirname "$staged_modules_dir" \
		--set-version "$kernel_version" \
		--show-depends qcom_wcnss_pil)
	if [[ $wifi_dependencies != */mdt_loader.ko* ]]; then
		die "the module index is wrong: Wi-Fi's dependencies are missing"
	fi

	cp --recursive "$staged_modules_dir/lib/modules/$kernel_version/." "$packaged_modules/"

	# Links to directories that exist only on the build machine
	rm -f "$packaged_modules/build" "$packaged_modules/source"
}

# Say what the kernel was built from.
write_source() {
	echo "Source: $kernel_repo"
	echo "Ref:    $KERNEL_REF ($(git -C "$source_dir" rev-parse HEAD))"
	echo "Stable: $STABLE_VERSION"
	echo "Ours:   $homepage ($(git -C "$repo_dir" rev-parse HEAD 2> /dev/null || echo unknown))"
}

# Usage: write_copyright DIRECTORY
write_copyright() {
	mkdir -p "$1"
	{
		write_source
		echo
		cat "$source_dir/COPYING"
	} > "$1/copyright"
}

# Usage: create_package VERSION KERNEL_VERSION
create_package() {
	local version=$1
	local kernel_version=$2
	local control_dir=$package_dir/DEBIAN
	local default=--default
	local kind=release
	local script

	if [ -n "$DEVEL" ]; then
		default=
		kind="test kernel"
	fi

	mkdir "$control_dir"
	{
		echo "Package: $(package_name "$version")"
		echo "Version: $(package_version "$version")"
		echo "Architecture: arm64"
		echo "Maintainer: $maintainer"
		echo "Homepage: $homepage"
		echo "Installed-Size: $(du --summarize --apparent-size --block-size=1K "$package_dir/usr" | cut -f 1)"
		echo "Section: kernel"
		echo "Priority: optional"
		echo "Description: Linux $kernel_version for the Xiaomi Mi A1, $kind"
	} > "$control_dir/control"

	for script in preinst postinst prerm; do
		sed -e "s/@KERNEL_VERSION@/$kernel_version/" -e "s/@DEFAULT@/$default/" \
			"$our_files_dir/package/$script" > "$control_dir/$script"
		chmod 755 "$control_dir/$script"
		sh -n "$control_dir/$script"
	done

	rm -f "$results_dir"/*.deb           # from earlier runs
	# Ubuntu's default compression is not the one that Debian uses.
	dpkg-deb --root-owner-group -Zxz --build "$package_dir" "$results_dir/$(package_file "$version")"
	dpkg-deb --info "$results_dir/$(package_file "$version")"
	check_package "$results_dir/$(package_file "$version")" "$package_dir"
}

# Put files next to the package that help to find out later how it was built, and
# the checksums of everything.
# Usage: add_build_information KERNEL_VERSION
add_build_information() {
	local kernel_version=$1

	cp "$build_dir/.config" "$results_dir/config-$kernel_version"

	# The symbol table translates addresses in kernel error messages to names.
	cp "$build_dir/System.map" "$results_dir/System.map-$kernel_version"

	cd "$results_dir"
	rm -f SHA256SUMS
	sha256sum -- * > "$output_dir/SHA256SUMS"
	mv "$output_dir/SHA256SUMS" .

	ls -l
	cat SHA256SUMS
}


# ------------------------------------------------------------------------------
# Steps: check-store and store
# ------------------------------------------------------------------------------

# Two different kernels must never have the same name.
check_store() {
	local version=$STABLE_VERSION

	if [ -n "$DEVEL" ]; then
		echo "A test kernel, it does not go into the store"
		return
	fi
	if is_in_store "$(package_file "$version")"; then
		die "$(package_file "$version") is in the store already. Raise kernel_revision in scripts/build-kernel.sh, or make a test kernel"
	fi
	echo "Not in the store yet: $(package_file "$version")"
}

# Older releases stay in the store, as a way back.
store() {
	if [ -n "$DEVEL" ]; then
		echo "A test kernel, it does not go into the store"
		return
	fi
	upload_to_store "$results_dir/$(package_file "$STABLE_VERSION")"
}


# ------------------------------------------------------------------------------
# Start here
# ------------------------------------------------------------------------------

check_setting KERNEL_REF '[A-Za-z0-9][A-Za-z0-9._/-]*'
check_setting STABLE_VERSION 'none|[0-9]+\.[0-9]+\.[1-9][0-9]*'
check_setting DEVEL '([1-9][0-9]*)?'

# A release is what this repository describes, nothing else.
if [ -z "$DEVEL" ] &&
	[ "$KERNEL_REF $STABLE_VERSION" != "$default_kernel_ref $default_stable_version" ]; then
	die "another source or stable release is only possible for a test kernel, set DEVEL"
fi

case ${1:-} in
	fetch)     fetch ;;
	patch)     patch ;;
	configure) configure ;;
	dtb)       dtb ;;
	compile)   compile ;;
	package)   package ;;
	check-store) check_store ;;
	store)     store ;;
	*)         die "usage: $0 fetch|patch|configure|dtb|compile|package|check-store|store" ;;
esac
