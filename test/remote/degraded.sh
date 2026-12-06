#!/bin/bash
# degraded.sh N, as root: the mirror runs on N of 4 members and nothing else is wrong.
set -u
name=$(findmnt -no SOURCE /)
name=${name##*/}
for _ in $(seq 30); do
	[ "$(systemctl is-system-running)" = starting ] || break
	sleep 2
done
faults=0
grep -A2 "^$name :" /proc/mdstat | grep -q "\[4/$1\]" || {
	echo "degraded.sh: the mirror is not $1 of 4: $(grep -A1 "^$name :" /proc/mdstat | tr -s ' \n' ' ')"
	faults=1
}
state=$(systemctl is-system-running)
[ "$state" = running ] || {
	echo "degraded.sh: the system is $state: $(systemctl --failed --no-legend | awk '{print $2}' | tr '\n' ' ')"
	faults=1
}
[ $faults = 0 ]
