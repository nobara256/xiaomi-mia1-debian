#!/bin/bash
#
# Get the images for the Xiaomi Mi A1 (xiaomi-mia1) ready to flash. Run this on your own
# computer. It needs no root, and never writes to a board.
#
# Usage: scripts/prepare-images.sh [--download BUILD]
#
#   --download release        the newest release: a build that was tested on the board.
#                             This is what you get without the option, too.
#   --download release=2      release 2, "mia1-images-2" on GitHub
#   --download devel          the newest finished run of the images workflow
#   --download devel=7        run number 7 of that workflow. The long number in the
#                             address of the run works too.
#
# Everything is in ~/xiaomi-mia1-images:
#
#   mia1-config               your settings: SSH keys, Wi-Fi, time zone. The script
#                             creates it the first time, and you fill it in.
#   release-2/, devel-7/      one directory for each build, with the images to flash
#                             and how-to-flash.txt
#   release-2/from-github/    the same images without your settings
#
# A build that is there already is not downloaded again. So after changing mia1-config,
# run the script again for the same build.
#
# It needs the GitHub program "gh", logged in with "gh auth login".

# Stop at the first error, also inside functions and pipes, and treat unset
# variables as errors.
set -Eeuo pipefail

# When a command fails, say which one and where.
trap 'echo "ERROR: line $LINENO failed: $BASH_COMMAND" >&2' ERR


# ------------------------------------------------------------------------------
# Settings
#
# Each one can be set as an environment variable of the same name. The value after
# ":-" is the default.
# ------------------------------------------------------------------------------

repo_dir=$(cd "$(dirname "$0")/.." && pwd)

# Where the builds and mia1-config are
IMAGES_DIR=$(realpath --canonicalize-missing "${IMAGES_DIR:-$HOME/xiaomi-mia1-images}")

# Only for the instructions: the program edl (https://github.com/bkerler/edl), and the
# loader that it sends to the board. It must be Xiaomi's, and fit this board.
EDL_COMMAND=${EDL_COMMAND:-$HOME/msm8953-debian-tissot/tools/venv-edl/bin/edl}
EDL_LOADER=${EDL_LOADER:-$HOME/msm8953-debian-tissot/tools/edl/Loaders/xiaomi/000460e100000000_57158eaf1814d78f.bin}

config_file=$IMAGES_DIR/mia1-config

# The images, in the order to flash them. boot.img is the last one: without the files
# in system.img, lk2nd marks its own slot as unbootable.
image_names=(system.img userdata.img boot.img)


# ------------------------------------------------------------------------------
# Helper functions
# ------------------------------------------------------------------------------

