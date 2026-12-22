#!/bin/zsh
# Runs Install.command the way it meets other people's Macs: a new Mac, one that keeps Terminal out of Final Cut's
# settings, one that holds the downloaded app back, and so on. Each case has a home folder and an Applications folder of
# its own in a temporary place, and a stand-in for Final Cut, so nothing on this Mac is installed or changed. The cases
# run at the same time.
#
# Usage: test-installer.zsh "/path/to/Subtitle.moti" "/path/to/FCP Audio Master.app"
#   Subtitle.moti   Final Cut's own template, from inside the app (it is Apple's, so it is not in this repository)
#   the app         a helper built and signed by Helper/build.zsh
#
# What stands in for what: refusals are real ones, made with sandbox-exec, so `defaults` fails with its own words. Only
# the programs that would reach this Mac's settings or start something are replaced, by small scripts: `defaults` sends
# each domain to a file in the case's home and then runs the real one, `open` writes down what it was asked to start.
set -uo pipefail
if (( $# != 2 )); then print -u2 'Usage: test-installer.zsh Subtitle.moti "FCP Audio Master.app"'; exit 2; fi
moti=${1:A}; built=${2:A}; repo=${0:A:h:h}
[[ -f "$moti" && -d "$built" ]] || { print -u2 'The template or the app is not there.'; exit 2; }
root=$(/usr/bin/mktemp -d -t FCPAudioMasterInstallerTests); root=${root:A}
trap '/bin/rm -rf -- "$root"' EXIT
id=com.apple.FinalCutApp
uid='~/Titles.localized/Outline Captions/SF Outline/SF Outline.moti'
own='~/Titles.localized/Mine/Mine.moti'
app='FCP Audio Master.app'

# ---- The release, with the stand-ins put in.
/bin/mkdir -p "$root/release/Helper" "$root/bin"
/bin/cp -R "$repo/Install.command" "$repo/Style" "$repo/Title" "$root/release/"
/bin/cp "$repo/Helper/install.zsh" "$repo/Helper/get-model.zsh" "$root/release/Helper/"
/usr/bin/ditto "$built" "$root/release/Helper/$app"
/bin/cat > "$root/bin/defaults" <<'EOF'
#!/bin/zsh
# Sends a domain to its file in this home, as macOS does to the real one, and runs the real tool on it.
container="$HOME/Library/Containers/com.apple.FinalCutApp/Data/Library/Preferences"
case "${2:-}" in
  pbs) file="$HOME/Library/Preferences/pbs";;
  -g) file="$HOME/Library/Preferences/.GlobalPreferences";;
  com.apple.FinalCutApp) file="$HOME/Library/Preferences/$2"; [[ -d "$container" ]] && file="$container/$2";;
  *) file="${2:-}";;
