# The store for our finished packages and lk2nd: the release "packages" of our GitHub
# repository. Other scripts read this file with "source". They need a function "die".
#
# The program "gh" reads the repository from GH_REPO, and the key from GH_TOKEN.
# shellcheck shell=bash

readonly store=packages

# Print the names of the files in the store, one per line. None if there is no store
# yet. Any other problem, such as no network, is an error.
list_store() {
	local answer

	if answer=$(gh release view "$store" --json assets --jq '.assets[].name' 2>&1); then
		echo "$answer"
	elif [[ $answer != *"release not found"* ]]; then
		die "cannot read the store: $answer"
	fi
}

# Usage: download_from_store FILE_NAME DIRECTORY
download_from_store() {
	mkdir -p "$2"
	gh release download "$store" --pattern "$1" --dir "$2" --clobber
	echo "From the store: $1"
}

# Is there a file with this name in the store?
# Usage: if is_in_store FILE_NAME; then ...
is_in_store() {
	local files

	files=$(list_store) || exit 1
	grep --quiet --line-regexp --fixed-strings -- "$1" <<< "$files"
}

# Usage: upload_to_store FILE
upload_to_store() {
	local file=$1

	if ! gh release view "$store" > /dev/null 2>&1; then
		gh release create "$store" --latest=false --title "Packages" \
			--notes "Our finished packages and lk2nd. The workflows packages, kernel and lk2nd-bootloader put them here."
	fi
	gh release upload "$store" "$file" --clobber

	if ! is_in_store "$(basename "$file")"; then
		die "$(basename "$file") is not in the store under this name"
	fi
	echo "In the store: $(basename "$file")"
}
