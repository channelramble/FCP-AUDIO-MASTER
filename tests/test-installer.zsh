#!/bin/zsh
# Runs Install.command the way it meets other people's Macs: a new Mac, one that keeps Terminal out of Final Cut's
# settings, one that holds the downloaded app back, and so on. Each case has a home folder and an Applications folder of
# its own in a temporary place, and a stand-in for Final Cut, so nothing on this Mac is installed or changed. The cases
# run at the same time.
#
# Usage: test-installer.zsh "/path/to/Subtitle.moti" "/path/to/FCP Toolkit.app"
#   Subtitle.moti   Final Cut's own template, from inside the app (it is Apple's, so it is not in this repository)
#   the app         a helper built and signed by Helper/build.zsh
#
# What stands in for what: refusals are real ones, made with sandbox-exec, so `defaults` fails with its own words. Only
# the programs that would reach this Mac's settings or start something are replaced, by small scripts: `defaults` sends
# each domain to a file in the case's home and then runs the real one, `open` writes down what it was asked to start.
set -uo pipefail
if (( $# != 2 )); then print -u2 'Usage: test-installer.zsh Subtitle.moti "FCP Toolkit.app"'; exit 2; fi
moti=${1:A}; built=${2:A}; repo=${0:A:h:h}
[[ -f "$moti" && -d "$built" ]] || { print -u2 'The template or the app is not there.'; exit 2; }
root=$(/usr/bin/mktemp -d -t FCPToolkitInstallerTests); root=${root:A}
trap '/bin/chmod -R u+w "$root" 2>/dev/null; /bin/rm -rf -- "$root"' EXIT
id=com.apple.FinalCutApp
uid='~/Titles.localized/Outline Captions/SF Outline/SF Outline.moti'
own='~/Titles.localized/Mine/Mine.moti'
app='FCP Toolkit.app'
# Until 3.5.2 the helper had this name, and before 2.2 the other one.
former='FCP Audio Master.app'
quotes='SF Outline Quotes.app'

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
if (( place )) && [[ ! -f "$HOME/held" ]]; then print -r -- "FCP Toolkit 0. Accessibility is $(< "$HOME/accessibility")." > "${@[place + 1]}"; fi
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
# there <name> [version] [folder] [app] [build]: a helper is in this Mac's Applications folder already, or in another folder of the
# case, of another version when one is named, and under another of its names.
there() {
  local place="$root/$1/${3:-Applications}/${4:-$app}"
  /usr/bin/ditto "$built" "$place"
  if [[ -n "${2:-}" ]]; then
    /usr/bin/plutil -replace CFBundleShortVersionString -string "$2" "$place/Contents/Info.plist"
  fi
  if [[ -n "${5:-}" ]]; then
    /usr/bin/plutil -replace CFBundleVersion -string "$5" "$place/Contents/Info.plist"
  fi
  if [[ -n "${2:-}" || -n "${5:-}" ]]; then
    /usr/bin/codesign --force --deep --sign - "$place" 2>/dev/null
  fi
}
# run <name> [rule for the sandbox …]: the installer, with macOS refusing what the rules say. It is started as Terminal
# starts it, by its first line, so what that line says about the person's own shell settings is part of the test.
run() {
  local case="$root/$1" refuses=(); shift
  print -l '(version 1)' '(allow default)' "$@" > "$case/rules.sb"
  # Only where something is refused: nothing in a sandbox may run `ps`, which the installer asks where a helper runs from.
  if (( $# )); then refuses=(/usr/bin/sandbox-exec -f "$case/rules.sb"); fi
  HOME="$case/home" FINAL_CUT_APP="${WITHOUT_FINAL_CUT:-$case/Final Cut Pro.app}" FCP_TOOLKIT_NO_MODEL=1 \
    $refuses "$case/release/Install.command" >> "$case/output" 2>&1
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
version_in() { local is; is=$(/usr/bin/plutil -extract CFBundleShortVersionString raw "$root/$1/$2/$app/Contents/Info.plist" 2>/dev/null); [[ "$is" == "$3" ]] || fail "$1" "holds version ${is:-none} in $2, not $3"; }
build_in() { local is; is=$(/usr/bin/plutil -extract CFBundleVersion raw "$root/$1/$2/$app/Contents/Info.plist" 2>/dev/null); [[ "$is" == "$3" ]] || fail "$1" "holds build ${is:-none} in $2, not $3"; }
only_in() { local has; has=$(/bin/ls -A "$root/$1/$2" 2>/dev/null); [[ "$has" == "$3" ]] || fail "$1" "$2 holds ${has:-nothing}, not only $3"; }
nothing_in() { [[ -z "$(/bin/ls "$root/$1/$2" 2>/dev/null)" ]] || fail "$1" "put something in $2"; }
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
prepare newer;    settings newer;   there newer 99.0
prepare older;    settings older;   there older 3.3.0 Applications "$app" 9999
prepare later;    settings later;   there later '' Applications "$app" 9999
prepare mixed;    settings mixed;   there mixed '' Applications "$app" 999; there mixed '' home/Applications "$former" 9999
prepare shared;   settings shared;  there shared '' Applications "$former" 1; /bin/chmod 555 "$root/shared/Applications"
prepare moved;    settings moved;   there moved 3.3.0;  there moved 99.0 home/Applications
prepare twice;    settings twice;   there twice 99.0;   there twice 3.3.0 home/Applications
prepare beside;   settings beside;  there beside;       /bin/chmod 555 "$root/beside/Applications"
prepare behind;   settings behind;  there behind 3.3.0; /bin/chmod 555 "$root/behind/Applications"
prepare closed;   settings closed
prepare alone;    settings alone;   /bin/rm -rf "$root/alone/release/"{Style,Helper,Title}
prepare source;   settings source;  /bin/rm -rf "$root/source/release/Helper/$app"
prepare options;  settings options; print 'setopt noclobber' > "$root/options/home/.zshenv"
# The installed helper is at work: itself, the process that holds the speech server, and the window with the picks of an edit.
prepare running;  settings running; there running 3.3.0 Applications "$former"
works="$root/running/Applications/$former/Contents/MacOS/FCPAudioMaster"
print 'unsigned sleep(unsigned); int main(void) { sleep(120); return 0; }' > "$root/sleeps.c"
/usr/bin/cc -o "$works" "$root/sleeps.c" || { print -u2 'There is no compiler here.'; exit 2; }
/usr/bin/codesign --force --deep --sign - "$root/running/Applications/$former" 2>/dev/null
# Not among the jobs that are waited for below. They end by themselves after two minutes.
"$works" > /dev/null 2>&1 &! helper=$!
"$works" --leash 1 > /dev/null 2>&1 &! leash=$!
"$works" --review "$root/running/home/picks" > /dev/null 2>&1 &! review=$!
# A helper that has updated itself and still has its former name: the app is the old one's, the program in it today's.
prepare updated;  settings updated; there updated '' Applications "$former"
/bin/cp "$works" "$root/updated/Applications/$former/Contents/MacOS/FCPToolkit"
/usr/bin/codesign --force --deep --sign - "$root/updated/Applications/$former" 2>/dev/null
"$root/updated/Applications/$former/Contents/MacOS/FCPToolkit" > /dev/null 2>&1 &! renamed=$!

# ---- Helpers under the names it had before.
prepare named;    settings named;    there named 3.5.2 Applications "$former"
prepare same;     settings same;     there same '' Applications "$former"
prepare ahead;    settings ahead;    there ahead 99.0 Applications "$former"
prepare private1; settings private1; there private1 3.5.2 home/Applications "$former"
prepare private9; settings private9; there private9 99.0 home/Applications "$former"
prepare spread;   settings spread;   there spread 3.5.2 Applications "$former"; there spread 99.0 home/Applications "$former"
prepare names;    settings names;    there names 3.6.0; there names 99.0 Applications "$former"
prepare names2;   settings names2;   there names2 99.0; there names2 3.5.0 Applications "$former"; there names2 3.3.0 home/Applications "$former"
prepare first;    settings first;    there first 2.1 Applications "$quotes"
prepare beside2;  settings beside2;  there beside2 '' Applications "$former";    /bin/chmod 555 "$root/beside2/Applications"
prepare behind2;  settings behind2;  there behind2 3.5.0 Applications "$former"; /bin/chmod 555 "$root/behind2/Applications"
prepare second;   settings second;   there second 3.5.2 Applications "$former";  /bin/mv "$root/second/release/Helper/$app" "$root/second/release/Helper/$former"
prepare stranger; settings stranger; there stranger 3.5.2 Applications "$former"
/usr/bin/plutil -replace CFBundleIdentifier -string org.example.other "$root/stranger/Applications/$former/Contents/Info.plist"
/usr/bin/codesign --force --deep --sign - "$root/stranger/Applications/$former" 2>/dev/null
prepare stuck;    settings stuck;    there stuck 3.5.2 Applications "$former"
there guarded; /usr/bin/plutil -replace CFBundleVersion -string 1 "$root/guarded/Applications/$app/Contents/Info.plist"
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
run newer &
run older &
run later &
run mixed &
run shared &
run moved &
run twice &
run beside &
run behind &
run closed "(deny file-read-data (subpath \"$root/closed/release\"))(allow file-read-data (literal \"$root/closed/release/Install.command\"))" &
run alone &
run source &
{ run options; run options; } &
run running &
run updated &
for case in named same ahead private1 private9 spread names names2 first beside2 behind2 second stranger; do run $case & done
run stuck "(deny file-write* (subpath \"$root/stuck/Applications/$former\"))" &
wait

status_is new 0; helper_in new Applications; subtitle_is new "$uid"; shortcut_in new "$finals"
says new 'Installed SF Outline'; says new 'Selected SF Outline as the default subtitle'; says new 'Done. You can close this window.'
says new 'Turn on FCP Toolkit in System Settings'; silent new 'Approve the app'; opened new "-gj $root/new/Applications/$app" || fail new 'the helper was not started to ask for its permission'

# The reported error: Terminal may not touch Final Cut's settings. Everything else must be done all the same.
status_is private 0; helper_in private Applications; subtitle_is private "$own"; shortcut_in private "$globals"
silent private 'Could not write domain'; silent private 'Selected SF Outline'; silent private 'Kept your own'; says private 'macOS keeps its settings private'; says private 'Make Default Subtitle'; says private 'Done.'

# Nothing may be written at all, as on a managed Mac: said, and still installed.
status_is refused 0; helper_in refused Applications; says refused 'The ⇧⌘J shortcut could not be set'; silent refused 'Could not write domain'; says refused 'Done.'

status_is custom 0; helper_in custom Applications; subtitle_is custom "$own"; says custom 'Kept your own default subtitle'
status_is unopened 0; helper_in unopened Applications; shortcut_in unopened "Preferences/$id.plist"; silent unopened 'If macOS asks whether Terminal'

# macOS holds the downloaded app back: the person is told how to approve it, and taken there.
status_is held 0; helper_in held Applications; says held '1. Approve the app.'; says held 'Open Anyway'; says held '2. Turn on FCP Toolkit'; opened held 'x-apple.systempreferences' || fail held 'System Settings was not opened'
silent new 'Open Anyway'; opened new 'x-apple.systempreferences' && fail new 'System Settings was opened for nothing'

status_is student 0; helper_in student home/Applications; says student "is installed in $root/student/home/Applications"

status_is again 0; helper_in again Applications; says again 'Done.'; silent again 'Turn on FCP Toolkit in'
[[ "$(/bin/ls "$root/again/Applications")" == "$app" ]] || fail again "left something beside the app: $(/bin/ls -A "$root/again/Applications")"

# An installed app that macOS will not let Terminal replace: said in words, and the installed one is still there.
status_is guarded 1; says guarded 'macOS did not let Terminal replace'; says guarded 'FCP Toolkit is not installed'; [[ -d "$root/guarded/Applications/$app" ]] || fail guarded 'the installed app is gone'

status_is missing 1; says missing 'Install Final Cut Pro'; [[ -z "$(/bin/ls "$root/missing/Applications")" ]] || fail missing 'installed something'
status_is old 1; says old 'needs macOS 26 or later, and this Mac has 15.7'; [[ -z "$(/bin/ls "$root/old/Applications")" ]] || fail old 'installed something'

# The installer is run again, from the download the helper once came from. The helper has updated itself since.
release=$(/usr/bin/plutil -extract CFBundleShortVersionString raw "$built/Contents/Info.plist")
status_is newer 0; version_in newer Applications 99.0; says newer 'Kept FCP Toolkit 99.0, which is newer'; says newer 'Done.'
status_is older 0; version_in older Applications "$release"; helper_in older Applications; silent older 'Kept FCP'

# Builds break a tie only within one version, across both application folders and names.
build=$(/usr/bin/plutil -extract CFBundleVersion raw "$built/Contents/Info.plist")
build_in older Applications "$build"
for case in later mixed; do
  status_is "$case" 0; helper_in "$case" Applications; build_in "$case" Applications 9999
  only_in "$case" Applications "$app"; nothing_in "$case" home/Applications; says "$case" 'build 9999'
done
status_is shared 0; helper_in shared home/Applications; build_in shared home/Applications "$build"; only_in shared Applications "$former"

# A copy in both Applications folders: the newest of them stays, in the common one, and the other goes.
for case in moved twice; do status_is $case 0; helper_in $case Applications; version_in $case Applications 99.0; nothing_in $case home/Applications; says $case 'Removed the earlier copy'; done
says moved 'which is newer than this release'; says twice 'Kept FCP Toolkit 99.0, which is newer'

# An account that may not change Applications, on a Mac where another account installed the helper. The same version is
# used as it is, with no second copy. An older one stays whole, and what is started and named is this account's own.
status_is beside 0; nothing_in beside home/Applications; says beside 'which another account of this Mac installed'; says beside "is installed in $root/beside/Applications."
opened beside "$root/beside/Applications/$app --args" || fail beside 'the helper that is there was not the one started'
status_is behind 0; helper_in behind home/Applications; helper_in behind Applications; version_in behind Applications 3.3.0; version_in behind home/Applications "$release"
says behind "is installed in $root/behind/home/Applications."; says behind 'could not be removed'
opened behind "$root/behind/home/Applications/$app --args" || fail behind 'the helper of this account was not the one started'

# What Install.command needs is not there, or cannot be read: said in words that help, before anything is installed.
for case in closed alone source; do status_is $case 1; nothing_in $case Applications; nothing_in $case home/Movies; says $case 'Nothing was installed.'; done
says closed 'macOS does not let Terminal read the folder'; says alone 'Extract the whole ZIP first'; says source 'This is the source code'

# The helper ends when it is replaced. The other two end by themselves once it is gone: one has the speech server to close, and the
# other tells whoever is choosing among the picks why it closes.
status_is running 0; version_in running Applications "$release"
/bin/kill -0 $helper 2>/dev/null && fail running 'the old helper was left running'
for one in leash review; do /bin/kill -0 ${(P)one} 2>/dev/null || fail running "the process with --$one was stopped"; done
/bin/kill $leash $review 2>/dev/null
only_in running Applications "$app"
status_is updated 0; version_in updated Applications "$release"; only_in updated Applications "$app"
/bin/kill -0 $renamed 2>/dev/null && fail updated 'the helper that had updated itself was left running, without its app'

# Under a name from before, in either folder: today's name from now on, the newest of what was there, and nothing left of the others.
for case in named same first second; do status_is $case 0; helper_in $case Applications; version_in $case Applications "$release"; only_in $case Applications "$app"; nothing_in $case home/Applications; says $case 'Removed the earlier copy'; done
for case in ahead spread names; do status_is $case 0; helper_in $case Applications; version_in $case Applications 99.0; only_in $case Applications "$app"; nothing_in $case home/Applications; says $case 'Using FCP Toolkit 99.0'; done
status_is private1 0; version_in private1 home/Applications "$release"; only_in private1 home/Applications "$app"; nothing_in private1 Applications
status_is private9 0; version_in private9 home/Applications 99.0; only_in private9 home/Applications "$app"; nothing_in private9 Applications
status_is names2 0; version_in names2 Applications 99.0; only_in names2 Applications "$app"; nothing_in names2 home/Applications; says names2 'Kept FCP Toolkit 99.0'
# Another account's, which cannot be renamed from here: the same version is used as it is, and beside an older one this account has its own.
status_is beside2 0; nothing_in beside2 home/Applications; only_in beside2 Applications "$former"; says beside2 "is installed in $root/beside2/Applications."
opened beside2 "$root/beside2/Applications/$former --args" || fail beside2 'the helper that is there was not the one started'
status_is behind2 0; helper_in behind2 home/Applications; only_in behind2 Applications "$former"; says behind2 'macOS goes on using that one until it is in the Trash'
# Another product of that name stays, and one macOS does not let Terminal remove is no reason to stop.
status_is stranger 0; helper_in stranger Applications; says stranger 'it is not a version of this helper'; [[ -d "$root/stranger/Applications/$former" ]] || fail stranger 'another app was removed'
status_is stuck 0; helper_in stuck Applications; version_in stuck Applications "$release"; says stuck 'It is not used any more'; says stuck 'Done.'

# An option the person set for their own shell.
status_is options 0; helper_in options Applications; silent options 'file exists'

if (( failures )); then
  for case in "$root"/*/output; do print -- "\n--- ${case:h:t}"; /bin/cat "$case"; done
  print "\n$failures installer checks failed."
  exit 1
fi
if [[ -n "${SHOW:-}" ]]; then for case in ${=SHOW}; do print -- "--- $case"; /bin/cat "$root/$case/output"; print; done; fi
print 'All installer checks passed.'
