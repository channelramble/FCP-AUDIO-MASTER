#!/bin/zsh -f
# Put the helper app in the Applications folder and tell macOS about its commands. Install.command runs this, and
# starts the helper itself when everything else is done. With a file named, the app's place is written into it.
#
# One rule for whatever is there already, under any of the names the helper has had and in either Applications folder:
# the newest of those and of this release goes to the name it has today, and then the others are removed. The new one
# goes in first, so there is a helper that works at every moment.
set -euo pipefail
place=${1:+${1:A}}
cd -- "${0:A:h}"
name='FCP Toolkit.app'
# Until 3.5.2 it was called FCP Audio Master, and before 2.2 SF Outline Quotes. It has kept its identifier, so its
# permission carries over.
former=('FCP Audio Master.app' 'SF Outline Quotes.app')
programs=(FCPToolkit FCPAudioMaster SFOutlineQuotes)
identifier='com.channelramble.sf-outline-captions.quotes'
lsregister='/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister'
candidate="$PWD/$name"
# The archive that helpers up to 3.5.2 update themselves from holds the same app under its former name.
if [[ ! -d "$candidate" ]]; then candidate="$PWD/$former[1]"; fi
work=$(/usr/bin/mktemp -d -t FCPToolkitInstall)
trap '/bin/rm -rf -- "$work"' EXIT
if [[ ! -d "$candidate" ]]; then
  candidate="$work/$name"
  "$PWD/build.zsh" "$candidate"
