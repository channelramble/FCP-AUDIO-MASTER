#!/bin/zsh
set -euo pipefail
cd -- "${0:A:h}"
name='SF Outline Quotes.app'
identifier='com.channelramble.sf-outline-captions.quotes'
candidate="$PWD/$name"
work=$(/usr/bin/mktemp -d -t SFOutlineQuotesInstall)
trap '/bin/rm -rf -- "$work"' EXIT
if [[ ! -d "$candidate" ]]; then
  candidate="$work/$name"
  "$PWD/build.zsh" "$candidate"
fi
verify_bundle() {
  [[ -d "$1" && "$(/usr/bin/plutil -extract CFBundleIdentifier raw "$1/Contents/Info.plist")" == "$identifier" ]] &&
    /usr/bin/codesign --verify --strict "$1"
}
verify_bundle "$candidate" || { print -u2 'The helper bundle could not be verified. Extract the release again.'; exit 1; }

folder='/Applications'
if [[ -d "$HOME/Applications/$name" && ! -d "$folder/$name" ]] || [[ ! -w "$folder" ]]; then
  folder="$HOME/Applications"
fi
/bin/mkdir -p "$folder"
target="$folder/$name"
if [[ -e "$target" ]]; then
  verify_bundle "$target" || { print -u2 "A different or modified app is at $target. Move it aside before installing."; exit 1; }
fi
if [[ ! -x "$target/Contents/MacOS/SFOutlineQuotes" ]] ||
   ! /usr/bin/diff -qr "$candidate/Contents" "$target/Contents" >/dev/null; then
  pending=$(/usr/bin/mktemp -d "$folder/.sf-outline-quotes.XXXXXXXX")
  cleanup() {
    if [[ -d "$pending/previous.app" && ! -e "$target" ]]; then /bin/mv "$pending/previous.app" "$target"; fi
    /bin/rm -rf -- "$pending" "$work"
  }
  trap cleanup EXIT
  /usr/bin/ditto "$candidate" "$pending/new.app"
  verify_bundle "$pending/new.app"
  if [[ -d "$target" ]]; then
    for pid in ${(f)"$(/usr/bin/pgrep -xu "$UID" SFOutlineQuotes || true)"}; do
      [[ -n "$pid" ]] || continue
      if [[ "$(/bin/ps -p "$pid" -o comm=)" == "$target/Contents/MacOS/SFOutlineQuotes" ]]; then /bin/kill -TERM "$pid" 2>/dev/null || true; fi
    done
    /bin/mv "$target" "$pending/previous.app"
  fi
  /bin/mv "$pending/new.app" "$target"
fi
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$target"
/System/Library/CoreServices/pbs -update
/usr/bin/open -gj "$target"
print "Registered the caption service from $target."
print 'Allow SF Outline Quotes in System Settings → Privacy & Security → Accessibility.'
