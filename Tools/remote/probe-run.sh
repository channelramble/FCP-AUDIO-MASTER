#!/bin/zsh
# Runs the probe app with the given mode and arguments and prints what it wrote.
out=$(mktemp -t fcp-toolkit-probe)
open -Wngj "$HOME/fcp-toolkit-probe/Probe.app" --args "$out" "$@"
cat "$out"; echo
rm -f "$out"