# Print an error message and stop.
die() {
	echo "ERROR: $*" >&2
	exit 1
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


# ------------------------------------------------------------------------------
# Your settings: the file mia1-config
# ------------------------------------------------------------------------------

# Without a file, create one and stop.
find_config() {
	[ ! -e "$config_file" ] || return 0

	# It may hold a Wi-Fi password, so nobody else may read it.
	umask 077
	mkdir -p "$IMAGES_DIR"
	print_empty_config > "$config_file"
	echo "Created $config_file, for your settings: SSH keys, Wi-Fi, time zone."
	echo "Fill it in with an editor, then run this script again."
	exit 0
}

print_empty_config() {
	cat <<'END'
# Your settings for the images of the Xiaomi Mi A1. Fill them in, then run:
#
#   scripts/prepare-images.sh
#
# It may hold a Wi-Fi password, so do not share it.
#
# Write values between single quotes, without spaces around the "=". To leave a
# setting out, keep it empty: ''. If a value itself contains a single quote, write
# that quote as '\''

# The name in the prompt (debian@xiaomi-mia1) and on the network
HOST_NAME='xiaomi-mia1'

# Such as 'Asia/Kolkata' or 'Europe/Berlin'. "timedatectl list-timezones" shows all.
TIMEZONE='Etc/UTC'

# Who may log in over SSH: the paths of public keys, separated by spaces.
# Empty: only the USB serial port works at first.
SSH_KEYS='~/.ssh/id_ed25519.pub'

# The board's own SSH identity, which your computer remembers: the path of a private
# key (ed25519, without a password). Empty: the board makes one on its first start,
# and your computer warns you after flashing it again.
SSH_HOST_KEY=''

# 'yes':              the modem and the Wi-Fi/Bluetooth chip never start.
# 'except-bluetooth': only Bluetooth works.
# 'modem':            Wi-Fi and Bluetooth work, only the modem (LTE and GPS) is off.
# Empty:              all radios work. Connect all antennas for that.
RADIOS_OFF='yes'

# The name of your Wi-Fi network. Empty: no Wi-Fi connection.
WIFI_NAME=''

# 8 to 63 characters. Empty means an open network without a password.
WIFI_PASSWORD=''

# Your country's two-letter code, such as 'IN', 'DE' or 'US'. It sets which Wi-Fi
# channels may be used. Empty: the board uses settings that are safe everywhere.
WIFI_COUNTRY=''

# '5' or '2.4': use only this band (GHz). 5 keeps Wi-Fi out of Bluetooth's way.
# Empty: both.
WIFI_BAND=''

# 'yes': let the Wi-Fi chip sleep between the router's signals, so it stays cooler.
WIFI_POWERSAVE=''
END
}

setting_names=(
	HOST_NAME TIMEZONE SSH_KEYS SSH_HOST_KEY RADIOS_OFF
	WIFI_NAME WIFI_PASSWORD WIFI_COUNTRY WIFI_BAND WIFI_POWERSAVE
)

read_settings() {
	local name

	chmod 600 "$config_file"

	# Find spelling mistakes in the names. Otherwise such a line would do nothing.
	for name in $(sed -nE 's/^[[:space:]]*([A-Za-z_0-9]+)=.*/\1/p' "$config_file"); do
		if [[ " ${setting_names[*]} " != *" $name "* ]]; then
			die "unknown setting in mia1-config: $name"
		fi
	done

	# Settings that are not in the file are empty. The file itself is shell code
	# that sets these variables.
	for name in "${setting_names[@]}"; do
		printf -v "$name" '%s' ''
	done
	# shellcheck source=/dev/null
	source "$config_file"

	HOST_NAME=${HOST_NAME:-xiaomi-mia1}
	TIMEZONE=${TIMEZONE:-Etc/UTC}
}

# Stop if a setting has a value we do not expect. Empty values are fine.
# Usage: check_setting NAME PATTERN EXPLANATION
check_setting() {
	local value=${!1}           # the value of the variable whose name is in $1
	local LC_ALL=C              # ranges such as a-z depend on the language otherwise

	if [ -n "$value" ] && [[ ! $value =~ ^($2)$ ]]; then
		die "$1 in mia1-config: $3"
	fi
}

check_settings() {
	local name

	check_setting HOST_NAME '[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?' "only a-z, 0-9 and - are allowed"
	check_setting TIMEZONE '[A-Za-z0-9_+-]+(/[A-Za-z0-9_+-]+)*' "must look like Asia/Kolkata"
	check_setting RADIOS_OFF 'yes|except-bluetooth|modem' "must be 'yes', 'except-bluetooth', 'modem' or empty"
	check_setting WIFI_NAME '[^[:cntrl:]]+' "must be one line of normal characters"
	check_setting WIFI_PASSWORD '[ -~]{8,63}' "must have 8 to 63 characters, without accents or emoji"
	check_setting WIFI_COUNTRY '[A-Z][A-Z]' "must be two capital letters, such as IN"
	check_setting WIFI_BAND '5|2\.4' "must be '5', '2.4' or empty"
	check_setting WIFI_POWERSAVE 'yes' "must be 'yes' or empty"

	if [ "$(printf '%s' "$WIFI_NAME" | wc -c)" -gt 32 ]; then
		die "WIFI_NAME in mia1-config: Wi-Fi names have at most 32 characters"
	fi
	if [ -z "$WIFI_NAME" ]; then
		for name in WIFI_PASSWORD WIFI_BAND WIFI_POWERSAVE; do
			[ -z "${!name}" ] || die "$name in mia1-config needs WIFI_NAME too"
		done
	elif [ -n "$RADIOS_OFF" ] && [ "$RADIOS_OFF" != modem ]; then
		die "RADIOS_OFF in mia1-config turns Wi-Fi off too, so WIFI_NAME must be empty"
	elif [ -z "$WIFI_PASSWORD" ]; then
		echo "WARNING: WIFI_PASSWORD is empty, so '$WIFI_NAME' must be an open network"
	fi
}


# ------------------------------------------------------------------------------
# Download
#
# These functions work with "kind" (release or devel) and "id" (its number).
# ------------------------------------------------------------------------------

# Usage: read_download_option BUILD
read_download_option() {
	if [[ ! $1 =~ ^(release|devel)(=([1-9][0-9]*))?$ ]]; then
		die "bad --download '$1', it must be release, release=ID, devel or devel=ID"
	fi
	kind=${BASH_REMATCH[1]}
	id=${BASH_REMATCH[3]:-}
}

set_build_dir() {
	build_dir=$IMAGES_DIR/$kind-$id
	download_dir=$build_dir/from-github
	work_dir=$build_dir/partial
}

# Delete unfinished files, and the directory of the build if nothing else is in it.
# This runs whenever the script ends.
clean_up() {
	if [ -n "${build_dir:-}" ] && [ -d "$build_dir" ]; then
		rm -rf "$download_dir.partial" "$work_dir"
		rmdir --ignore-fail-on-non-empty "$build_dir"
	fi
}

# Find the build and download it, if it is not there yet.
get_build() {
	if [ -n "$id" ]; then
		set_build_dir
	fi
	if [ -z "$id" ] || [ ! -d "$download_dir" ]; then
		"find_$kind"
		set_build_dir
	fi

	if [ -d "$download_dir" ]; then
		echo "Build: $kind $id, which is in $build_dir already"
	else
		echo "Build: $kind $id, downloading it to $build_dir ..."
		rm -rf "$download_dir.partial"
		mkdir -p "$download_dir.partial"
		"download_$kind" "$download_dir.partial"
		mv "$download_dir.partial" "$download_dir"
	fi

	echo "Checking the download ..."
	(cd "$download_dir" && sha256sum --check --quiet SHA256SUMS) ||
		die "the download is damaged. Delete $download_dir and run this again"
}

# Set "id" to the newest release, or check that the chosen one exists.
find_release() {
	local ids

	ids=$(gh release list --limit 1000 --exclude-drafts --json tagName --jq '.[].tagName') ||
		die "cannot read the releases from GitHub"
	ids=$(sed -n 's/^mia1-images-\([0-9]*\)$/\1/p' <<< "$ids" | sort --numeric-sort)
	if [ -z "$ids" ]; then
		die "there is no release of the images yet. For the newest build: --download devel"
	fi
	if [ -z "$id" ]; then
		id=$(tail -n 1 <<< "$ids")
	elif ! grep --quiet --line-regexp "$id" <<< "$ids"; then
		die "there is no release $id. There are: $(tr '\n' ' ' <<< "$ids")"
	fi
}

# Usage: download_release DIRECTORY
download_release() {
	gh release download "mia1-images-$id" --pattern images.tar.zst --dir "$1" ||
		die "cannot download release $id"
	tar --extract --zstd --file "$1/images.tar.zst" --directory "$1" --no-same-owner \
		SHA256SUMS "${image_names[@]}"
	rm "$1/images.tar.zst"
}

# Set "id" to the number of the newest run, or of the chosen one, and "run_id" to its
# long number, which gh needs.
find_devel() {
	local runs
	local run

	runs=$(gh run list --workflow images.yml --status success --limit 1000 \
		--json number,databaseId --jq '.[] | "\(.number) \(.databaseId)"') ||
		die "cannot read the builds from GitHub"
	[ -n "$runs" ] || die "there is no finished build, run the images workflow first"

	if [ -z "$id" ]; then
		run=$(sort --numeric-sort <<< "$runs" | tail -n 1)
	else
		run=$(awk -v id="$id" '$1 == id || $2 == id' <<< "$runs")
		[ -n "$run" ] || die "there is no finished run $id of the images workflow"
	fi
	read -r id run_id <<< "$run"
}

# Usage: download_devel DIRECTORY
download_devel() {
	gh run download "$run_id" --name images --dir "$1" ||
		die "cannot download run $id. GitHub deletes the images of a run after 90 days"
}


# ------------------------------------------------------------------------------
# Write the settings into userdata.img
# ------------------------------------------------------------------------------

write_settings() {
	echo "$HOST_NAME" | put_file 644 0 /etc/hostname
	look_into "$image" 'cat /etc/hosts' |
		sed "s/^127\.0\.1\.1.*/127.0.1.1 $HOST_NAME/" | put_file 644 0 /etc/hosts

	is_in_image "$image" "/usr/share/zoneinfo/$TIMEZONE" ||
		die "TIMEZONE in mia1-config: there is no time zone $TIMEZONE"
	put_link /etc/localtime "/usr/share/zoneinfo/$TIMEZONE"

	write_ssh_keys
	if [ -n "$RADIOS_OFF" ]; then
		print_radios_off | put_file 644 0 /etc/modprobe.d/radios-off.conf
	fi
	if [ -n "$WIFI_NAME" ]; then
		# NetworkManager ignores connections that other users can read.
		print_wifi_connection |
			put_file 600 0 /etc/NetworkManager/system-connections/wifi.nmconnection
	fi
	if [ -n "$WIFI_COUNTRY" ]; then
		write_wifi_country
	fi
}

write_ssh_keys() {
	local keys=$work_dir/files/authorized_keys
	local host_key=${SSH_HOST_KEY/#\~/$HOME}
	local file

	: > "$keys"
	for file in $SSH_KEYS; do
		file=${file/#\~/$HOME}
		if [ ! -f "$file" ] || grep --quiet 'PRIVATE KEY' "$file" ||
			! ssh-keygen -l -f "$file" > /dev/null 2>&1; then
			die "SSH_KEYS in mia1-config: $file is not a public key"
		fi
		echo "May log in: $file"
		# The empty "echo" is for a file without a newline at its end.
		{ cat "$file"; echo; } >> "$keys"
	done
	if [ -s "$keys" ]; then
		# 1000 is the user debian.
		put_file 600 1000 /home/debian/.ssh/authorized_keys < "$keys"
	else
		echo "WARNING: SSH_KEYS is empty, so you can only log in over the USB serial port"
	fi

	if [ -n "$host_key" ]; then
		# "-P ''" makes this fail for a key with a password.
		if ! ssh-keygen -y -P '' -f "$host_key" > "$work_dir/files/host_key.pub" 2> /dev/null ||
			[[ $(cat "$work_dir/files/host_key.pub") != ssh-ed25519\ * ]]; then
			die "SSH_HOST_KEY in mia1-config must be a private ed25519 key without a password"
		fi
		put_file 600 0 /etc/ssh/ssh_host_ed25519_key < "$host_key"
		put_file 644 0 /etc/ssh/ssh_host_ed25519_key.pub < "$work_dir/files/host_key.pub"
	fi
}

# "install ... /bin/false" stops a driver, also if another one asks for it.
print_radios_off() {
	echo "# From RADIOS_OFF in the image's settings. To use these radios, connect their"
	echo "# antennas, delete this file and restart."
	echo "# Modem (LTE and GPS)"
	echo "install qcom_q6v5_mss /bin/false"
	if [ "$RADIOS_OFF" != modem ]; then
		echo "# Wi-Fi"
		echo "install wcn36xx /bin/false"
	fi
	if [ "$RADIOS_OFF" = yes ]; then
		echo "# Bluetooth, and the chip that it shares with Wi-Fi"
		echo "install btqcomsmd /bin/false"
		echo "install wcnss_ctrl /bin/false"
		echo "install qcom_wcnss_pil /bin/false"
	fi
}

print_wifi_connection() {
	echo "[connection]"
	echo "id=wifi"
	echo "type=wifi"
	# Never give up: after a power cut the board starts faster than the router.
	echo "autoconnect-retries=0"

	echo
	echo "[wifi]"
	echo "mode=infrastructure"
	# A semicolon would separate a list here, so it needs a backslash of its own.
	echo "ssid=$(escape_connection_value "${WIFI_NAME//;/\\;}")"
	case $WIFI_BAND in
		5)   echo "band=a" ;;
		2.4) echo "band=bg" ;;
	esac
	if [ "$WIFI_POWERSAVE" = yes ]; then
		echo "powersave=3"              # on. wifi-powersave-off.conf turns it off
	fi

	if [ -n "$WIFI_PASSWORD" ]; then
		echo
		echo "[wifi-security]"
		echo "key-mgmt=wpa-psk"
		echo "psk=$(escape_connection_value "$WIFI_PASSWORD")"
	fi

	echo
	echo "[ipv4]"
	echo "method=auto"
	echo
	echo "[ipv6]"
	echo "method=auto"
}

# In these files a backslash has a special meaning, and spaces at the start and
# the end get lost. Write them in the way NetworkManager reads them correctly.
# Usage: escape_connection_value TEXT
escape_connection_value() {
	printf '%s\n' "$1" | sed -e 's/\\/\\\\/g' -e 's/^ /\\s/' -e 's/ $/\\s/'
}

# Set the Wi-Fi country before NetworkManager starts. The kernel looks for the
# list of countries before / is mounted and does not find it, so "iw reg reload"
# makes it look again.
write_wifi_country() {
	# In /usr/lib and not in /etc, because the first start turns off units in /etc
	# that the image's own list does not know.
	local units=/usr/lib/systemd/system

	put_file 644 0 "$units/wifi-country.service" <<-END
		[Unit]
		Description=Set the Wi-Fi country to $WIFI_COUNTRY
		Before=NetworkManager.service

		[Service]
		Type=oneshot
		RemainAfterExit=yes
		ExecStart=/usr/sbin/iw reg reload
		ExecStart=/usr/sbin/iw reg set $WIFI_COUNTRY
	END
	put_link "$units/NetworkManager.service.wants/wifi-country.service" ../wifi-country.service
}


# ------------------------------------------------------------------------------
# Writing into an image, without root
#
# debugfs always says that it succeeded, so read everything back.
# ------------------------------------------------------------------------------

# Run debugfs commands from standard input.
change_image() {
	debugfs -w -f - "$image" > /dev/null 2>&1
}

# Make the directory of a file, if it is not there.
# Usage: make_directory_for PATH
make_directory_for() {
	local dir

	dir=$(dirname "$1")
	is_in_image "$image" "$dir" && return
	is_in_image "$image" "$(dirname "$dir")" || die "$(dirname "$dir") is not in the image"
	change_image <<-END
		mkdir "$dir"
		sif "$dir" mode 040755
	END
	is_in_image "$image" "$dir" || die "could not make $dir in the image"
}

# Write the text from standard input to a file in the image.
# Usage: ... | put_file MODE USER_ID PATH
put_file() {
	local mode=$1
	local user=$2
	local path=$3
	local file=$work_dir/files/new
	local info

	cat > "$file"
	make_directory_for "$path"
	if is_in_image "$image" "$path"; then
		echo "rm \"$path\"" | change_image
	fi
	change_image <<-END
		write "$file" "$path"
		sif "$path" mode 0100$mode
		sif "$path" uid $user
		sif "$path" gid $user
	END

	# "Mode: 0600 ... User: 1000 Group: 1000", on two lines
	info=$(look_into "$image" "stat \"$path\"" | tr -s ' \n' ' ')
	if ! look_into "$image" "cat \"$path\"" | cmp --quiet - "$file" ||
		[[ $info != *" Mode: 0$mode "*" User: $user Group: $user "* ]]; then
		die "could not write $path into the image"
	fi
}

# Usage: put_link PATH TARGET
put_link() {
	make_directory_for "$1"
	if is_in_image "$image" "$1"; then
		echo "rm \"$1\"" | change_image
	fi
	echo "symlink \"$1\" \"$2\"" | change_image
	if ! look_into "$image" "stat \"$1\"" | grep --quiet --fixed-strings "$2"; then
		die "could not write the link $1 into the image"
	fi
}


# ------------------------------------------------------------------------------
# How to flash
# ------------------------------------------------------------------------------

# Usage: print_instructions DIRECTORY
print_instructions() {
	local dir=$1
	local edl="edl"
	local loader="LOADER"
	local name
	local -A partition=([system.img]=system_a [userdata.img]=userdata [boot.img]=boot_a)

	# Where these partitions start, in sectors of 512 bytes, on the 64 GB model
	local -A first_sector=([system.img]=1185792 [userdata.img]=14550032 [boot.img]=921600)
	local sectors

	[ ! -x "$EDL_COMMAND" ] || edl=$EDL_COMMAND
	[ ! -f "$EDL_LOADER" ] || loader=$EDL_LOADER

	cat <<-END
		HOW TO FLASH

		This deletes everything in Debian on the board. Back up what you need first, and
		the board's own partitions too (persist, modemst1, modemst2, fsg, fsc, sec): they
		exist only once. Nothing below writes to those.

		Keep the order: boot.img is the last one. Stop at the first error.
		All of this is for slot a, which must be the active one.

		  cd "$dir"


		WITH FASTBOOT

		If Debian starts on the board, "sudo systemctl reboot bootloader" should lead there.
		That is not tested yet. If it starts Debian again, use EDL.

		The phone's own bootloader and lk2nd both have a fastboot mode. Look which one it is:

		  fastboot getvar current-slot      # must say: a
		  fastboot getvar product

		Then, in both:

		  fastboot flash system_a system.img
		  fastboot flash userdata userdata.img

		Last, if the product is "lk2nd-msm8953":

		  fastboot flash lk2nd boot.img     # not boot_a: lk2nd would write to the wrong place

		or if it is anything else, the phone's own bootloader:

		  fastboot flash boot_a boot.img

		And start it:

		  fastboot reboot


		OVER EDL

		Enter EDL with the test points on the board, or from lk2nd's fastboot with
		"fastboot oem reboot-edl". "lsusb" then shows 05c6:9008.
	END
	if [ "$loader" = LOADER ]; then
		echo "Write the path of Xiaomi's loader for this board instead of LOADER."
	fi
	cat <<-END

		  mia1_edl() { "$edl" "\$@" --memory=emmc --loader="$loader"; }
		  mia1_edl printgpt                 # look at the partitions, writes nothing

		The numbers below are for the 64 GB model. Go on only if printgpt shows these offsets:
		boot_a 0x1c200000, system_a 0x24300000, userdata 0x1bc082000.

	END
	for name in "${image_names[@]}"; do
		echo "  mia1_edl w ${partition[$name]} $name"
	done
	cat <<-END

		Read everything back and compare. "cmp" prints nothing if it is right:

	END
	for name in "${image_names[@]}"; do
		sectors=$((($(stat --format=%s "$dir/$name") + 511) / 512))
		echo "  mia1_edl rs ${first_sector[$name]} $sectors check.bin && cmp --bytes=$(stat --format=%s "$dir/$name") $name check.bin"
	done
	cat <<-END

		And start it:

		  rm check.bin
		  "$edl" reset --loader="$loader"
	END
}


# ------------------------------------------------------------------------------
# Start here
# ------------------------------------------------------------------------------

usage="usage: $0 [--download release|release=ID|devel|devel=ID]"
case $# in
	0) read_download_option release ;;
	2) [ "$1" = --download ] || die "$usage"
	   read_download_option "$2" ;;
	*) die "$usage" ;;
esac
for program in gh debugfs e2fsck ssh-keygen zstd; do
	command -v "$program" > /dev/null || die "the program $program is missing"
done

# gh finds out from the current directory which repository it is.
cd "$repo_dir"

find_config
read_settings
check_settings

# The images will hold secrets, so nobody else may read them.
umask 077
trap clean_up EXIT
get_build

rm -rf "$work_dir"
mkdir -p "$work_dir/files"
for name in "${image_names[@]}"; do
	cp --reflink=auto "$download_dir/$name" "$work_dir/$name"
done
image=$work_dir/userdata.img
write_settings
e2fsck -f -n "$image" > /dev/null 2>&1 || die "userdata.img has a damaged filesystem"

for name in "${image_names[@]}"; do
	mv -f "$work_dir/$name" "$build_dir/$name"
done
print_instructions "$build_dir" > "$build_dir/how-to-flash.txt"

echo
cat "$build_dir/how-to-flash.txt"
echo
echo "The images are in $build_dir, and this text is there in how-to-flash.txt."
echo "They hold your settings, so do not share them."
