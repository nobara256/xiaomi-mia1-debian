#!/bin/bash
#
# Build lk2nd for the Xiaomi Mi A1 (xiaomi-mia1): the bootloader that starts our
# kernel.
#
# Usage: scripts/build-lk2nd-bootloader.sh STEP
#
# The steps, in the order to run them:
#
#   fetch       Download the source of lk2nd, and apply our patches to it.
#   compile     Build two images of lk2nd: the normal one, and one that always
#               stops in its fastboot mode.
#   package     Check the results and write their checksums.
#   store       Put the normal image into the store, for scripts/build-images.sh.
#
# The lk2nd-bootloader workflow on GitHub runs these steps. The results are in
# $OUTPUT_DIR/dist.
#
# The phone's own bootloader, which is unlocked, starts lk2nd from the "boot_a" or
# "boot_b" partition. So lk2nd is an Android boot image, and needs no signature.
# It finds out by itself which phone it is on.
#
# The two images:
#
#   lk2nd-msm8953-<version>-nobara.img    Starts the kernel named in
#                                         /extlinux/extlinux.conf. This is the one
#                                         to use once the system is installed.
#   lk2nd-msm8953-<version>-nobara-fastboot.img
#                                         Always stops in fastboot, and never
#                                         tries to start anything. For a board
#                                         without our /boot.
#
# Why the second one: when the normal lk2nd finds no extlinux.conf, it tries to
# start an Android image instead, and if there is none, it marks its own slot
# "unbootable" in the partition table. After that, the phone's own bootloader no
# longer starts it. The fastboot image skips all of this.
#
# WARNING: with a bad lk2nd the board stops before Linux. It can be repaired in
# EDL mode, or from the fastboot mode of the phone's own bootloader. This script
# only builds. It never writes to a board.

# Stop at the first error, also inside functions and pipes, and treat unset
# variables as errors.
set -Eeuo pipefail

# When a command fails, say which one and where.
trap 'echo "ERROR: line $LINENO failed: $BASH_COMMAND" >&2' ERR


# ------------------------------------------------------------------------------
# Settings
#
# Each one can be set as an environment variable of the same name. The workflow
# does that. The value after ":-" is the default.
# ------------------------------------------------------------------------------

# The number in the version name, as in 23.1-1-nobara. "fastboot getvar
# version-bootloader" shows it, so it tells two builds apart. It is not in the
# files' names.
BUILD_NUMBER=${BUILD_NUMBER:-1}

# Where everything is created, outside of the repository
OUTPUT_DIR=${OUTPUT_DIR:-$HOME/msm8953-debian-tissot/build/lk2nd-bootloader}


# ------------------------------------------------------------------------------
# What we build
# ------------------------------------------------------------------------------

# msm8953-mainline/lk2nd is archived. Its README sends users here.
lk2nd_repo=https://github.com/msm8916-mainline/lk2nd.git

# The release, and the commit that its tag must point to: a tag can be moved, a
# commit cannot change. For another release, change both.
lk2nd_version=23.1
lk2nd_commit=e9c8b21735c13dd7ace808b1e35451638f0a0c6d

# lk2nd's build target for this chip
lk2nd_target=lk2nd-msm8953

lk2nd_options=(
	# No old Qualcomm device tree list ("QCDT"). With one, other MSM8953 phones hang
	# at the first screen since lk2nd 21. postmarketOS builds without it too.
	LK2ND_QCDTBS=

	# Switch off the splash of the phone's own bootloader, see
	# lk2nd/patches/stop-splash.patch. With a display connected, use 0: otherwise
	# lk2nd's menu is not visible.
	LK2ND_STOP_SPLASH=1
)


# ------------------------------------------------------------------------------
# What "package" looks for in the images
# ------------------------------------------------------------------------------

texts_to_find=(
	"xiaomi,tissot"                         # it knows the Mi A1
	"*TISSOT*"                              # and the name of the phone's own bootloader
	"extlinux"                              # it can read our /boot
	"Continuous splash stopped"             # it switches off the splash
)

