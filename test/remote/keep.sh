#!/bin/bash
# keep.sh make|check, as root. make: a small partition after the system's on
# every disk, as a pool is, holding a file that names its disk. check: each
# one is there as it was made.
set -u
faults=0
bad() {
	echo "keep.sh: $*"
	faults=$((faults + 1))
}
for disk in $(lsblk -dnpo PATH,TYPE | awk '$2=="disk"{print $1}'); do
	serial=$(lsblk -dno SERIAL "$disk")
	if [ "$1" = make ]; then
		sgdisk -n 3:0:+64M "$disk" >/dev/null 2>&1 || bad "could not add a partition to $disk"
		partprobe "$disk"
		udevadm settle
	fi
	part=$(lsblk -lnpo PATH,PARTN "$disk" | awk '$2==3{print $1}')
	if [ -z "$part" ]; then
		bad "$disk has no third partition"
	elif [ "$1" = make ]; then
		{ mkfs.ext4 -q "$part" && mount "$part" /mnt && echo "$serial" >/mnt/kept && umount /mnt; } ||
			bad "could not write to $part"
	elif mount -o ro "$part" /mnt 2>/dev/null; then
		[ "$(cat /mnt/kept 2>/dev/null)" = "$serial" ] || bad "$part does not hold the file written before the reinstall"
		umount /mnt
	else
		bad "$part no longer mounts"
	fi
done
[ $faults = 0 ]
