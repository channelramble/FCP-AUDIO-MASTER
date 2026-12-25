#!/bin/zsh
# Assemble the release ZIP: the signed helper, the installer, and the files the installer needs.
# Usage: make-release.zsh output-folder [built.app]
# Pass the app that was tested, so the release ships that exact binary. Without it, the helper is built here.
set -euo pipefail
if (( $# < 1 || $# > 2 )); then print -u2 'Usage: make-release.zsh output-folder [built.app]'; exit 2; fi
root=${0:A:h:h}
output=${1:A}
built=${2:+${2:A}}
name='FCP Audio Master'
version=$(/usr/bin/plutil -extract CFBundleShortVersionString raw "$root/Helper/Info.plist")
archive="$output/FCP-Audio-Master-$version.zip"
if [[ -e "$archive" ]]; then print -u2 "Already there: $archive"; exit 1; fi
stage=$(/usr/bin/mktemp -d -t FCPAudioMasterRelease)
trap '/bin/rm -rf -- "$stage"' EXIT
folder="$stage/$name"
/bin/mkdir -p "$folder" "$output"

# Only files git tracks go in. The handoff notes for agents stay out.
# Through a file, not a pipe: the reading tar can stop at the end of the archive before the writing one has finished, and then the script fails.
/usr/bin/git -C "$root" ls-files -z | /usr/bin/tar -C "$root" --null -T - -cf "$stage/files.tar"
/usr/bin/tar -C "$folder" -xf "$stage/files.tar"
/bin/rm -f "$stage/files.tar"
/bin/rm -f "$folder/AGENTS.md" "$folder/CLAUDE.md" "$folder/Tools/handoff.zsh"

if [[ -n "$built" ]]; then
  [[ "$(/usr/bin/plutil -extract CFBundleShortVersionString raw "$built/Contents/Info.plist")" == "$version" ]] ||
    { print -u2 "That app is not version $version."; exit 1; }
  /usr/bin/ditto "$built" "$folder/Helper/$name.app"
else
  "$root/Helper/build.zsh" "$folder/Helper/$name.app"
fi
/usr/bin/codesign --verify --strict "$folder/Helper/$name.app"
/usr/bin/ditto -c -k --norsrc --keepParent "$folder" "$archive"
print "$archive"
print "helper sha256: $(/usr/bin/shasum -a 256 "$folder/Helper/$name.app/Contents/MacOS/FCPAudioMaster" | /usr/bin/cut -d' ' -f1)"
