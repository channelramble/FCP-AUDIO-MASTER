#!/bin/zsh
# Build the caption helper. The release includes this app already built.
set -euo pipefail
if (( $# != 1 )); then print -u2 'Usage: build.zsh output.app'; exit 2; fi
output=${1:A}
if [[ -e "$output" ]]; then print -u2 "Choose a new output path: $output"; exit 1; fi
cd -- "${0:A:h}"
staging=$(/usr/bin/mktemp -d -t SFOutlineQuotesBuild)
trap '/bin/rm -rf -- "$staging"' EXIT
bundle="$staging/SF Outline Quotes.app"
/bin/mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources" "${output:h}"
/bin/cp Info.plist "$bundle/Contents/"
/bin/cp Resources/ConnectedTitle.plist "$bundle/Contents/Resources/"
# On-device speech recognition needs macOS 26 on Apple silicon.
/usr/bin/xcrun swiftc -parse-as-library -swift-version 5 -O -target arm64-apple-macos26.0 Sources/*.swift -o "$bundle/Contents/MacOS/SFOutlineQuotes"
/usr/bin/codesign --force --options runtime --timestamp=none --sign "${SF_OUTLINE_SIGN_ID:--}" "$bundle"
/usr/bin/codesign --verify --strict "$bundle"
/usr/bin/ditto "$bundle" "$output"
