#!/bin/bash
# esps.sh N, as root: N boot partitions, each with both loaders, all holding
# the same files, and GRUB's list naming N.
set -u
faults=0
bad() {
	echo "esps.sh: $*"
	faults=$((faults + 1))
}
sums=""
count=0
for esp in $(lsblk -lno PATH,PARTTYPE | awk '$2=="c12a7328-f81f-11d2-ba4b-00a0c93ec93b"{print $1}'); do
	count=$((count + 1))
	if mount -o ro "$esp" /mnt; then
		[ -d /mnt/EFI/BOOT ] && [ -d /mnt/EFI/ubuntu ] || bad "$esp lacks EFI/BOOT or EFI/ubuntu"
		sums="$sums$(cd /mnt && find . -type f | sort | xargs md5sum | md5sum | cut -c1-32)
"
		umount /mnt
	else
		bad "$esp does not mount"
	fi
done
[ "$count" = "$1" ] || bad "$count boot partitions, not $1"
[ "$(printf '%s' "$sums" | sort -u | wc -l)" = 1 ] || bad "the boot partitions do not hold the same files"
listed=$(debconf-show grub-efi-amd64 2>/dev/null | sed -n 's/^[* ] *grub-efi\/install_devices: //p' | tr ',' '\n' | grep -c .)
[ "$listed" = "$1" ] || bad "GRUB's list names $listed boot partitions, not $1"
[ $faults = 0 ]
