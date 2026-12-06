# Design: Ubuntu Server with the OS mirrored on every disk

## Status

Built on 2026-12-05 from the design the owner approved that day; the steps
are in the [plan](./plan.md). `make test-vm` passes every case in a four-disk VM (Evidence, below), and
the ISO as shipped was installed once by hand, to a sign-in on the console,
before the review's fixes.
It has not been installed on real hardware; the checklist for that is in the
[README](../README.md). What the build and its review found, and the decisions taken on the
way, are in [build-findings.md](./build-findings.md). This repository holds
the installer only, and nothing
in the LinuxIO packages changes for it.

On 2026-12-06 the owner decided that the ISO installs the base system only.
Until then it also installed LinuxIO from its package repository, which made
the install need the network: a check before the erase, a failure path after
it and a test case for both. LinuxIO is now added afterwards (the
[README](../README.md), "Adding LinuxIO"). The ISO carries a copy of
LinuxIO's apt source file and puts it on the machine, so that is two
commands and the install itself uses no network.

## Problem

LinuxIO is installed on a system someone else installed, usually on one disk.
When that disk goes, the machine goes, whatever pools the other disks hold.
The owner wants what a NAS appliance does: the system is on every disk, any
disk can be pulled or put back, and the machine always boots.

Ubuntu's own installer can put `/` on an md RAID 1, but the result does not
meet that. On a stock install of 26.04 across four disks:

1. With the disk whose boot partition was mounted at `/boot/efi` removed, the
   boot stops. dracut, which builds 26.04's boot image, bakes a wait with no
   time limit for that one partition into the image; the machine reaches an
   emergency shell after five minutes and hangs again after Control-D.
2. With any other disk removed, the mirror starts only after 120 seconds
   (dracut's `rd.retry` defaults to 180 and a degraded array is started at two
   thirds of it).
3. A member that comes back is refused as stale ("kicking non-fresh") and
   stays out until someone runs `mdadm`.
4. While a disk is out, every update of GRUB or shim fails: the package
   script (`/usr/lib/grub/grub-multi-install`) mounts each boot partition on
   its list in turn, exits 32 at the missing one and writes none of the rest.

## Goals

- One ISO installs Ubuntu Server (minimal, no snaps, no cloud-init after the
  first boot) with `/` on an md RAID 1 across every fixed disk of the
  machine. It does not install LinuxIO; it leaves LinuxIO's package
  repository known to apt.
- The machine boots with any disks missing as long as one remains, with no
  prompt and no emergency shell, in under a minute.
- A member disk that is put back, with the power on or off, is rebuilt by
  itself.
- A package update works with a disk out.
- The rest of every disk is left unpartitioned, for pools made in LinuxIO:
  Create pool takes the free space of a partitioned disk today (`FreeSpace`
  in `storage.btrfs_pool_create`), so this needs no LinuxIO change.

## Non-goals

- A disk that was never a member (a new or blank disk) is not touched. Making
  one a member is a later LinuxIO feature ("system disks"), not this.
- Fedora, Debian or any other distribution; an installer of our own.
- A LinuxIO page for the system mirror beyond what Storage shows of an md
  array today.
- Reinstalling over a machine while keeping its pools: the install erases
  every fixed disk, whole.
- Legacy BIOS boot.
- Handing the built ISO to anyone. It is Ubuntu's image with files added,
  and Canonical's policy on redistributing a modified Ubuntu under its name is
  not something this project has cleared. What is shared is this folder and
  `make iso`: each person builds their own from Ubuntu's download.

## Anti-goals

- Erasing a disk without one explicit confirmation by a person at the machine.
- A boot that waits for, or depends on, one particular disk.
- A change to the LinuxIO packages or a new root surface in LinuxIO.

## Approaches

**Boot partitions.** Each disk needs a FAT boot partition the firmware can
read. (a) One per disk, kept alike by Ubuntu's own `grub-multi-install`, which
is what Subiquity writes when every disk is marked a boot device. (b) One md
RAID 1 with metadata 1.0 across them, which Ubuntu's installer and GRUB
packaging do not support, and which the firmware can write behind md's back.
Picked: (a), with the fixes below for what it gets wrong.

