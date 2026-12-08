#!/bin/bash
# installed.sh [N [linuxio]], as root on the installed system: everything the
# install must leave, on a system that N disks carry, 4 unless given, with
# LinuxIO when the person asked for it and without it otherwise.
# Prints one line per fault and exits 1 when there is any.
set -u
n=${1:-4}
faults=0
bad() {
	echo "installed.sh: $*"
	faults=$((faults + 1))
}

md=$(findmnt -no SOURCE /)
name=${md##*/}
uuid=$(mdadm --detail --export "$md" | sed -n 's/^MD_UUID=//p')

grep -Eq '[[:space:]]/boot/efi[[:space:]].*noauto,nofail[[:space:]]+0[[:space:]]+0' /etc/fstab || bad "/etc/fstab: /boot/efi is not noauto,nofail 0 0"
conf=/etc/dracut.conf.d/linuxio.conf
grep -qx 'hostonly_cmdline="no"' $conf || bad "$conf: no hostonly_cmdline=\"no\""
grep -q "rd.md.uuid=$uuid rd.retry=30" $conf || bad "$conf: not this mirror's UUID with rd.retry=30"
if image=$(lsinitrd /boot/initrd.img 2>&1); then
	case $image in *devexists*) bad "the boot image waits for a device (devexists hook)" ;; esac
else
	bad "lsinitrd could not read the boot image"
fi
[ ! -e /var/lib/linuxio-boot-sync.retry ] || bad "linuxio-boot-sync left its retry mark"
grep -qx 'POLICY action=re-add' /etc/mdadm/mdadm.conf || bad "mdadm.conf: no POLICY action=re-add"
grep -A2 "^$name :" /proc/mdstat | grep -q "\[$n/$n\] \[U*\]" || bad "the mirror is not $n of $n: $(grep -A1 "^$name :" /proc/mdstat | tr -s ' \n' ' ')"
grep -A3 "^$name :" /proc/mdstat | grep -q 'bitmap:' || bad "the mirror has no bitmap"

entries=$(efibootmgr | grep -ci '^Boot[0-9A-F]*\*\? *ubuntu')
[ "$entries" = "$n" ] || bad "$entries Ubuntu firmware entries, not $n"

for d in $(lsblk -dno NAME,TYPE | awk '$2=="disk"{print $1}'); do
	total=$(lsblk -bdno SIZE "/dev/$d")
	used=$(lsblk -bno SIZE,TYPE "/dev/$d" | awk '$2=="part"{s+=$1} END{print s+0}')
	[ $((total - used)) -ge $((2 << 30)) ] || bad "/dev/$d has under 2 GiB left unpartitioned"
done

dpkg-query -W -f='${Status}' snapd 2>/dev/null | grep -q 'ok installed' && bad "snapd is installed"
apt-cache policy snapd | grep -q 'Candidate: (none)' || bad "apt would install snapd again"
for p in cloud-init cloud-init-base cloud-guest-utils eatmydata usbmuxd upower firmware-sof-signed os-prober xauth modemmanager cloud-initramfs-copymods cloud-initramfs-dyn-netconf overlayroot lxd-agent-loader motd-news-config; do
	dpkg-query -W -f='${Status}' $p 2>/dev/null | grep -q 'ok installed' && bad "$p is installed"
done
for p in netplan.io fdisk gdisk ethtool netcat-openbsd software-properties-common curl iproute2 make iputils-ping; do
	dpkg-query -W -f='${Status}' $p 2>/dev/null | grep -q 'ok installed' || bad "$p was removed"
done
# The 8 GiB test partition is too small for Ubuntu's rule to make a swap file; that the rule ran is what shows.
grep -q 'swap suggestion analysis' /var/log/installer/curtin-install.log || bad "the swap size was not left to Ubuntu's rule"
! grep -q crashkernel /proc/cmdline || bad "the kernel command line reserves memory for crash dumps"
dpkg-query -W -f='${Status}' kdump-tools 2>/dev/null | grep -q 'ok installed' && bad "kdump-tools is installed"
apt-get -s autoremove | grep -q '^0 upgraded, 0 newly installed, 0 to remove' || bad "apt still has packages to autoremove"
[ ! -e /etc/cloud ] && [ ! -e /var/lib/cloud ] || bad "cloud-init's first-boot data is still there"
# Without its configuration file the login message's news script fetches nothing.
[ ! -e /etc/default/motd-news ] || bad "the login message still fetches Ubuntu's news"
pro config show | grep -q '^apt_news  *False' || bad "apt still fetches Ubuntu's news"
[ ! -e /snap ] && [ ! -e /var/snap ] && [ ! -e /var/lib/snapd ] || bad "snapd's directories are still there"
units=$(systemctl list-unit-files --no-legend | grep -E '^(snapd|cloud-(init|config|final))' | awk '{print $1}' | tr '\n' ' ')
[ -z "$units" ] || bad "units of snapd or cloud-init are still there: $units"
if [ "${2:-}" = linuxio ]; then
	dpkg-query -W -f='${Status}' linuxio 2>/dev/null | grep -q 'ok installed' || bad "linuxio was asked for and is not installed"
	curl -ksS -o /dev/null --max-time 20 https://127.0.0.1:8090/ || bad "LinuxIO does not answer on port 8090"
else
	dpkg-query -W -f='${Status}' linuxio 2>/dev/null | grep -q 'ok installed' && bad "the installer installed linuxio unasked"
fi
make --version >/dev/null 2>&1 || bad "make does not run"
ping -c1 -W2 127.0.0.1 >/dev/null 2>&1 || bad "ping does not run"
# Ubuntu's full server image, and the first boot's autoremove left what it adds.
for p in man-db vim nano less tmux git htop rsync wget dosfstools parted logrotate cron iptables nftables ufw rsyslog jq strace tcpdump; do
	dpkg-query -W -f='${Status}' $p 2>/dev/null | grep -q 'ok installed' || bad "$p is not installed: Ubuntu's full server image has it"
done
# The live system checked the ISO against its md5sum.txt, which build.sh rewrote without the NVIDIA packages.
grep -q '"result": *"pass"' /var/log/installer/casper-md5check.json || bad "the ISO did not pass its own media check: $(tr -d '\n' </var/log/installer/casper-md5check.json | cut -c1-200)"
# The source file is a copy on the ISO: this is what shows its key still matches the repository.
if ! apt-get update -qq 2>/dev/null || ! apt-cache policy linuxio | grep -q 'Candidate: [0-9]'; then
	bad "apt finds no linuxio package through the installed source file (its key changed, or the repository is unreachable)"
fi
[ "$(systemctl is-enabled linuxio-boot-sync.service 2>/dev/null)" = enabled ] || bad "linuxio-boot-sync.service is not enabled"
dpkg-query -W -f='${Status}' linuxio-iso-tools 2>/dev/null | grep -q 'ok installed' || bad "linuxio-iso-tools is not installed"
grep -q /usr/sbin/linuxio-boot-sync /etc/apt/apt.conf.d/90linuxio-boot-sync || bad "apt does not run linuxio-boot-sync before it installs"
failed=$(systemctl --failed --no-legend | awk '{print $2}' | tr '\n' ' ')
[ -z "$failed" ] || bad "failed units: $failed"

[ $faults = 0 ]
