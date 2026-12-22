#!/bin/zsh
# Put the helper app in the Applications folder and tell macOS about its commands. Install.command runs this, and
# starts the helper itself when everything else is done.
set -euo pipefail
cd -- "${0:A:h}"
name='FCP Audio Master.app'
executable='FCPAudioMaster'
# Before 2.2 the helper was called SF Outline Quotes. It kept its identifier, so its permission carries over.
old_name='SF Outline Quotes.app'
old_executable='SFOutlineQuotes'
identifier='com.channelramble.sf-outline-captions.quotes'
lsregister='/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister'
candidate="$PWD/$name"
work=$(/usr/bin/mktemp -d -t FCPAudioMasterInstall)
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
# Stops a helper that is running from the given bundle, or from the hidden copy macOS runs a downloaded app from.
stop_helper() {
  local pid place arguments
  for pid in ${(f)"$(/usr/bin/pgrep -xu "$UID" "$2" || true)"}; do
    [[ -n "$pid" ]] || continue
    place=$(/bin/ps -p "$pid" -o comm= || true)
    [[ "$place" == "$1/Contents/MacOS/$2" || "$place" == */AppTranslocation/*/"${1:t}/Contents/MacOS/$2" ]] || continue
    # The helper's second process holds the Whisper server and ends it when the helper goes. Stopped by itself, it
    # would leave the server running with nobody to end it (versions before 3.4.1).
    arguments=$(/bin/ps -p "$pid" -o args= || true)
    [[ "$arguments" == *' --leash '* ]] && continue
    /bin/kill -TERM "$pid" 2>/dev/null || true
  done
}
verify_bundle "$candidate" || { print -u2 'The helper bundle could not be verified. Extract the release again.'; exit 1; }

folder='/Applications'
in_home=0
for existing in "$name" "$old_name"; do
  if [[ -d "$HOME/Applications/$existing" && ! -d "$folder/$existing" ]]; then in_home=1; fi
done
if (( in_home )) && [[ ! -d "$folder/$name" ]] || [[ ! -w "$folder" ]]; then
  folder="$HOME/Applications"
fi
/bin/mkdir -p "$folder"
target="$folder/$name"
if [[ -e "$target" ]]; then
  verify_bundle "$target" || { print -u2 "A different or modified app is at $target. Move it aside before installing."; exit 1; }
fi
if [[ ! -x "$target/Contents/MacOS/$executable" ]] ||
   ! /usr/bin/diff -qr "$candidate/Contents" "$target/Contents" >/dev/null; then
  pending=$(/usr/bin/mktemp -d "$folder/.fcp-audio-master.XXXXXXXX")
  cleanup() {
    if [[ -d "$pending/previous.app" && ! -e "$target" ]]; then /bin/mv "$pending/previous.app" "$target"; fi
    /bin/rm -rf -- "$pending" "$work"
  }
  trap cleanup EXIT
  /usr/bin/ditto "$candidate" "$pending/new.app"
  verify_bundle "$pending/new.app"
  if [[ -d "$target" ]]; then
    stop_helper "$target" "$executable"
    # macOS can keep Terminal from changing apps that are installed already.
    if ! /bin/mv "$target" "$pending/previous.app" 2>/dev/null; then
      print -u2 "macOS did not let Terminal replace $target."
      print -u2 'Move that app to the Trash and run the installer again, or allow Terminal in System Settings → Privacy & Security → App Management.'
      exit 1
    fi
  fi
  /bin/mv "$pending/new.app" "$target"
fi

# Remove the helper under its old name, or the Services menu lists every command twice.
for old in "/Applications/$old_name" "$HOME/Applications/$old_name"; do
  [[ -e "$old" ]] || continue
  if ! is_ours "$old"; then
    print -u2 "Left $old in place: it is not the earlier version of this helper."
    continue
  fi
  stop_helper "$old" "$old_executable"
  "$lsregister" -u "$old" >/dev/null 2>&1 || true
  if /bin/rm -rf -- "$old" 2>/dev/null; then
    print "Removed the earlier version, ${old_name:r}."
  else
    print -u2 "Could not remove $old. Move it to the Trash, or Services will list each command twice."
  fi
done

# A copy of this helper in the other Applications folder would also list every command twice.
for other in "/Applications/$name" "$HOME/Applications/$name"; do
  # The two folders can be one and the same, when one is a link to the other.
  [[ "$other" != "$target" && ! "$other" -ef "$target" ]] && is_ours "$other" || continue
  stop_helper "$other" "$executable"
  "$lsregister" -u "$other" >/dev/null 2>&1 || true
  if /bin/rm -rf -- "$other" 2>/dev/null; then
    print "Removed the second copy at $other."
  else
    print -u2 "Another copy is at $other and could not be removed. Move it to the Trash, or Services will list each command twice."
  fi
done

# Tell macOS about the commands. It finds them by itself too, only later, so a refusal here is no reason to stop.
"$lsregister" -f "$target" >/dev/null 2>&1 || true
/System/Library/CoreServices/pbs -update >/dev/null 2>&1 || true
print "Installed ${name:r} in $folder."
