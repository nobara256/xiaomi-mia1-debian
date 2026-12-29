#!/bin/bash
#
# Build our own Debian packages, from the recipes in packages/, and keep the
# finished ones in a store on GitHub.
#
# Usage: scripts/build-packages.sh STEP
#
#   build       Build the packages in PACKAGES, one after the other, and put each
#               one into the store as soon as it is finished.
#   download    Get the latest version of every package from the store, for the
#               root filesystem.
#
# Every directory in packages/ with a file BUILD is a package. How to write one:
# packages/README.md.
#
# The packages workflow on GitHub runs "build", as root in a Debian arm64
# container. It has to be the Debian release of the board, because the programs
# use its libraries. The finished files are in $OUTPUT_DIR/dist.
#
# The store is the release "packages" of our GitHub repository. It has one file for
# each package, which stays until a newer build replaces it.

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

# What to build: names of packages, separated by spaces, or "all". Empty: the
# packages whose version is not in the store yet.
PACKAGES=${PACKAGES:-}

# For a test build: a number. 1 makes 1.6.12-2-nobara~devel1 out of 1.6.12-2-nobara. Debian
# sorts that before 1.6.12-2-nobara, so the release is an update to it. Test builds do not go
# into the store. Empty for a release.
DEVEL=${DEVEL:-}

# Where everything is created, outside of the repository
OUTPUT_DIR=${OUTPUT_DIR:-$HOME/msm8953-debian-tissot/build/packages}


# ------------------------------------------------------------------------------
# Names and directories
# ------------------------------------------------------------------------------

# Our packages have the same names as Debian's, so they are updates to those. This is at
# the end of their versions, such as 1.6.12-1-nobara, and shows which ones are ours.
version_mark=-nobara

# This is in front of their versions. Debian compares it first, so ours always count as
# newer, whatever version Debian releases. Never lower it: apt would refuse the update.
# It is not in the file names, as in all Debian packages.
version_epoch=9:

architecture=arm64
maintainer="nobara256 <37484578+nobara256@users.noreply.github.com>"
homepage=https://github.com/nobara256/xiaomi-mia1-debian

repo_dir=$(cd "$(dirname "$0")/.." && pwd)
recipes_dir=$repo_dir/packages

output_dir=$(realpath --canonicalize-missing "$OUTPUT_DIR")
results_dir=$output_dir/dist                # the finished packages

# A recipe that uses one of these names for itself stops with an error.
readonly version_mark version_epoch architecture maintainer homepage
readonly repo_dir recipes_dir output_dir results_dir


# ------------------------------------------------------------------------------
# Helper functions
# ------------------------------------------------------------------------------

# Print an error message and stop.
die() {
	echo "ERROR: $*" >&2
	exit 1
}

# Print a headline, to find the way in a long log.
headline() {
	echo
	echo "== $*"
}

