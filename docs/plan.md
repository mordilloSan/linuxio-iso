# LinuxIO Installer ISO Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Build an ISO that installs Ubuntu Server with `/` on an md RAID 1 across every fixed disk, without snaps, with LinuxIO, and that keeps booting with any disk missing.

**Architecture:** Ubuntu's own server ISO is repacked with `xorriso`, adding `/autoinstall.yaml` and a `/linuxio/` folder and changing nothing else. In the live installer one early command (`layout.py`) writes the storage section for the disks it finds, and one late command (`late.sh`) applies the settings that make the installed system boot degraded and take a returned disk back. On the installed machine a small script (`linuxio-boot-sync`) keeps GRUB's list of boot partitions matched to the disks present.

**Tech Stack:** Subiquity autoinstall and curtin storage actions, Python 3 standard library plus PyYAML (both in the live installer), POSIX shell, `xorriso`, mdadm, dracut, GRUB's `grub-multi-install`, libvirt with OVMF for the test.

**Spec:** [docs/design.md](./design.md). Read it first; this plan argues from it.

## Global Constraints

- Ubuntu Server 26.04.1 live ISO, amd64, UEFI only. Pin: `ubuntu-26.04.1-live-server-amd64.iso`, SHA-256 `cc8a95cde20f6ced61a322420de00f10cc3c90ced545daa46cb9c1a117f1d927`.
- Per disk: partition 1 is 1 GiB FAT32, partition 2 is 32 GiB (md member), the rest unpartitioned. A disk under 34 GiB is not used. `LINUXIO_OS_GIB` overrides the 32 for the test only.
- Nothing is erased before one explicit confirmation that names every disk by model, serial and size.
- No user, password or key is baked into the shipped ISO. Only the test build carries a test user and key.
- The ISO's GRUB menu, shim, GRUB and kernel are not changed.
- No change to the LinuxIO packages. LinuxIO comes from `https://packages.engmariz.com/apt/linuxio.sources`.
- The mirror is always found from what `/` (or `/target`) is mounted from, never by the name `md0`.
- Every step of `late.sh` is fatal.
- Shell is linted with `shellcheck <files> && shfmt -d <files>`; Python tests use `unittest` from the standard library, no new dependency.
- The VM test touches only the domain `linuxio-iso-test` and the volumes `linuxio-iso-test-*` in libvirt's `default` pool, and deletes them when it ends. No other domain on the host is touched, whatever its state.
- The VM test refuses to start under 60 GB free on the pool's filesystem, uses four 12 GiB disks with `detect_zeroes='unmap'` and `LINUXIO_OS_GIB=8`, and stops its VM under 50 GB free.
- `xorriso` must be on the host (`sudo apt install xorriso`, the owner's to run). `build.sh` names the missing tool and stops.
- Commits: an agent commits only if the owner has allowed commits in this repository. Otherwise it leaves the tree and gives the message each task ends with (Conventional Commits, no `Co-Authored-By`, body paragraphs unwrapped).

## Review Focus

Inputs the design implies that are most likely to bite someone, each pinned by a test in the task named:

1. **Disks that were used before** (an old mirror, a pool, LVM): the install must still succeed. Task 6 installs a second time over the first.
2. **No network at install:** the install must fail and say why on the screen, not leave a machine without LinuxIO. Task 6.
3. **A disk the installer must not take** (USB stick, the install medium, read-only, removable, under 34 GiB): skipped, and the confirmation says which and why. Task 1 unit tests.
4. **NVMe disks** (`/dev/nvme0n1`, partitions `p1`, `p2`): the layout and the boot-partition lookup must not assume `sdX1` names. Task 1 unit test; Task 2 forbids building partition names by appending a number.
5. **A machine the installer cannot serve** (one eligible disk, or started through legacy BIOS): refused with a plain message before any question. Task 1 unit tests.

## File Structure

| File | Responsibility |
|---|---|
| `Makefile` | `check`, `iso`, `iso-test`, `test-vm`, `help` |
| `AGENTS.md` | The host-safety and commit rules above, for whoever works here |
| `.gitignore` | `dist/`, `__pycache__/`, `.work/` |
| `ubuntu.env` | The pin: `UBUNTU_ISO`, `UBUNTU_URL`, `UBUNTU_SHA256` |
| `autoinstall.yaml` | Subiquity's config for the shipped ISO |
| `files/layout.py` | Chooses disks, writes the storage section, prints the disk list |
| `files/late.sh` | Every change the install makes on the target |
| `files/linuxio-boot-sync` | Keeps GRUB's boot-partition list matched to the mirror's disks |
| `files/linuxio-boot-sync.service` | Runs it at boot |
| `files/90linuxio-boot-sync` | apt hook that runs it before dpkg |
| `build.sh` | Fetch, check, repack; `--test KEY.pub` adds the overlay |
| `test/overlay.yaml` | What the test build changes in `autoinstall.yaml` |
| `test/test_layout.py` | Unit tests of `layout.py` |
| `test/vm.sh` | The VM test |
| `test/remote/*.sh` | Small scripts `vm.sh` runs on the installed system |
| `README.md` | What this is, how to build, how to install, what gets erased |

`files/` is copied onto the ISO as `/linuxio/`, which the live installer sees as `/cdrom/linuxio/`.

The spike's files are in `~/.cache/linuxio-iso-spike/` on the development host (`seed/layout.py`, `seed/user-data`, `esp-sync.sh`, `vm.sh`, `state.sh`, `domain.xml`). They are a reference that may not exist elsewhere; everything needed from them is written out below.

---

### Task 1: Disk selection and layout (`layout.py`)

**Files:**
- Create: `files/layout.py`, `test/test_layout.py`, `Makefile`, `.gitignore`, `AGENTS.md`

**Interfaces:**
- Produces, in `files/layout.py`:
  - `GIB = 1 << 30`, `ESP_SIZE = GIB`, `SPARE = GIB`
  - `os_size(environ: dict) -> int`: bytes; `LINUXIO_OS_GIB` or 32; exits on a value that is not a whole number of at least 4.
  - `skip_reason(dev: dict, medium: str, os_bytes: int) -> str | None`: `None` when the disk is taken, else one of `"removable"`, `"read-only"`, `"USB"`, `"install medium"`, `"smaller than 34 GiB"` (the number is `(ESP_SIZE + os_bytes + SPARE) // GIB`).
  - `pick(blockdevices: list[dict], medium: str, os_bytes: int) -> tuple[list[dict], list[tuple[dict, str]]]`: disks taken, sorted by `path`, and disks skipped with their reason. Entries whose `type` is not `disk` are ignored, in neither list.
  - `refusal(taken: list[dict], uefi: bool) -> str | None`
  - `storage(paths: list[str], os_bytes: int) -> dict`
  - `describe(taken: list[dict], skipped: list[tuple[dict, str]]) -> str`
  - `main() -> None`
- `make check` runs `shellcheck` and `shfmt -d` on every shell file that exists and `python3 -m unittest discover -s test -v`.

`dev` dicts are `lsblk -J -b -d -o NAME,PATH,TYPE,RM,RO,SIZE,TRAN,MODEL,SERIAL` entries.

- [ ] **Step 1: Write the failing tests** in `test/test_layout.py` (load the module from `files/layout.py` by path):

```python
def disk(path, size_gib=100, **kw):
    d = {"name": path.rsplit("/", 1)[1], "path": path, "type": "disk", "rm": False,
         "ro": False, "size": size_gib * GIB, "tran": "sata", "model": "M", "serial": "S"}
    d.update(kw)
    return d

class Layout(unittest.TestCase):
    def test_os_size(self):
        self.assertEqual(layout.os_size({}), 32 * GIB)
        self.assertEqual(layout.os_size({"LINUXIO_OS_GIB": "8"}), 8 * GIB)
        for bad in ("0", "abc", "3", "-1", ""):
            with self.assertRaises(SystemExit):
                layout.os_size({"LINUXIO_OS_GIB": bad})

    def test_pick_skips_and_says_why(self):
        devs = [disk("/dev/sdb"), disk("/dev/sda"), disk("/dev/sdc", tran="usb"),
                disk("/dev/sdd", rm=True), disk("/dev/sde", ro=True), disk("/dev/sdf"),
                disk("/dev/sdg", size_gib=33), {"path": "/dev/sr0", "type": "rom"}]
        taken, skipped = layout.pick(devs, "/dev/sdf", 32 * GIB)
        self.assertEqual([d["path"] for d in taken], ["/dev/sda", "/dev/sdb"])
        self.assertEqual({d["path"]: why for d, why in skipped},
                         {"/dev/sdc": "USB", "/dev/sdd": "removable", "/dev/sde": "read-only",
                          "/dev/sdf": "install medium", "/dev/sdg": "smaller than 34 GiB"})

    def test_pick_keeps_nvme_paths(self):
        taken, _ = layout.pick([disk("/dev/nvme1n1", tran="nvme"), disk("/dev/nvme0n1", tran="nvme")], "", 32 * GIB)
        self.assertEqual([d["path"] for d in taken], ["/dev/nvme0n1", "/dev/nvme1n1"])

    def test_refusal(self):
        two = [disk("/dev/sda"), disk("/dev/sdb")]
        self.assertIsNone(layout.refusal(two, uefi=True))
        self.assertIn("UEFI", layout.refusal(two, uefi=False))
        self.assertIn("at least two disks", layout.refusal(two[:1], uefi=True))

    def test_storage(self):
        s = layout.storage(["/dev/sda", "/dev/nvme0n1"], 32 * GIB)
        self.assertEqual(s["swap"], {"size": 0})
        by_id = {c["id"]: c for c in s["config"]}
        self.assertEqual(by_id["disk1"]["path"], "/dev/nvme0n1")
        self.assertEqual(by_id["disk1"]["ptable"], "gpt")
        self.assertEqual(by_id["disk1-esp"]["size"], GIB)
        self.assertEqual(by_id["disk1-esp"]["flag"], "boot")
        self.assertIs(by_id["disk1-esp"]["grub_device"], True)
        self.assertEqual(by_id["disk1-os"]["size"], 32 * GIB)
        self.assertEqual(by_id["md0"]["raidlevel"], "raid1")
        self.assertEqual(by_id["md0"]["devices"], ["disk0-os", "disk1-os"])
        self.assertEqual(by_id["md0-fs"]["fstype"], "ext4")
        self.assertEqual(by_id["root-mount"]["path"], "/")
        self.assertEqual(by_id["esp-mount"], {"id": "esp-mount", "type": "mount",
                                              "device": "disk0-esp-fs", "path": "/boot/efi"})

    def test_describe(self):
        text = layout.describe([disk("/dev/sda", size_gib=932, model="WDC WD10", serial="WX1")],
                               [(disk("/dev/sdc", tran="usb"), "USB")])
        self.assertIn("ERASED", text)
        self.assertIn("pools included", text)
        self.assertRegex(text, r"/dev/sda\s+WDC WD10\s+WX1\s+932 GiB")
        self.assertRegex(text, r"/dev/sdc.*USB")
```

- [ ] **Step 2: Run them and see them fail**

Run: `python3 -m unittest discover -s test -v`
Expected: an import error, `files/layout.py` does not exist.

- [ ] **Step 3: Implement `files/layout.py`.** The curtin actions are fixed by the spike; per disk `i` at `path`:

```python
{"id": f"disk{i}", "type": "disk", "path": path, "ptable": "gpt",
 "wipe": "superblock-recursive", "preserve": False, "grub_device": False},
{"id": f"disk{i}-esp", "type": "partition", "device": f"disk{i}", "number": 1, "size": ESP_SIZE,
 "flag": "boot", "grub_device": True, "wipe": "superblock", "preserve": False},
{"id": f"disk{i}-esp-fs", "type": "format", "volume": f"disk{i}-esp", "fstype": "fat32", "preserve": False},
{"id": f"disk{i}-os", "type": "partition", "device": f"disk{i}", "number": 2, "size": os_bytes,
 "wipe": "superblock", "preserve": False},
```

then once:

```python
{"id": "md0", "type": "raid", "name": "md0", "raidlevel": "raid1", "devices": members,
 "spare_devices": [], "preserve": False},
{"id": "md0-fs", "type": "format", "volume": "md0", "fstype": "ext4", "preserve": False},
{"id": "root-mount", "type": "mount", "device": "md0-fs", "path": "/"},
{"id": "esp-mount", "type": "mount", "device": "disk0-esp-fs", "path": "/boot/efi"},
```

`main()`: the install medium is the parent disk of what `/cdrom` is mounted from (`findmnt -no SOURCE /cdrom`, then `lsblk -ndo PKNAME`); `uefi` is whether `/sys/firmware/efi` exists; on a refusal it prints the message and exits 1. Otherwise it loads `/autoinstall.yaml`, sets `storage` on the `autoinstall` mapping when that key exists and on the document otherwise, writes it back, prints `describe(...)` and also writes that text to `/run/linuxio-disks.txt`.

- [ ] **Step 4: Run the tests and see them pass**

Run: `make check`
Expected: 6 tests, OK.

- [ ] **Step 5:** Write `AGENTS.md` with the Global Constraints lines on the VM test, host free space, other domains and commits, and `.gitignore`.

- [ ] **Step 6: Commit message**

```
feat(layout): choose the disks and write the mirrored layout
```

---

### Task 2: What the install leaves on the machine

**Files:**
- Create: `files/late.sh`, `files/linuxio-boot-sync`, `files/linuxio-boot-sync.service`, `files/90linuxio-boot-sync`

**Interfaces:**
- Consumes: nothing from Task 1.
- Produces: `sh /cdrom/linuxio/late.sh` (run in the live installer, target at `/target`); on the machine `/usr/local/sbin/linuxio-boot-sync` (no arguments; prints `linuxio-boot-sync: rewrote <list>` only when it changed the list, nothing otherwise; exit 0 when `/` is not on an md array or no boot partition is found, with a line saying so).

These files run only inside an installer or an installed system, so this task's check is the linters; Tasks 4 to 6 prove them.

- [ ] **Step 1: Write `files/late.sh`** (`#!/bin/sh`, `set -eu`). The commands are the ones the spike proved, in the design's order:

```sh
T=/target
MD=$(findmnt -no SOURCE "$T")
fail() { echo "LinuxIO installer: $*" | tee /dev/tty1 >&2; exit 1; }
in_target() { curtin in-target --target="$T" -- "$@"; }

# 1. No boot partition is mounted or checked at boot.
sed -i -E '/[[:space:]]\/boot\/efi[[:space:]]/ s/defaults[[:space:]]+0[[:space:]]+1/noauto,nofail 0 0/' "$T/etc/fstab"
grep -Eq '[[:space:]]/boot/efi[[:space:]].*noauto,nofail' "$T/etc/fstab" || fail "the /boot/efi line of /etc/fstab was not as expected"
# 2. The boot image waits for the mirror only, 20 s when a disk is missing.
uuid=$(mdadm --detail --export "$MD" | sed -n 's/^MD_UUID=//p')
printf 'hostonly_cmdline="no"\nkernel_cmdline="rd.md.uuid=%s rd.retry=30"\n' "$uuid" > "$T/etc/dracut.conf.d/linuxio.conf"
# 3. GRUB cannot record a failed boot on a mirror; do not show its 30 s menu.
mkdir -p "$T/etc/default/grub.d"
echo 'GRUB_RECORDFAIL_TIMEOUT=3' > "$T/etc/default/grub.d/linuxio.cfg"
in_target update-grub
# 4. The bitmap cannot be added while the first sync runs.
mdadm --wait "$MD" || true
mdadm --grow --bitmap=internal "$MD"
# 5. A returned member is taken back.
echo 'POLICY action=re-add' >> "$T/etc/mdadm/mdadm.conf"
# 6.
in_target update-initramfs -u -k all
# 7.
in_target apt-get purge -y snapd lxd-installer
# 8.
wget -q -O "$T/etc/apt/sources.list.d/linuxio.sources" https://packages.engmariz.com/apt/linuxio.sources \
    || fail "could not reach packages.engmariz.com; the install needs the network"
in_target apt-get update
in_target apt-get install -y linuxio
# 9.
install -m 755 /cdrom/linuxio/linuxio-boot-sync "$T/usr/local/sbin/linuxio-boot-sync"
install -m 644 /cdrom/linuxio/linuxio-boot-sync.service "$T/etc/systemd/system/linuxio-boot-sync.service"
install -m 644 /cdrom/linuxio/90linuxio-boot-sync "$T/etc/apt/apt.conf.d/90linuxio-boot-sync"
in_target systemctl enable linuxio-boot-sync.service
```

`[ -b "$MD" ]` and a non-empty `$uuid` are checked with `fail` before they are used.

- [ ] **Step 2: Write `files/linuxio-boot-sync`** (`#!/bin/sh`, `set -eu`). The spike's draft, with the "only when the list changed" branch added:

```sh
md=$(findmnt -no SOURCE /)
name=${md##*/}
[ -d "/sys/block/$name/md" ] || { echo "linuxio-boot-sync: / is not on an md array"; exit 0; }
links=""
for member in "/sys/block/$name/slaves"/*; do
    disk=$(lsblk -dno PKNAME "/dev/${member##*/}")
    esp=$(lsblk -lno PATH,PARTTYPE "/dev/$disk" | awk '$2=="c12a7328-f81f-11d2-ba4b-00a0c93ec93b"{print $1; exit}')
    [ -n "$esp" ] || continue
    for link in /dev/disk/by-id/*; do
        [ "$(readlink -f "$link")" = "$esp" ] && { links="$links$link
"; break; }
    done
done
# Kernel names move between boots; the by-id names, sorted, do not.
want=$(printf '%s' "$links" | sort | paste -sd, - | sed 's/,/, /g')
[ -n "$want" ] || { echo "linuxio-boot-sync: no boot partition found"; exit 0; }
have=$(debconf-show grub-efi-amd64 2>/dev/null | sed -n 's/^[* ] *grub-efi\/install_devices: //p')
[ "$want" = "$have" ] && exit 0
echo "grub-efi-amd64 grub-efi/install_devices multiselect $want" | debconf-set-selections
/usr/lib/grub/grub-multi-install
echo "linuxio-boot-sync: rewrote $want"
```

A partition is always found through `lsblk`, never by appending a number to a disk name (NVMe partitions are `p1`). The list is sorted by its by-id names because a disk's kernel name changes between boots; unsorted, the list would differ from itself and every boot would rewrite the boot partitions. Task 5, Step 4 holds this.

- [ ] **Step 3: Write the unit and the hook**

```ini
[Unit]
Description=Match GRUB's boot partitions to the disks of the system mirror
After=local-fs.target
ConditionPathExists=/usr/lib/grub/grub-multi-install

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/linuxio-boot-sync

[Install]
WantedBy=multi-user.target
```

```
DPkg::Pre-Invoke { "/usr/local/sbin/linuxio-boot-sync || true"; };
```

- [ ] **Step 4: Lint**

Run: `make check`
Expected: `shellcheck` and `shfmt -d` print nothing for `files/late.sh` and `files/linuxio-boot-sync`; the unit tests still pass.

- [ ] **Step 5: Commit message**

```
feat(files): add the late script and the boot-partition sync
```

---

### Task 3: The installer config and the build

**Files:**
- Create: `autoinstall.yaml`, `ubuntu.env`, `build.sh`, `test/overlay.yaml`
- Modify: `Makefile` (`iso`, `iso-test`)

**Interfaces:**
- Consumes: `files/` from Tasks 1 and 2.
- Produces: `./build.sh` writes `dist/linuxio-ubuntu-26.04.1-amd64.iso` and prints its path; `./build.sh --test KEY.pub` writes `dist/linuxio-ubuntu-26.04.1-amd64-test.iso`. The download is cached in `${LINUXIO_ISO_CACHE:-$HOME/.cache/linuxio-iso}`. `make iso` and `make iso-test KEY=<file>` call them.

- [ ] **Step 1: Write `ubuntu.env` and `autoinstall.yaml`**

```sh
UBUNTU_ISO=ubuntu-26.04.1-live-server-amd64.iso
UBUNTU_URL=https://releases.ubuntu.com/26.04/ubuntu-26.04.1-live-server-amd64.iso
UBUNTU_SHA256=cc8a95cde20f6ced61a322420de00f10cc3c90ced545daa46cb9c1a117f1d927
```

Check that the address answers (`curl -sI`); a point release that has been replaced moves to `old-releases.ubuntu.com`.

```yaml
autoinstall:
  version: 1
  interactive-sections: [keyboard, identity, ssh]
  source:
    id: ubuntu-server-minimal
  early-commands:
    - python3 /cdrom/linuxio/layout.py
  late-commands:
    - sh /cdrom/linuxio/late.sh
```

- [ ] **Step 2: Write `test/overlay.yaml`.** `build.sh --test` applies it to the `autoinstall` mapping: every key replaces the key of the same name, except `late-commands`, whose items are appended. `@KEY@` and `@HASH@` are filled in at build time: the key is the file given to `--test`, the hash is `openssl passwd -6` of a random password that is thrown away (sign-in is by key).

```yaml
interactive-sections: []
identity:
  hostname: linuxio-iso-test
  username: tester
  password: "@HASH@"
ssh:
  install-server: true
  allow-pw: false
  authorized-keys: ["@KEY@"]
early-commands:
  - mkdir -p -m 700 /root/.ssh && echo "@KEY@" > /root/.ssh/authorized_keys
  - LINUXIO_OS_GIB=8 python3 /cdrom/linuxio/layout.py
late-commands:
  - echo 'tester ALL=(ALL) NOPASSWD:ALL' > /target/etc/sudoers.d/tester && chmod 440 /target/etc/sudoers.d/tester
shutdown: poweroff
```

- [ ] **Step 3: Write `build.sh`** (`#!/bin/bash`, `set -euo pipefail`). It sources `ubuntu.env`; stops with `build.sh: xorriso is not installed (sudo apt install xorriso)` when the tool is missing; downloads to the cache only when the cached file is absent or its SHA-256 differs; refuses a file whose SHA-256 differs after download; stages `autoinstall.yaml` (merged with the overlay for `--test`, with `python3` and PyYAML) and a copy of `files/` in a temporary folder it removes on exit; and writes the ISO with:

```sh
xorriso -indev "$src" -outdev "$out" -boot_image any replay \
    -map "$stage/autoinstall.yaml" /autoinstall.yaml -map "$stage/linuxio" /linuxio
```

This command was not run in the spike (the host had no `xorriso`); Step 4 is its proof. On the development host the verified ISO can be copied from `~/.cache/linuxio-iso-spike/` into the cache instead of downloading it again.

- [ ] **Step 4: Verify the build**

Run: `make check && make iso && xorriso -indev dist/linuxio-ubuntu-26.04.1-amd64.iso -find /autoinstall.yaml /linuxio -type f 2>/dev/null`
Expected: the lint is clean, and the listing shows `/autoinstall.yaml` and the five files of `/linuxio`.

Run: `diff <(xorriso -indev "$HOME/.cache/linuxio-iso/ubuntu-26.04.1-live-server-amd64.iso" -report_el_torito plain 2>/dev/null) <(xorriso -indev dist/linuxio-ubuntu-26.04.1-amd64.iso -report_el_torito plain 2>/dev/null)`
Expected: no difference in the boot images and their load parameters (block addresses may differ).

Run: `mkdir -p .work && ssh-keygen -t ed25519 -N '' -f .work/key -q && make iso-test KEY=.work/key.pub`, then read `/autoinstall.yaml` out of the test ISO (`xorriso -osirrox on -indev ... -extract /autoinstall.yaml .work/a.yaml`).
Expected: no `interactive-sections` entries, user `tester`, two late commands with `sh /cdrom/linuxio/late.sh` first, `shutdown: poweroff`.

- [ ] **Step 5: Commit message**

```
feat(build): repack Ubuntu's server ISO with the installer files
```

---

### Task 4: VM test, install and what it leaves

**Files:**
- Create: `test/vm.sh`, `test/remote/installed.sh`
- Modify: `Makefile` (`test-vm`)

**Interfaces:**
- Consumes: `make iso-test KEY=<file>` from Task 3.
- Produces: `test/vm.sh <case>...` with the cases `install` (this task), `disks` (Task 5), `reinstall`, `offline` (Task 6), `confirm` (Task 7), and `all`. `KEEP=1` leaves the VM and its disks in place after a failure. Shell functions later tasks use: `vm_define`, `vm_up` (starts, waits for SSH, prints the seconds), `vm_down`, `pull N`, `put N`, `pull_live N`, `put_live N`, `remote FILE` (runs a script as root on the VM), `wait_mirror N` (waits until the mirror shows N of 4 in sync, 180 s at most), `fail MSG`.

What the spike proved about driving this, which the script follows:

- Domain: `q35`, 4 GiB, 2 vCPUs, `cpu mode='host-passthrough'`; loader `/usr/share/OVMF/OVMF_CODE_4M.fd` as read-only pflash with `<nvram template='/usr/share/OVMF/OVMF_VARS_4M.fd'/>`; a `virtio-scsi` controller; four disks on bus `scsi` as `sda` to `sdd` with serials `ISO-D1` to `ISO-D4`, `<driver name='qemu' type='qcow2' discard='unmap' detect_zeroes='unmap'/>` and boot orders 2 to 5; the ISO as a SATA cdrom `sdz` with boot order 1; the `default` network with a virtio card; VNC on 127.0.0.1; `on_reboot` restart.
- A domain defined again gets a new MAC and address; read the address with `virsh domifaddr` every time, never keep it.
- The live installer accepts a root SSH sign-in with the test key (the overlay's first early command). Signing in as `installer` starts the installer's screen and hangs a script.
- The text of the installer's screen is `/dev/vcs1`, read over that root sign-in. Keys are typed with `virsh send-key linuxio-iso-test KEY_Y` and so on.
- After the install powers off, the cdrom is removed with `virsh detach-disk linuxio-iso-test sdz --config` before the next start, or the installer boots again.
- A disk is removed with `virsh detach-disk ... sdX --config` (add `--live` with the power on) and returned with `virsh attach-device ... diskN.xml --config`. The guest's `sdX` names do not follow the serials; find a disk in the guest by serial (`lsblk -dno NAME,SERIAL`).
- `virsh undefine linuxio-iso-test --nvram` is needed for a clean firmware state.

- [ ] **Step 1: Write the guards first.** `vm.sh` exits before creating anything when the filesystem of `/var/lib/libvirt/images` has under 60 GB free; it starts a background loop that runs `virsh destroy linuxio-iso-test` under 50 GB and makes the test fail; an exit trap stops that loop and, unless `KEEP=1` and the test failed, destroys and undefines the domain and deletes the `linuxio-iso-test-*` volumes.

- [ ] **Step 2: Write the `install` case.** Make a key in `.work/`, run `make iso-test`, copy the ISO into the pool as `linuxio-iso-test-installer.iso`, create the four 12 GiB volumes, define and start. Wait for `/dev/vcs1` to hold `Continue with autoinstall`; fail on `error occurred`. Check that `/run/linuxio-disks.txt` in the live installer holds the four disks' serials and `ERASED` (whether that text is still on the screen beside the question is Task 7's to settle). Type `yes` and Enter. Wait up to 20 minutes for the domain to shut off, failing on `error occurred`. Detach the cdrom, `vm_up`.

- [ ] **Step 3: Write `test/remote/installed.sh`**, which exits non-zero with a line naming what is wrong unless all of these hold:

  - `/etc/fstab`'s `/boot/efi` line has `noauto,nofail 0 0`;
  - `/etc/dracut.conf.d/linuxio.conf` has `hostonly_cmdline="no"` and `rd.retry=30` and the mirror's own UUID;
  - `lsinitrd /boot/initrd.img` lists no path containing `devexists`;
  - `/etc/mdadm/mdadm.conf` has `POLICY action=re-add`;
  - the mirror `/` is on shows `[4/4] [UUUU]` and a `bitmap:` line in `/proc/mdstat`;
  - four EFI system partitions exist, each mounts read-only, each holds `EFI/BOOT` and `EFI/ubuntu`, and the checksum of their file trees is the same for all four;
  - `grub-efi/install_devices` names four devices and `efibootmgr` shows four `Ubuntu` entries;
  - every disk has at least 2 GiB of free space after partition 2 (`sfdisk --list-free`);
  - `dpkg -l snapd` does not show it installed, `dpkg -l linuxio` does;
  - `curl -sk -o /dev/null -w '%{http_code}' https://127.0.0.1:8090/` prints `200`;
  - `systemctl is-enabled linuxio-boot-sync.service` prints `enabled`, and `systemctl --failed --no-legend` prints nothing.

- [ ] **Step 4: Run it**

Run: `make test-vm CASES=install`
Expected: about ten minutes; the last line is `install: ok`, and `virsh list --all` and `virsh vol-list default` show nothing named `linuxio-iso-test` afterwards.

If Subiquity does not act on `/autoinstall.yaml` from the ISO's root (no question appears and the ordinary installer starts), remove the top-level `autoinstall:` key from the file, keeping its content at the top level, and build again; `layout.py` already handles both forms.

- [ ] **Step 5: Commit message**

```
test(vm): install in a four-disk VM and check what the install leaves
```

---

### Task 5: VM test, disks removed and returned

**Files:**
- Modify: `test/vm.sh` (the `disks` case)
- Create: `test/remote/degraded.sh`, `test/remote/write.sh`

**Interfaces:**
- Consumes: the functions and the installed VM of Task 4's `install` case; `disks` runs after it in the same VM.
- Produces: nothing later tasks use.

Each line is one check, in this order; `write.sh` writes 100 MB of random data to `/var/tmp` and syncs, so a returned disk is always stale.

- [ ] **Step 1: First disk removed, power off.** `vm_down`, `pull 1`, `vm_up`. SSH must answer within 60 s of power-on (the spike measured 36 s). `degraded.sh 3`: the mirror shows 3 of 4, `systemctl is-system-running` prints `running`, `systemctl --failed` prints nothing. Then `dpkg-reconfigure shim-signed` exits 0. Then `write.sh`.
- [ ] **Step 2: Second boot with it still out.** `vm_down`, `vm_up`: SSH within 30 s.
- [ ] **Step 3: That disk returned, power off.** `vm_down`, `put 1`, `vm_up`, `wait_mirror 4`. No command is run on the VM between `vm_up` and the wait.
- [ ] **Step 4: Ordinary reboot rewrites nothing.** `vm_down`, `vm_up`; `journalctl -b -u linuxio-boot-sync.service` holds no `rewrote`.
- [ ] **Step 5: A disk pulled with the power on.** `pull_live 2`; `write.sh` succeeds; the mirror shows 3 of 4; `apt-get install --reinstall -y shim-signed` exits 0 (this is the apt hook: no reboot has run the unit); `grub-efi/install_devices` now names three devices.
- [ ] **Step 6: That disk put back with the power on.** `put_live 2`, `wait_mirror 4`; then `linuxio-boot-sync` run by hand prints `rewrote` with four devices, and the four boot partitions' checksums are equal.
- [ ] **Step 7: One disk alone.** `vm_down`, `pull 1`, `pull 2`, `pull 4`, `vm_up` within 60 s; `degraded.sh 1`; `write.sh`.
- [ ] **Step 8: The other three returned.** `vm_down`, `put` each, `vm_up`, `wait_mirror 4`.

- [ ] **Step 9: Run it**

Run: `make test-vm CASES="install disks"`
Expected: about twenty minutes; the last line is `disks: ok`.

- [ ] **Step 10: Commit message**

```
test(vm): cover disks removed and returned, with the power on and off
```

---

### Task 6: VM test, used disks and no network

**Files:**
- Modify: `test/vm.sh` (the `reinstall` and `offline` cases)

**Interfaces:**
- Consumes: Task 4's functions.

- [ ] **Step 1: `reinstall`.** After an `install`, attach the cdrom again, give the firmware a clean state (`undefine --nvram`, define), start, answer `yes`, wait for power-off, detach the cdrom, `vm_up`, `remote test/remote/installed.sh`. The disks hold the first install's mirror and boot partitions when the second starts.
- [ ] **Step 2: `offline`.** Fresh disks. Start the test ISO; once the question shows, make the package repository unreachable from the live installer over the root sign-in (`echo '127.0.0.1 packages.engmariz.com' >> /etc/hosts`; `late.sh`'s `wget` runs there, not in the target), then type `yes`. Wait up to 20 minutes for `/dev/vcs1` to hold `could not reach packages.engmariz.com`; fail if the domain shuts off instead, which would mean the install was reported as done.
- [ ] **Step 3: Run them**

Run: `make test-vm CASES="install reinstall offline"`
Expected: `reinstall: ok` and `offline: ok`.

If the sentence is in the installer's log but not on the screen, `fail()` in `late.sh` is what to change; the requirement is that a person at the machine reads why. A machine with no network at all is not covered: Subiquity's own steps may fail before `late.sh` runs.

- [ ] **Step 4: Commit message**

```
test(vm): cover an install over used disks and an install with no network
```

---

### Task 7: The shipped ISO: first user and the confirmation

**Files:**
- Modify: `autoinstall.yaml`, `files/layout.py`, `test/vm.sh` (the `confirm` case), `docs/design.md`

**Interfaces:**
- Consumes: `make iso` from Task 3, the VM functions of Task 4.

The spike proved the confirmation only with no interactive section. This task finds out what Subiquity does with `interactive-sections: [keyboard, identity, ssh]` and makes the requirement hold. The requirement does not move: the keyboard, host name, user and SSH screens are shown; then one question that names every disk by model, serial and size; "no" leaves every disk unwritten.

- [ ] **Step 1: Write the `confirm` case so it fails honestly.** Build the shipped ISO, boot it with four blank disks, and drive the screens with `virsh send-key` (the VM has no sign-in on this ISO; read the screen with `virsh screenshot`, which gives a PNG). Record the allocation of the four volumes before (`virsh vol-info`), answer the screens, answer "no" at the confirmation, and require that no volume's allocation grew and that no volume holds a partition table (`qemu-img map` shows no data). Run it and record what Subiquity shows.
- [ ] **Step 2: Decide by what was seen.**
  - Subiquity still asks its own question after the screens, and `layout.py`'s list is on the screen with it: nothing to change.
  - Subiquity asks nothing after the interactive screens, or its question shows after the list has scrolled away: the guard becomes the installer's own. `layout.py` gains `confirm(text: str, tty: str = "/dev/tty1") -> bool`, which writes the list and `Type yes to erase these disks and install:` to the console, reads a line, and returns whether it is exactly `yes`; `main()` leaves `/autoinstall.yaml` without a `storage` section and exits 1 on anything else. Unit-test `confirm` with a temporary file standing in for the console.
  - The console cannot be read from an early command while Subiquity runs, or the interactive screens cannot be combined with any guard: stop and report to the owner. How the first user is made is then theirs to decide; do not ship an ISO that erases without the question.
- [ ] **Step 3: Run it**

Run: `make check && make test-vm CASES=confirm`
Expected: `confirm: ok`.

- [ ] **Step 4: Write what was found into `docs/design.md`**, under "Confirmation" and "First user", and delete the item under "Left to the builder".
- [ ] **Step 5: Commit message**

```
feat(install): ask for the first user and confirm the disks by name
```

---

### Task 8: README and the real-hardware checklist

**Files:**
- Create: `README.md`
- Modify: `docs/design.md` (Status, Evidence)

- [ ] **Step 1: Write `README.md`:** what the ISO does in five lines; a warning, before anything else, that it erases every fixed disk of the machine; what is needed to build (`xorriso`, 3 GB download) and the one command; that the built ISO is not for handing on and why (the design's non-goal); what the installer asks; what the machine looks like afterwards (the layout table); what happens when a disk is pulled, returned or new; the known limits, by link to the design.
- [ ] **Step 2: Add the checklist for one install on real hardware**, the owner's to run: install; boot; `efibootmgr` shows one entry per disk; power off, pull the first disk, power on and time it; put it back and watch `/proc/mdstat`; pull a different disk with the power on; in LinuxIO, create a pool from the free space of the disks. Each line has a blank for the result.
- [ ] **Step 3: Update the design's Status and Evidence** to what `make test-vm` showed: which cases pass, their timings, and which limits still stand untested.
- [ ] **Step 4: Run everything once**

Run: `make check && make test-vm`
Expected: every case prints `ok`; nothing named `linuxio-iso-test` is left in libvirt; free space on the host is back to where it started.

- [ ] **Step 5: Commit message**

```
docs: describe the installer, its limits and the real-hardware checks
```
