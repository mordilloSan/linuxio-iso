# Findings from the first build

Written on 2026-12-05, when the installer was first built and tested. What
the installer does today, and why, is in [design.md](./design.md); this file
records what building and testing it showed, what the code review found, the
decisions taken along the way with what each costs if it was wrong, and what
is still open. It is a record of that day and is not kept in step with later
changes.

## State at the end of the build

- `make check` (shellcheck, shfmt) and `make test` (11 unit tests of
  `files/layout.py`) pass, and `actionlint` is clean on the workflows.
- `make test-vm` passes every case in a four-disk libvirt VM: `install`,
  `disks`, `reinstall`, `offline` and `confirm`. The results and timings are
  in [design.md, "Evidence"](./design.md#evidence).
- The ISO as shipped was installed to the end once by hand in the VM, on four
  36 GiB disks, before the review's fixes went in. It has not been installed
  to the end again since; the `confirm` case shows that it still reaches the
  question and begins.
- Nothing has been installed on real hardware.

## What the build showed

Each line was seen in the test VM unless it says "reasoned".

### Subiquity (Ubuntu's installer)

- It reads `/autoinstall.yaml` from the root of the ISO, with the top-level
  `autoinstall:` key, on Ubuntu Server 26.04.1.
- With interactive sections (`keyboard`, `identity`, `ssh`) it shows the
  keyboard screen and then a dialog, "Confirm destructive action", with
  **No** selected. No returns to the keyboard screen and writes nothing;
  Continue starts the install. The profile and SSH screens come while the
  install runs.
- That dialog names no disk, and no Subiquity screen can carry text from a
  command. This is why the installer shows its own disk list first, on a
  console of its own (`openvt -s -w`).
- With no interactive section and no `autoinstall` kernel argument it asks
  "Continue with autoinstall? (yes|no)" on the console instead. The test
  build gets this question.
- A failing early or late command shows only "user-supplied Autoinstall
  command error". The reason has to be shown some other way.
- `admin` is a reserved user name and is refused on the profile screen.
- Reasoned, not seen: text written to `/dev/tty1` while Subiquity's
  full-screen interface is there is drawn over at its next redraw.

### The installed system

- Ubuntu 26.04 builds its boot image with dracut. With the default
  `hostonly_cmdline="yes"` the image waits without end for the device that
  was mounted at `/boot/efi` when it was built, so a machine whose first
  disk is missing drops to an emergency shell after five minutes.
  `hostonly_cmdline="no"` with `rd.md.uuid=<the mirror's>` removes the wait.
- dracut's default `rd.retry` of 180 starts a degraded mirror after 120 s;
  `rd.retry=30` starts it after 20 s.
- md kicks a returned member that is behind ("kicking non-fresh") and takes
  it back by itself only when the array has a write-intent bitmap and
  `mdadm.conf` holds `POLICY action=re-add`. Without the bitmap, three
  returned disks stayed out of the mirror.
- A bitmap cannot be added while the first sync runs, so `late.sh` waits for
  the sync first.
- Ubuntu's `/usr/lib/grub/grub-multi-install` exits 32 when a boot partition
  on its list (`grub-efi/install_devices`) is missing, which fails every
  GRUB and shim package update while a disk is out. The install writes one
  "Ubuntu" firmware entry per boot partition and the fallback loader
  `EFI/BOOT` on each.
- At boot, `local-fs.target` is reached before udev has read the disks again:
  the initramfs wipes udev's database on its way out
  (`initrd-udevadm-cleanup-db.service`), and `udevadm settle --timeout=0`
  reported a busy queue at the moment `linuxio-boot-sync.service` started in
  three boots of three. A disk udev has not finished with has no
  `/dev/disk/by-id` name yet.
- Kernel names (`sda` to `sdd`) move between boots of the same machine with
  the same disks.
- GRUB's list as the installer writes it holds the same partitions as
  `linuxio-boot-sync`'s in another order.

### The build and the test

- `xorriso -indev SRC -outdev OUT -boot_image any replay -map ...` adds files
  to Ubuntu's ISO and the result boots under UEFI. `xorriso -find` takes one
  path per `-find`.
- A mirror's first sync writes the whole member to every other disk, so thin
  VM disks grow to nearly their full size: a full install on four 36 GiB
  disks wrote 27 GB.
- A libvirt domain that is defined again gets a new MAC address and so a new
  IP address.
- The shipped ISO takes no disk under 34 GiB, so the test cannot run it on
  the 12 GiB disks the other cases use.

## The bug the VM test found

After the review's fixes, the `disks` case failed twice in two runs: a pulled
disk was put back, the mirror took it back, and GRUB's list still named three
boot partitions. `linuxio-boot-sync` had run before udev had read the disks
again (above) and had not counted the returned disk. The script now waits for
udev (`udevadm settle --timeout=30`) before it looks at the disks. The code
from before the fixes had the same race and had passed by timing: the fixes
made the script slightly faster.

## The code review

One reviewer with no part in the build read the whole change. It found
nothing that erases a disk without the disk list and an explicit Continue,
and nothing it rated critical.

| # | Finding | Rated | What was done |
|---|---|---|---|
| 1 | In `test/vm.sh`, a VM stopped by the free-space guard was read as "the install finished" | Important | The guard is checked before any wait is believed (`guard_ok`); it goes on stopping the VM; `KEEP=1` is ignored when it tripped |
| 2 | Two `test/vm.sh` runs at once: the second one's cleanup deletes the first one's VM | Important | One run at a time holds a lock in `.work/` |
| 3 | The network was first needed after the disks were erased, and a failing `apt-get` gave no reason | Important | `layout.py` refuses before the erase when the repository does not answer; `late.sh` fetches `linuxio.sources` first and says why apt failed |
| 4 | The `disks` case pulled disk 1, which need not be the disk `/etc/fstab` names for `/boot/efi` | Important | The test asks the installed system which disk that is and pulls it |
| 5 | ISO file names were written out in `test/vm.sh` with the Ubuntu version in them | Important | The test uses the path `build.sh` prints |
| 6 | `linuxio-boot-sync` saved GRUB's list before the rewrite, so a failed rewrite was never retried; no lock; an empty UUID was not checked | Minor | A retry mark (`/var/lib/linuxio-boot-sync.retry`), a lock in `/run`, and the check |
| 7 | "An ordinary reboot rewrites nothing" could pass when the journal could not be read | Minor | The read is checked before its text is |
| 8 | The No half of the `confirm` case could pass without reaching the question | Minor | Continue follows in the same boot, from the screen No returns to |
| 9 | Ctrl-C was ignored while `test/vm.sh` waited on ssh | Minor | A trap ends the run and cleans up |
| 10 | Sourcing `test/vm.sh` set the caller's shell options | Minor | Options are set only when it is run; `AGENTS.md` says a sourced session has no guard and no lock |
| 11 | The refusal screen did not list the disks left out or why | Minor | It does |
| 12 | The disk list was waited on even when it could not be read (`cat; read`) | Minor | `cat && read` |
| 13 | The boot-image check passed when `lsinitrd` failed | Minor | A failed `lsinitrd` is a fault |
| 14 | README and `AGENTS.md` described one question; the code has two screens | Minor | Both describe the two screens |
| 15 | `POLICY action=re-add` applies to every md array on the machine | Minor | Not changed; written under "Known limits" in design.md |

The reviewer also noted that the workflow's `shfmt` install had no
`apt-get update` before it, which was added.

It declined to judge these, and each was settled as shown:

| Matter | Outcome |
|---|---|
| `late.sh` writing its failure to `/dev/tty1` under Subiquity's interface | Failures are now shown on a console of their own and wait for Enter |
| NVMe and SATA `by-id` names differing from the ones the installer stores | `linuxio-boot-sync` compares the lists by device, not by name. Not run on NVMe |
| Subiquity's defaults in a newer Ubuntu ISO | `AGENTS.md` asks for a full `make test-vm` after the pin in `ubuntu.env` moves |
| Install over LVM, a btrfs pool or another md array | Not tested; under "Known limits" |
| No network at all, split brain, Secure Boot, real firmware | Not testable in this VM; under "Known limits" and in the README's hardware checklist |

## Decisions taken during the build

Each was the builder's call, not the owner's, and is listed so that it can be
overturned.

| Decision | Why | Cost if it was wrong |
|---|---|---|
| The confirmation is two screens: the installer's disk list (Enter), then Subiquity's own question, which starts on No | A typed answer on our screen would come before the keyboard layout is chosen ("yes" is "zes" on QWERTZ), and Subiquity's question cannot be removed while a section is interactive | The owner wanted the list and the question on one screen |
| A refusal (no UEFI, under two usable disks, repository unreachable) is shown on the same kind of screen | Subiquity would show only "command error" | None seen |
| The network check comes after the disk list, not before it | The test can cut the repository only once the live installer's SSH is up, and the wait gives DHCP time | A person reads the list before learning the network is missing |
| `late.sh` failures are shown on a console of their own and wait for Enter | The reason is otherwise never seen | A failed unattended install waits there |
| `linuxio-boot-sync` and its unit are installed before the packages; its apt hook is installed last | Placed earlier, the hook would run inside the installer during the two apt calls (reasoned, not seen) | A failed LinuxIO install leaves a machine without the hook; that install is reported failed anyway |
| `linuxio-boot-sync` finds the mirror's disks by the array UUID in each member's superblock, not by the array's current members | A disk that has just returned is present before mdadm has added it again | One `mdadm --examine` per member |
| It compares GRUB's list with its own as a set of devices | The installer writes another order and may use another `by-id` link; an ordinary boot must rewrite nothing | Not run on NVMe |
| `POLICY action=re-add` names no array | Scoping it takes more than a line in `mdadm.conf` | Another md array with a bitmap also takes returned members back |
| The `confirm` case drives the shipped ISO by time and judges by what reaches the disk images | That ISO has no sign-in and its screen is a picture | A much slower host needs a longer `BOOT_WAIT`; the Continue half then fails, it does not pass |
| The `confirm` case uses four thin 36 GiB disks and stops the VM when the install begins | The shipped ISO takes none smaller | A full install there writes about 27 GB; the free-space guard still stands |
| The boot-partition checks are a script of their own (`test/remote/esps.sh`), and the test waits for the boot to finish before any check | The checks are reused by every step; the first run collided with `linuxio-boot-sync` mounting a boot partition | None seen |
| `make check` lints and `make test` runs the unit tests, as the repository's Makefile and workflow already had them; `make test-vm` is separate | The plan had one `make check` for both | Names only |
| `layout.py` imports `yaml` inside `main()` | The unit tests then need only the standard library, also in the workflow | None |
| The workflow installs `shfmt` when the runner lacks it | `make check` needs it | One apt call per run |
| The build needs `xorriso` on `PATH` and says so when it is missing | It is the only tool not on a stock Ubuntu desktop | None |

## Not fixed, not tested

- The free-space guard's new paths and the run lock in `test/vm.sh` were not
  exercised by a test.
- The retry mark of `linuxio-boot-sync` is tested by placing the mark, not by
  making a rewrite fail.
- The shipped ISO was not installed to the end again after the review's
  fixes.
- The 32 GiB system partition was installed once by hand; `make test-vm` uses
  8 GiB.
- Everything under "Known limits" in [design.md](./design.md#known-limits).

## Still to do

One install on real hardware, following the checklist in the
[README](../README.md), before the ISO is relied on: a VM's firmware follows
the boot order it is given and falls back to `EFI/BOOT` where a board may
not.
