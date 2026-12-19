#!/bin/zsh
# Waits (at most the given minutes) until the screen is unlocked and the Mac has been idle for the given seconds,
# then runs the command once. Never runs while the screen is locked: Final Cut cannot be driven then.
# Usage: when-free.sh <idle seconds> <minutes> <command> …
need=$1; minutes=$2; shift 2
end=$(( $(date +%s) + minutes * 60 ))
while (( $(date +%s) < end )); do
  locked=$(ioreg -n Root -d1 | grep -c 'CGSSessionScreenIsLocked"=Yes')
  idle=$(ioreg -c IOHIDSystem | awk '/HIDIdleTime/ {printf "%d\n", $NF/1000000000; exit}')
  if (( locked == 0 && idle >= need )); then print "unlocked, idle $idle s, running at $(date +%H:%M:%S)"; exec "$@"; fi
  sleep 5
done
print "no free moment within $minutes minutes"; exit 75