# Print the names of all packages, one per line.
list_packages() {
	local recipe

	for recipe in "$recipes_dir"/*/BUILD; do
		basename "$(dirname "$recipe")"
	done
}

# Read a recipe into variables and functions. Always do this in a subshell, "( )",
# so that nothing is left over for the next package.
# Usage: load_recipe NAME
load_recipe() {
	recipe_dir=$recipes_dir/$1

	version='' description=''
	sources=() licenses=() build_needs=() needs=() replaces=()
	check() { :; }

	# shellcheck source=/dev/null
	source "$recipe_dir/BUILD"

	if [[ ! $version =~ ^[0-9][A-Za-z0-9.+]*-[1-9][0-9]*$ ]]; then
		die "packages/$1/BUILD: bad version '$version', it must look like 1.6.12-1"
	fi
	if [ -z "$description" ] || [ ${#sources[@]} = 0 ] || [ ${#licenses[@]} = 0 ]; then
		die "packages/$1/BUILD: description, sources and licenses must be set"
	fi
	project_version=${version%-*}
	version=$version_epoch$version$version_mark${DEVEL:+~devel$DEVEL}
}

# Stop if a program does not report the version that it should have. For check().
# Usage: check_version VERSION PROGRAM ARGUMENT...
check_version() {
	local wanted=$1
	local answer
	shift

	answer=$("$@")
	echo "$answer"
	if ! grep --quiet --word-regexp --fixed-strings -- "$wanted" <<< "$answer"; then
		die "$(basename "$1") is not version $wanted"
	fi
}

# Print the file name of a package, such as pipewire_1.6.12-1-nobara_arm64.deb
# Usage: package_file NAME
package_file() {
	(
		load_recipe "$1"
		echo "${1}_${version#"$version_epoch"}_$architecture.deb"
	)
}

# Install Debian packages on this machine: names, or paths of .deb files.
install_here() {
	DEBIAN_FRONTEND=noninteractive \
		apt-get install --yes --no-install-recommends "$@"
}


# ------------------------------------------------------------------------------
# The store
# ------------------------------------------------------------------------------

# list_store, is_in_store and upload_to_store
# shellcheck source=scripts/store.sh
source "$repo_dir/scripts/store.sh"

# check_package
# shellcheck source=scripts/package-utils.sh
source "$repo_dir/scripts/package-utils.sh"

# Print the name of a package's file in the store, or nothing.
# Usage: find_in_store NAME
find_in_store() {
	local files

	files=$(list_store)
	sed -n "/^${1}_[^_]*_$architecture\.deb$/p" <<< "$files" | sort --version-sort | tail -n 1
}

# Usage: get_from_store NAME DIRECTORY
get_from_store() {
	local file

	file=$(find_in_store "$1")
	if [ -z "$file" ]; then
		die "$1 is not in the store, build it first"
	fi
	download_from_store "$file" "$2"
}

# Put a package into the store, and take its older versions out.
# Usage: put_into_store NAME FILE
put_into_store() {
	local name=$1
	local file=$2
	local files
	local old_file

	upload_to_store "$file"

	files=$(list_store)
	for old_file in $(sed -n "/^${name}_[^_]*_$architecture\.deb$/p" <<< "$files"); do
		if [ "$old_file" != "$(basename "$file")" ]; then
			gh release delete-asset "$store" "$old_file" --yes
		fi
	done
}


# ------------------------------------------------------------------------------
# Step: build
# ------------------------------------------------------------------------------

selected=()                                 # names of the packages to build
declare -A state                            # of each package: building or done

build_packages() {
	local name

	if [ "$(id -u)" != 0 ] || [ "$(dpkg --print-architecture)" != "$architecture" ]; then
		die "run this as root on a Debian $architecture machine, as the packages workflow does"
	fi

	select_packages
	if [ ${#selected[@]} = 0 ]; then
		echo "Nothing to build: the store has every package in its current version."
		return
	fi
	echo "To build: ${selected[*]}"

	rm -rf "$results_dir"
	mkdir -p "$results_dir"
	apt-get update

	for name in "${selected[@]}"; do
		build_package "$name"
	done

	headline "Finished"
	ls -l "$results_dir"
}

# Fill the list "selected" from the setting PACKAGES.
select_packages() {
	local files
	local file
	local name

	case $PACKAGES in
		'')
			files=$(list_store)
			for name in $(list_packages); do
				# The store only has releases, so compare without "~devel".
				file=$(DEVEL='' package_file "$name")
				if grep --quiet --line-regexp --fixed-strings "$file" <<< "$files"; then
					echo "Skipped, already in the store: $file"
				else
					selected+=("$name")
				fi
			done
			;;
		all)
			mapfile -t selected < <(list_packages)
			;;
		*)
			for name in $PACKAGES; do
				[ -f "$recipes_dir/$name/BUILD" ] || die "there is no packages/$name/BUILD"
				selected+=("$name")
			done
			;;
	esac
}

# Build one package, install it here, and put it into the store.
# Usage: build_package NAME
build_package() {
	local name=$1
	local file
	local own_packages
	local own_package

	case ${state[$name]:-} in
		done) return ;;                     # another package needed it already
		building) die "$name needs itself, through the build_needs of our packages" ;;
	esac
	state[$name]=building

	# Our own packages that this one is compiled against come first.
	own_packages=$(
		load_recipe "$name"
		for own_package in "${build_needs[@]}"; do
			if [ -f "$recipes_dir/$own_package/BUILD" ]; then
				echo "$own_package"
			fi
		done
	)
	for own_package in $own_packages; do
		if [[ " ${selected[*]} " == *" $own_package "* ]]; then
			build_package "$own_package"
		else
			get_from_store "$own_package" "$output_dir/from-store"
			install_here "$output_dir/from-store/$own_package"_*.deb
		fi
	done

	file=$results_dir/$(package_file "$name")
	headline "Building $(basename "$file")"
	( make_package "$name" "$file" )

	# This proves that it can be installed, and lets the next ones use it.
	headline "Installing $(basename "$file") here"
	install_here "$file"

	if [ -z "$DEVEL" ]; then
		put_into_store "$name" "$file"
	fi
	state[$name]=done
}

# The recipe's functions run in here. They can use:
#   $source_dir        has one directory for each source
#   $package_dir       the contents of the package: install into this
#   $recipe_dir        the package's directory in packages/
#   $project_version   the version without our own number, such as 1.6.12
#
# Usage: make_package NAME FILE
make_package() {
	local package=$1
	local deb_file=$2
	local work_dir=$output_dir/$1
	local control_dir
	local binaries=()

	load_recipe "$1"
	source_dir=$work_dir/source
	package_dir=$work_dir/root
	control_dir=$package_dir/DEBIAN

	rm -rf "$work_dir"
	mkdir -p "$source_dir" "$package_dir"

	install_here "${build_needs[@]}"
	fetch_sources
	apply_patches

	cd "$source_dir"
	build
	cd "$source_dir"
	check

	if [ -d "$recipe_dir/files" ]; then
		cp --recursive --no-dereference "$recipe_dir/files/." "$package_dir/"
	fi
	check_locations
	write_copyright

	# Everything belongs to root ("dpkg-deb" does that). Directories can be entered
	# and files read by everyone, changed by root only.
	chmod --recursive u=rwX,go=rX "$package_dir"

	# Programs and libraries, without their debugging information
	mapfile -t binaries < <(list_binaries)
	if [ ${#binaries[@]} -gt 0 ]; then
		strip --strip-unneeded "${binaries[@]}"
	fi

	mkdir "$control_dir"
	write_library_list
	write_control
	write_settings_list
	add_package_scripts

	dpkg-deb --root-owner-group --build "$package_dir" "$deb_file"
	check_package "$deb_file" "$package_dir"
	dpkg-deb --info "$deb_file"
	dpkg-deb --contents "$deb_file" | awk '{ print $1, $3, $6, $7, $8 }'
}

# Download the sources: each one is "NAME REPOSITORY COMMIT". A tag can be moved, a
# commit cannot change.
fetch_sources() {
	local line
	local name
	local repository
	local commit

	for line in "${sources[@]}"; do
		read -r name repository commit <<< "$line"
		if [[ ! $commit =~ ^[0-9a-f]{40}$ ]]; then
			die "source $name needs a full commit id, not '$commit'"
		fi
		git init --quiet "$source_dir/$name"
		git -C "$source_dir/$name" fetch --quiet --depth 1 "$repository" "$commit"
		git -C "$source_dir/$name" checkout --quiet --detach FETCH_HEAD
		git -C "$source_dir/$name" log -1 --format="Source: $name %H %s"
	done
}

# Apply patches/SOURCE/*.patch, in the order of their names.
apply_patches() {
	local patch
	local name

	for patch in "$recipe_dir"/patches/*/*.patch; do
		[ -e "$patch" ] || continue
		name=$(basename "$(dirname "$patch")")
		[ -d "$source_dir/$name" ] || die "${patch#"$repo_dir"/}: there is no source $name"
		echo "Our patch: ${patch#"$repo_dir"/}"
		git -C "$source_dir/$name" apply --whitespace=nowarn "$patch"
	done
}

