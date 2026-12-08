#!/bin/bash
# test/vm.sh [case...]: install the ISO in a four-disk libvirt VM and check it.
# Cases: install disks replace reinstall confirm, or all (the default).
# KEEP=1 leaves the VM and its disks in place after a failure.
#
# Touches only the domain linuxio-iso-test and the volumes linuxio-iso-test-*
# of libvirt's default pool, and deletes them when it ends.
# Sourced, it only defines the functions, for working on a kept VM by hand:
# no free-space guard, no cleanup, and the caller's shell options stay its own.
[ "${BASH_SOURCE[0]}" != "$0" ] || set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
work=$here/.work
D=linuxio-iso-test
POOL=default
MIN_FREE_START=60 # GB; a mirror's first sync writes the whole member to every other disk
MIN_FREE_RUN=50
SSH_OPTS=(-i "$work/key" -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR
	-o ConnectTimeout=8 -o BatchMode=yes)
ISO="" # the test ISO, as build.sh names it
INSTALLED=""
ASKED=""
LISTED=""
LINUXIO_KEYS=(KEY_ENTER) # the answer to the installer's question about LinuxIO: no
UP_SECONDS=0

v() { virsh -c qemu:///system "$@"; }
say() { echo "$(date +%T) $*"; }
fail() {
	echo "FAIL: $*" >&2
	exit 1
}

# The watchdog in main stops the VM when the host runs short of space; a VM
# that is off for that reason has not finished anything.
guard_ok() { [ ! -e "$work/guard-tripped" ] || fail "host free space fell under $MIN_FREE_RUN GB; the VM was stopped"; }

pool_path=$(v pool-dumpxml "$POOL" | sed -n 's:.*<path>\(.*\)</path>.*:\1:p')
free_gb() { df -BG --output=avail "$pool_path" | tail -1 | tr -dc 0-9; }

# ---- the VM ---------------------------------------------------------------

dev() { echo "sd$(echo abcd | cut -c"$1")"; }

disk_xml() { # N
	cat <<XML
<disk type='file' device='disk'><driver name='qemu' type='qcow2' discard='unmap' detect_zeroes='unmap'/><source file='$pool_path/$D-d$1.qcow2'/><target dev='$(dev "$1")' bus='scsi'/><serial>ISO-D$1</serial><boot order='$(($1 + 1))'/></disk>
XML
}

cdrom_xml() {
	cat <<XML
<disk type='file' device='cdrom'><driver name='qemu' type='raw'/><source file='$pool_path/$D-installer.iso'/><target dev='sdz' bus='sata'/><readonly/><boot order='1'/></disk>
XML
}

vm_define() { # with a clean firmware state, four disks and the installer
	v destroy "$D" >/dev/null 2>&1 || true
	v undefine "$D" --nvram >/dev/null 2>&1 || true
	for n in 1 2 3 4; do disk_xml "$n" >"$work/disk$n.xml"; done
	cdrom_xml >"$work/cdrom.xml"
	cat >"$work/domain.xml" <<XML
<domain type='kvm'>
  <name>$D</name>
  <memory unit='GiB'>4</memory>
  <vcpu>2</vcpu>
  <os>
    <type arch='x86_64' machine='q35'>hvm</type>
    <loader readonly='yes' type='pflash'>/usr/share/OVMF/OVMF_CODE_4M.fd</loader>
    <nvram template='/usr/share/OVMF/OVMF_VARS_4M.fd'/>
  </os>
  <features><acpi/><apic/></features>
  <cpu mode='host-passthrough'/>
  <clock offset='utc'/>
  <on_poweroff>destroy</on_poweroff>
  <on_reboot>restart</on_reboot>
  <on_crash>destroy</on_crash>
  <devices>
    <controller type='scsi' model='virtio-scsi'/>
    $(cat "$work"/disk[1-4].xml)
    $(cat "$work/cdrom.xml")
    <interface type='network'><source network='default'/><model type='virtio'/></interface>
    <serial type='pty'/>
    <console type='pty'/>
    <rng model='virtio'><backend model='random'>/dev/urandom</backend></rng>
    <graphics type='vnc' listen='127.0.0.1' autoport='yes'/>
    <video><model type='virtio'/></video>
  </devices>
</domain>
XML
	v define "$work/domain.xml" >/dev/null
}

new_disks() { # [SIZE], 12G unless given
	v destroy "$D" >/dev/null 2>&1 || true
	for n in 1 2 3 4; do
		v vol-delete --pool "$POOL" "$D-d$n.qcow2" >/dev/null 2>&1 || true
		v vol-create-as "$POOL" "$D-d$n.qcow2" "${1:-12G}" --format qcow2 >/dev/null
	done
}

# A domain defined again gets a new MAC and address, so the address is read every time.
vm_ip() { v domifaddr "$D" 2>/dev/null | awk '/ipv4/{sub("/.*","",$4); print $4; exit}'; }
state() { v domstate "$D" 2>/dev/null || true; }

ssh_as() { # USER COMMAND...
	local user=$1 ip
	shift
	ip=$(vm_ip)
	[ -n "$ip" ] || return 1
	timeout "${T:-120}" ssh "${SSH_OPTS[@]}" "$user@$ip" "$@"
}
live() { T=20 ssh_as root "$@"; }                          # the live installer
run() { ssh_as tester sudo "$@"; }                         # the installed system, as root
remote() { ssh_as tester sudo bash -s -- "${@:2}" <"$1"; } # FILE [ARG...]

# What a person sees: the console that is showing, whichever it is.
screen() { live 'cat /dev/vcs' 2>/dev/null | tr -s ' ' || true; }

wait_screen() { # TEXT SECONDS: wait for the installer's screen to hold TEXT
	local end=$((SECONDS + $2)) text
	while [ $SECONDS -lt $end ]; do
		text=$(screen)
		case $text in
		*"$1"*) return 0 ;;
		*"error occurred"*) fail "the installer reports an error before showing: $1" ;;
		esac
		guard_ok
		sleep 5
	done
	fail "the installer did not show within $2 s: $1"
}

