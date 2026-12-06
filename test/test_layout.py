"""Unit tests of iso/files/layout.py: which disks are taken, the layout, the refusals."""

import importlib.util
import os
import tempfile
import unittest
from pathlib import Path

_spec = importlib.util.spec_from_file_location("layout", Path(__file__).parent.parent / "iso" / "files" / "layout.py")
layout = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(layout)
GIB = layout.GIB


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
        self.assertNotIn("swap", s)  # Ubuntu's own swap file, not none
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
        self.assertIn("Nothing is erased yet", text)
        self.assertIn("Press Enter", text)
        self.assertIn("asks once more", text)

    def test_refusal_text_says_nothing_changed(self):
        text = layout.refusal_text("the installer needs at least two disks it can use, and found 1",
                                   [(disk("/dev/sdc", serial="USB1", tran="usb"), "USB")])
        self.assertIn("at least two disks", text)
        self.assertIn("Nothing was changed", text)
        self.assertIn("Press Enter", text)
        self.assertRegex(text, r"/dev/sdc.*USB1.*\(USB\)")  # why a disk the person counted on is not used

    def test_show_waits_for_enter_on_a_console_of_its_own(self):
        calls = []

        def run(argv, **kw):
            calls.append(argv)
            return type("R", (), {"returncode": 0})()

        with tempfile.TemporaryDirectory() as tmp:
            path = os.path.join(tmp, "disks.txt")
            layout.show("the list", path, run=run)
            self.assertEqual(open(path).read(), "the list")
        argv = calls[0]
        self.assertEqual(argv[0], "openvt")
        self.assertIn("-s", argv)  # switch to it, so the person sees it
        self.assertIn("-w", argv)  # and wait until they pressed Enter
        self.assertIn(path, argv[-1])
        self.assertNotIn(";", argv[-1])  # a list that cannot be read is not waited on as if it had been

    def test_show_refuses_to_go_on_when_the_list_cannot_be_shown(self):
        def run(argv, **kw):
            return type("R", (), {"returncode": 1})()

        with tempfile.TemporaryDirectory() as tmp:
            with self.assertRaises(SystemExit):
                layout.show("the list", os.path.join(tmp, "disks.txt"), run=run)


if __name__ == "__main__":
    unittest.main()
