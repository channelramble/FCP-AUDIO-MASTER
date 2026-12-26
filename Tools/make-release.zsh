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
output=${1:a}
built=${2:+${2:A}}
name='FCP Toolkit'
former='FCP Audio Master'
fail() { print -ru2 -- "$*"; exit 1; }
plist="$root/Helper/Info.plist"
version=$(/usr/bin/plutil -extract CFBundleShortVersionString raw "$plist")
[[ $version =~ '^[0-9]+(\.[0-9]+)+$' ]] || fail "Invalid release version: $version"
archive="$output/FCP-Toolkit-$version.zip"
second="$output/FCP-Audio-Master-$version.zip"
[[ ! -L "$output" ]] || fail "Choose a folder instead of a symbolic link: $output"
for file in "$archive" "$second"; do
  [[ ! -e "$file" && ! -L "$file" ]] || fail "Already there: $file"
done

# Keep the archives private on their destination volume until both have passed every check.
# link(2) publishes only if the name is still free. If the second link fails, remove only our own first one.
complete=no
/bin/mkdir -p "$output"
stage=$(/usr/bin/mktemp -d "$output/.FCPToolkitRelease.XXXXXXXX")
cleanup() {
  local file
  if [[ $complete != yes ]]; then
    for file in "$archive" "$second"; do
      if [[ ! -L "$file" && "$file" -ef "$stage/${file:t}" ]]; then /bin/rm -f -- "$file"; fi
    done
  fi
  /bin/rm -rf -- "$stage"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
folder="$stage/$name"
/bin/mkdir -p "$folder" "$stage/home"

# Only files git tracks go in. The handoff notes for agents stay out.
# Through a file, not a pipe: the reading tar can stop at the end of the archive before the writing one has finished, and then the script fails.
/usr/bin/git -C "$root" ls-files -z | /usr/bin/tar -C "$root" --null -T - -cf "$stage/files.tar"
/usr/bin/tar -C "$folder" -xf "$stage/files.tar"
/bin/rm -f "$stage/files.tar"
/bin/rm -f "$folder/AGENTS.md" "$folder/CLAUDE.md" "$folder/Tools/handoff.zsh"

app="$folder/Helper/$name.app"
if [[ -n "$built" ]]; then
  /usr/bin/ditto "$built" "$app"
else
  "$root/Helper/build.zsh" "$app"
fi

# A developer build may use a local Whisper installation. A release must work without one.
# Explicit failure exits inside functions matter: a zsh errexit there can skip the EXIT trap.
check_bundle() {
  local contents="$1/Contents" key expected actual tool license
  for key in CFBundleShortVersionString CFBundleVersion CFBundleIdentifier CFBundleExecutable; do
    expected=$(/usr/bin/plutil -extract "$key" raw "$plist") || fail "Missing $key in $plist."
    actual=$(/usr/bin/plutil -extract "$key" raw "$contents/Info.plist") || fail "Missing $key in $1."
    [[ -n $expected && $actual == "$expected" ]] || fail "Unexpected $key in $1. Expected $expected, found $actual."
  done
  for tool in Helpers/whisper-cli Helpers/whisper-server MacOS/FCPToolkit MacOS/FCPAudioMaster; do
    [[ -f "$contents/$tool" && -s "$contents/$tool" && -x "$contents/$tool" && ! -L "$contents/$tool" ]] ||
      fail "Missing or non-executable $tool in $1. Check the helper build and its bundled Whisper tools."
  done
  license="$contents/Resources/whisper.cpp-LICENSE.txt"
  [[ -f "$license" && -s "$license" && ! -L "$license" ]] && LC_ALL=C /usr/bin/grep -q '[^[:space:]]' "$license" ||
    fail "Missing or empty whisper.cpp-LICENSE.txt in $1."
  /usr/bin/codesign --verify --deep --strict "$1" || fail "Invalid code signature in $1."
}
code_of() { /usr/bin/codesign -d -vvv "$1" 2>&1 | /usr/bin/sed -n 's/^CDHash=//p'; }
check_bundle "$app"
code=$(code_of "$app")
[[ -n "$code" ]] || fail "Cannot identify the signed helper."
/usr/bin/ditto "$folder" "$stage/$former"
/bin/mv "$stage/$former/Helper/$name.app" "$stage/$former/Helper/$former.app"

# Verify what an updater would receive, including permissions and the old entry point.
pack() { # <archive name> <name of folder and app> <program called by the updater>
  local zip="$stage/$1" unpacked="$stage/unpacked/$2/Helper/$2.app" said part
  /usr/bin/ditto -c -k --norsrc --keepParent "$stage/$2" "$zip" || fail "Cannot write $1."
  # Consume the full listing. An early grep match can break zipinfo's pipe and hide the link under pipefail.
  /usr/bin/zipinfo -l "$zip" | /usr/bin/awk '/^l/ { linkFound=1 } END { exit linkFound }' ||
    fail "Cannot list $1 or it contains a symbolic link."
  /usr/bin/unzip -tq "$zip" > /dev/null || fail "Corrupt archive: $1."
  /usr/bin/ditto -x -k "$zip" "$stage/unpacked" || fail "Cannot extract $1."
  for part in Install.command Style/build-title.zsh Helper/install.zsh Helper/get-model.zsh; do
    [[ -f "$stage/unpacked/$2/$part" && -s "$stage/unpacked/$2/$part" && -x "$stage/unpacked/$2/$part" ]] ||
      fail "Missing or non-executable $part in $1."
  done
  check_bundle "$unpacked"
  [[ $(code_of "$unpacked") == "$code" ]] || fail "The app in $1 is a different build."
  said=$(HOME="$stage/home" CFFIXED_USER_HOME="$stage/home" "$unpacked/Contents/MacOS/$3" --check) ||
    fail "$2.app: $3 --check ended with an error."
  [[ "$said" == *"$2 $version."* ]] || fail "$2.app: $3 --check did not report $2 $version."
}
pack "${archive:t}" "$name" FCPToolkit
pack "${second:t}" "$former" FCPAudioMaster
digest=$(/usr/bin/shasum -a 256 "$app/Contents/MacOS/FCPToolkit" | /usr/bin/cut -d' ' -f1)
/bin/link "$stage/${archive:t}" "$archive"
/bin/link "$stage/${second:t}" "$second"
complete=yes
print -rl -- "$archive" "$second" "helper sha256: $digest"