**Where the boot-partition script lives.** (a) In the ISO only: a script, a
unit and an apt hook the installer copies onto the machine; about three files,
no package change, but a fix to it never reaches a machine already installed.
(b) A word of `linuxio-worker`, which is what LinuxIO's own rules ask of a
root hook LinuxIO ships: ten to fifteen files and a new root command, updated
with LinuxIO. Picked by the owner on 2026-12-05: (a). The files are the
installer's, not the package's, so removing the LinuxIO package leaves them.
Moving to (b) belongs with "system disks".

**Which repository.** (a) A folder of the LinuxIO repository
(`packaging/iso/`), built and tested by its Make targets. (b) A repository of
its own. Picked by the owner on 2026-12-05: (b). The installer changes no
LinuxIO code and is not part of a LinuxIO release.

**Distributions.** (a) Ubuntu only, with what is installed on the machine
kept in plain files apart from the installer config, so a Fedora Kickstart
could reuse the mirror and boot-image settings later. (b) Ubuntu and Fedora
now: a Kickstart file, a second boot-partition script (Fedora has no
`grub-multi-install`, and its packages write into a mounted `/boot/efi`) and
a second round of VM tests. (c) An installer of our own. Picked by the owner:
(a).

**How the ISO is made.** (a) Repack Ubuntu's ISO with `xorriso`, adding
`autoinstall.yaml` and a folder of files, changing nothing else, so Ubuntu's
signed shim, GRUB and kernel stay as they are and Secure Boot keeps working.
(b) Build a live image from packages. (c) Keep serving the config over the
network, as the VM run did, which needs a second machine at install time.
Picked: (a). On 2026-12-06 the owner added one exception to "nothing else":
the NVIDIA driver packages are taken out of the ISO's package pool (Build,
below).

## Design

### Files

| File | What it is |
|---|---|
| `autoinstall.yaml` | Subiquity's config: source, early and late commands |
| `files/layout.py` | Run in the live installer; writes the storage section for the disks it finds |
| `files/late.sh` | Run by the one late command; makes every change under "What the install writes on the machine" |
| `files/linuxio-boot-sync` | Shell script copied to `/usr/local/sbin` on the machine |
| `files/linuxio-boot-sync.service` | Runs it once at every boot |
| `files/90linuxio-boot-sync` | apt hook that runs it before dpkg |
| `files/linuxio-drop-cloud-init.service` | Removes cloud-init at the end of the first boot |
| `files/linuxio.sources` | A copy of LinuxIO's apt source file (`https://packages.engmariz.com/apt/linuxio.sources`), with the repository's public key in it |
| `ubuntu.env` | The pins: Ubuntu's ISO by name, address and SHA-256, and the two packages `build.sh` adds, by archive path and SHA-256 |
| `build.sh` | Fetches and checks Ubuntu's ISO and the added packages, and repacks the ISO |
| `test/overlay.yaml` | What the test build changes in `autoinstall.yaml` |
| `test/vm.sh` | The VM test under [Tests](#tests) |
| `test/remote/*.sh` | The checks `vm.sh` runs as root on the installed system |
| `test/test_layout.py` | Unit tests of `layout.py` |

`files/` is what the ISO carries as `/linuxio/`. `make iso` runs `build.sh`,
`make check` runs the linters, `make test` the unit tests, and `make test-vm`
runs `test/vm.sh`, which needs the 3 GB download and libvirt.

### Build

`build.sh` downloads the Ubuntu Server live ISO named in a pin file beside it
(release, file name, SHA-256), refuses a file whose checksum differs, and
writes a new ISO with `xorriso` that is the old one plus `/autoinstall.yaml`
and `/linuxio/` (the other files above). It does not edit the ISO's GRUB
menu: without `autoinstall` on the kernel command line Subiquity asks before
it acts, which is the confirmation this design relies on.

It takes one thing out. Ubuntu's ISO is 2.93 GB, and 975 MB of that is 38
NVIDIA driver packages in `/pool`, in two versions, which this installer
never installs: the driver screen is not shown and `autoinstall.yaml` says
`drivers: install: false`. `build.sh` removes every file under `/pool` with
`nvidia` in its name and the same lines from `/md5sum.txt`, the list the live
system checks its medium against, and stops if one is left. The result is
1.95 GB. The pool's index and its signature are not touched, so apt on the
ISO still lists those packages; nothing asks for them.

It also adds two packages the owner wants on every machine and that neither
the minimal image nor the pool holds: `make` and `iputils-ping`. `ubuntu.env`
names each by its path in Ubuntu's archive and its SHA-256, `build.sh`
downloads and checks them like the ISO, and they travel as `/linuxio/debs/`.
Both are from the release pocket, whose files do not change, and everything
they depend on is in the minimal image.

`xorriso` is not on the development host and an agent cannot install it; the
script names the missing tool and stops.

### Which disks

`layout.py` takes every block device that is a whole disk, not removable, not
read-only, not on USB, not the install medium, and at least 34 GiB (1 GiB
boot partition, 32 GiB system partition, 1 GiB spare). It stops the install
with a plain message when the machine did not boot through UEFI or when fewer
than two such disks exist.

Each disk gets a GPT with:

| Partition | Size | Content |
|---|---|---|
| 1 | 1 GiB | FAT32 boot partition (`flag: boot`, `grub_device: true`) |
| 2 | 32 GiB | member of the md RAID 1 that holds `/` (ext4) |
| the rest | | unpartitioned |

One boot partition, the first disk's, is given the `/boot/efi` mount, because
curtin needs one. There is no swap partition: the storage section names no
swap, so the installer applies Ubuntu's usual rule (curtin's
`suggested_swapsize`) and makes the swap file `/swap.img` on the mirror. The
rule takes the lesser of a quarter of the free space, at most 8 GiB, and a
size from the memory: twice it up to 1 GiB, 2 GiB up to 2, the same up to 4,
4 GiB up to 16, half up to 64; and it makes no file when that is under both
half the memory and 4 GiB. On the 32 GiB partition the quarter is about
7 GiB, so there is always a file. LinuxIO's Memory page can change it. The script writes this as the `storage` section of
`/autoinstall.yaml`, which Subiquity reads again after the early commands.
`LINUXIO_OS_GIB` overrides the 32, for the test only.

