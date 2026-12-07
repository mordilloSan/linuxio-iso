#!/bin/sh
# Run by the installer's one late command, with the new system at /target.
# Every step is needed for the machine to boot with a disk missing, so any
# failure fails the install.
set -eu

T=/target

# The installer's own screen says only that a command failed, so the reason is
# shown on a console of its own, as the disk list was.
fail() {
	echo "LinuxIO installer: $*" >&2
	printf '\nLinuxIO installer: %s.\n\nThe install did not finish. Press Enter.\n' "$*" >/run/linuxio-failed.txt
	openvt -s -w -- sh -c 'cat /run/linuxio-failed.txt && read -r _' || true
	exit 1
}
in_target() { curtin in-target --target="$T" -- "$@"; }

MD=$(findmnt -no SOURCE "$T")
[ -b "$MD" ] && [ -d "/sys/block/${MD##*/}/md" ] || fail "$T is not on an md array"

# 1. No boot partition is mounted or checked at boot.
sed -i -E '/[[:space:]]\/boot\/efi[[:space:]]/ s/defaults[[:space:]]+0[[:space:]]+1/noauto,nofail 0 0/' "$T/etc/fstab"
grep -Eq '[[:space:]]/boot/efi[[:space:]].*noauto,nofail' "$T/etc/fstab" ||
	fail "the /boot/efi line of /etc/fstab was not as expected"

# 2. The boot image waits for the mirror only, and 20 s when a disk is missing.
uuid=$(mdadm --detail --export "$MD" | sed -n 's/^MD_UUID=//p')
[ -n "$uuid" ] || fail "could not read the UUID of $MD"
printf 'hostonly_cmdline="no"\nkernel_cmdline="rd.md.uuid=%s rd.retry=30"\n' "$uuid" >"$T/etc/dracut.conf.d/linuxio.conf"

# 3. GRUB cannot record a failed boot on a mirror; do not show its 30 s menu.
mkdir -p "$T/etc/default/grub.d"
echo 'GRUB_RECORDFAIL_TIMEOUT=3' >"$T/etc/default/grub.d/linuxio.cfg"
# Nor keep RAM back for crash dumps: kdump-tools puts crashkernel= on the kernel
# command line, 512 MiB of a 4 to 32 GiB machine, and its purge alone leaves
# that in grub.cfg.
in_target apt-get purge -y kdump-tools kexec-tools makedumpfile crash
in_target update-grub

# 4. A returned member is taken back only with a bitmap, which cannot be added
# while the first sync runs.
mdadm --wait "$MD" || true
mdadm --grow --bitmap=internal "$MD"

# 5. A returned member is taken back.
echo 'POLICY action=re-add' >>"$T/etc/mdadm/mdadm.conf"

# 6. The boot image carries 2 and 5.
in_target update-initramfs -u -k all

# 7. GRUB's list of boot partitions follows the disks present.
install -m 755 /cdrom/linuxio/linuxio-boot-sync "$T/usr/local/sbin/linuxio-boot-sync"
install -m 644 /cdrom/linuxio/linuxio-boot-sync.service "$T/etc/systemd/system/linuxio-boot-sync.service"
in_target systemctl enable linuxio-boot-sync.service
# And a disk that replaces one that is gone is made a system disk by one command.
install -m 755 /cdrom/linuxio/linuxio-system-disk "$T/usr/local/sbin/linuxio-system-disk"

# 8. No snaps, now or later: apt refuses a package that would bring snapd back.
in_target apt-get purge -y snapd lxd-installer
# Nor what serves phones, laptops and other systems on the disks.
in_target apt-get purge -y usbmuxd upower firmware-sof-signed os-prober xauth
# Nor what serves mobile modems, cloud images and LXD guests.
in_target apt-get purge -y modemmanager cloud-initramfs-copymods cloud-initramfs-dyn-netconf overlayroot lxd-agent-loader
# Nor Ubuntu's news: motd-news-config is what makes the login message fetch it
# twice a day, sending the kernel and CPU model, and apt fetches its own after
# each update.
in_target apt-get purge -y motd-news-config
in_target pro config set apt_news=false
printf 'Package: snapd\nPin: release a=*\nPin-Priority: -10\n' >"$T/etc/apt/preferences.d/linuxio-no-snapd.pref"

# 9. apt runs the same check before it installs; added after the apt calls
# above, so that it does not run inside the installer during them.
install -m 644 /cdrom/linuxio/90linuxio-boot-sync "$T/etc/apt/apt.conf.d/90linuxio-boot-sync"

# 10. cloud-init makes the first user on the first boot, so it is removed at
# the end of that boot, not here.
install -m 644 /cdrom/linuxio/linuxio-drop-cloud-init.service "$T/etc/systemd/system/linuxio-drop-cloud-init.service"
in_target systemctl enable linuxio-drop-cloud-init.service

# 11. LinuxIO's package repository is known to apt, from the copy on the ISO,
# so that adding LinuxIO is `apt update` and `apt install linuxio`. Nothing is
# installed from it here and the network is not used.
install -m 644 /cdrom/linuxio/linuxio.sources "$T/etc/apt/sources.list.d/linuxio.sources"

# 12. make: neither Ubuntu's server image nor the ISO's package pool has it,
# so build.sh put its package on the ISO. dpkg, not apt: nothing
# is fetched, and a dependency the image lacks fails the install here.
mkdir "$T/tmp/linuxio-debs"
cp /cdrom/linuxio/debs/*.deb "$T/tmp/linuxio-debs/"
in_target sh -c 'dpkg -i /tmp/linuxio-debs/*.deb' || fail "the packages carried on the ISO could not be installed"
rm -r "$T/tmp/linuxio-debs"
