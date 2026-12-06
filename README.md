# linuxio-iso

An installer ISO for a home or small-office server: Ubuntu Server with the
operating system mirrored on every disk, no snaps and no cloud-init. It is
the base for [LinuxIO](https://github.com/mordilloSan/LinuxIO), which you add
afterwards with two commands.

> **The installer erases every fixed disk in the machine, whole.** Pools,
> partitions and data on them are lost. It lists each disk first and then asks before
> it does; USB disks and the install medium are left alone.

## What you get

Every disk of at least 34 GiB gets the same three parts:

| Part | Size | Holds |
|---|---|---|
| Boot partition | 1 GiB | GRUB, one copy per disk |
| System partition | 32 GiB | One member of a RAID 1 mirror that holds Ubuntu |
| The rest | everything else | Nothing; make pools there in LinuxIO's Storage page |

The machine needs UEFI and at least two disks.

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

A replacement for a failed disk is not made a system disk automatically.

## Building the ISO

You need `xorriso`, `curl`, `python3` with PyYAML, and about 6 GB of disk.

```sh
sudo apt install xorriso
make iso
```

The first run downloads Ubuntu's server ISO (3 GB) and the `make` package
into `~/.cache/linuxio-iso` and checks each against its SHA-256 in
`iso/ubuntu.env`. The result is
`dist/linuxio-ubuntu-<version>-amd64.iso`. Write it to a USB stick with any
ISO writer.

The built ISO is Ubuntu's image with a few files added and the NVIDIA
driver packages removed, so please do not pass
it on; share this repository instead and let people build their own.

## Installing

1. Start the machine from the USB stick, in UEFI mode.
2. Read the list of disks that will be erased. Press Enter to go on, or
   switch the machine off; nothing has been changed yet.
3. Choose the keyboard.
4. Answer "Confirm destructive action". **Continue** erases the disks and
   starts the install; **No**, which is selected, goes back.
5. Enter the host name, your name, a user name and a password, and choose
   whether to install an SSH server (off unless you tick it).
6. Wait a few minutes, choose **Reboot Now** and remove the stick.
7. Sign in on the console with the user you made.

## Adding LinuxIO

The installer does not install LinuxIO, but it tells apt where LinuxIO's
packages are. On the installed machine, with a network connection:

```sh
sudo apt update
sudo apt install linuxio
```

Then open `https://<the machine's address>:8090` and sign in with the user
you made.

## Before trusting it: one install on real hardware

The tests run in a virtual machine, whose firmware does not behave like a
real board's. Run this once on the hardware you will use and note each
result.

| Step | Expected | Result |
|---|---|---|
| Install from the stick | Ends at "Installation complete" | |
| `sudo efibootmgr` | One `Ubuntu` entry per disk | |
| `cat /proc/mdstat` | The mirror shows every disk, e.g. `[4/4] [UUUU]` | |
| Power off, pull one disk, power on | Boots in under a minute | |
| Power off, put it back, power on | `/proc/mdstat` returns to all disks by itself | |
| The same two steps with each other disk in turn | The same, whichever disk is out | |
| Pull a different disk while it runs | Keeps running; `/proc/mdstat` shows the mirror without it | |
| Put it back while it runs | The mirror returns to all disks by itself | |
| With LinuxIO added: Storage, Create pool, from the disks' free space | The pool is made beside the system partitions | |

## Working on it

`make check` lints the shell scripts and `make test` runs the unit tests.
`make test-vm` installs the ISO in a libvirt VM with four disks and pulls
them in turn; read `AGENTS.md` before running it, since it needs about 60 GB
of free disk space. What the installer does is in `iso/autoinstall.yaml`,
`iso/files/layout.py` and `iso/files/late.sh`; the comments there say why
each step is there.