fi
is_ours() {
  [[ -d "$1" && "$(/usr/bin/plutil -extract CFBundleIdentifier raw "$1/Contents/Info.plist" 2>/dev/null)" == "$identifier" ]]
}
verify_bundle() {
  is_ours "$1" && /usr/bin/codesign --verify --strict "$1"
}
version_of() { /usr/bin/plutil -extract CFBundleShortVersionString raw "$1/Contents/Info.plist" 2>/dev/null || print 0; }
# Whether version $1 is newer than version $2, number by number: 3.10 is newer than 3.9.
newer() {
  local -a one=(${(s:.:)1}) two=(${(s:.:)2})
  local place a b
  for place in 1 2 3 4; do
    a=${one[place]:-0} b=${two[place]:-0}
    a=${a//[^0-9]/} b=${b//[^0-9]/}
    if (( ${a:-0} != ${b:-0} )); then (( ${a:-0} > ${b:-0} )); return; fi
  done
  return 1
}
# A corrected package can keep its version number. In that case the build number decides.
build_of() {
  local value
  value=$(/usr/bin/plutil -extract CFBundleVersion raw "$1/Contents/Info.plist" 2>/dev/null) || value=0
  print -r -- "$value"
}
newer_bundle() {
  local one two
  one=$(version_of "$1")
  two=$(version_of "$2")
  if newer "$one" "$two"; then return 0; fi
  if newer "$two" "$one"; then return 1; fi
  newer "$(build_of "$1")" "$(build_of "$2")"
}
# Deletes an app only where its folder may be changed too. Without that right everything inside the app would go and an
# empty shell of it stay behind, which is what happened until 3.4.2.
remove() { [[ -w "${1:h}" ]] && /bin/rm -rf -- "$1" 2>/dev/null; }
# Stops a helper that is running from the given bundle, or from the hidden copy macOS runs a downloaded app from. Under
# any of its programs' names: an update has put today's program into an app that still has its former name.
stop_helper() {
  local pid place arguments
  for pid in ${(f)"$(/usr/bin/pgrep -xu "$UID" "${(j:|:)programs}" || true)"}; do
    [[ -n "$pid" ]] || continue
    place=$(/bin/ps -p "$pid" -o comm= || true)
    [[ "${place:h}" == "$1/Contents/MacOS" || "${place:h}" == */AppTranslocation/*/"${1:t}/Contents/MacOS" ]] || continue
    # The helper's second process holds the Whisper server and ends it when the helper goes. Stopped by itself, it
    # would leave the server running with nobody to end it (versions before 3.4.1). The window with the picks of an edit
    # is a process of its own too. It closes when the helper goes, and says why before it does.
    arguments=$(/bin/ps -p "$pid" -o args= || true)
    [[ "$arguments" == *' --leash '* || "$arguments" == *' --review '* ]] && continue
    /bin/kill -TERM "$pid" 2>/dev/null || true
  done
}
verify_bundle "$candidate" || { print -u2 'The helper bundle could not be verified. Extract the release again.'; exit 1; }

common='/Applications'
own="$HOME/Applications"
there=()
for folder in "$common" "$own"; do
  for one in "$name" $former; do
    if verify_bundle "$folder/$one" 2>/dev/null; then there+=("$folder/$one"); fi
  done
done
in_common=(${(M)there:#$common/*})
in_home=(${(M)there:#$own/*})
folder="$common"
if [[ ! -w "$common" ]] || (( $#in_home && ! $#in_common )); then folder="$own"; fi
target="$folder/$name"
# The helper updates itself, so it can be newer than the download it once came from, and people run that installer
# again: to fetch the speech model, or because a command is missing. Until 3.4.2 that put the old version back.
download="$candidate"
for copy in $there; do
  if newer_bundle "$copy" "$candidate"; then candidate="$copy"; fi
done
offered=$(version_of "$download")
release=$(version_of "$candidate")
if [[ "$candidate" != "$download" && "$release" == "$offered" ]]; then
  offered+=" (build $(build_of "$download"))"
  release+=" (build $(build_of "$candidate"))"
fi
# An account that may not change /Applications uses the helper another account put there, if that is no older than this
# one. macOS would go on using that one beside a second copy in the home folder.
if [[ ! -w "$common" ]] && (( $#in_common && ! $#in_home )); then
  for copy in $in_common; do
    if ! newer_bundle "$candidate" "$copy"; then target="$copy"; break; fi
  done
fi
if [[ -e "$target" ]]; then
  verify_bundle "$target" || { print -u2 "A different or modified app is at $target. Move it aside before installing."; exit 1; }
fi
if [[ "$candidate" -ef "$target" ]]; then
  print "Kept ${name:r} $release, which is newer than this release ($offered)."
elif [[ ! -w "${target:h}" && -e "$target" ]]; then
  print "Kept ${name:r} $(version_of "$target") in ${target:h}, which another account of this Mac installed."
elif [[ ! -x "$target/Contents/MacOS/$programs[1]" ]] ||
   ! /usr/bin/diff -qr "$candidate/Contents" "$target/Contents" >/dev/null; then
  if [[ "$release" != "$offered" ]]; then
    print "Using ${name:r} $release from ${candidate:h}, which is newer than this release ($offered)."
  fi
  /bin/mkdir -p "$folder"
  pending=$(/usr/bin/mktemp -d "$folder/.fcp-toolkit.XXXXXXXX")
  cleanup() {
    if [[ -d "$pending/previous.app" && ! -e "$target" ]]; then /bin/mv "$pending/previous.app" "$target"; fi
    /bin/rm -rf -- "$pending" "$work"
  }
  trap cleanup EXIT
  /usr/bin/ditto "$candidate" "$pending/new.app"
  verify_bundle "$pending/new.app"
  for copy in $there; do stop_helper "$copy"; done
  if [[ -d "$target" ]]; then
    # macOS can keep Terminal from changing apps that are installed already.
    if ! /bin/mv "$target" "$pending/previous.app" 2>/dev/null; then
      print -u2 "macOS did not let Terminal replace $target."
      print -u2 'Move that app to the Trash and run the installer again, or allow Terminal in System Settings → Privacy & Security → App Management.'
      exit 1
    fi
  fi
  /bin/mv "$pending/new.app" "$target"
fi

# The others go: one under a former name, and one in the other Applications folder. The two folders can be one and the
# same, when one is a link to the other. A copy that stays is no reason to stop, because macOS uses only one of them.
for folder in "$common" "$own"; do
  for one in "$name" $former; do
    other="$folder/$one"
    [[ -e "$other" && ! "$other" -ef "$target" ]] || continue
    if ! is_ours "$other"; then
      print -u2 "Left $other in place: it is not a version of this helper."
      continue
    fi
    stop_helper "$other"
    "$lsregister" -u "$other" >/dev/null 2>&1 || true
    if remove "$other"; then
      print "Removed the earlier copy at $other."
    elif [[ "$folder" == "$common" && "${target:h}" != "$common" ]]; then
      print -u2 "Another copy is at $other and could not be removed. macOS goes on using that one until it is in the Trash."
    else
      print -u2 "The earlier copy at $other could not be removed. It is not used any more. You can move it to the Trash."
    fi
  done
done

# Tell macOS about the commands. It finds them by itself too, only later, so a refusal here is no reason to stop.
"$lsregister" -f "$target" >/dev/null 2>&1 || true
/System/Library/CoreServices/pbs -update >/dev/null 2>&1 || true
if [[ -n "$place" ]]; then print -r -- "$target" > "$place"; fi
print "${name:r} $(version_of "$target") is in ${target:h}."