esac
exec /usr/bin/defaults "$1" "$file" "${@:3}"
EOF
/bin/cat > "$root/bin/open" <<'EOF'
#!/bin/zsh
# Notes what was to be opened. The helper answers a question about itself, unless macOS is to hold it back in this case.
print -r -- "$*" >> "$HOME/opened"
place=${@[(I)--status]}
if (( place )) && [[ ! -f "$HOME/held" ]]; then print -r -- "FCP Audio Master 0. Accessibility is $(< "$HOME/accessibility")." > "${@[place + 1]}"; fi
exit 0
EOF
print '#!/bin/zsh\nexit 0' > "$root/bin/nothing"
/bin/chmod +x "$root"/bin/*

# case <name>: a copy of the release for a case of its own, with an empty home and a stand-in for Final Cut.
prepare() {
  local case="$root/$1" home="$root/$1/home" template
  /bin/mkdir -p "$home/Library/Preferences" "$home/Movies" "$case/Applications"
  /bin/cp -cR "$root/release" "$case/release" 2>/dev/null || /bin/cp -R "$root/release" "$case/release"
  # Paths to this Mac's own places lead into the case. "$HOME/Applications" stays as it is: it is there already.
  /usr/bin/sed -i '' -E "s#(['\"])/Applications#\\1$case/Applications#g; s#/usr/bin/defaults#$root/bin/defaults#g; s#/usr/bin/open #$root/bin/open #g; s#/System/Library/CoreServices/pbs#$root/bin/nothing#g; s#^lsregister=.*#lsregister='$root/bin/nothing'#" \
    "$case/release/Install.command" "$case/release/Helper/install.zsh"
  template="$case/Final Cut Pro.app/Contents/PlugIns/MediaProviders/MotionEffect.fxp/Contents/Resources/METemplates.localized/Titles.localized/Subtitles.localized/Subtitle.localized"
  /bin/mkdir -p "$template"
  /bin/cp "$moti" "$template/Subtitle.moti"
  /usr/bin/plutil -create xml1 "$case/Final Cut Pro.app/Contents/Info.plist"
  /usr/bin/plutil -insert CFBundleIdentifier -string "$id" "$case/Final Cut Pro.app/Contents/Info.plist"
  print off > "$home/accessibility"
}
# settings <name> [default subtitle]: Final Cut has been opened on this Mac, and keeps its settings in its own folder.
settings() {
  local folder="$root/$1/home/Library/Containers/$id/Data/Library/Preferences"
  /bin/mkdir -p "$folder"
  /usr/bin/plutil -create xml1 "$folder/$id.plist"
  /usr/bin/plutil -insert FFSomething -string x "$folder/$id.plist"
  if [[ -n "${2:-}" ]]; then /usr/bin/plutil -insert FFDefaultSubtitleEffect -string "$2" "$folder/$id.plist"; fi
}
# run <name> [rule for the sandbox …]: the installer, with macOS refusing what the rules say.
run() {
  local case="$root/$1"; shift
  print -l '(version 1)' '(allow default)' "$@" > "$case/rules.sb"
  HOME="$case/home" FINAL_CUT_APP="${WITHOUT_FINAL_CUT:-$case/Final Cut Pro.app}" FCP_AUDIO_MASTER_NO_MODEL=1 \
    /usr/bin/sandbox-exec -f "$case/rules.sb" /bin/zsh "$case/release/Install.command" >> "$case/output" 2>&1
  print $? > "$case/status"
}
# What macOS does for a folder of another app that Terminal may not look into: the files are there, and cannot be read.
closed() { print "(deny file-read* file-write* (subpath \"$root/$1/home/Library/Containers/$id\"))(allow file-read-metadata (subpath \"$root/$1/home/Library/Containers/$id\"))"; }

# ---- What is checked afterwards.
failures=0
fail() { (( failures += 1 )); print "FAILED: $1: $2"; }
status_is() { [[ "$(< "$root/$1/status")" == "$2" ]] || fail "$1" "ended with $(< "$root/$1/status"), not $2"; }
says() { /usr/bin/grep -Fq -- "$2" "$root/$1/output" || fail "$1" "does not say “$2”"; }
silent() { ! /usr/bin/grep -Fq -- "$2" "$root/$1/output" || fail "$1" "says “$2”"; }
helper_in() { /usr/bin/codesign --verify --strict "$root/$1/$2/$app" 2>/dev/null || fail "$1" "no working helper app in $2"; }
setting() { /usr/bin/plutil -extract "$2" raw "$root/$1/home/Library/$3" 2>/dev/null; }
subtitle_is() { [[ "$(setting "$1" FFDefaultSubtitleEffect "Containers/$id/Data/Library/Preferences/$id.plist")" == "$2" ]] || fail "$1" "the default subtitle is not ${2:-as it was}"; }
shortcut_in() { [[ "$(setting "$1" 'NSUserKeyEquivalents.Generate Quoted Captions' "$2")" == '@$j' ]] || fail "$1" "no shortcut in $2"; }
opened() { /usr/bin/grep -Fq -- "$2" "$root/$1/home/opened" 2>/dev/null; }
finals="Containers/$id/Data/Library/Preferences/$id.plist"; globals='Preferences/.GlobalPreferences.plist'

# ---- The cases.
prepare new;      settings new
prepare private;  settings private "$own"
prepare refused;  settings refused
prepare custom;   settings custom "$own"
prepare unopened
prepare held;     settings held; : > "$root/held/home/held"
prepare student;  settings student
prepare again;    settings again; print on > "$root/again/home/accessibility"
prepare guarded;  settings guarded
prepare missing;  settings missing
prepare old;      settings old
/usr/bin/ditto "$built" "$root/guarded/Applications/$app"; /usr/bin/plutil -replace CFBundleVersion -string 1 "$root/guarded/Applications/$app/Contents/Info.plist"
/usr/bin/codesign --force --deep --sign - "$root/guarded/Applications/$app" 2>/dev/null
/usr/bin/xattr -r -w com.apple.quarantine '0083;00000000;Safari;' "$root/held/release/Helper/$app"
/usr/bin/sed -i '' 's#/usr/bin/sw_vers -productVersion#print 15.7#' "$root/old/release/Install.command"

run new &
run private "$(closed private)" &
run refused "$(closed refused)" "(deny file-write* (subpath \"$root/refused/home/Library/Preferences\"))" &
run custom &
run unopened &
run held &
run student "(deny file-write* (subpath \"$root/student/Applications\"))" &
{ run again; run again; } &
run guarded "(deny file-write* (subpath \"$root/guarded/Applications/$app\"))" &
WITHOUT_FINAL_CUT="$root/nowhere.app" run missing &
run old &
wait

status_is new 0; helper_in new Applications; subtitle_is new "$uid"; shortcut_in new "$finals"
says new 'Installed SF Outline'; says new 'Selected SF Outline as the default subtitle'; says new 'Done. You can close this window.'
says new 'Turn on FCP Audio Master in System Settings'; silent new 'Approve the app'; opened new "-gj $root/new/Applications/$app" || fail new 'the helper was not started to ask for its permission'

# The reported error: Terminal may not touch Final Cut's settings. Everything else must be done all the same.
status_is private 0; helper_in private Applications; subtitle_is private "$own"; shortcut_in private "$globals"
silent private 'Could not write domain'; silent private 'Selected SF Outline'; silent private 'Kept your own'; says private 'macOS keeps its settings private'; says private 'Make Default Subtitle'; says private 'Done.'

# Nothing may be written at all, as on a managed Mac: said, and still installed.
status_is refused 0; helper_in refused Applications; says refused 'The ⇧⌘J shortcut could not be set'; silent refused 'Could not write domain'; says refused 'Done.'

status_is custom 0; helper_in custom Applications; subtitle_is custom "$own"; says custom 'Kept your own default subtitle'
status_is unopened 0; helper_in unopened Applications; shortcut_in unopened "Preferences/$id.plist"; silent unopened 'If macOS asks whether Terminal'

# macOS holds the downloaded app back: the person is told how to approve it, and taken there.
status_is held 0; helper_in held Applications; says held '1. Approve the app.'; says held 'Open Anyway'; says held '2. Turn on FCP Audio Master'; opened held 'x-apple.systempreferences' || fail held 'System Settings was not opened'
silent new 'Open Anyway'; opened new 'x-apple.systempreferences' && fail new 'System Settings was opened for nothing'

status_is student 0; helper_in student home/Applications; says student "is installed in $root/student/home/Applications"

status_is again 0; helper_in again Applications; says again 'Done.'; silent again 'Turn on FCP Audio Master in'
[[ "$(/bin/ls "$root/again/Applications")" == "$app" ]] || fail again "left something beside the app: $(/bin/ls -A "$root/again/Applications")"

# An installed app that macOS will not let Terminal replace: said in words, and the installed one is still there.
status_is guarded 1; says guarded 'macOS did not let Terminal replace'; says guarded 'FCP Audio Master is not installed'; [[ -d "$root/guarded/Applications/$app" ]] || fail guarded 'the installed app is gone'

status_is missing 1; says missing 'Install Final Cut Pro'; [[ -z "$(/bin/ls "$root/missing/Applications")" ]] || fail missing 'installed something'
status_is old 1; says old 'needs macOS 26 or later, and this Mac has 15.7'; [[ -z "$(/bin/ls "$root/old/Applications")" ]] || fail old 'installed something'

if (( failures )); then
  for case in "$root"/*/output; do print -- "\n--- ${case:h:t}"; /bin/cat "$case"; done
  print "\n$failures installer checks failed."
  exit 1
fi
if [[ -n "${SHOW:-}" ]]; then for case in ${=SHOW}; do print -- "--- $case"; /bin/cat "$root/$case/output"; print; done; fi
print 'All installer checks passed.'
