#!/bin/zsh
# Waits for the helper's final message (anything that is not a progress line) and prints it.
for i in $(seq 1 60); do
  sleep 2
  s=$(defaults read com.channelramble.sf-outline-captions.quotes lastStatus 2>/dev/null)
  case "$s" in ""|Balancing*|Undoing*) ;; *) print -r -- "$s"; exit 0;; esac
done
print "no final message after two minutes: $s"
