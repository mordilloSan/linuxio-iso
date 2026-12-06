#!/bin/sh
# As root: the serial of the disk whose boot partition /etc/fstab names.
lsblk -ndo SERIAL "/dev/$(lsblk -ndo PKNAME "$(findmnt -sno SOURCE --evaluate /boot/efi)")"
