#!/bin/zsh
# Runs the probe app with the given mode and arguments and prints what it wrote.
out=$(mktemp -t fcpam-probe)
open -Wngj "$HOME/fcpam-probe/Probe.app" --args "$out" "$@"
cat "$out"; echo
rm -f "$out"
