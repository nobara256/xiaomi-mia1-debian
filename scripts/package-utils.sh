# Checks for the finished .deb files. Other scripts read this file with "source". They
# need a function "die".
# shellcheck shell=bash

# Stop if a package is not what its file name says: NAME_VERSION_arm64.deb.
# Usage: check_package FILE DIRECTORY       (DIRECTORY has the contents of the package)
check_package() {
	local file=$1
	local directory=$2
	local file_name
	local expected
	local version
	local package
	local wrong

	file_name=$(basename "$file")

	# The name must agree with what Debian reads inside the package.
	package=$(dpkg-deb --field "$file" Package)
	version=$(dpkg-deb --field "$file" Version)
	dpkg --validate-version "$version"
	expected=${package}_${version#*:}_$(dpkg-deb --field "$file" Architecture).deb
	if [ "$file_name" != "$expected" ]; then
		die "the package $file_name should be called $expected"
	fi
	# A version of ours: 1.6.12-1-nobara, or 1.6.12-1-nobara~devel1 for a test build. The kernel
	# has "mia1" in its name instead.
	if [[ ! $file_name =~ ^[a-z0-9][a-z0-9.+-]+_[0-9][A-Za-z0-9.+]*-[1-9][0-9]*(-nobara)?(~devel[1-9][0-9]*)?_arm64\.deb$ ]]; then
		die "bad package name: $file_name, it must look like NAME_1.2.3-1-nobara_arm64.deb"
	fi
	if [[ $package != mia1-kernel-* && $version != *-nobara* ]]; then
		die "$file_name has no \"-nobara\" in its version, so it looks like Debian's"
	fi
	if [[ $package != mia1-kernel-* && $version != 9:* ]]; then
		die "$file_name has version $version, without \"9:\" in front, so Debian's could replace it"
	fi

	# "arm64" must be true for every program, library and kernel module.
	wrong=$(find "$directory" -type f -print0 |
		xargs -0 file --no-pad --separator '|' |
		awk -F '|' '$2 ~ /^ ELF / && $2 !~ /ARM aarch64/')
	if [ -n "$wrong" ]; then
		die "$file_name has files that are not for arm64: $wrong"
	fi

	echo "Package: $file_name"
}
