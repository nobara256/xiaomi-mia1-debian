#!/bin/bash
#
# Build the images for the Xiaomi Mi A1 (xiaomi-mia1).
#
#   Image          Partition   Contents
#   boot.img       boot_a      lk2nd, which starts the kernel
#   system.img     system_a    /boot: kernel, device tree, extlinux.conf
#   userdata.img   userdata    /: Debian, the kernel's modules, our own packages
#
# Usage: scripts/build-images.sh STEP
#
# The steps, in the order to run them:
#
#   download    Get the kernel, lk2nd and our own packages from the store.
#   build       Install all of it with Debian, see scripts/build-debian-rootfs.sh.
#               Also makes rootfs.tar.gz, with the same files as userdata.img.
#   images      Make the images.
#   verify      Check them. Lists every problem it finds.
#
# The images workflow on GitHub runs these steps, as root in a Debian arm64
# container. The results are in $OUTPUT_DIR/dist: the images in images/, and
# rootfs.tar.gz with its lists in rootfs/.
#
# They have no settings of yours. scripts/prepare-images.sh downloads the images to
# your computer and adds them.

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

# For a test kernel: the number of a run of the kernel workflow. Empty: the newest
# release in the store.
KERNEL_RUN=${KERNEL_RUN:-}

# Where everything is created, outside of the repository
OUTPUT_DIR=${OUTPUT_DIR:-$HOME/msm8953-debian-tissot/build/images}


# ------------------------------------------------------------------------------
# The images
# ------------------------------------------------------------------------------

lk2nd_pattern='lk2nd-msm8953-[0-9.]*-nobara\.img'

# lk2nd keeps the first 512 KiB of its partition for itself.
max_lk2nd_bytes=$((512 * 1024))

# lk2nd only looks at filesystems over 16 MiB. This leaves room for several kernels,
# and is much faster to flash than the whole partition of 3 GiB.
system_image_bytes=$((256 * 1024 * 1024))

# lk2nd can only read an ext2 filesystem without newer features.
system_features="ext_attr resize_inode dir_index filetype sparse_super large_file"

# The partition userdata of the 64 GB model. The image is only as big as its
# contents, and grows on the first start. Until then it has this much free space.
userdata_partition_bytes=55087439360
userdata_free_mb=64


# ------------------------------------------------------------------------------
# Directories
# ------------------------------------------------------------------------------

repo_dir=$(cd "$(dirname "$0")/.." && pwd)

output_dir=$(realpath --canonicalize-missing "$OUTPUT_DIR")
kernel_dir=$output_dir/kernel               # downloads
lk2nd_dir=$output_dir/lk2nd
packages_dir=$output_dir/packages
system_dir=$output_dir/system               # what build-debian-rootfs.sh makes
images_dir=$output_dir/dist/images          # the finished files
rootfs_dir=$output_dir/dist/rootfs


# ------------------------------------------------------------------------------
# Helper functions
# ------------------------------------------------------------------------------

# Print an error message and stop.
die() {
	echo "ERROR: $*" >&2
	exit 1
}

