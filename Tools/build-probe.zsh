#!/bin/zsh
# Build the development probe (Tools/Probe.swift) as an app that shares the helper's Accessibility permission.
# macOS ties that permission to the bundle identifier and the signing certificate, so sign the probe with the
# same certificate as the installed helper: set FCP_AUDIO_MASTER_SIGN_ID as for Helper/build.zsh.
# Usage: build-probe.zsh output.app
# Run it with: open -Wngj output.app --args <output file> <mode> [arguments]
set -euo pipefail
if (( $# != 1 )); then print -u2 'Usage: build-probe.zsh output.app'; exit 2; fi
root=${0:A:h:h}
output=${1:A}
if [[ -e "$output" ]]; then print -u2 "Choose a new output path: $output"; exit 1; fi
staging=$(/usr/bin/mktemp -d -t FCPAudioMasterProbe)
trap '/bin/rm -rf -- "$staging"' EXIT
bundle="$staging/Probe.app"
/bin/mkdir -p "$bundle/Contents/MacOS" "${output:h}"
plist="$bundle/Contents/Info.plist"
/bin/cp "$root/Helper/Info.plist" "$plist"
# The probe must not offer the Services commands a second time.
/usr/bin/plutil -remove NSServices "$plist"
/usr/bin/plutil -replace CFBundleExecutable -string Probe "$plist"
/usr/bin/plutil -replace CFBundleName -string 'FCP Audio Master Probe' "$plist"
/usr/bin/plutil -replace CFBundleDisplayName -string 'FCP Audio Master Probe' "$plist"
sources=("$root"/Helper/Sources/*.swift(N))
sources=(${sources:#*/Main.swift} "$root/Tools/Probe.swift")
/usr/bin/xcrun swiftc -parse-as-library -swift-version 5 -O -target arm64-apple-macos26.0 $sources -o "$bundle/Contents/MacOS/Probe"
/usr/bin/codesign --force --options runtime --timestamp=none --sign "${FCP_AUDIO_MASTER_SIGN_ID:-${SF_OUTLINE_SIGN_ID:--}}" "$bundle"
/usr/bin/codesign --verify --strict "$bundle"
/usr/bin/ditto "$bundle" "$output"
