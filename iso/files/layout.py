#!/usr/bin/python3
"""Write the storage section of /autoinstall.yaml for the disks the person chooses,
and note whether they asked for LinuxIO.

Each chosen disk gets a boot partition (EFI) and a system partition; the
system partitions form one RAID 1 holding /. The rest of each disk is left
unpartitioned, and on a disk this installer laid out before, the partitions
after the system's are kept. A disk that is not chosen is not in the section.
Run by the installer's early command, before anything is erased.
"""

import json
import os
import subprocess
import sys

GIB = 1 << 30
ESP_SIZE = GIB
SPARE = GIB
ESP_TYPE = "c12a7328-f81f-11d2-ba4b-00a0c93ec93b"
CONFIG = "/autoinstall.yaml"
DISK_LIST = "/run/linuxio-disks.txt"
WANTED = "/run/linuxio-wanted"  # there when the person asked for LinuxIO; late.sh reads it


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


def kept(dev, os_bytes):
    """The partitions to keep on a disk this installer laid out before; None on any other disk.

    Such a disk has this boot partition and this system partition first, so
    both are made anew where they are and the table stays as it is.
    """
    parts = sorted((p for p in dev.get("children") or [] if p.get("type") == "part"), key=lambda p: p["partn"])
    if dev.get("pttype") != "gpt" or len(parts) < 2:
        return None
    esp, member = parts[0], parts[1]
    if (esp["partn"], esp.get("parttype"), int(esp["size"])) != (1, ESP_TYPE, ESP_SIZE):
        return None
    if (member["partn"], int(member["size"])) != (2, os_bytes):
        return None
    return parts[2:]


def pick(blockdevices, medium, os_bytes):
    """Split lsblk's whole disks into those that can be taken, by path, and those skipped with the reason."""
    taken, skipped = [], []
    for dev in sorted((d for d in blockdevices if d.get("type") == "disk"), key=lambda d: d["path"]):
        why = skip_reason(dev, medium, os_bytes)
        if why is None:
            dev["keep"] = kept(dev, os_bytes)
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


def numbers(answer, count, default):
    """The places typed, counted from 0; the default for Enter alone; None for anything else."""
    words = answer.replace(",", " ").split()
    if not words:
        return default
    if not all(w.isdigit() and 1 <= int(w) <= count for w in words):
        return None
    places = sorted({int(w) - 1 for w in words})
    return places if len(places) >= 2 else None


def default_choice(taken):
    """What Enter alone takes: the disks that hold a system now, or every disk when none does.

    With a system on one disk only there is no default: every disk would
    erase the others whole, pools included, for a person who only pressed Enter.
    """
    held = [i for i, d in enumerate(taken) if d.get("keep") is not None]
    if not held:
        return list(range(len(taken)))
    return held if len(held) >= 2 else None


def question(taken, skipped, default, wrong=False):
    """What a person reads when asked which disks carry the system."""
    lines = [""]
    if wrong:
        lines += ["That was not two or more of the numbers below.", ""]
    lines += ["LinuxIO installer: which disks carry the system?", ""]
    lines += [_line(d, "  (holds a system now)" if d.get("keep") is not None else "", f"  {i + 1}  ")
              for i, d in enumerate(taken)]
    if skipped:
        lines.append("Not used:")
        lines += [_line(d, f"  ({why})") for d, why in skipped]
    lines += ["", "The system is mirrored on the disks you choose, two or more. A disk you do",
              "not choose keeps its data. Nothing is erased yet.", "",
              "Type their numbers, for example 1 2, and press Enter."]
    if default is not None:
        lines.append(f"Enter alone takes {' '.join(str(i + 1) for i in default)}.")
    return "\n".join(lines) + "\n"


def choose(taken, skipped, ask):
    """The disks the person chose, asked until the answer is two or more of them."""
    if len(taken) == 2:  # the mirror needs both
        return taken
    default = default_choice(taken)
    places = numbers(ask(question(taken, skipped, default)), len(taken), default)
    while places is None:
        places = numbers(ask(question(taken, skipped, default, wrong=True)), len(taken), default)
    return [taken[i] for i in places]


def yes_no(answer):
    """True for yes, False for no or Enter alone, None for anything else."""
    word = answer.strip().lower()
    # z: the key marked Y on a German keyboard, since the keyboard is chosen after this.
    if word in ("y", "yes", "z"):
        return True
    return False if word in ("", "n", "no") else None


def linuxio_question(wrong=False):
    """What a person reads when asked whether LinuxIO is installed too."""
    lines = [""]
    if wrong:
        lines += ["That was neither y nor n.", ""]
    lines += ["LinuxIO installer: install LinuxIO as well?", "",
              "LinuxIO manages this server from a web browser, on port 8090, for the user",
              "you make. It is installed from this medium, with no network. Without it",
              "you get Ubuntu Server alone, and can add LinuxIO later with apt.", "",
              "Type y and press Enter to install it. Enter alone does not."]
    return "\n".join(lines) + "\n"


