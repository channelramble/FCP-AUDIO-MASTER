#!/bin/zsh
# Runs the probe with a time limit, so a slow answer from Final Cut cannot pile up probes. Usage: tprobe.sh <seconds> <mode> …
limit=$1; shift
out=$(mktemp -t fcp-toolkit-tprobe)
( ~/fcp-toolkit-probe/probe-run.sh "$@" > "$out" 2>/dev/null ) &
pid=$!
n=0
while kill -0 $pid 2>/dev/null && (( n < limit * 2 )); do n=$((n+1)); sleep 0.5; done
if kill -0 $pid 2>/dev/null; then
  pkill -f "fcp-toolkit-probe/Probe.app/Contents/MacOS/Probe"
  kill $pid 2>/dev/null
  print "timed out after $limit s"
else
  cat "$out"
fi
rm -f "$out"