type_keys() { for k in "$@"; do v send-key "$D" "$k" >/dev/null; done; }

wait_off() { # SECONDS
	local end=$((SECONDS + $1))
	while [ $SECONDS -lt $end ]; do
		guard_ok
		[ "$(state)" = "shut off" ] && return 0
		sleep 3
	done
	return 1
}

vm_up() { # start, wait for the installed system's SSH, record the seconds
	local t0=$SECONDS
	guard_ok
	v start "$D" >/dev/null
	while [ $((SECONDS - t0)) -lt 300 ]; do
		guard_ok
		if T=5 ssh_as tester true 2>/dev/null; then
			UP_SECONDS=$((SECONDS - t0))
			say "  up, SSH answers ${UP_SECONDS}s after power-on"
			# Checks start once the boot is over: linuxio-boot-sync may be rewriting boot partitions.
			T=120 ssh_as tester systemctl is-system-running --wait >/dev/null 2>&1 || true
			return 0
		fi
		[ "$(state)" = "running" ] || fail "the VM stopped while starting"
		sleep 2
	done
	fail "no SSH 300 s after power-on"
}

vm_down() {
	T=20 ssh_as tester sudo poweroff >/dev/null 2>&1 || true
	wait_off 120 || fail "the VM did not power off"
}

pull() { v detach-disk "$D" "$(dev "$1")" --config >/dev/null; }
put() { v attach-device "$D" "$work/disk$1.xml" --config >/dev/null; }
pull_live() { v detach-disk "$D" "$(dev "$1")" --live --config >/dev/null; }
put_live() { v attach-device "$D" "$work/disk$1.xml" --live --config >/dev/null; }

