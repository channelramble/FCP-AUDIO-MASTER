#!/bin/zsh
# Runs the installed helper with the given arguments and prints its final message.
out=$(mktemp -t fcp-toolkit-helper)
open -Wngj "/Applications/FCP Toolkit.app" --args --status "$out" "$@"
cat "$out"; echo
rm -f "$out"
