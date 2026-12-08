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


if __name__ == "__main__":
    unittest.main()