wait_mirror() { # N [SECONDS [OF]]: the mirror shows N of 4 members, or of OF, and no sync is running
	local limit=${2:-180} of=${3:-4}
	local end=$((SECONDS + limit))
	while [ $SECONDS -lt $end ]; do
		if T=10 ssh_as tester "grep -q '\[$of/$1\]' /proc/mdstat && ! grep -Eq 'recovery|resync' /proc/mdstat" 2>/dev/null; then
			return 0
		fi
		sleep 3
	done
	T=10 ssh_as tester cat /proc/mdstat >&2 || true
	fail "the mirror did not reach $1 of $of within $limit s"
}

# ---- cases ----------------------------------------------------------------

boot_installer() { # ISO: fresh firmware, the ISO as the cdrom, power on
	v vol-delete --pool "$POOL" "$D-installer.iso" >/dev/null 2>&1 || true
	v vol-create-as "$POOL" "$D-installer.iso" "$(stat -c %s "$1")" --format raw >/dev/null
	v vol-upload --pool "$POOL" "$D-installer.iso" "$1" >/dev/null
	vm_define
	guard_ok
	v start "$D" >/dev/null
}

# The installer's own three screens. The question of which disks carry the
# system is answered with the keys given, or with Enter alone, and the one
# about LinuxIO with LINUXIO_KEYS; then the list must name every disk by
# serial. ASKED and LISTED keep what the first and the last showed.
pass_disk_list() { # [KEY...]
	wait_screen "which disks carry the system" 600
	ASKED=$(screen)
	type_keys "${@:-KEY_ENTER}"
	wait_screen "install LinuxIO as well" 60
	type_keys "${LINUXIO_KEYS[@]}"
	wait_screen "asks once more" 60
	LISTED=$(screen)
	for n in 1 2 3 4; do
		case $LISTED in *"ISO-D$n"*) ;; *) fail "the disk list on the screen does not name ISO-D$n" ;; esac
	done
	type_keys KEY_ENTER
}

shown() { grep -o -- "$2" <<<"$1" | wc -l; } # TEXT PHRASE: how many times a screen showed it

answer_yes_and_install() { # [KEY...], for pass_disk_list
	pass_disk_list "$@"
	wait_screen "Continue with autoinstall" 300
	type_keys KEY_Y KEY_E KEY_S KEY_ENTER
	say "  answered yes; installing"
	local end=$((SECONDS + 1200))
	while [ "$(state)" != "shut off" ]; do
		[ $SECONDS -lt $end ] || fail "the install did not finish within 20 minutes"
		case $(screen) in *"error occurred"* | *"The install did not finish"*) fail "the install failed: $(screen | tail -c 400)" ;; esac
		sleep 10
	done
	guard_ok
	v detach-disk "$D" sdz --config >/dev/null
}

case_install() {
	new_disks
	boot_installer "$ISO"
	answer_yes_and_install
	case $ASKED in *"Enter alone takes 1 2 3 4."*) ;; *) fail "blank disks: Enter alone was not offered as every disk" ;; esac
	[ "$(shown "$LISTED" "ISO-D")" = 4 ] && [ "$(shown "$LISTED" "will be ERASED")" = 1 ] ||
		fail "the list did not show four disks to erase"
	vm_up
	remote "$here/test/remote/installed.sh"
	remote "$here/test/remote/esps.sh" 4

	say "  the package installed over what the 1.0.0 installer left, then over itself"
	ssh_as tester "cat >/tmp/tools.deb" <"$("$here/package/build.sh" "$work" 2>/dev/null)" || fail "could not copy the package to the VM"
	remote "$here/test/remote/upgrade.sh" /tmp/tools.deb
	remote "$here/test/remote/installed.sh"
	INSTALLED=1
}

