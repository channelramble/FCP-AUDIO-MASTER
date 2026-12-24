#!/bin/zsh -f
# A test copy of the helper whose review window drives itself, without a sound (review-live.swift).
# It has to be signed like the installed helper, or macOS asks whether it may read the drive with the footage: set
# FCP_AUDIO_MASTER_SIGN_ID as for Helper/build.zsh. Usage: build-review-live.zsh output.app
set -euo pipefail
if (( $# != 1 )); then print -u2 'Usage: build-review-live.zsh output.app'; exit 2; fi
root=${0:A:h:h:h} output=${1:A}
if [[ -e "$output" ]]; then print -u2 "Choose a new output path: $output"; exit 1; fi
work=$(/usr/bin/mktemp -d -t ReviewLive)
trap '/bin/rm -rf -- "$work"' EXIT
/bin/mkdir "$work/Helper"
/bin/cp -R "$root"/Helper/{Sources,Resources,Info.plist,build.zsh} "$work/Helper/"
/bin/cp "$root/Tools/qa/review-live.swift" "$work/Helper/Sources/ReviewLive.swift"
cd -- "$work/Helper/Sources"
/usr/bin/sed -i '' $'s/^        ReviewApp.runIfAsked()/        LiveTest.runIfAsked()\\\n        ReviewApp.runIfAsked()/' Main.swift
# It looks into everything, and nobody hears it.
/usr/bin/sed -i '' -E 's/private\(set\) //; s/^( *)(@objc )?private /\1\2/; s/nonisolated private/nonisolated/' ReviewWindow.swift ReviewPlayer.swift
/usr/bin/sed -i '' $'s/^            player.actionAtItemEnd = .pause/            player.isMuted = true\\\n            player.actionAtItemEnd = .pause/' ReviewPlayer.swift
/usr/bin/grep -q 'LiveTest.runIfAsked' Main.swift && /usr/bin/grep -q 'player.isMuted = true' ReviewPlayer.swift || { print -u2 'The sources have changed: look at the sed lines in this script.'; exit 1; }
FCP_AUDIO_MASTER_WHISPER=/nowhere "$work/Helper/build.zsh" "$work/Live.app"
# It must not offer the Services commands a second time.
/usr/bin/plutil -remove NSServices "$work/Live.app/Contents/Info.plist"
/usr/bin/codesign --force --options runtime --timestamp=none --sign "${FCP_AUDIO_MASTER_SIGN_ID:-${SF_OUTLINE_SIGN_ID:--}}" "$work/Live.app"
/usr/bin/ditto "$work/Live.app" "$output"
