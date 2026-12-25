#!/bin/zsh
# Assemble the release: the signed helper, the installer, and the files the installer needs. Always as two archives:
#   FCP-Toolkit-<version>.zip        the one people download
#   FCP-Audio-Master-<version>.zip   the same files, with the folder and the app under their former name
# Until 3.5.2 the helper was called FCP Audio Master. Those versions update themselves from the first file of the latest release whose
# name begins with FCP-Audio-Master-, and old instructions send people to it. A release without it leaves them behind without a word, so
# every release has both from the moment it is published, and nothing else in it may begin that way.
# Usage: make-release.zsh output-folder [built.app]
# Pass the app that was tested, so the release ships that exact binary. Without it, the helper is built here.
set -euo pipefail
if (( $# < 1 || $# > 2 )); then print -u2 'Usage: make-release.zsh output-folder [built.app]'; exit 2; fi
root=${0:A:h:h}
output=${1:A}
built=${2:+${2:A}}
name='FCP Toolkit'
former='FCP Audio Master'
version=$(/usr/bin/plutil -extract CFBundleShortVersionString raw "$root/Helper/Info.plist")
archive="$output/FCP-Toolkit-$version.zip"
second="$output/FCP-Audio-Master-$version.zip"
for file in "$archive" "$second"; do if [[ -e "$file" ]]; then print -u2 "Already there: $file"; exit 1; fi; done
stage=$(/usr/bin/mktemp -d -t FCPToolkitRelease)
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
/usr/bin/ditto "$folder" "$stage/$former"
/bin/mv "$stage/$former/Helper/$name.app" "$stage/$former/Helper/$former.app"

# What the versions that are installed ask of an update before they use it. Whatever fails here would leave them where they are.
code_of() { /usr/bin/codesign -d -vvv "$1" 2>&1 | /usr/bin/sed -n 's/^CDHash=//p'; }
fits() { # <name of the folder and the app> <program that is asked>
  local app="$stage/$1/Helper/$1.app" said
  /usr/bin/codesign --verify --deep --strict "$app"
  said=$("$app/Contents/MacOS/$2" --check) || { print -u2 "$1.app: $2 --check ended with an error."; exit 1; }
  [[ "$said" == *"$1 $version."* ]] || { print -u2 "$1.app: $2 --check does not say “$1 $version.” but: $said"; exit 1; }
}
fits "$name" FCPToolkit
fits "$former" FCPAudioMaster
[[ -n "$(code_of "$folder/Helper/$name.app")" && "$(code_of "$folder/Helper/$name.app")" == "$(code_of "$stage/$former/Helper/$former.app")" ]] ||
  { print -u2 'The two apps are not the same build.'; exit 1; }

/usr/bin/ditto -c -k --norsrc --keepParent "$folder" "$archive"
/usr/bin/ditto -c -k --norsrc --keepParent "$stage/$former" "$second"
for file in "$archive" "$second"; do
  if /usr/bin/zipinfo "$file" | /usr/bin/grep -q '^l'; then
    print -u2 "There is a symbolic link in ${file:t}, and no version would take it."
    /bin/rm -f -- "$archive" "$second"
    exit 1
  fi
  print "$file"
done
print "helper sha256: $(/usr/bin/shasum -a 256 "$folder/Helper/$name.app/Contents/MacOS/FCPToolkit" | /usr/bin/cut -d' ' -f1)"