# Print the paths of all programs and libraries in the package.
list_binaries() {
	find "$package_dir" -type f -print0 |
		xargs -0 --no-run-if-empty file --no-pad --separator '|' |
		sed -n 's/|.* ELF .*//p'
}

# On Debian /lib and /bin are links into /usr, and /var and /run belong to the
# running system.
check_locations() {
	local wrong

	wrong=$(find "$package_dir" -mindepth 1 -maxdepth 1 ! -name etc ! -name usr)
	if [ -n "$wrong" ]; then
		die "the package may only have files in /etc and /usr, but has: $wrong"
	fi
}

# Write where the package comes from, and its licenses.
write_copyright() {
	local file=$package_dir/usr/share/doc/$package/copyright
	local license

	mkdir -p "$(dirname "$file")"
	{
		echo "Built by $homepage (packages/$(basename "$recipe_dir")) from:"
		printf '  %s\n' "${sources[@]}"
		for license in "${licenses[@]}"; do
			echo
			echo "---- $license ----"
			echo
			cat "$source_dir/$license"
		done
	} > "$file"
}

# Write which libraries the package has, for itself and for packages that are
# compiled against it. A line "libpipewire-0.3 0 pipewire" means: whoever uses
# libpipewire-0.3.so.0 needs the package pipewire.
write_library_list() {
	local binary

	for binary in "${binaries[@]}"; do
		readelf --dynamic "$binary" |
			sed -nE "s/.*\(SONAME\).*\[(.+)\.so\.([^]]+)\]/\1 \2 $package/p"
	done | LC_ALL=C sort --unique > "$control_dir/shlibs"

	if [ -s "$control_dir/shlibs" ]; then
		# The system must look for new libraries after installing.
		echo "activate-noawait ldconfig" > "$control_dir/triggers"
	else
		rm "$control_dir/shlibs"
	fi
}

