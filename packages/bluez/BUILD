# BlueZ: the Bluetooth service, bluetoothctl and a few tools.
# Newer than Debian's bluez (5.82 in Debian 13), with the same name.

version=5.88-1
description="Bluetooth service and tools, for the Xiaomi Mi A1"

sources=(
	"bluez https://git.kernel.org/pub/scm/bluetooth/bluez.git 34b6f8e0e998728ce9e8e64e280d9d390c511804"
)
licenses=(bluez/COPYING bluez/COPYING.LIB)

build_needs=(
	autoconf automake libtool pkgconf
	libdbus-1-dev libglib2.0-dev libreadline-dev libudev-dev systemd-dev
)
needs=(dbus systemd)

options=(
	# In the same places as in Debian's package: D-Bus and systemd look there.
	--prefix=/usr
	--sysconfdir=/etc
	--localstatedir=/var
	--libexecdir=/usr/libexec
	--with-dbusconfdir=/usr/share
	--with-systemdsystemunitdir=/usr/lib/systemd/system
	--with-systemduserunitdir=/usr/lib/systemd/user

	--enable-client                         # bluetoothctl
	--enable-tools
	--enable-monitor                        # btmon, shows the Bluetooth traffic

	# Of no use here
	--disable-obex                          # sending files
	--disable-cups                          # printers
	--disable-manpages
)

build() {
	cd bluez

	# Debian's compiler options, with all protections: this program talks to
	# whoever is near.
	eval "$(DEB_BUILD_MAINT_OPTIONS=hardening=+all dpkg-buildflags --export=sh)"

	./bootstrap
	./configure "${options[@]}"
	make -j "$(nproc)"
	make DESTDIR="$package_dir" install

	# BlueZ builds this tool, but does not install it.
	install -D -m 755 tools/btmgmt "$package_dir/usr/bin/btmgmt"

	# The service makes this directory itself. It holds the pairings.
	rm -rf "$package_dir/var"

	# Passes the buttons of headphones on to music players: we have none.
	rm -f "$package_dir/usr/bin/mpris-proxy" "$package_dir/usr/lib/systemd/user/mpris-proxy.service"
}

check() {
	check_version "$project_version" "$package_dir/usr/libexec/bluetooth/bluetoothd" --version
	check_version "$project_version" "$package_dir/usr/bin/bluetoothctl" --version
}
