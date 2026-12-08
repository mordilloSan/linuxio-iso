"""The linuxio-iso-tools package: what package/build.sh puts in it, and under which version."""

import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).parent.parent


class Package(unittest.TestCase):
    def test_build(self):
        with tempfile.TemporaryDirectory() as tmp:
            out = subprocess.run([ROOT / "package" / "build.sh", tmp], check=True, capture_output=True, text=True).stdout
            deb = Path(out.strip())  # the path alone: iso/build.sh and the Release workflow read it
            version = subprocess.run(["dpkg-deb", "-f", deb, "Version"], check=True, capture_output=True, text=True).stdout
            self.assertEqual(deb.name, f"linuxio-iso-tools_{version.strip()}_all.deb")
            listing = subprocess.run(["dpkg-deb", "-c", deb], check=True, capture_output=True, text=True).stdout
            files = {line.split()[5]: line.split()[0] for line in listing.splitlines() if not line.startswith("d")}
            self.assertEqual(files, {"./etc/apt/apt.conf.d/90linuxio-boot-sync": "-rw-r--r--",
                                     "./usr/lib/systemd/system/linuxio-boot-sync.service": "-rw-r--r--",
                                     "./usr/sbin/linuxio-boot-sync": "-rwxr-xr-x",
                                     "./usr/sbin/linuxio-system-disk": "-rwxr-xr-x"})
            self.assertNotIn("/usr/local", listing)  # removing the package would take the folder with it

    def test_every_caller_names_the_packaged_path(self):
        for path in ("etc/apt/apt.conf.d/90linuxio-boot-sync", "usr/lib/systemd/system/linuxio-boot-sync.service",
                     "usr/sbin/linuxio-system-disk"):
            self.assertIn("/usr/sbin/linuxio-boot-sync", (ROOT / "package" / "root" / path).read_text(), path)


class Deps(unittest.TestCase):
    """iso/deps.sh: a carried package whose dependencies the image lacks stops the build."""

    def check(self, depends, *manifests):
        with tempfile.TemporaryDirectory() as tmp:
            control = Path(tmp, "pkg", "DEBIAN")
            control.mkdir(parents=True)
            (control / "control").write_text("Package: t\nVersion: 1\nArchitecture: all\nMaintainer: t <t@t>\n"
                                             f"Description: t\nDepends: {depends}\n")
            Path(tmp, "debs").mkdir()
            subprocess.run(["dpkg-deb", "--root-owner-group", "--build", Path(tmp, "pkg"), Path(tmp, "debs", "t.deb")],
                           check=True, capture_output=True)
            paths = []
            for i, text in enumerate(manifests):
                paths.append(Path(tmp, f"{i}.manifest"))
                paths[-1].write_text(text)
            return subprocess.run([ROOT / "iso" / "deps.sh", Path(tmp, "debs"), *paths], capture_output=True, text=True)

    # As on Ubuntu's ISO: each layer's manifest is a diff against the layer under it.
    MINIMAL = "--- /a/.manifest\n+++ /a/minimal.manifest\n+libc6:amd64\t2.43\n+mdadm\t4.4\n+polkitd\t127\n"
    SERVER = "--- /a/minimal.manifest\n+++ /a/server.manifest\n+gdisk\t1.0\n-mdadm\t4.4\n"

    def test_dependencies_the_image_has(self):
        done = self.check("libc6 (>= 2.38), polkitd | policykit-1, gdisk:any", self.MINIMAL, self.SERVER)
        self.assertEqual((done.returncode, done.stderr), (0, ""))

    def test_dependencies_the_image_lacks(self):
        done = self.check("libc6, dosfstools, policykit-1 | pkexec, mdadm", self.MINIMAL, self.SERVER)
        self.assertEqual(done.returncode, 1)
        self.assertIn("t.deb depends on dosfstools", done.stderr)
        self.assertIn("policykit-1 | pkexec", done.stderr)  # no alternative is there
        self.assertIn("depends on mdadm", done.stderr)  # the upper layer took it out
        self.assertNotIn("libc6", done.stderr)


if __name__ == "__main__":
    unittest.main()