case_disks() {
	need_install
	local r=$here/test/remote out first hot alone n

	# The first disk is the one whose boot partition /etc/fstab names, whatever its place in the VM.
	first=$(remote "$r/first-disk.sh") || fail "could not read which disk /etc/fstab names"
	first=${first#ISO-D}
	case $first in [1-4]) ;; *) fail "the disk /etc/fstab names is not one of the four: $first" ;; esac
	hot=$((first % 4 + 1))
	alone=$((hot % 4 + 1))

	say "  first disk (ISO-D$first) removed, power off"
	vm_down
	pull "$first"
	vm_up
	[ $UP_SECONDS -le 60 ] || fail "took ${UP_SECONDS}s to boot without the first disk, over 60"
	remote "$r/degraded.sh" 3
	run env DEBIAN_FRONTEND=noninteractive dpkg-reconfigure shim-signed >/dev/null 2>&1 ||
		fail "shim's package script fails with a disk out"
	remote "$r/write.sh"

	say "  second boot with it still out"
	vm_down
	vm_up
	[ $UP_SECONDS -le 30 ] || fail "took ${UP_SECONDS}s on the second boot without the first disk, over 30"

	say "  that disk returned, power off"
	vm_down
	put "$first"
	vm_up
	wait_mirror 4
	remote "$r/esps.sh" 4

	say "  an ordinary reboot rewrites no boot partition"
	vm_down
	vm_up
	out=$(run journalctl -b -u linuxio-boot-sync.service --no-pager) || fail "could not read linuxio-boot-sync's log"
	case $out in *rewrote*) fail "linuxio-boot-sync rewrote the boot partitions on an ordinary boot" ;; esac

	say "  a rewrite that failed is tried again"
	run touch /var/lib/linuxio-boot-sync.retry
	out=$(run /usr/sbin/linuxio-boot-sync 2>/dev/null) || fail "linuxio-boot-sync failed"
	case $out in *rewrote*) ;; *) fail "linuxio-boot-sync did not try again: $out" ;; esac
	run test ! -e /var/lib/linuxio-boot-sync.retry || fail "linuxio-boot-sync kept its retry mark after a rewrite"

	say "  a disk pulled with the power on"
	pull_live "$hot"
	sleep 5
	remote "$r/write.sh"
	wait_mirror 3
	run env DEBIAN_FRONTEND=noninteractive apt-get install --reinstall -y shim-signed >"$work/apt.log" 2>&1 ||
		fail "apt fails with a disk pulled, see $work/apt.log"
	remote "$r/esps.sh" 3

	say "  that disk put back with the power on"
	put_live "$hot"
	wait_mirror 4
	out=$(run /usr/sbin/linuxio-boot-sync 2>/dev/null)
	case $out in *rewrote*) ;; *) fail "linuxio-boot-sync did not take the returned disk's boot partition back: $out" ;; esac
	remote "$r/esps.sh" 4

	say "  one disk alone"
	vm_down
	for n in 1 2 3 4; do [ "$n" = "$alone" ] || pull "$n"; done
	vm_up
	[ $UP_SECONDS -le 60 ] || fail "took ${UP_SECONDS}s to boot from one disk, over 60"
	remote "$r/degraded.sh" 1
	remote "$r/write.sh"

	say "  the other three returned"
	vm_down
	for n in 1 2 3 4; do [ "$n" = "$alone" ] || put "$n"; done
	vm_up
	wait_mirror 4
}

need_install() { [ -n "$INSTALLED" ] || case_install; }

case_replace() { # a blank disk in place of one that is gone, made a system disk by linuxio-system-disk
	need_install
	local r=$here/test/remote n=4 new other m
	say "  disk $n pulled with the power on, a blank one in its place"
	pull_live "$n"
	sleep 5
	remote "$r/write.sh"
	wait_mirror 3
	v vol-delete --pool "$POOL" "$D-d$n.qcow2" >/dev/null
	v vol-create-as "$POOL" "$D-d$n.qcow2" 12G --format qcow2 >/dev/null
	put_live "$n"
	sleep 5
	new=$(run lsblk -dnpo PATH,SERIAL | awk -v s="ISO-D$n" '$2==s{print $1}')
	other=$(run lsblk -dnpo PATH,SERIAL | awk '$2=="ISO-D1"{print $1}')
	[ -n "$new" ] && [ -n "$other" ] || fail "the blank disk did not appear"
	! run /usr/sbin/linuxio-system-disk --erase "$other" 2>/dev/null ||
		fail "linuxio-system-disk took a disk the mirror runs on"
	run /usr/sbin/linuxio-system-disk "$new" >/dev/null || fail "linuxio-system-disk failed on the blank disk"
	wait_mirror 4 900 # a whole member is copied, not what changed while a disk was out
	remote "$r/esps.sh" 4

	say "  the replacement alone"
	vm_down
	for m in 1 2 3; do pull "$m"; done
	vm_up
	[ $UP_SECONDS -le 60 ] || fail "took ${UP_SECONDS}s to boot from the replacement, over 60"
	remote "$r/degraded.sh" 1
	remote "$r/write.sh"

	say "  the other three returned"
	vm_down
	for m in 1 2 3; do put "$m"; done
	vm_up
	wait_mirror 4
}

