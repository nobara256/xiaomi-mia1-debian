# PipeWire (sound) and WirePlumber (decides what is connected to what).
# Debian's PipeWire can only send LDAC over Bluetooth, ours can also receive it.
#
# Both are in one package, because WirePlumber is compiled against PipeWire.

version=1.6.12-1
wireplumber_version=0.5.21
description="Sound server that can receive LDAC, with WirePlumber $wireplumber_version, for the Xiaomi Mi A1"

sources=(
	"pipewire https://gitlab.freedesktop.org/pipewire/pipewire.git d3069f761fe7d6e54980d55d59de22ce8cdf6bb4"        # 1.6.12
	"wireplumber https://gitlab.freedesktop.org/pipewire/wireplumber.git e1517228aba0b604bfdc410e4ae58a5faee1deba"  # 0.5.21

	# Sony's LDAC library. This copy has the decoder, the one in Android and in
	# Debian only has the encoder. Sony's NOTICE asks for a certification of
	# products that use LDAC.
	"ldac https://github.com/open-vela/external_libldac.git 6e0474c954103ff7aefb7908b97e65522c9208fa"
)
licenses=(pipewire/COPYING wireplumber/LICENSE ldac/NOTICE ldac/LICENSE)

build_needs=(
	gettext meson ninja-build pkgconf python3
	libasound2-dev libbluetooth-dev libdbus-1-dev libfreeaptx-dev libglib2.0-dev
	liblc3-dev liblua5.4-dev libncurses-dev libreadline-dev libsbc-dev
	libsndfile1-dev libsystemd-dev libudev-dev systemd-dev
)
needs=(
	dbus-user-session                       # the user's message bus
	bluez                                   # Bluetooth itself, PipeWire only does the sound
	alsa-ucm-conf                           # describes sound cards
	rtkit                                   # realtime priority for users outside the group pipewire
	systemd
)
# Debian splits PipeWire into several packages. Ours has the files of these too.
replaces=(pipewire-bin pipewire-alsa pipewire-pulse wireplumber)

prefix=/usr/local
library_dir=lib/aarch64-linux-gnu

meson_options=(
	--prefix="$prefix"
	--libdir="$library_dir"
	--sysconfdir=/etc
	--buildtype=debugoptimized              # -O2, as Debian does
	--wrap-mode=nodownload                  # only build what we fetched ourselves
	--auto-features=disabled                # nothing that is not named below
	-Dsystemd-user-unit-dir="$prefix/lib/systemd/user"
)

pipewire_options=(
	# Bluetooth, and the codecs. SBC is always in it, that cannot be turned off.
	-Dbluez5=enabled
	-Dbluez5-codec-ldac=enabled
	-Dbluez5-codec-ldac-dec=enabled
	-Dbluez5-codec-aptx=enabled             # aptX and aptX HD
	-Dbluez5-codec-lc3=enabled
	-Dbluez5-backend-ofono=disabled         # for phone calls
	-Dbluez5-backend-hsphfpd=disabled

	# Sound card, services, tools
	-Dalsa=enabled
	-Dudev=enabled
	-Dudevrulesdir="$prefix/lib/udev/rules.d"
	-Dlibsystemd=enabled
	-Dsystemd-user-service=enabled
	-Dpw-cat=enabled                        # pw-play and pw-record
	-Dsndfile=enabled
	-Dreadline=enabled
	-Dsession-managers=[]                   # we build WirePlumber ourselves

	-Dpipewire-alsa=enabled                 # programs that use ALSA play through PipeWire

	# On by default, but of no use here
	-Dpipewire-jack=disabled
	-Dpipewire-v4l2=disabled
	-Dvideoconvert=disabled
	-Dvideotestsrc=disabled
	-Daudiotestsrc=disabled
	-Dflatpak=disabled
	-Dexamples=disabled
	-Dtests=disabled
	-Drlimits-install=false                 # it is in files/
)

wireplumber_options=(
	-Dsystem-lua=true
	-Dsystemd=enabled
	-Dsystemd-user-service=true
	-Dtests=false
)

build() {
	installed_dir=$package_dir$prefix

	compile_ldac
	compile_with_meson pipewire "$source_dir/build/ldac" "${pipewire_options[@]}"
	make_pipewire_usable
	compile_with_meson wireplumber "$source_dir/build/pkgconfig" "${wireplumber_options[@]}"

	# Only for compiling other programs, and translations
	rm -rf "$installed_dir/include" "$installed_dir/$library_dir/pkgconfig" "$installed_dir/share/locale"
}

# Build Sony's library with the encoder, the decoder and the automatic choice of
# the bitrate (abr) in one file. As separate libraries, the encoder and the decoder
# have functions with the same names, which get mixed up. It is a static library,
# so it becomes part of PipeWire's LDAC file, and Debian's library cannot get in
# the way.
compile_ldac() {
	local dir=$source_dir/build/ldac
	local file
	local part

	mkdir -p "$dir"
	cp ldac/inc/ldacBT.h ldac/abr/inc/ldacBT_abr.h "$dir"

	# The first two include all the other .c files.
	for file in src/ldacBT.c src/ldaclib.c abr/src/ldacBT_abr.c; do
		gcc -O3 -fPIC -fno-merge-constants -Wall -I "$dir" \
			-c "ldac/$file" -o "$dir/$(basename "$file" .c).o"
	done
	ar rcs "$dir/libldacBT.a" "$dir"/*.o

	# PipeWire looks for three libraries. All of them are this one.
	for part in enc dec abr; do
		{
			echo "Name: ldacBT-$part"
			echo "Description: Sony's LDAC library"
			echo "Version: 2.0.72"
			echo "Cflags: -I$dir"
			echo "Libs: -L$dir -lldacBT -lm"
		} > "$dir/ldacBT-$part.pc"
	done
}

# Usage: compile_with_meson SOURCE PKG_CONFIG_DIRECTORY OPTION...
compile_with_meson() {
	local name=$1
	local pkg_config_dir=$2
	shift 2

	PKG_CONFIG_PATH=$pkg_config_dir \
		meson setup "${meson_options[@]}" "$@" "build/$name" "$name"
	meson compile -C "build/$name"
	DESTDIR=$package_dir meson install -C "build/$name" --no-rebuild --quiet
}

# WirePlumber must use the PipeWire we just built. That one is not in /usr/local
# yet, so tell pkg-config where it is now.
make_pipewire_usable() {
	local file

	mkdir -p build/pkgconfig
	for file in "$installed_dir/$library_dir"/pkgconfig/*.pc; do
		sed "s|^prefix=.*|prefix=$installed_dir|" "$file" > "build/pkgconfig/$(basename "$file")"
	done
}

# Start the programs, and load the Bluetooth codecs like PipeWire does. LDAC is also
# tested with a tone.
check() {
	local codecs=$installed_dir/$library_dir/spa-0.2/bluez5/libspa-codec-bluez5
	local -x LD_LIBRARY_PATH=$installed_dir/$library_dir

	check_version "$project_version" "$installed_dir/bin/pipewire" --version
	check_version "$wireplumber_version" "$installed_dir/bin/wireplumber" --version
	unset LD_LIBRARY_PATH

	gcc -O2 -Wall -D_GNU_SOURCE \
		-I pipewire/spa/include -I pipewire/spa/plugins/bluez5 \
		"$recipe_dir/check-codec.c" -o build/check-codec -lm -ldl
	build/check-codec "$codecs-ldac.so" ldac
	build/check-codec "$codecs-aptx.so" aptx_hd aptx
	build/check-codec "$codecs-lc3.so" lc3
}