def want_linuxio(ask):
    """Whether the person asked for LinuxIO, asked until the answer is yes or no."""
    answer = yes_no(ask(linuxio_question()))
    while answer is None:
        answer = yes_no(ask(linuxio_question(wrong=True)))
    return answer


def storage(disks, os_bytes):
    """The curtin storage section: per disk a boot partition and a mirror member."""
    config, members = [], []
    for i, dev in enumerate(disks):
        disk, esp, part = f"disk{i}", f"disk{i}-esp", f"disk{i}-os"
        keep = dev.get("keep") or []
        # With partitions to keep, the table stays and its first two are made anew in place.
        old = bool(keep)
        config += [
            {"id": disk, "type": "disk", "path": dev["path"], "ptable": "gpt",
             "preserve": old, "grub_device": False, **({} if old else {"wipe": "superblock-recursive"})},
            {"id": esp, "type": "partition", "device": disk, "number": 1, "size": ESP_SIZE,
             "flag": "boot", "grub_device": True, "wipe": "superblock", "preserve": old},
            {"id": esp + "-fs", "type": "format", "volume": esp, "fstype": "fat32", "preserve": False},
            {"id": part, "type": "partition", "device": disk, "number": 2, "size": os_bytes,
             "wipe": "superblock", "preserve": old},
        ]
        # lsblk gives a partition's start in 512-byte sectors, whatever the disk's own.
        config += [{"id": f"{disk}-keep{p['partn']}", "type": "partition", "device": disk, "number": p["partn"],
                    "size": int(p["size"]), "offset": int(p["start"]) * 512, "preserve": True} for p in keep]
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


def _line(dev, tail="", head="  "):
    size = f"{int(dev['size']) // GIB} GiB"
    model = (dev.get("model") or "?").strip()
    serial = (dev.get("serial") or "?").strip()
    return f"{head}{dev['path']}  {model}  {serial}  {size}{tail}"


def describe(chosen, left, skipped):
    """What a person reads before the confirmation: every disk, and what happens to it."""
    whole = [d for d in chosen if not d.get("keep")]
    partly = [d for d in chosen if d.get("keep")]
    lines = [""]
    if whole:
        lines.append("LinuxIO installer: these disks will be ERASED. Everything on them is lost, pools included:")
        lines += [_line(d) for d in whole]
    if partly:
        lines.append("These disks get a new system. Only their partitions after the system's are kept:")
        lines += [_line(d, f"  (keeps {len(d['keep'])})") for d in partly]
    if left:
        lines.append("Not chosen; their data is kept:")
        lines += [_line(d, "  (but not its old system)" if d.get("keep") is not None else "")
                  for d in left]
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
    """Show text on a console of its own, wait for Enter and return the line typed before it.

    The installer's own screens name no disk, so the list is shown before them;
    when it cannot be shown, the install does not go on. The answer's file is
    what says that it was shown and Enter pressed.
    """
    answer = path + ".answer"
    with open(path, "w") as f:
        f.write(text)
    if os.path.exists(answer):
        os.remove(answer)
    done = run(["openvt", "-s", "-w", "--", "sh", "-c", f'cat {path} && read -r line && printf %s "$line" >{answer}'])
    if done.returncode != 0 or not os.path.exists(answer):
        sys.exit("LinuxIO installer: could not show the disk list on a console; nothing was changed")
    with open(answer) as f:
        return f.read()


def _install_medium():
    out = subprocess.run(["findmnt", "-no", "SOURCE", "/cdrom"], capture_output=True, text=True).stdout.strip()
    if not out:
        return ""
    parent = subprocess.run(["lsblk", "-ndo", "PKNAME", out], capture_output=True, text=True).stdout.strip()
    return "/dev/" + parent if parent else out


def main():
    import yaml  # here, so the unit tests need only the standard library

    os_bytes = os_size(os.environ)
    out = subprocess.run(["lsblk", "-J", "-b", "-o",
                          "NAME,PATH,TYPE,RM,RO,SIZE,TRAN,MODEL,SERIAL,PTTYPE,PARTN,PARTTYPE,START"],
                         check=True, capture_output=True, text=True).stdout
    taken, skipped = pick(json.loads(out)["blockdevices"], _install_medium(), os_bytes)
    why = refusal(taken, os.path.isdir("/sys/firmware/efi"))
    if why:
        show(refusal_text(why, skipped))
        sys.exit(f"LinuxIO installer: {why}")
    chosen = choose(taken, skipped, show)
    if want_linuxio(show):
        open(WANTED, "w").close()
    elif os.path.exists(WANTED):
        os.remove(WANTED)
    show(describe(chosen, [d for d in taken if d not in chosen], skipped))
    with open(CONFIG) as f:
        doc = yaml.safe_load(f)
    (doc["autoinstall"] if "autoinstall" in doc else doc)["storage"] = storage(chosen, os_bytes)
    with open(CONFIG, "w") as f:
        yaml.safe_dump(doc, f)


if __name__ == "__main__":
    main()
