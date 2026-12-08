#!/bin/bash
# build.sh OUTDIR: build the linuxio-iso-tools package from package/root, which
# is laid out as the installed system, and print the file's path. build.sh
# puts it on the ISO and the Release workflow attaches it to the release.
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
[ $# = 1 ] || {
	echo "usage: build.sh OUTDIR" >&2
	exit 1
}
command -v dpkg-deb >/dev/null || {
	echo "build.sh: dpkg-deb is not installed (sudo apt install dpkg)" >&2
	exit 1
}

stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
cp -R "$here/root" "$stage/root"
# A checkout's modes follow the umask of whoever made it; the package's do not.
chmod -R u=rwX,go=rX "$stage/root"
version=$(sed -n 's/^Version: //p' "$stage/root/DEBIAN/control")
mkdir -p "$1"
out=$1/linuxio-iso-tools_${version}_all.deb
dpkg-deb --root-owner-group --build "$stage/root" "$out" >&2
echo "$out"
