#!/bin/zsh
# Prints how many whole seconds the Mac has gone without keyboard or mouse input.
ioreg -c IOHIDSystem | awk '/HIDIdleTime/ {printf "%d\n", $NF/1000000000; exit}'
