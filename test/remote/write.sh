#!/bin/bash
# As root: write 100 MB, so a disk that is out is stale when it returns.
set -eu
dd if=/dev/urandom of=/var/tmp/linuxio-iso-test bs=1M count=100 status=none
sync
