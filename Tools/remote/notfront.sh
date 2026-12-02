#!/bin/zsh
# Runs a command only while Final Cut Pro is not the app in front, so nothing the user types can land in its timeline.
front=$(lsappinfo info -only bundleid "$(lsappinfo front)" 2>/dev/null)
case "$front" in *com.apple.FinalCut*) print "refused: Final Cut Pro is in front"; exit 75;; esac
exec "$@"