# Only the image that always stops in fastboot has this text.
fastboot_text="Fastboot mode was forced with compile-time flag."

# lk2nd keeps the first 512 KiB of the boot partition for itself: "fastboot flash
# boot" writes behind them. So it must fit in there.
max_image_bytes=$((512 * 1024))


# ------------------------------------------------------------------------------
# Directories and files
# ------------------------------------------------------------------------------

repo_dir=$(cd "$(dirname "$0")/.." && pwd)
our_patches_dir=$repo_dir/lk2nd/patches

output_dir=$(realpath --canonicalize-missing "$OUTPUT_DIR")
lk2nd_dir=$output_dir/lk2nd                 # the source of lk2nd
results_dir=$output_dir/dist                # the finished files

# lk2nd's own build directories, one for each image. lk2nd also copies a file
# "emmc_appsboot.mbn" two directories above the one we name, as in Android's
# build tree. So we name a directory two levels deep, to keep that copy, which we
# do not use, in $output_dir/normal or $output_dir/fastboot.
normal_build_dir=$output_dir/normal/build/out
fastboot_build_dir=$output_dir/fastboot/build/out

# The names that lk2nd shows as its version
normal_name=$lk2nd_version-$BUILD_NUMBER-nobara
fastboot_name=$normal_name-fastboot

# The files to flash
normal_image=$results_dir/lk2nd-msm8953-$lk2nd_version-nobara.img
fastboot_image=$results_dir/lk2nd-msm8953-$lk2nd_version-nobara-fastboot.img


# ------------------------------------------------------------------------------
# Helper functions
# ------------------------------------------------------------------------------

# Print an error message and stop.
die() {
	echo "ERROR: $*" >&2
	exit 1
}

# Is this text in the file?
# Usage: if contains FILE TEXT; then ...
contains() {
	grep --quiet --text --fixed-strings -- "$2" "$1"
}

# Print a 32-bit number from a file, at a byte offset. Android boot images store
# their numbers with the lowest byte first, as does od on this processor.
# Usage: read_number FILE OFFSET
read_number() {
	od --address-radix=n --format=u4 --skip-bytes="$2" --read-bytes=4 "$1" | tr -d ' '
}


# ------------------------------------------------------------------------------
# Step: fetch
# ------------------------------------------------------------------------------

