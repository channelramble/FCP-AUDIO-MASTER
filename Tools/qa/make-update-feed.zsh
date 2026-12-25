#!/bin/zsh
# Builds a stand-in for the release feed on this Mac, for trying the helper's updater without GitHub: a copy of a built
# helper under another version, zipped the way a release is (both archives, see Tools/make-release.zsh), and a feed file
# that names them.
# Usage: make-update-feed.zsh <built.app> <folder> <version in the app> <version in the feed> <dev | adhoc | broken | nested | link> [wrong-digest]
#   dev     signed with FCP_TOOLKIT_SIGN_ID, as a real release is
#   adhoc   signed by nobody: the updater must refuse it
#   broken  signed, then altered: the updater must refuse it
#   nested  signed, then one of the Whisper programs inside altered: refused
#   link    signed and whole, but the archive also holds a symbolic link: refused before it is unpacked
# Then point a helper at it and ask:
#   defaults write com.channelramble.sf-outline-captions.quotes updateFeed "file://<folder>/latest.json"
#   "<installed.app>/Contents/MacOS/FCPToolkit" --update      (FCPAudioMaster up to 3.5.2)
# Delete the updateFeed setting afterwards.
set -euo pipefail
if (( $# < 5 )); then print -u2 'Usage: make-update-feed.zsh built.app folder app-version feed-version dev|adhoc|broken|nested|link [wrong-digest]'; exit 2; fi
src=${1:A}; feed=${2:A}; appv=$3; tag=$4; sign=$5; bad=${6:-}
identity="${FCP_TOOLKIT_SIGN_ID:-${FCP_AUDIO_MASTER_SIGN_ID:?set FCP_TOOLKIT_SIGN_ID to the certificate the installed helper is signed with}}"
name='FCP Toolkit' former='FCP Audio Master'
/bin/rm -rf "$feed"; /bin/mkdir -p "$feed/stage/$name/Helper"
app="$feed/stage/$name/Helper/$name.app"
/usr/bin/ditto "$src" "$app"
/usr/bin/plutil -replace CFBundleShortVersionString -string "$appv" "$app/Contents/Info.plist"
case $sign in
  dev) /usr/bin/codesign --force --options runtime --timestamp=none --sign "$identity" "$app" 2>/dev/null;;
  adhoc) /usr/bin/codesign --force --deep --sign - "$app" 2>/dev/null;;
  broken) /usr/bin/codesign --force --options runtime --timestamp=none --sign "$identity" "$app" 2>/dev/null; print -n 'x' >> "$app/Contents/Resources/ConnectedTitle.plist";;
  nested) /usr/bin/codesign --force --options runtime --timestamp=none --sign "$identity" "$app" 2>/dev/null; print -n 'x' >> "$app/Contents/Helpers/whisper-server";;
  link) /usr/bin/codesign --force --options runtime --timestamp=none --sign "$identity" "$app" 2>/dev/null; /bin/ln -s /tmp "$feed/stage/$name/elsewhere";;
  *) print -u2 "unknown kind of signature: $sign"; exit 2;;
esac
/usr/bin/ditto "$feed/stage/$name" "$feed/stage/$former"
/bin/mv "$feed/stage/$former/Helper/$name.app" "$feed/stage/$former/Helper/$former.app"
assets=()
for one in "$name" "$former"; do
  zip="$feed/${one// /-}-$tag.zip"
  /usr/bin/ditto -c -k --norsrc --keepParent "$feed/stage/$one" "$zip"
  sum=$(/usr/bin/shasum -a 256 "$zip" | /usr/bin/cut -d' ' -f1)
  [[ -n "$bad" ]] && sum=0000000000000000000000000000000000000000000000000000000000000000
  assets+=("{\"name\": \"${zip:t}\", \"browser_download_url\": \"file://$zip\", \"digest\": \"sha256:$sum\"}")
done
print -r -- "{\"tag_name\": \"v$tag\", \"draft\": false, \"prerelease\": false, \"assets\": [${(j:, :)assets}]}" > "$feed/latest.json"
print "$feed/latest.json"
