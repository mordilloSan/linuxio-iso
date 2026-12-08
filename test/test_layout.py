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


def part(n, size, parttype="0fc63daf-8483-4772-8e79-3d69d8477de4", start=2048):
    return {"type": "part", "partn": n, "size": size, "parttype": parttype, "start": start}


def ours(path, extra=(), os_gib=32):
    """A disk as this installer leaves it, with any partitions made after."""
    parts = [part(1, GIB, layout.ESP_TYPE), part(2, os_gib * GIB), *extra]
    return disk(path, pttype="gpt", children=parts)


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

    def test_kept(self):
        pool = part(3, 60 * GIB, start=69208064)
        self.assertEqual(layout.kept(ours("/dev/sda", [pool]), 32 * GIB), [pool])
        self.assertEqual(layout.kept(ours("/dev/sda"), 32 * GIB), [])
        for other in (disk("/dev/sda"),  # blank
                      ours("/dev/sda", [pool], os_gib=8),  # a system partition of another size
                      disk("/dev/sda", pttype="dos", children=ours("/dev/sda")["children"]),
                      disk("/dev/sda", pttype="gpt", children=[part(1, GIB), part(2, 32 * GIB)]),  # no boot partition
                      disk("/dev/sda", pttype="gpt", children=[part(2, GIB, layout.ESP_TYPE), part(3, 32 * GIB)])):
            self.assertIsNone(layout.kept(other, 32 * GIB))

    def test_pick_notes_what_a_disk_keeps(self):
        pool = part(3, 60 * GIB)
        taken, _ = layout.pick([disk("/dev/sda"), ours("/dev/sdb", [pool])], "", 32 * GIB)
        self.assertEqual([d["keep"] for d in taken], [None, [pool]])

    def test_numbers(self):
        self.assertEqual(layout.numbers("", 4, [0, 1]), [0, 1])
        self.assertEqual(layout.numbers("  ", 4, None), None)  # no default: Enter alone is not an answer
        self.assertEqual(layout.numbers("3 1", 4, None), [0, 2])
        self.assertEqual(layout.numbers("1,2, 4", 4, None), [0, 1, 3])
        for bad in ("1", "1 1", "0 1", "1 5", "1 two", "-1 2", "all"):
            self.assertIsNone(layout.numbers(bad, 4, [0, 1, 2, 3]), bad)

    def test_default_choice(self):
        blank, held = disk("/dev/sda", keep=None), disk("/dev/sdb", keep=[])
        self.assertEqual(layout.default_choice([blank, blank, blank]), [0, 1, 2])
        self.assertEqual(layout.default_choice([blank, held, held]), [1, 2])
        self.assertIsNone(layout.default_choice([blank, held, blank]))  # Enter must not erase the other two whole

    def test_question(self):
        taken = [disk("/dev/sda", keep=None), disk("/dev/sdb", keep=[]), disk("/dev/sdc", keep=[])]
        text = layout.question(taken, [(disk("/dev/sdd", tran="usb"), "USB")], [1, 2])
        self.assertRegex(text, r"1  /dev/sda .*GiB\n")
        self.assertRegex(text, r"2  /dev/sdb .*holds a system now")
        self.assertRegex(text, r"/dev/sdd.*USB")
        self.assertIn("Enter alone takes 2 3.", text)
        self.assertIn("Nothing is erased yet", text)
        self.assertNotIn("That was not", text)
        text = layout.question(taken, [], None, wrong=True)
        self.assertIn("That was not two or more", text)
        self.assertNotIn("Enter alone", text)

    def test_choose(self):
        four = [disk(f"/dev/sd{c}", keep=None) for c in "abcd"]
        asked = []

        def ask(answers):
            def one(text):
                asked.append(text)
                return answers.pop(0)
            return one

        self.assertEqual(layout.choose(four, [], ask([""])), four)
        self.assertEqual(layout.choose(four, [], ask(["2 4"])), [four[1], four[3]])
        del asked[:]
        self.assertEqual(layout.choose(four, [], ask(["9", "1", "1 3"])), [four[0], four[2]])
        self.assertEqual(["That was not" in t for t in asked], [False, True, True])
        del asked[:]
        self.assertEqual(layout.choose(four[:2], [], ask([])), four[:2])  # two disks: nothing to choose
        self.assertEqual(asked, [])

    def test_yes_no(self):
        for yes in ("y", "Y", " yes ", "YES", "z"):
            self.assertIs(layout.yes_no(yes), True, yes)
        for no in ("", "  ", "n", "No"):
            self.assertIs(layout.yes_no(no), False, no)  # Enter alone installs nothing more
        for other in ("1", "yy", "ok", "install"):
            self.assertIsNone(layout.yes_no(other), other)

    def test_want_linuxio(self):
        asked = []

        def ask(answers):
            def one(text):
                asked.append(text)
                return answers.pop(0)
            return one

        self.assertIs(layout.want_linuxio(ask([""])), False)
        self.assertIn("Enter alone does not", asked[0])
        self.assertIn("no network", asked[0])
        del asked[:]
        self.assertIs(layout.want_linuxio(ask(["maybe", "y"])), True)
        self.assertEqual(["That was neither" in t for t in asked], [False, True])

    def test_storage_keeps_the_partitions_after_the_system(self):
        pool = part(3, 60 * GIB, start=69208064)
        s = layout.storage([disk("/dev/sda"), ours("/dev/sdb", [pool]) | {"keep": [pool]}], 32 * GIB)
        by_id = {c["id"]: c for c in s["config"]}
        self.assertEqual(by_id["disk0"]["wipe"], "superblock-recursive")
        self.assertIs(by_id["disk0"]["preserve"], False)
        self.assertNotIn("wipe", by_id["disk1"])  # curtin refuses a disk with both, and wipe would erase the pool
        self.assertIs(by_id["disk1"]["preserve"], True)
        for made_anew in ("disk1-esp", "disk1-os"):
            self.assertIs(by_id[made_anew]["preserve"], True)
            self.assertEqual(by_id[made_anew]["wipe"], "superblock")
        self.assertIs(by_id["disk1-esp-fs"]["preserve"], False)
        self.assertEqual(by_id["disk1-keep3"], {"id": "disk1-keep3", "type": "partition", "device": "disk1",
                                                "number": 3, "size": 60 * GIB, "offset": 69208064 * 512,
                                                "preserve": True})
        self.assertEqual(by_id["md0"]["devices"], ["disk0-os", "disk1-os"])

    def test_storage(self):
        s = layout.storage([disk("/dev/sda"), disk("/dev/nvme0n1")], 32 * GIB)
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
        text = layout.describe([disk("/dev/sda", size_gib=932, model="WDC WD10", serial="WX1")], [],
                               [(disk("/dev/sdc", tran="usb"), "USB")])
        self.assertNotIn("new system", text)
        self.assertNotIn("Not chosen", text)
        self.assertIn("ERASED", text)
        self.assertIn("pools included", text)
        self.assertRegex(text, r"/dev/sda\s+WDC WD10\s+WX1\s+932 GiB")
        self.assertRegex(text, r"/dev/sdc.*USB")
        self.assertIn("Nothing is erased yet", text)
        self.assertIn("Press Enter", text)
        self.assertIn("asks once more", text)

    def test_describe_says_what_is_kept(self):
        pool = part(3, 60 * GIB)
        text = layout.describe([disk("/dev/sda", keep=[]), disk("/dev/sdb", keep=[pool])],
                               [disk("/dev/sdc", keep=None), disk("/dev/sdd", keep=[pool])], [])
        erased, renewed, left = text.split("These disks get a new system")[0], *text.split(
            "These disks get a new system")[1].split("Not chosen")
        self.assertIn("/dev/sda", erased)  # ours, but with nothing after the system: erased whole
        self.assertNotIn("/dev/sdb", erased)
        self.assertRegex(renewed, r"/dev/sdb.*keeps 1")
        self.assertRegex(left, r"/dev/sdc.*GiB\n")
        self.assertRegex(left, r"/dev/sdd.*not its old system")
        self.assertIn("Nothing is erased yet", text)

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
            with open(path + ".answer", "w") as f:  # what the console's shell does after Enter
                f.write("1 2")
            return type("R", (), {"returncode": 0})()

        with tempfile.TemporaryDirectory() as tmp:
            path = os.path.join(tmp, "disks.txt")
            with open(path + ".answer", "w") as f:
                f.write("the answer to a screen before")
            self.assertEqual(layout.show("the list", path, run=run), "1 2")
            self.assertEqual(open(path).read(), "the list")
        argv = calls[0]
        self.assertEqual(argv[0], "openvt")
        self.assertIn("-s", argv)  # switch to it, so the person sees it
        self.assertIn("-w", argv)  # and wait until they pressed Enter
        self.assertIn(path, argv[-1])
        self.assertNotIn(";", argv[-1])  # a list that cannot be read is not waited on as if it had been

    def test_show_refuses_to_go_on_when_the_list_cannot_be_shown(self):
        # A console that failed, and one that ended without Enter whatever openvt returned.
        for status in (1, 0):
            def run(argv, **kw):
                return type("R", (), {"returncode": status})()

            with tempfile.TemporaryDirectory() as tmp:
                with self.assertRaises(SystemExit):
                    layout.show("the list", os.path.join(tmp, "disks.txt"), run=run)


if __name__ == "__main__":
    unittest.main()