# Print the Debian packages whose libraries this package uses, in one line.
find_needed_packages() {
	local options=(-O "-x$package")
	local library_dir

	[ ${#binaries[@]} -gt 0 ] || return 0

	if [ -f "$control_dir/shlibs" ]; then
		options+=("-L$control_dir/shlibs")
		while IFS= read -r library_dir; do
			options+=("-l$library_dir")
		done < <(printf '%s\n' "${binaries[@]}" | grep '\.so' | xargs -n 1 dirname | sort --unique)
	fi

	# dpkg-shlibdeps insists on a file debian/control.
	mkdir -p "$output_dir/shlibdeps/debian"
	printf 'Source: %s\n\nPackage: %s\nArchitecture: any\n' "$package" "$package" \
		> "$output_dir/shlibdeps/debian/control"
	(
		cd "$output_dir/shlibdeps"
		dpkg-shlibdeps "${options[@]}" "${binaries[@]}" | sed -n 's/^shlibs:Depends=//p'
	)
}

# Write the package's description for Debian.
write_control() {
	local libraries
	local all_needs=''
	local others

	libraries=$(find_needed_packages)
	if [ ${#needs[@]} -gt 0 ]; then
		all_needs=$(printf '%s, ' "${needs[@]}")
	fi
	all_needs+=$libraries

	{
		echo "Package: $package"
		echo "Version: $version"
		echo "Architecture: $architecture"
		echo "Maintainer: $maintainer"
		echo "Homepage: $homepage"
		echo "Installed-Size: $(du --summarize --apparent-size --block-size=1K "$package_dir" | cut -f 1)"
		if [ -n "${all_needs%, }" ]; then
			echo "Depends: ${all_needs%, }"
		fi
		if [ ${#replaces[@]} -gt 0 ]; then
			# Debian's package is removed when ours is installed, and ours counts
			# as that package for all others that need it.
			others=$(printf '%s, ' "${replaces[@]}")
			echo "Conflicts: ${others%, }"
			echo "Replaces: ${others%, }"
			others=$(printf "%s (= $version), " "${replaces[@]}")
			echo "Provides: ${others%, }"
		fi
		echo "Section: misc"
		echo "Priority: optional"
		echo "Description: $description"
	} > "$control_dir/control"
}

# List the files in /etc. Updates then keep the user's changes to them.
write_settings_list() {
	if [ -d "$package_dir/etc" ]; then
		(cd "$package_dir" && find etc -type f -printf '/%p\n' | LC_ALL=C sort) \
			> "$control_dir/conffiles"
	fi
}

# Add the scripts that Debian runs when the package is installed or removed, from the
# recipe's directory package/.
add_package_scripts() {
	local script
	local name

	for script in "$recipe_dir"/package/*; do
		[ -e "$script" ] || continue
		name=$(basename "$script")
		case $name in
			preinst | postinst | prerm | postrm) ;;
			*) die "${script#"$repo_dir"/}: the name must be preinst, postinst, prerm or postrm" ;;
		esac
		if [ "$(head -n 1 "$script")" != "#!/bin/sh" ] || ! sh -n "$script"; then
			die "${script#"$repo_dir"/} must be a shell script that starts with #!/bin/sh"
		fi
		install -m 755 "$script" "$control_dir/$name"
	done
}


# ------------------------------------------------------------------------------
# Step: download
# ------------------------------------------------------------------------------

download_packages() {
	local name

	rm -rf "$results_dir"
	for name in $(list_packages); do
		get_from_store "$name" "$results_dir"
		if [ ! -e "$results_dir/$(package_file "$name")" ]; then
			echo "NOTE: packages/$name/BUILD has another version, which is not in the store"
		fi
	done
}


# ------------------------------------------------------------------------------
# Start here
# ------------------------------------------------------------------------------

if [[ ! $PACKAGES =~ ^[a-z0-9.+\ -]*$ ]]; then
	die "bad PACKAGES: '$PACKAGES'"
fi
if [[ ! $DEVEL =~ ^([1-9][0-9]*)?$ ]]; then
	die "bad DEVEL: '$DEVEL', it must be a number"
fi

case ${1:-} in
	build)    build_packages ;;
	download) download_packages ;;
	*)        die "usage: $0 build|download" ;;
esac
