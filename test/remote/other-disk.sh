#!/bin/sh
# As root: the path of the first disk the system mirror does not run on.
md=$(findmnt -no SOURCE /)
members=$(for member in "/sys/block/${md##*/}/slaves"/*; do lsblk -dno PKNAME "/dev/${member##*/}"; done)
for disk in $(lsblk -dno NAME,TYPE | awk '$2=="disk"{print $1}'); do
	echo "$members" | grep -qx "$disk" || {
		echo "/dev/$disk"
		exit 0
	}
done
exit 1
