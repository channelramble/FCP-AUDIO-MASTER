#!/bin/zsh
# Runs the test copy of the helper with the given arguments and prints its final message.
out=$(mktemp -t fcpam-helper)
open -Wngj "$HOME/fcpam-probe/Candidate.app" --args --status "$out" "$@"
cat "$out"; echo
rm -f "$out"
