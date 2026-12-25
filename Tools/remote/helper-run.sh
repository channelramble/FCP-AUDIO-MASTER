#!/bin/zsh
# Runs the test copy of the helper with the given arguments and prints its final message.
out=$(mktemp -t fcp-toolkit-helper)
open -Wngj "$HOME/fcp-toolkit-probe/Candidate.app" --args --status "$out" "$@"
cat "$out"; echo
rm -f "$out"