# Over four disks that hold a system, each with a partition made after it, as
# a pool is: the system goes on two of them, and all four partitions stay.
# LinuxIO is asked for this time. Then linuxio-system-disk makes one of the
# other two a third system disk.
case_reinstall() {
	need_install
	local r=$here/test/remote more n m
	remote "$r/keep.sh" make
	vm_down
	boot_installer "$ISO"
	LINUXIO_KEYS=(KEY_Y KEY_ENTER)
	answer_yes_and_install KEY_1 KEY_SPACE KEY_2 KEY_ENTER
	LINUXIO_KEYS=(KEY_ENTER)
	[ "$(shown "$ASKED" "holds a system now")" = 4 ] || fail "the question did not show four disks that hold a system"
	case $ASKED in *"Enter alone takes 1 2 3 4."*) ;; *) fail "Enter alone was not offered as the four disks that hold a system" ;; esac
	[ "$(shown "$LISTED" "keeps 1")" = 2 ] && [ "$(shown "$LISTED" "but not its old system")" = 2 ] ||
		fail "the list did not show two disks keeping a partition and two not chosen"
	case $LISTED in *"will be ERASED"*) fail "the list says a disk is erased whole" ;; esac
	vm_up
	remote "$r/installed.sh" 2 linuxio
	remote "$r/esps.sh" 2
	remote "$r/keep.sh" check
	[ "$(run lsblk -lno FSTYPE | grep -c linux_raid_member)" = 2 ] ||
		fail "a disk that was not chosen still holds a member of the old mirror"

	say "  a third disk added to the mirror, which has both of its own"
	more=$(remote "$r/other-disk.sh") || fail "found no disk the mirror does not run on"
	n=$(run lsblk -dno SERIAL "$more")
	n=${n#ISO-D}
	! run /usr/sbin/linuxio-system-disk "$more" 2>/dev/null ||
		fail "linuxio-system-disk took a disk that holds a partition, without --erase"
	remote "$r/keep.sh" check
	run /usr/sbin/linuxio-system-disk --erase "$more" >/dev/null || fail "linuxio-system-disk --erase failed"
	wait_mirror 3 900 3
	remote "$r/esps.sh" 3

	say "  that disk alone"
	vm_down
	for m in 1 2 3 4; do [ "$m" = "$n" ] || pull "$m"; done
	vm_up
	[ $UP_SECONDS -le 60 ] || fail "took ${UP_SECONDS}s to boot from the added disk, over 60"
	wait_mirror 1 30 3
	# For the next case: this system is on two disks, and the cases above need four.
	INSTALLED=""
}

allocated() { # bytes written to the four disk images
	for n in 1 2 3 4; do v vol-info --pool "$POOL" "$D-d$n.qcow2" --bytes; done | awk '/Allocation/{s+=$2} END{print s}'
}

