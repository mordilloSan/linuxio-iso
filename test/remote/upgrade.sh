#!/bin/bash
# upgrade.sh DEB, as root: the package installs over what the 1.0.0 installer
# left, which copied linuxio-boot-sync, its unit and its apt hook in by hand,
# and then over itself. The copies go, and the unit stays enabled and runs.
set -u
faults=0
bad() {
	echo "upgrade.sh: $*"
	faults=$((faults + 1))
}

dpkg -r linuxio-iso-tools >/dev/null 2>&1 || bad "the package could not be removed"
# A copy that fails, so that a unit or a hook still running it shows.
printf '#!/bin/sh\nexit 1\n' >/usr/local/sbin/linuxio-boot-sync
chmod 755 /usr/local/sbin/linuxio-boot-sync
printf '[Service]\nType=oneshot\nExecStart=/usr/local/sbin/linuxio-boot-sync\n\n[Install]\nWantedBy=multi-user.target\n' \
	>/etc/systemd/system/linuxio-boot-sync.service
echo 'DPkg::Pre-Invoke { "/usr/local/sbin/linuxio-boot-sync || true"; };' >/etc/apt/apt.conf.d/90linuxio-boot-sync
systemctl daemon-reload
systemctl enable linuxio-boot-sync.service >/dev/null 2>&1

for turn in "over the 1.0.0 copies" "over itself"; do
	dpkg -i "$1" >/dev/null 2>&1 || bad "dpkg -i failed $turn"
	[ ! -e /usr/local/sbin/linuxio-boot-sync ] && [ ! -e /etc/systemd/system/linuxio-boot-sync.service ] ||
		bad "$turn: the copies of the 1.0.0 installer are still there"
	[ "$(systemctl is-enabled linuxio-boot-sync.service 2>/dev/null)" = enabled ] || bad "$turn: the unit is not enabled"
	systemctl start linuxio-boot-sync.service || bad "$turn: the unit does not run"
	grep -q /usr/sbin/linuxio-boot-sync /etc/apt/apt.conf.d/90linuxio-boot-sync || bad "$turn: apt still runs the old copy"
done
[ $faults = 0 ]
