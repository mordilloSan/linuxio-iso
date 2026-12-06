#!/usr/bin/python3
"""Write the storage section of /autoinstall.yaml for every fixed disk.

Each disk gets a boot partition (EFI) and a system partition; the system
partitions form one RAID 1 holding /. The rest of each disk is left
unpartitioned. Run by the installer's early command, before anything is erased.
"""

import json
import os
import subprocess
import sys

GIB = 1 << 30
ESP_SIZE = GIB
SPARE = GIB
CONFIG = "/autoinstall.yaml"
DISK_LIST = "/run/linuxio-disks.txt"


def os_size(environ):
    """Size of the system partition in bytes: 32 GiB, or LINUXIO_OS_GIB for the test."""
    raw = environ.get("LINUXIO_OS_GIB", "32")
    if not raw.isdigit() or int(raw) < 4:
        sys.exit(f"LinuxIO installer: LINUXIO_OS_GIB must be a whole number of at least 4, not {raw!r}")
    return int(raw) * GIB


def skip_reason(dev, medium, os_bytes):
    """Why this disk is not used, or None when it is."""
    need = ESP_SIZE + os_bytes + SPARE
    if dev.get("rm"):
        return "removable"
    if dev.get("ro"):
        return "read-only"
    if dev.get("tran") == "usb":
        return "USB"
    if dev["path"] == medium:
        return "install medium"
    if int(dev["size"]) < need:
        return f"smaller than {need // GIB} GiB"
    return None


def pick(blockdevices, medium, os_bytes):
    """Split lsblk's whole disks into those taken, by path, and those skipped with the reason."""
    taken, skipped = [], []
    for dev in sorted((d for d in blockdevices if d.get("type") == "disk"), key=lambda d: d["path"]):
        why = skip_reason(dev, medium, os_bytes)
        if why is None:
            taken.append(dev)
        else:
            skipped.append((dev, why))
    return taken, skipped


def refusal(taken, uefi):
    """Why this machine cannot be installed, or None."""
    if not uefi:
        return "this machine did not start through UEFI, which the installer needs"
    if len(taken) < 2:
        return f"the installer needs at least two disks it can use, and found {len(taken)}"
    return None


def storage(paths, os_bytes):
    """The curtin storage section: per disk a boot partition and a mirror member."""
    config, members = [], []
    for i, path in enumerate(paths):
        disk, esp, part = f"disk{i}", f"disk{i}-esp", f"disk{i}-os"
        config += [
            {"id": disk, "type": "disk", "path": path, "ptable": "gpt",
             "wipe": "superblock-recursive", "preserve": False, "grub_device": False},
            {"id": esp, "type": "partition", "device": disk, "number": 1, "size": ESP_SIZE,
             "flag": "boot", "grub_device": True, "wipe": "superblock", "preserve": False},
            {"id": esp + "-fs", "type": "format", "volume": esp, "fstype": "fat32", "preserve": False},
            {"id": part, "type": "partition", "device": disk, "number": 2, "size": os_bytes,
             "wipe": "superblock", "preserve": False},
        ]
        members.append(part)
    config += [
        {"id": "md0", "type": "raid", "name": "md0", "raidlevel": "raid1", "devices": members,
         "spare_devices": [], "preserve": False},
        {"id": "md0-fs", "type": "format", "volume": "md0", "fstype": "ext4", "preserve": False},
        {"id": "root-mount", "type": "mount", "device": "md0-fs", "path": "/"},
        # curtin needs one boot partition mounted; late.sh keeps it out of the boot.
        {"id": "esp-mount", "type": "mount", "device": "disk0-esp-fs", "path": "/boot/efi"},
    ]
    return {"config": config}  # no "swap" key: the installer makes its usual /swap.img


def _line(dev, tail=""):
    size = f"{int(dev['size']) // GIB} GiB"
    model = (dev.get("model") or "?").strip()
    serial = (dev.get("serial") or "?").strip()
    return f"  {dev['path']}  {model}  {serial}  {size}{tail}"


def describe(taken, skipped):
    """What a person reads before the confirmation: every disk, and what happens to it."""
    lines = ["", "LinuxIO installer: these disks will be ERASED. Everything on them is lost, pools included:"]
    lines += [_line(d) for d in taken]
    if skipped:
        lines.append("Not used:")
        lines += [_line(d, f"  ({why})") for d, why in skipped]
    lines += ["", "Nothing is erased yet. Press Enter to go on: the installer asks once more",
              "before it erases anything. To stop here, switch the machine off."]
    return "\n".join(lines) + "\n"


def refusal_text(why, skipped=()):
    """What a person reads when this machine cannot be installed."""
    lines = ["", f"LinuxIO installer: {why}."]
    if skipped:
        lines.append("Not used:")
        lines += [_line(d, f"  ({reason})") for d, reason in skipped]
    lines += ["", "Nothing was changed. Press Enter, then switch the machine off."]
    return "\n".join(lines) + "\n"


def show(text, path=DISK_LIST, run=subprocess.run):
    """Show text on a console of its own and wait for Enter.

    The installer's own screens name no disk, so the list is shown before them;
    when it cannot be shown, the install does not go on.
    """
    with open(path, "w") as f:
        f.write(text)
    done = run(["openvt", "-s", "-w", "--", "sh", "-c", f"cat {path} && read -r _"])
    if done.returncode != 0:
        sys.exit("LinuxIO installer: could not show the disk list on a console; nothing was changed")


def _install_medium():
    out = subprocess.run(["findmnt", "-no", "SOURCE", "/cdrom"], capture_output=True, text=True).stdout.strip()
    if not out:
        return ""
    parent = subprocess.run(["lsblk", "-ndo", "PKNAME", out], capture_output=True, text=True).stdout.strip()
    return "/dev/" + parent if parent else out


def main():
    import yaml  # here, so the unit tests need only the standard library

    os_bytes = os_size(os.environ)
    out = subprocess.run(["lsblk", "-J", "-b", "-d", "-o", "NAME,PATH,TYPE,RM,RO,SIZE,TRAN,MODEL,SERIAL"],
                         check=True, capture_output=True, text=True).stdout
    taken, skipped = pick(json.loads(out)["blockdevices"], _install_medium(), os_bytes)
    why = refusal(taken, os.path.isdir("/sys/firmware/efi"))
    if why:
        show(refusal_text(why, skipped))
        sys.exit(f"LinuxIO installer: {why}")
    show(describe(taken, skipped))
    with open(CONFIG) as f:
        doc = yaml.safe_load(f)
    (doc["autoinstall"] if "autoinstall" in doc else doc)["storage"] = storage([d["path"] for d in taken], os_bytes)
    with open(CONFIG, "w") as f:
        yaml.safe_dump(doc, f)


if __name__ == "__main__":
    main()
