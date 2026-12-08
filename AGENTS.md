# linuxio-iso Agent Instructions

This repository builds an installer ISO: Ubuntu Server with the OS mirrored on
the disks the person chooses, every disk unless they say otherwise. It
installs LinuxIO only when the person asks for it.

## Rules

- Nothing is erased before the installer has shown its list of every disk
  and the person has then answered Continue to Subiquity's question, which
  starts on No. A change that weakens either screen is refused, whatever it
  is for.
- A disk the person did not choose is not in the storage section. A disk
  that carries the installer's layout keeps its partitions after the system's:
  its table is preserved and only its first two partitions are made anew.
  Enter alone never takes a disk whole when another disk holds a system.
- LinuxIO is installed only when the person answered yes on the installer's
  own screen, where Enter alone is no, and from the package `iso/build.sh`
  put on the ISO, pinned in `iso/ubuntu.env`.
- The install needs nothing from the network. A step that would is refused
  unless what it needs is checked before the erase, in `layout.py`.
- No user, password or key is baked into the shipped ISO. Only the test build
  (`iso/build.sh --test`) carries a test user and key.
- Ubuntu's ISO is repacked with files added and the NVIDIA driver packages
  taken out of its package pool, and nothing else changed: its GRUB menu,
  shim, GRUB, kernel and package index stay as they are.
- A partition is found through `lsblk`, never by appending a number to a disk
  name; the system mirror is found from what `/` is mounted from, never by the
  name `md0`.
- The built ISO is not handed on: it is Ubuntu's image with files added. What
  is shared is this repository and `make iso`.

## Checks

- `make check` lints the shell scripts (`shellcheck`, `shfmt -d`) and
  `make test` runs the unit tests; both run on every pull request.
- A change of the Ubuntu ISO in `iso/ubuntu.env` is followed by a full
  `make test-vm`: the confirmation rests on the order of Subiquity's screens.
- `make test-vm` installs the ISO in a libvirt VM, pulls its disks, replaces
  one and reinstalls over them. It
  needs `xorriso`, libvirt with OVMF and a 3 GB download, takes about an hour
  for every case, and is not run by the workflow. Run one case with
  `make test-vm CASES=<case>`.

## The VM test and the host

- The test touches only the domain `linuxio-iso-test` and the volumes
  `linuxio-iso-test-*` in libvirt's `default` pool, and deletes them when it
  ends. Never start, stop, resume or edit any other domain on the host,
  whatever state it is in: report it and give the command.
- A mirror's first sync writes the whole member to every other disk, so thin
  VM disks grow to their full size. The test uses four 12 GiB disks with
  `detect_zeroes='unmap'` and an 8 GiB system partition, refuses to start
  under 60 GB free and stops its VM under 50 GB. Do not raise those sizes or
  remove those guards; a full disk pauses every other VM on the host.
- The `confirm` case is the exception in size only: the shipped ISO takes no
  disk under 34 GiB, so it uses four thin 36 GiB disks, and it stops the VM
  the moment an install begins. A full install on such disks wrote 27 GB.
- `source test/vm.sh` defines the test's functions without running it, for
  working on a VM kept with `KEEP=1`; call `cleanup` when done. A sourced
  session has no free-space guard and no lock, so watch `df` yourself and
  start no `make test-vm` beside it.
- One `make test-vm` at a time: it holds a lock in `.work/`, and `KEEP=1`
  is ignored when the free-space guard stopped the VM.

## Git

- Never create, amend or push a commit unless the owner asks. End a change
  with a suggested Conventional Commits message.
- Releases go through `gh release-flow` and its `dev/vX.Y.Z` branches; never
  create a tag or a GitHub Release by hand.
- A release carries the `linuxio-iso-tools` package, built from `package/`
  (`make deb`), which is also what `iso/build.sh` puts on the ISO. Its
  `Version` in `package/root/DEBIAN/control` is the release's, set on the
  release branch; the Check workflow refuses a `dev/vX.Y.Z` pull request that
  carries another. The release also carries the package's `SHA256SUMS` and a
  signed attestation of it; none is published without them.
- A package carried on the ISO depends only on what Ubuntu's server image
  holds: `iso/deps.sh` checks that when the ISO is built, since `late.sh`
  installs it after the erase.
- What stays on the installed system and runs after the install belongs in
  that package, under `package/root`, laid out as the installed system; the
  installer copies no loose program or unit of its own onto it, the one that
  removes cloud-init at the first boot apart.