# Print the path of the only file that fits a pattern.
# Usage: only_file DIRECTORY PATTERN
only_file() {
	local files

	mapfile -t files < <(find "$1" -type f -name "$2")
	if [ ${#files[@]} != 1 ]; then
		die "expected one file $2 in $1, found ${#files[@]}"
	fi
	echo "${files[0]}"
}

# Run a debugfs command that reads. debugfs looks into a filesystem image without
# mounting it, which would need root.
# Usage: look_into IMAGE COMMAND
look_into() {
	debugfs -R "$2" "$1" 2> /dev/null
}

# Usage: if is_in_image IMAGE PATH; then ...
is_in_image() {
	[[ $(look_into "$1" "stat \"$2\"") == Inode:* ]]
}

# Write SHA256SUMS for all files in a directory, and show them.
# Usage: write_checksums DIRECTORY
write_checksums() {
	(
		cd "$1"
		rm -f SHA256SUMS
		sha256sum -- * > "$1.sums"
		mv "$1.sums" SHA256SUMS
		ls -l
		cat SHA256SUMS
	)
}


# ------------------------------------------------------------------------------
# Step: download
# ------------------------------------------------------------------------------

download() {
	local files
	local lk2nd

	# list_store and download_from_store
	# shellcheck source=scripts/store.sh
	source "$repo_dir/scripts/store.sh"

	rm -rf "$kernel_dir" "$lk2nd_dir" "$packages_dir"
	files=$(list_store)

	if [ -n "$KERNEL_RUN" ]; then
		gh run download "$KERNEL_RUN" --pattern 'kernel-*' --dir "$kernel_dir"
		echo "Kernel from run $KERNEL_RUN: $(basename "$(only_file "$kernel_dir" 'mia1-kernel-*.deb')")"
	else
		download_newest_kernel "$files"
	fi

	lk2nd=$(grep --line-regexp "$lk2nd_pattern" <<< "$files" | sort --version-sort | tail -n 1) ||
		die "there is no lk2nd in the store, run the lk2nd-bootloader workflow first"
	download_from_store "$lk2nd" "$lk2nd_dir"

	OUTPUT_DIR=$packages_dir "$repo_dir/scripts/build-packages.sh" download
}

# Usage: download_newest_kernel FILE_NAMES
download_newest_kernel() {
	local kernel

	kernel=$(grep '^mia1-kernel-.*_arm64\.deb$' <<< "$1" | sort --version-sort | tail -n 1) ||
		die "there is no kernel in the store, run the kernel workflow first"
	download_from_store "$kernel" "$kernel_dir"
}


# ------------------------------------------------------------------------------
# Step: build
# ------------------------------------------------------------------------------

build() {
	local step

	export OUTPUT_DIR=$system_dir
	export PACKAGES_DIR=$packages_dir/dist
	KERNEL_PACKAGE=$(only_file "$kernel_dir" 'mia1-kernel-*.deb')
	export KERNEL_PACKAGE

	for step in build verify package; do
		"$repo_dir/scripts/build-debian-rootfs.sh" "$step"
	done
}


# ------------------------------------------------------------------------------
# Step: images
# ------------------------------------------------------------------------------

images() {
	rm -rf "$images_dir" "$rootfs_dir"
	mkdir -p "$images_dir" "$rootfs_dir"

	cp "$(only_file "$lk2nd_dir" '*.img')" "$images_dir/boot.img"
	make_system_image "$system_dir/boot" "$images_dir/system.img"
	make_userdata_image "$system_dir/rootfs" "$images_dir/userdata.img"

	# rootfs.tar.gz, and the lists of packages and services
	cp "$system_dir"/dist/rootfs.* "$rootfs_dir/"

	write_checksums "$images_dir"
	write_checksums "$rootfs_dir"
}

# Usage: make_system_image DIRECTORY IMAGE
make_system_image() {
	truncate --size="$system_image_bytes" "$2"
	mke2fs -q -F \
		-t ext2 \
		-b 4096 -I 256 \
		-O "none,${system_features// /,}" \
		-E no_copy_xattrs \
		-d "$1" \
		"$2"
}

# Usage: make_userdata_image DIRECTORY IMAGE
make_userdata_image() {
	local image=$2
	local content_mb
	local block_count
	local block_bytes=4096

	# First make it too big, because it is not known yet how much space the
	# filesystem needs for itself.
	content_mb=$(du --summarize --block-size=1M "$1" | cut -f 1)
	truncate --size="$((content_mb * 13 / 10 + 128))M" "$image"
	mke2fs -q -F \
		-t ext4 \
		-b "$block_bytes" -I 256 \
		-O metadata_csum,64bit,^orphan_file,^metadata_csum_seed \
		-d "$1" \
		"$image"

	# Then shrink it as far as possible, and add some free space again.
	e2fsck -f -y "$image" > /dev/null
	resize2fs -M "$image" > /dev/null 2>&1
	block_count=$(dumpe2fs -h "$image" 2> /dev/null | awk '/^Block count:/ { print $3 }')
	block_count=$((block_count + userdata_free_mb * 1024 * 1024 / block_bytes))
	resize2fs "$image" "$block_count" > /dev/null 2>&1
	truncate --size="$((block_count * block_bytes))" "$image"
}


# ------------------------------------------------------------------------------
# Step: verify
#
# Every check calls "problem" for each thing that is wrong, and then goes on, so
# you see all problems at once. build-debian-rootfs.sh has checked Debian itself.
# ------------------------------------------------------------------------------

problem_count=0

# Report a problem.
problem() {
	echo "PROBLEM: $*"
	problem_count=$((problem_count + 1))
}

verify() {
	check_boot_image "$images_dir/boot.img"
	check_filesystem "$images_dir/system.img"
	check_filesystem "$images_dir/userdata.img"
	check_system_image "$images_dir/system.img" "$images_dir/userdata.img"
	check_userdata_image "$images_dir/userdata.img"

	if [ "$problem_count" -gt 0 ]; then
		die "found $problem_count problem(s)"
	fi
	echo "The images are fine"
}

# build-lk2nd-bootloader.sh has more checks. These only find a mixed up file.
check_boot_image() {
	if [ "$(head --bytes=8 "$1")" != "ANDROID!" ] ||
		! grep --quiet --text --fixed-strings lk2nd-msm8953 "$1"; then
		problem "boot.img is not lk2nd"
	fi
	if grep --quiet --text --fixed-strings "Fastboot mode was forced" "$1"; then
		problem "boot.img is the lk2nd that never starts a kernel"
	fi
	if [ "$(stat --format=%s "$1")" -gt "$max_lk2nd_bytes" ]; then
		problem "boot.img is larger than $max_lk2nd_bytes bytes"
	fi
}

check_filesystem() {
	if ! e2fsck -f -n "$1" > /dev/null 2>&1; then
		problem "$(basename "$1") has a damaged filesystem"
	fi
}

# Usage: check_system_image SYSTEM_IMAGE USERDATA_IMAGE
check_system_image() {
	local features
	local config
	local kernel_version
	local options
	local option
	local file

	features=$(dumpe2fs -h "$1" 2> /dev/null | sed -n 's/^Filesystem features: *//p')
	if [ "$features" != "$system_features" ]; then
		problem "system.img has features that lk2nd may not know: $features"
	fi

	# One kernel, which is the default. Its entry has the name of its version.
	config=$(look_into "$1" 'cat /extlinux/extlinux.conf')
	kernel_version=$(awk '$1 == "default" { print $2 }' <<< "$config")
	if [ -z "$kernel_version" ] || [ "$(awk '$1 == "label" { print $2 }' <<< "$config")" != "$kernel_version" ]; then
		problem "extlinux.conf does not have exactly one kernel, as the default"
		return
	fi
	echo "Kernel: $kernel_version"

	for file in "/vmlinuz-$kernel_version" "/dtb-$kernel_version"; do
		if ! grep --quiet " $file\$" <<< "$config"; then
			problem "extlinux.conf does not name $file"
		fi
		if ! is_in_image "$1" "$file"; then
			problem "system.img lacks $file"
		fi
	done
	if ! is_in_image "$2" "/usr/lib/modules/$kernel_version/modules.dep"; then
		problem "userdata.img lacks the modules of $kernel_version"
	fi

	options=$(sed -n 's/^ *append //p' <<< "$config")
	for option in root=PARTLABEL=userdata rw rootwait console=ttyMSM0,115200; do
		if [[ " $options " != *" $option "* ]]; then
			problem "extlinux.conf lacks the kernel option $option"
		fi
	done
}

check_userdata_image() {
	local file

	if [ "$(stat --format=%s "$1")" -gt "$userdata_partition_bytes" ]; then
		problem "userdata.img is bigger than its partition"
	fi
	for file in \
		/usr/sbin/msm-firmware-loader.sh \
		/etc/systemd/system/local-fs.target.wants/systemd-growfs-root.service; do
		if ! is_in_image "$1" "$file"; then
			problem "userdata.img lacks $file"
		fi
	done

	# The "4" lets sudo run as root. It gets lost if files are copied carelessly.
	if ! look_into "$1" 'stat /usr/bin/sudo' | grep --quiet 'Mode: *04755'; then
		problem "sudo in userdata.img does not have mode 4755"
	fi
	if ! look_into "$1" 'stat /home/debian' | grep --quiet 'User: *1000 *Group: *1000'; then
		problem "the home directory does not belong to the user debian"
	fi
}


# ------------------------------------------------------------------------------
# Start here
# ------------------------------------------------------------------------------

if [[ ! $KERNEL_RUN =~ ^[0-9]*$ ]]; then
	die "bad KERNEL_RUN: '$KERNEL_RUN', it must be a number"
fi

case ${1:-} in
	build | images)
		if [ "$(uname -m)" != aarch64 ] || [ "$(id -u)" != 0 ]; then
			die "run this as root on an arm64 machine, as the images workflow does"
		fi
		;;
esac

case ${1:-} in
	download) download ;;
	build)    build ;;
	images)   images ;;
	verify)   verify ;;
	*)        die "usage: $0 download|build|images|verify" ;;
esac