fetch() {
	local commit
	local our_patch

	# Download one release, without its history.
	rm -rf "$lk2nd_dir"
	git init --quiet "$lk2nd_dir"
	git -C "$lk2nd_dir" fetch --quiet --depth 1 "$lk2nd_repo" "refs/tags/$lk2nd_version"
	git -C "$lk2nd_dir" checkout --quiet --detach FETCH_HEAD

	commit=$(git -C "$lk2nd_dir" rev-parse HEAD)
	if [ "$commit" != "$lk2nd_commit" ]; then
		die "tag $lk2nd_version is commit $commit, not $lk2nd_commit"
	fi
	echo "Source: $lk2nd_version $commit"

	# All of them, in the order of their names
	for our_patch in "$our_patches_dir"/*.patch; do
		[ -e "$our_patch" ] || continue
		echo "Our patch: ${our_patch#"$repo_dir"/}"
		git -C "$lk2nd_dir" apply "$our_patch"
	done
}


# ------------------------------------------------------------------------------
# Step: compile
# ------------------------------------------------------------------------------

compile() {
	rm -rf "$output_dir/normal" "$output_dir/fastboot" "$results_dir"
	mkdir -p "$results_dir"

	build_lk2nd "$normal_build_dir" "$normal_name" 0 "$normal_image"
	build_lk2nd "$fastboot_build_dir" "$fastboot_name" 1 "$fastboot_image"
}

# Run lk2nd's own build once. lk2nd is a 32-bit program, so its compiler is not the
# one that builds the kernel.
# Usage: build_lk2nd BUILD_DIRECTORY VERSION_NAME FORCE_FASTBOOT(0|1) IMAGE
build_lk2nd() {
	local build_dir=$1
	local name=$2
	local force_fastboot=$3
	local image=$4

	mkdir -p "$build_dir"
	make \
		-C "$lk2nd_dir" \
		-j "$(nproc)" \
		BOOTLOADER_OUT="$build_dir" \
		TOOLCHAIN_PREFIX=arm-none-eabi- \
		"${lk2nd_options[@]}" \
		LK2ND_FORCE_FASTBOOT="$force_fastboot" \
		LK2ND_VERSION="$name" \
		"$lk2nd_target"
	cp "$build_dir/build-$lk2nd_target/lk2nd.img" "$image"
}


# ------------------------------------------------------------------------------
# Step: package
# ------------------------------------------------------------------------------

# Look for mistakes that would leave the board without a working lk2nd. This
# cannot prove that it starts: only the board can.
package() {
	check_image "$normal_image" "$normal_name"
	if contains "$normal_image" "$fastboot_text"; then
		die "$(basename "$normal_image") always stops in fastboot"
	fi

	check_image "$fastboot_image" "$fastboot_name"
	if ! contains "$fastboot_image" "$fastboot_text"; then
		die "$(basename "$fastboot_image") does not stop in fastboot"
	fi

	# Write down what the images were built from.
	{
		echo "lk2nd:     $lk2nd_repo"
		echo "           $normal_name ($(git -C "$lk2nd_dir" rev-parse HEAD))"
		echo "Patches:   $(find "$our_patches_dir" -name '*.patch' -printf '%f\n' | sort | xargs)"
		echo "Options:   ${lk2nd_options[*]}"
		echo "Compiler:  $(arm-none-eabi-gcc --version | head -n 1)"
		echo "dtc:       $(dtc --version)"
	} > "$results_dir/SOURCE"

	cd "$results_dir"
	sha256sum -- *.img SOURCE > SHA256SUMS
	ls -l
	cat SOURCE SHA256SUMS
}

# The phone's own bootloader starts Android boot images, version 0, with 2048-byte
# pages. The number at byte 40 is the header version in newer images, and the size
# of a QCDT list in Qualcomm's: it must be 0 here.
# Usage: check_image FILE VERSION_NAME
check_image() {
	local file=$1
	local name=$2
	local file_name
	local text

	file_name=$(basename "$file")

	if [ "$(stat --format=%s "$file")" -gt "$max_image_bytes" ]; then
		die "$file_name is larger than $max_image_bytes bytes"
	fi
	if [ "$(head --bytes=8 "$file")" != "ANDROID!" ]; then
		die "$file_name is not an Android boot image"
	fi
	if [ "$(read_number "$file" 36)" != 2048 ]; then
		die "$file_name does not have 2048-byte pages"
	fi
	if [ "$(read_number "$file" 40)" != 0 ]; then
		die "$file_name has a QCDT list or a newer header"
	fi

	for text in "$name" "${texts_to_find[@]}"; do
		if ! contains "$file" "$text"; then
			die "'$text' is missing in $file_name"
		fi
	done

	echo "$file_name is fine: $name"
}


# ------------------------------------------------------------------------------
# Step: store
# ------------------------------------------------------------------------------

store() {
	# shellcheck source=scripts/store.sh
	source "$repo_dir/scripts/store.sh"
	upload_to_store "$normal_image"
}


# ------------------------------------------------------------------------------
# Start here
# ------------------------------------------------------------------------------

if [[ ! $BUILD_NUMBER =~ ^[0-9]+$ ]]; then
	die "bad BUILD_NUMBER: '$BUILD_NUMBER'"
fi

case ${1:-} in
	fetch)   fetch ;;
	compile) compile ;;
	package) package ;;
	store)   store ;;
	*)       die "usage: $0 fetch|compile|package|store" ;;
esac
