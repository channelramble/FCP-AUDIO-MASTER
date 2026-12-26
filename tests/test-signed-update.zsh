#!/bin/zsh -f
# Run the actual validation and swap code on throwaway app copies. No updater feed, GUI,
# Services registration, or changes to a real installation. Requires the build's signing identity.
# Usage: FCP_TOOLKIT_SIGN_ID=... tests/test-signed-update.zsh "/path/to/FCP Toolkit.app"
set -euo pipefail
[[ $# == 1 && -n ${FCP_TOOLKIT_SIGN_ID:-} ]] || {
  print -u2 "Supply FCP_TOOLKIT_SIGN_ID and the path to a developer-signed helper."
  exit 2
}
built=${1:A}
[[ -d "$built/Contents" && -f "$built/Contents/Info.plist" ]] || exit 2
repo=${0:A:h:h}
room=$(/usr/bin/mktemp -d -t FCPToolkitSwap)
trap '/bin/rm -rf -- "$room"' EXIT
driver="$room/Check.app"
contents="$driver/Contents"
mkdir -p "$room/home" "$contents/MacOS"
# Use the same identifier for the designated requirement. No Services or UI entry points.
plist="$contents/Info.plist"
/usr/bin/plutil -create xml1 "$plist"
/usr/bin/plutil -insert CFBundleIdentifier -string "$(/usr/bin/plutil -extract CFBundleIdentifier raw "$repo/Helper/Info.plist")" "$plist"
/usr/bin/plutil -insert CFBundleExecutable -string Check "$plist"
/usr/bin/plutil -insert CFBundlePackageType -string APPL "$plist"
/usr/bin/plutil -insert CFBundleShortVersionString -string 0.0.1 "$plist"
/usr/bin/plutil -insert CFBundleVersion -string 1 "$plist"
/usr/bin/xcrun swiftc -parse-as-library -swift-version 5 "$repo/Helper/Sources"/{Toolkit,Updater,CaptionLog}.swift "$repo/tests/SignedUpdateTests.swift" -o "$contents/MacOS/Check"
/usr/bin/codesign --force --options runtime --timestamp=none --sign "$FCP_TOOLKIT_SIGN_ID" "$driver"
HOME="$room/home" CFFIXED_USER_HOME="$room/home" "$contents/MacOS/Check" "$built"
