#!/bin/zsh
# Runs a command only when the Mac has been idle for at least the given number of seconds.
need=$1; shift
idle=$(ioreg -c IOHIDSystem | awk '/HIDIdleTime/ {printf "%d\n", $NF/1000000000; exit}')
if (( idle < need )); then print "refused: the Mac was used $idle s ago (need $need s idle)"; exit 75; fi
exec "$@"