### Confirmation

Two screens stand before anything is erased, and both were seen in the VM.

First, the installer's own: `layout.py` shows every disk that will be erased,
by model, serial and size, and every disk it leaves alone with the reason,
says that everything on them is lost, pools included, and waits for Enter. It
is on a console of its own (`openvt`), because Subiquity's screens cannot
carry text from a command. It changes nothing: `/autoinstall.yaml` gets its
storage section only after Enter, and when the list cannot be shown the
install stops. A machine the installer cannot serve (no UEFI, under two
usable disks) is told so on the same kind of screen, with the disks it would
not use and why.

Then Subiquity's: after the keyboard screen it asks "Confirm destructive
action", with **No** selected. No returns to the keyboard screen and writes
nothing; Continue starts the install. Enter alone therefore never erases.
Subiquity's question names no disk, which is why the first screen exists; a
single question that held the list would have to be typed, and a typed "yes"
is "zes" on a keyboard whose layout has not been chosen yet.

In the test build, which has no interactive screen, Subiquity asks "Continue
with autoinstall? (yes|no)" in place of its dialog.

### First user

The installer asks for the keyboard, then, once the install has begun, for
the host name and the first user's name and password, and nothing else
(Subiquity's `interactive-sections`). No user, password or key is baked into
the ISO. `admin` is refused by Ubuntu as a reserved name, which the
installer's screen already says.

Subiquity's SSH screen is shown too, with Ubuntu's default (no server): the
ISO opens no password SSH on a machine by itself.

### What the install writes on the machine

One late command runs `late.sh`, which makes these changes in this order.
Each is fatal: a machine that lacks one of
these does not meet the goals. A step that fails says why on a console of its own and waits for
Enter, since Subiquity's screen says only that a command failed.

| # | Change | Why |
|---|---|---|
| 1 | `/etc/fstab`: the `/boot/efi` line gets `noauto,nofail 0 0` | Nothing at boot mounts or checks one disk's boot partition |
| 2 | `/etc/dracut.conf.d/linuxio.conf`: `hostonly_cmdline="no"` and `kernel_cmdline="rd.md.uuid=<the mirror's> rd.retry=30"` | No baked-in wait for any device, whatever is mounted when a kernel update rebuilds the image; only the system mirror is assembled in the boot image; a degraded start after 20 s |
| 3 | `/etc/default/grub.d/linuxio.cfg`: `GRUB_RECORDFAIL_TIMEOUT=3`; `apt-get purge kdump-tools kexec-tools makedumpfile crash`; then `update-grub` | GRUB cannot write to a mirror, so Ubuntu's 30 s "last boot failed" menu would otherwise show at every boot. `kdump-tools` puts `crashkernel=` on the kernel command line, which keeps 512 MiB of a 4 to 32 GiB machine (1 GiB up to 64 GiB) out of use, in the VM with the dump service itself switched off: 3392 MiB of 4096 reached the system with it, 3904 without. The purge does not rewrite `grub.cfg`, so it comes before `update-grub`. `systemd-pstore` stays enabled, for a panic's last kernel messages where the firmware stores them (not tested) |
| 4 | `mdadm --wait` for the first sync, then `mdadm --grow --bitmap=internal` | The re-add policy acts only on an array with a write-intent bitmap, and a bitmap cannot be added during a sync |
| 5 | `/etc/mdadm/mdadm.conf`: `POLICY action=re-add` | mdadm takes a returning member back, at boot and on hotplug |
| 6 | `update-initramfs -u -k all` | The boot image carries 2 and 5 |
| 7 | `linuxio-boot-sync` and its unit (enabled) | Below |
| 8 | `apt-get purge snapd lxd-installer`, and `/etc/apt/preferences.d/linuxio-no-snapd.pref` pins `snapd` below zero; `apt-get purge usbmuxd upower firmware-sof-signed os-prober xauth` | No snaps, and apt refuses a later package that depends on `snapd`. Nothing for phones, laptop batteries, sound cards, other systems on the disks or X forwarding |
| 9 | `linuxio-boot-sync`'s apt hook | Below; after the purges of 3 and 8, so it does not run inside the installer during them |
| 10 | `linuxio-drop-cloud-init.service` (enabled) | Subiquity hands the first user, the host name and the SSH choice to cloud-init, which applies them on the first boot. The unit runs once cloud-init has finished that boot: it purges `cloud-init`, `cloud-init-base`, `cloud-guest-utils` and `eatmydata`, runs `apt-get autoremove --purge`, deletes `/etc/cloud` and `/var/lib/cloud` (they hold the password hash) and disables itself. Before the autoremove it marks `netplan.io`, `fdisk`, `gdisk`, `ethtool`, `netcat-openbsd`, `software-properties-common` and `groff-base` as installed by hand: Ubuntu's image holds them only as dependencies of what was purged, and without the mark the autoremove takes them, the network configuration included. The autoremove also takes the kernel the image came with, once the install has put a newer one beside it. `/etc/netplan/50-cloud-init.yaml` belongs to no package and stays |
| 11 | `/etc/apt/sources.list.d/linuxio.sources`, from the copy on the ISO | Adding LinuxIO is then `apt update` and `apt install linuxio`, with no address to type at a console. Nothing is installed from the repository and the network is not used. Every installed machine's `apt update` asks that repository from then on |
| 12 | `dpkg -i` of the packages in `/linuxio/debs/`: `make` and `iputils-ping` | The owner wants them on every machine. `dpkg`, not `apt`: nothing is fetched, so the install still uses no network, and a dependency the image lacks fails the install here. `curl` and `iproute2`, also wanted, are in the minimal image; the first-boot unit marks `curl` as installed by hand |

The mirror is found from what `/target` is mounted from, never by the name
`md0`.

### Boot-partition sync

`linuxio-boot-sync` finds the array `/` is on, every disk present that holds
a member of it, and the EFI system partition on each of those disks. A member
is known by the array's UUID in its own superblock, not by the array's
current list: a disk that has just come back is present before mdadm has
added it again. It first waits for udev to finish (`udevadm settle`): the
unit starts while udev is still reading the disks again after the initramfs,
whose exit wipes udev's database, and a disk udev has not finished with has
no `by-id` name yet. Without the wait a returned disk was left off the list
in two runs of two. The script compares those partitions with the ones
`grub-efi/install_devices` of `grub-efi-amd64` names, as a set of devices:
the installer writes its list in another order, and may name a partition by
another of its `/dev/disk/by-id` links. When they
differ it writes its own list, by `by-id` names, with
`debconf-set-selections` and runs
`/usr/lib/grub/grub-multi-install`, which rewrites every listed boot
partition; when they do not, it writes nothing, so an ordinary boot touches
neither a boot partition nor the firmware's variables. A rewrite that fails
leaves `/var/lib/linuxio-boot-sync.retry`, and the next run rewrites again
although the saved list is already the new one. Two runs at once (the unit
and the hook) take turns on a lock in `/run`.

The install itself already leaves one firmware entry per disk (four
"Ubuntu" entries in the VM, written by `grub-multi-install`) and the
removable-media loader `EFI/BOOT` on every boot partition, so the script adds
no entry of its own; a run after the list changed writes them again.

It runs at every boot (the unit) and before every dpkg run (the hook,
`DPkg::Pre-Invoke`), so the list is right when GRUB's or shim's package
script reads it, and a disk that missed a GRUB update while it was out gets
the current one at the next boot after it returns. It exits 0 when it finds
no boot partition at all rather than block dpkg, and says so in the journal.

### Tests

`make test-vm` runs in two
passes, in a libvirt UEFI VM named `linuxio-iso-test` with four 12 GiB disks.

The first pass (`confirm`) boots the ISO exactly as `make iso` built it. That
ISO has no sign-in, so its screens are driven by time with `virsh send-key`
and judged by what reaches the disk images: Enter on the disk list, Enter on
the keyboard screen and Enter on the question (No) must write nothing; then,
in the same boot, Enter on the keyboard screen No went back to and Continue
on the question must start an install. Keys that never reached the question
leave the installer on another screen, where those three start nothing, so
the second half is what shows the first one answered No. It uses four thin 36 GiB disks, since
the shipped ISO takes none smaller, and stops the VM as soon as the install
begins.

The second pass boots a test build: the same files plus an overlay that
The second pass boots the test build: `build.sh --test` adds
`test/overlay.yaml`, which answers the interactive sections (a fixed test
user), turns the SSH server on with a key made for the run, and sets
`LINUXIO_OS_GIB=8`. The test reads the disk list off the screen, presses
Enter, answers "yes" and checks:

- after install: four identical boot partitions, each with `EFI/BOOT` and
  `EFI/ubuntu`; the mirror at 4 of 4 with a bitmap; no `devexists` hook in the
  boot image; `snapd` absent and not installable; cloud-init, its data and
  the other purged packages gone, the packages marked by hand still there
  and nothing left to autoremove; no `crashkernel=` on the kernel command
  line; the swap size left to Ubuntu's rule; `linuxio` not installed and apt
  finding it through the installed source file; `make` and `ping` running;
  none of the packages Ubuntu's default image adds to the minimal one; the
  ISO's own media check passed; no failed unit;
  free space after partition 2 on every disk;
- with the first disk, the one whose boot partition `/etc/fstab` names,
  removed (power off): SSH within 60 s, the mirror at 3 of
  4, no failed unit; `dpkg-reconfigure shim-signed` exits 0;
- that disk returned (power off): the mirror at 4 of 4 without a command;
- a disk pulled and put back with the power on: the same;
- one disk alone boots; the other three returned are rebuilt;
- with a disk pulled and no reboot, `apt-get install --reinstall shim-signed`
  exits 0 (the apt hook);
- an ordinary reboot rewrites no boot partition, and a run that finds the
  retry mark rewrites;
- a second install over the first succeeds (disks that hold an old mirror).

`make check` runs `shellcheck` and `shfmt -d`, and `make test` the unit tests
of `layout.py`:
which disks are taken and which are skipped and why (USB, removable,
read-only, the install medium, under 34 GiB), NVMe names, the refusals, and
the text of the disk list.

It touches only its own domain and volumes and deletes them when it ends;
this repository's `AGENTS.md` says so, and that no other domain on the host
is touched. An agent may run it.

One run at a time holds a lock in `.work/`, since a second run's cleanup
would delete the first one's VM. It refuses to start when the pool's
filesystem has under 60 GB free, sets
`detect_zeroes='unmap'` on the disks and stops its VM when free space falls
under 50 GB, which fails the run whatever it was waiting for: a mirror's first sync writes the whole member to every other
disk, and four thin 40 GB disks with a 32 GB member filled the host on
2026-12-05.

Real firmware is not covered by a VM: OVMF follows the boot order libvirt
gives it, and falls back to `EFI/BOOT` where a board may not. One install on
real hardware, with the first disk pulled, is the owner's to run before the
ISO is relied on.

## Evidence

`make test-vm`, every case, on the code as it stands (2026-12-05, ended
22:07, exit 0), in a four-disk VM with 12 GiB disks and an 8 GiB system
partition:

| Case | Result |
|---|---|
| Install after "yes" | About six and a half minutes to a powered-off machine; SSH answers 13 s after power-on; `snapd` gone |
| First disk removed, power off | SSH after 36 s, of which 20 s is the wait for the missing member; the next boot 11 s |
| That disk returned, power off | Taken back and rebuilt without a command; GRUB's list names four boot partitions again |
| Ordinary reboot | No boot partition rewritten |
| A disk pulled with the power on | Keeps running; `apt-get install --reinstall shim-signed` exits 0 |
| That disk put back with the power on | Back in the mirror within 15 s |
| One disk of four alone | SSH after 36 s |
| The other three returned | Rebuilt without a command |
| Install over the first install | The same result as the first |
| Shipped ISO, No on the question | Nothing written to any disk |
| Shipped ISO, Continue | The install begins |

A run before the last fix failed twice at "that disk returned": the script
ran before udev had read the disks again and left the returned disk off the
list. The wait in `linuxio-boot-sync` is the fix.

By hand, on the ISO as shipped and before the review's fixes: an install to
the end on four 36 GiB disks wrote 27 GB, the user typed on the profile
screen signs in on the console, the mirror is 32 GiB at 4 of 4 with a
bitmap, LinuxIO, which the ISO still installed then, answers on 8090 and
port 22 is closed.

From the spike before the build: without the bitmap, three returned disks
stayed out of the mirror; and after OVMF dropped its "Ubuntu" entries the VM
booted through a disk's `EFI/BOOT` loader.

## Known limits

- A machine with an NVIDIA card gets no NVIDIA driver from the ISO. It never
  did through this installer; afterwards `ubuntu-drivers install` fetches
  one from the network.
- `make` and `iputils-ping` are the versions pinned in `ubuntu.env` until
  the machine's first upgrade. A change of the Ubuntu ISO pin is followed by
  a check that both still install on its image.
- The copy of `linuxio.sources` on the ISO holds the repository's key as it
  was when the copy was made. If the key is replaced, the copy in `files/`
  must be fetched again, and a machine installed before that needs the new
  file. `make test-vm` fails when the copy no longer matches.
- `make test-vm` does not see a swap file made: on its 8 GiB partition
  Ubuntu's rule allows 1 GiB against 3 GiB of memory and makes none ("size <
  memsize/2 and size < 4GiB" in the installer's log). The test checks that
  the rule ran. A swap file on the 32 GiB partition is not tested.
- The first boot's `apt-get autoremove --purge` takes whatever apt counts as
  unneeded that day, not a fixed list. The packages it must leave are marked
  by hand first, from what one VM run showed; a later change in Ubuntu's
  packages can orphan another. The unit's journal on a fresh install lists
  what went.
- The two halves of a mirror, each booted and written on its own and then
  joined: the half with the higher event count wins, and mdadm's bitmap
  re-add copies only what the winner changed, so blocks only the loser wrote
  stay different. This is mdadm's own `POLICY action=re-add` behaviour. The
  alternative, always a full rebuild, needs a script in place of the policy.
- A kernel update while a disk is out, then a boot in which GRUB reads that
  stale disk first: GRUB may load the old kernel. Not tested.
- A disk put back with the power on that missed a GRUB update keeps the old
  GRUB on its boot partition until the next boot or GRUB update.
- The installer's own steps need no network, but an install on a machine
  with none is not tested: the test VM has one, and Subiquity uses it for
  updates.
- No test makes `late.sh` fail any more, so its failure screen is not seen;
  the removed `offline` case was what showed it. The refusal screen before
  the erase (no UEFI, under two disks) is not driven in the VM either.
- `POLICY action=re-add` in `mdadm.conf` names no array, so mdadm also takes
  back a returning member of any other md array on the machine that has a
  bitmap. LinuxIO's pools are btrfs and are not touched by it.
- A fix to `linuxio-boot-sync` reaches only machines installed from a newer
  ISO.
- Not run on real firmware. The 32 GiB size was installed once by hand in
  the VM; `make test-vm` uses 8.
- The installer needs a screen and a keyboard: the disk list is shown on a
  virtual console, so a machine reached only over a serial line stops there.
- `make test-vm` drives the shipped ISO's screens by time, so a much slower
  host needs a longer `BOOT_WAIT`, and its positive half fails, not passes,
  when the timing is off.
- Installing over disks that hold LVM, a btrfs pool or another md array is
  not tested; the test reinstalls over this installer's own layout only, and
  curtin's `superblock-recursive` wipe is relied on for the rest.
- Subiquity's screens and their order are those of the Ubuntu ISO pinned in
  `ubuntu.env`. A newer ISO may change them; `make test-vm` on the new pin
  is what shows it.
- Secure Boot is expected to work, since nothing Ubuntu signed is changed,
  and is not tested: the test VM's firmware has it off.
