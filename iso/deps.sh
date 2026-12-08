#!/bin/bash
# deps.sh DEBS_DIR MANIFEST...: every package a .deb in DEBS_DIR depends on is
# in Ubuntu's server image, whose manifests on the ISO list what each of its
# layers adds, in the order given. late.sh installs these packages with dpkg
# after the disks are erased, so one that cannot install is found here, when
# the ISO is built. Prints each dependency the image lacks and exits 1.
#
# shortcut: names only, not versions, nor what late.sh purges before its dpkg;
# install them in a chroot of the image when a carried package needs a newer
# version than the image has.
set -euo pipefail

[ $# -ge 2 ] || {
	echo "usage: deps.sh DEBS_DIR MANIFEST..." >&2
	exit 1
}
debs=$1
shift
image=$(awk '
	/^\+[a-z0-9]/ { sub(/^\+/, "", $1); sub(/:.*/, "", $1); has[$1] = 1 }
	/^-[a-z0-9]/ { sub(/^-/, "", $1); sub(/:.*/, "", $1); delete has[$1] }
	END { for (p in has) print p }' "$@")

missing=0
for deb in "$debs"/*.deb; do
	# Between commas, alternatives: any one of them in the image will do.
	while read -r dep; do
		[ -n "$dep" ] || continue
		found=""
		read -ra names < <(sed 's/([^)]*)//g; s/:[a-z0-9]*//g; s/|/ /g' <<<"$dep")
		for name in "${names[@]}"; do
			! grep -qxF "$name" <<<"$image" || found=1
		done
		[ -n "$found" ] || {
			echo "deps.sh: ${deb##*/} depends on $dep, which Ubuntu's server image does not have" >&2
			missing=1
		}
	done < <({
		dpkg-deb -f "$deb" Depends
		echo ,
		dpkg-deb -f "$deb" Pre-Depends
	} | tr ',' '\n')
done
[ $missing = 0 ]
