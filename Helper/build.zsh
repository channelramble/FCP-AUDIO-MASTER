#!/bin/zsh
# Build the FCP Toolkit helper. The release includes this app already built.
set -euo pipefail
if (( $# != 1 )); then print -u2 'Usage: build.zsh output.app'; exit 2; fi
output=${1:A}
if [[ -e "$output" ]]; then print -u2 "Choose a new output path: $output"; exit 1; fi
cd -- "${0:A:h}"
staging=$(/usr/bin/mktemp -d -t FCPToolkitBuild)
trap '/bin/rm -rf -- "$staging"' EXIT
bundle="$staging/FCP Toolkit.app"
/bin/mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources" "${output:h}"
/bin/cp Info.plist "$bundle/Contents/"
/bin/cp Resources/{ConnectedTitle.plist,edit-tech.md,edit-vlog.md,edit-model.json,AppIcon.icns} "$bundle/Contents/Resources/"
# On-device speech recognition needs macOS 26 on Apple silicon.
/usr/bin/xcrun swiftc -parse-as-library -swift-version 5 -O -target arm64-apple-macos26.0 Sources/*.swift -o "$bundle/Contents/MacOS/FCPToolkit"
# FCP_TOOLKIT_SIGN_ID names the signing certificate. The older FCP_AUDIO_MASTER_SIGN_ID and SF_OUTLINE_SIGN_ID still work.
identity="${FCP_TOOLKIT_SIGN_ID:-${FCP_AUDIO_MASTER_SIGN_ID:-${SF_OUTLINE_SIGN_ID:--}}}"
# The program under its former name, by which the versions up to 3.5.2 start an update to see whether it works.
/usr/bin/xcrun clang -Wall -Werror -O2 -target arm64-apple-macos26.0 Former/FCPAudioMaster.c -o "$bundle/Contents/MacOS/FCPAudioMaster"
/usr/bin/codesign --force --options runtime --timestamp=none --sign "$identity" "$bundle/Contents/MacOS/FCPAudioMaster"
# Whisper, the second listener for captions, rides inside the app: the two programs Tools/build-whisper.zsh makes.
# FCP_TOOLKIT_WHISPER names the folder they are in. Without them the helper is built without Whisper of its own,
# and uses one installed by Homebrew if there is one.
whisper="${FCP_TOOLKIT_WHISPER:-${FCP_AUDIO_MASTER_WHISPER:-$PWD/whisper}}"
if [[ -x "$whisper/whisper-server" && -x "$whisper/whisper-cli" ]]; then
  /bin/mkdir -p "$bundle/Contents/Helpers"
  for tool in whisper-server whisper-cli; do
    /bin/cp "$whisper/$tool" "$bundle/Contents/Helpers/$tool"
    /usr/bin/codesign --force --options runtime --timestamp=none --sign "$identity" "$bundle/Contents/Helpers/$tool"
  done
  [[ -f "$whisper/whisper.cpp-LICENSE.txt" ]] && /bin/cp "$whisper/whisper.cpp-LICENSE.txt" "$bundle/Contents/Resources/"
else
  print -u2 "note: no Whisper in $whisper, so this build carries none (run Tools/build-whisper.zsh Helper/whisper first)"
fi
/usr/bin/codesign --force --options runtime --timestamp=none --sign "$identity" "$bundle"
/usr/bin/codesign --verify --strict "$bundle"
/usr/bin/ditto "$bundle" "$output"
