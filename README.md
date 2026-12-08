# linuxio-iso

An installer ISO for a home or small-office server: Ubuntu Server with the
operating system mirrored on the disks you choose, every disk unless you say
otherwise, no snaps and no cloud-init. It is the base for
[LinuxIO](https://github.com/mordilloSan/LinuxIO), which the installer puts
on when you ask it to, or you add afterwards with two commands.

> **The installer erases the disks you choose, whole, and offers every fixed
> disk in the machine.** Pools, partitions and data on them are lost. It lists
> each disk first and then asks before it does; USB disks and the install
> medium are left alone.
>
> The exception is a disk this installer laid out before. On a
> [reinstall](#reinstalling) it gets a new system and keeps the partitions
> after the system's, so a pool made there is still there afterwards.

## What you get

Every disk you choose, of at least 34 GiB, gets the same three parts:

| Part | Size | Holds |
|---|---|---|
| Boot partition | 1 GiB | GRUB, one copy per disk |
| System partition | 32 GiB | One member of a RAID 1 mirror that holds Ubuntu |
| The rest | everything else | Nothing; make pools there in LinuxIO's Storage page |

The machine needs UEFI and at least two disks.

A disk you do not choose is not touched and carries no system. With the
system on two SSDs, say, the hard disks beside them hold only data: nothing
of the system is written to them, and a pool can be given each one whole.

## What is on the installed system

Ubuntu's full server image, the one Ubuntu's own installer puts on by
default: an editor, man pages, `git`, a firewall and the usual disk and
network tools are there before the machine has a network. `make` is added.
Security updates install themselves and swap is Ubuntu's usual swap file,
as on any Ubuntu Server.

| Not there | Why |
|---|---|
| snapd | No snaps. apt is told never to install it, so a package that needs it is refused |
| cloud-init | It makes your user on the first boot and is removed at the end of that boot |
| Crash dumps (kdump) | They keep 512 MiB of memory back on a machine with 4 to 32 GiB |
| NVIDIA's driver packages | Taken off the ISO; a card runs on the open `nouveau` driver until you install NVIDIA's |
| Ubuntu's news at login and in apt's output | Each is fetched from Ubuntu's servers, the first with the kernel version and CPU model |
| ModemManager, and the helpers for phones, laptops, cloud images and LXD guests | No use on this kind of server |

## What happens to a disk afterwards

| You do this | The machine does this |
|---|---|
| Pull any disk, power on or off | Keeps running, or boots without it; the first boot after a disk goes waits about 20 seconds for it |
| Put that disk back | Rebuilds its copy of the system by itself |
| Boot with only one disk left | Boots |
| Add a new or blank disk | Nothing; it is yours to use in LinuxIO |
| Put a blank disk in place of one that is gone, then `sudo linuxio-system-disk /dev/sdX` | Makes it a system disk: a boot partition, a copy of the system and GRUB |
| The same command while the mirror has all its disks | Makes it one more system disk |

A disk you put in is not made a system disk by itself, a replacement
included: it is yours until you name it.

A pool in the rest of those disks needs its own replacement as well, a
partition on the new disk and `zpool replace`: ZFS replaces a disk by itself
only in a pool that was given whole disks.

## Commands on the installed system

Both come from one package, `linuxio-iso-tools`, which the installer puts
on from the ISO. They are in `/usr/sbin` and need root.

| Command | What it does | When it runs |
|---|---|---|
| `linuxio-system-disk [--erase] DISK` | Makes `DISK` a system disk: a boot partition and a system partition the size the other disks have, a copy of the system and GRUB. It fills the place of a disk that is gone, or widens the mirror by one when none is. A disk that holds anything is refused without `--erase`, which erases it whole; a disk in use is refused either way | Only when you run it |
| `linuxio-boot-sync` | Points GRUB's list of boot partitions at the system disks that are present, and writes GRUB to them when that list changed | By itself, at every boot and before apt installs anything; there is seldom a reason to run it |

Nothing takes a disk out of the system mirror for good; that is `mdadm`'s
`--fail`, `--remove` and `--grow --raid-devices`, by hand.

Nothing updates the package by itself either. Each
[release](https://github.com/mordilloSan/linuxio-iso/releases) of this
repository carries it; download `linuxio-iso-tools_<version>_all.deb` and
`SHA256SUMS`, check the one against the other and install it:

```sh
sha256sum -c SHA256SUMS
sudo dpkg -i linuxio-iso-tools_<version>_all.deb
```

The sum shows the download is whole. That the file is the one this
repository's release built is shown by its signed attestation, on any machine
with GitHub's `gh`:

```sh
gh attestation verify linuxio-iso-tools_<version>_all.deb --repo mordilloSan/linuxio-iso
```

A machine installed from the 1.0.0 ISO has `linuxio-boot-sync` as a loose
file and no package. The same command puts the package in its place and adds
`linuxio-system-disk`.

## Building the ISO

You need `xorriso`, `curl`, `dpkg-deb`, `python3` with PyYAML, and about
6 GB of disk.

```sh
sudo apt install xorriso
make iso
```

The first run downloads Ubuntu's server ISO (3 GB) and the `make` and
LinuxIO packages into `~/.cache/linuxio-iso` and checks each against its SHA-256 in
`iso/ubuntu.env`. The result is
`dist/linuxio-ubuntu-<version>-amd64.iso`. Write it to a USB stick with any
ISO writer.

The built ISO is Ubuntu's image with a few files added and the NVIDIA
driver packages removed, so please do not pass
it on; share this repository instead and let people build their own.

## Installing

1. Start the machine from the USB stick, in UEFI mode.
2. Choose the disks that carry the system: type their numbers and press
   Enter, or press Enter alone for every disk. A machine with only two
   usable disks is not asked.
3. Say whether LinuxIO is installed too: type `y` and press Enter, or press
   Enter alone for Ubuntu Server without it.
4. Read the list of what happens to each disk. Press Enter to go on, or
   switch the machine off; nothing has been changed yet.
5. Choose the keyboard.
6. Answer "Confirm destructive action". **Continue** erases the disks and
   starts the install; **No**, which is selected, goes back.
7. Enter the host name, your name, a user name and a password, and choose
   whether to install an SSH server (off unless you tick it).
8. Wait a few minutes, choose **Reboot Now** and remove the stick.
9. Sign in on the console with the user you made.

## Reinstalling

Start from the stick again. The disks that hold a system are marked, and
Enter alone takes those and no other. On each of them the boot and system
partitions are made anew and every partition after them is kept, which the
list says before you go on. A disk you do not choose keeps its data but not
its copy of the old system. When only one disk holds a system, Enter alone
takes nothing and you type the numbers.

The new system knows nothing of the pools. Once ZFS is installed again,
`sudo zpool import` lists the pools it finds and `sudo zpool import <name>`
brings one back, with its mount points and properties; add `-f` when it says
the pool was last used by another system.

## LinuxIO

When you answered `y`, LinuxIO is installed from the ISO, with no network,
in the version the ISO was built with (`iso/ubuntu.env` names it). Open
`https://<the machine's address>:8090` and sign in with the user you made.

The installer tells apt where LinuxIO's packages are either way, so on the
installed machine, with a network connection, this brings LinuxIO up to
date, or adds it when you answered no:

```sh
sudo apt update
sudo apt install linuxio
```

## Before trusting it: one install on real hardware

The tests run in a virtual machine, whose firmware does not behave like a
real board's. Run this once on the hardware you will use and note each
result.

| Step | Expected | Result |
|---|---|---|
| Install from the stick | Ends at "Installation complete" | |
| `sudo efibootmgr` | One `Ubuntu` entry per disk | |
| `cat /proc/mdstat` | The mirror shows every disk you chose, e.g. `[4/4] [UUUU]` | |
| Power off, pull one disk, power on | Boots in under a minute | |
| Power off, put it back, power on | `/proc/mdstat` returns to all disks by itself | |
| The same two steps with each other disk in turn | The same, whichever disk is out | |
| Pull a different disk while it runs | Keeps running; `/proc/mdstat` shows the mirror without it | |
| Put it back while it runs | The mirror returns to all disks by itself | |
| With LinuxIO added: Storage, Create pool, from the disks' free space | The pool is made beside the system partitions | |

## Working on it

`make check` lints the shell scripts and `make test` runs the unit tests.
`make test-vm` installs the ISO in a libvirt VM with four disks, pulls them
in turn, replaces one and reinstalls over them; read `AGENTS.md` before
running it, since it needs about 60 GB of free disk space. What the installer does is in `iso/autoinstall.yaml`,
`iso/files/layout.py` and `iso/files/late.sh`; the comments there say why
each step is there. What runs on the installed system afterwards is in
`package/root`, laid out as that system; `make deb` builds the package from
it.