# The shipped ISO, which has no sign-in: its screens are driven blind, by time,
# and judged by what reaches the disk images. Enter alone can never erase,
# since the installer's question starts on No.
shipped_keys() { # LAST_KEY...: which disks, LinuxIO, the disk list, the keyboard screen, then the question
	sleep "${BOOT_WAIT:-150}"
	type_keys KEY_ENTER # which disks carry the system: all four
	sleep 10
	type_keys KEY_ENTER # LinuxIO as well: no
	sleep 10
	type_keys KEY_ENTER # the disk list
	sleep 30
	type_keys KEY_ENTER # Keyboard: Done
	sleep 8
	type_keys "$@" # Confirm destructive action
}

case_confirm() {
	local shipped before end
	shipped=$(make -s -C "$here" iso 2>"$work/build.log") || fail "the build failed, see $work/build.log"
	# 36 GiB: the shipped ISO takes no smaller disk. They stay thin; this case never lets an install run on.
	new_disks 36G
	INSTALLED=""
	boot_installer "$shipped"
	before=$(allocated)

	shipped_keys KEY_ENTER # No, where the question starts
	sleep 30
	[ "$(allocated)" = "$before" ] || fail "the disks were written to after answering No"
	say "  No: nothing written"

	# No went back to the keyboard screen. From there, in the same boot, Done
	# and then Continue must start the install: only keys that reached the
	# question above leave the installer where these three do that.
	type_keys KEY_ENTER
	sleep 8
	type_keys KEY_DOWN KEY_ENTER
	end=$((SECONDS + 180))
	until [ "$(allocated)" -gt $((before + 50000000)) ]; do
		guard_ok
		[ $SECONDS -lt $end ] || fail "Continue did not start an install; the keys did not reach the question"
		sleep 5
	done
	say "  Continue: the install began"
	v destroy "$D" >/dev/null
}

# ---- main -----------------------------------------------------------------

cleanup() {
	local status=$?
	[ -n "${guard:-}" ] && kill "$guard" 2>/dev/null || true
	if [ $status -ne 0 ] && [ -n "${KEEP:-}" ] && [ ! -e "$work/guard-tripped" ]; then
		echo "KEEP is set: $D and its volumes are left in place" >&2
		return
	fi
	v destroy "$D" >/dev/null 2>&1 || true
	v undefine "$D" --nvram >/dev/null 2>&1 || true
	for vol in $(v vol-list "$POOL" 2>/dev/null | awk -v p="$D-" 'index($1, p) == 1 {print $1}'); do
		v vol-delete --pool "$POOL" "$vol" >/dev/null 2>&1 || true
	done
}

main() {
	local free
	free=$(free_gb)
	[ "$free" -ge $MIN_FREE_START ] || fail "$pool_path has $free GB free; the test needs $MIN_FREE_START"
	mkdir -p "$work"
	# One run at a time: a second one's cleanup would delete this one's VM.
	exec 9>"$work/lock"
	flock -n 9 || fail "another test/vm.sh run holds $work/lock"
	rm -f "$work/guard-tripped" "$work/key" "$work/key.pub"
	trap cleanup EXIT
	trap 'exit 130' INT TERM HUP
	# It goes on stopping the VM: the run may start it again before it sees the mark.
	(while sleep 10; do
		if [ -e "$work/guard-tripped" ] || [ "$(free_gb)" -lt $MIN_FREE_RUN ]; then
			touch "$work/guard-tripped"
			v destroy "$D" >/dev/null 2>&1 || true
		fi
	done) 9>&- &
	guard=$!

	ssh-keygen -t ed25519 -N '' -q -C "$D" -f "$work/key"
	say "building the test ISO"
	ISO=$(make -s -C "$here" iso-test KEY="$work/key.pub" 2>"$work/build.log") || fail "the build failed, see $work/build.log"
	[ -f "$ISO" ] || fail "the build did not name the ISO it wrote: $ISO"

	[ $# -gt 0 ] || set -- all
	[ "$1" != all ] || set -- install disks replace reinstall confirm
	for c in "$@"; do
		declare -F "case_$c" >/dev/null || fail "no such case: $c"
		say "$c"
		"case_$c"
		say "$c: ok"
	done
}

[ "${BASH_SOURCE[0]}" != "$0" ] || main "$@"
