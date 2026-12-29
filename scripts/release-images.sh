#!/bin/bash
#
# Turn a finished run of the images workflow into a release on GitHub. It publishes the
# same files that you tested on the board, and builds nothing.
#
# Usage: scripts/release-images.sh STEP
#
# The steps, in the order to run them:
#
#   download    Get the files of the run, and check them.
#   package     Pack the images into one compressed file, and write the description.
#   release     Create the release "mia1-images-N", with the next free number.
#
# The release-images workflow on GitHub runs these steps.
# scripts/prepare-images.sh downloads the release to your computer.
#
# The program "gh" reads the repository from GH_REPO, and the key from GH_TOKEN.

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

# The run to release: its number, such as 7, or the long number in its address
IMAGES_RUN=${IMAGES_RUN:-}

# Where everything is created
OUTPUT_DIR=${OUTPUT_DIR:-out}

output_dir=$(realpath --canonicalize-missing "$OUTPUT_DIR")
images_dir=$output_dir/images               # downloads
rootfs_dir=$output_dir/rootfs
results_dir=$output_dir/dist                # the files of the release
notes_file=$output_dir/notes.md             # its description


# ------------------------------------------------------------------------------
# The steps
# ------------------------------------------------------------------------------

# Print an error message and stop.
die() {
	echo "ERROR: $*" >&2
	exit 1
}

download() {
	local runs
	local run
	local number
	local run_id
	local commit
	local dir

	[[ $IMAGES_RUN =~ ^[1-9][0-9]*$ ]] || die "bad IMAGES_RUN: '$IMAGES_RUN', it must be a number"

	runs=$(gh run list --workflow images.yml --status success --limit 1000 \
		--json number,databaseId,headSha --jq '.[] | "\(.number) \(.databaseId) \(.headSha)"')
	run=$(awk -v id="$IMAGES_RUN" '$1 == id || $2 == id' <<< "$runs")
	[ -n "$run" ] || die "there is no finished run $IMAGES_RUN of the images workflow"
	read -r number run_id commit <<< "$run"

	rm -rf "$images_dir" "$rootfs_dir"
	gh run download "$run_id" --name images --dir "$images_dir"
	gh run download "$run_id" --name rootfs --dir "$rootfs_dir"
	for dir in "$images_dir" "$rootfs_dir"; do
		(cd "$dir" && sha256sum --check SHA256SUMS)
	done

	# For the description. The tag of the release names the newest commit instead: GitHub
	# does not let a workflow put a tag on an older commit with other workflow files.
	echo "Run $number of the images workflow, built from commit $commit." > "$output_dir/source"
}

package() {
	rm -rf "$results_dir"
	mkdir -p "$results_dir"

	tar --create --directory "$images_dir" --owner=0 --group=0 \
		SHA256SUMS boot.img system.img userdata.img |
		zstd -T0 -12 -q -o "$results_dir/images.tar.zst"
	cp "$rootfs_dir"/rootfs.* "$results_dir/"
	ls -l "$results_dir"

	{
		echo "Images for the Xiaomi Mi A1 that were tested on the board."
		echo "Get them ready to flash with \`scripts/prepare-images.sh\`."
		echo
		cat "$output_dir/source"
		echo
		echo "| Our packages | Version |"
		echo "|---|---|"
		awk '$1 ~ /^mia1-kernel-/ || $2 ~ /-nobara/ { print "| " $1 " | " $2 " |" }' "$rootfs_dir/rootfs.packages"
	} > "$notes_file"
	cat "$notes_file"
}

release() {
	local tags
	local last
	local name

	tags=$(gh release list --limit 1000 --json tagName --jq '.[].tagName')
	last=$(sed -n 's/^mia1-images-\([0-9]*\)$/\1/p' <<< "$tags" | sort --numeric-sort | tail -n 1)
	name=mia1-images-$((${last:-0} + 1))

	gh release create "$name" --title "$name" --notes-file "$notes_file" "$results_dir"/*
	echo "Released: $name"
}


# ------------------------------------------------------------------------------
# Start here
# ------------------------------------------------------------------------------

case ${1:-} in
	download) download ;;
	package)  package ;;
	release)  release ;;
	*)        die "usage: $0 download|package|release" ;;
esac
