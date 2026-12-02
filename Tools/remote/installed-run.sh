#!/bin/zsh
# Runs the installed helper with the given arguments and prints its final message.
out=$(mktemp -t fcpam-helper)
open -Wngj "/Applications/FCP Audio Master.app" --args --status "$out" "$@"
cat "$out"; echo
rm -f "$out"
