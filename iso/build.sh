#!/bin/bash
# build.sh [--test KEY.pub]
# Repack Ubuntu's server ISO with /autoinstall.yaml and /linuxio added and the
# NVIDIA driver packages taken out; nothing else changes. --test adds test/overlay.yaml and the given public key.
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
root=$(dirname "$here")
# shellcheck source=SCRIPTDIR/ubuntu.env
. "$here/ubuntu.env"
cache=${LINUXIO_ISO_CACHE:-$HOME/.cache/linuxio-iso}

die() {
	echo "build.sh: $*" >&2
	exit 1
}

key=""
case ${1:-} in
"") ;;
--test)
	key=${2:-}
	[ -r "$key" ] || die "--test needs a public key file"
	;;
*) die "usage: build.sh [--test KEY.pub]" ;;
esac

command -v xorriso >/dev/null || die "xorriso is not installed (sudo apt install xorriso)"

src=$cache/$UBUNTU_ISO
matches() { echo "$UBUNTU_SHA256  $src" | sha256sum --check --status; }
if ! { [ -f "$src" ] && matches; }; then
	mkdir -p "$cache"
	echo "build.sh: downloading $UBUNTU_URL" >&2
	curl -fL --retry 3 -o "$src.part" "$UBUNTU_URL"
	mv "$src.part" "$src"
	matches || die "$src does not have the SHA-256 in ubuntu.env"
fi

stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
cp -R "$here/files" "$stage/linuxio"
rm -rf "$stage/linuxio/__pycache__"
mkdir -p "$cache" "$stage/linuxio/debs"
# This repository's own package, built here; the ISO's name is all this script prints.
"$root/package/build.sh" "$stage/linuxio/debs" >&2
fetch() { # URL SHA256 DIR: a package into DIR, from the cache when its sum is the one given
	local deb=$cache/${1##*/}
	# Not run on a missing file: some sha256sum print that on stdout, where the ISO's name goes.
	if ! { [ -f "$deb" ] && echo "$2  $deb" | sha256sum --check --status; }; then
		echo "build.sh: downloading $1" >&2
		curl -fL --retry 3 -o "$deb.part" "$1"
		mv "$deb.part" "$deb"
		echo "$2  $deb" | sha256sum --check --status || die "$deb does not have the SHA-256 in ubuntu.env"
	fi
	cp "$deb" "$3/"
}
while read -r path sum; do
	[ -z "$path" ] || fetch "$UBUNTU_ARCHIVE/$path" "$sum" "$stage/linuxio/debs"
done <<<"$EXTRA_DEBS"
# In a folder of its own: late.sh installs it only when the person asked for LinuxIO.
mkdir "$stage/linuxio/debs-linuxio"
read -r url sum <<<"$LINUXIO_DEB"
fetch "$url" "$sum" "$stage/linuxio/debs-linuxio"
# The image the installer puts on is the second layer over the first.
for layer in ubuntu-server-minimal ubuntu-server-minimal.ubuntu-server; do
	xorriso -osirrox on -indev "$src" -extract "/casper/$layer.manifest" "$stage/$layer.manifest" >&2
done
for debs in debs debs-linuxio; do
	"$here/deps.sh" "$stage/linuxio/$debs" "$stage/ubuntu-server-minimal.manifest" "$stage/ubuntu-server-minimal.ubuntu-server.manifest" ||
		die "a package carried on the ISO could not be installed; nothing was built"
done
name=linuxio-${UBUNTU_ISO/-live-server/}
if [ -n "$key" ]; then
	name=${name%.iso}-test.iso
	hash=$(openssl passwd -6 "$(openssl rand -hex 16)")
	python3 - "$here/autoinstall.yaml" "$root/test/overlay.yaml" "$(cat "$key")" "$hash" >"$stage/autoinstall.yaml" <<'PY'
import sys, yaml

base, overlay, key, pwhash = sys.argv[1:]
doc = yaml.safe_load(open(base))
changes = yaml.safe_load(open(overlay).read().replace("@KEY@", key).replace("@HASH@", pwhash))
late = changes.pop("late-commands", [])
doc["autoinstall"].update(changes)
doc["autoinstall"]["late-commands"] += late
yaml.safe_dump(doc, sys.stdout, sort_keys=False)
PY
else
	cp "$here/autoinstall.yaml" "$stage/autoinstall.yaml"
fi

out=$root/dist/$name
mkdir -p "$root/dist"
rm -f "$out"
# Ubuntu's NVIDIA driver packages are a third of the ISO and this installer
# never installs them. Only the files go, with their lines in the list the live
# system checks its medium against; the package index and its signature stay.
xorriso -osirrox on -indev "$src" -extract /md5sum.txt "$stage/md5sum.ubuntu" >&2
grep -vi nvidia "$stage/md5sum.ubuntu" >"$stage/md5sum.txt"
xorriso -indev "$src" -outdev "$out" -boot_image any replay \
	-find /pool -name '*nvidia*' -exec rm_r -- \
	-map "$stage/md5sum.txt" /md5sum.txt \
	-map "$stage/autoinstall.yaml" /autoinstall.yaml -map "$stage/linuxio" /linuxio >&2
left=$(xorriso -indev "$out" -find / -name '*nvidia*' 2>/dev/null)
[ -z "$left" ] || die "NVIDIA files are still on the ISO: $left"
echo "$out"
