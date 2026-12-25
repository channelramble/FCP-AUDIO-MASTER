#!/bin/zsh -f
# Install FCP Toolkit: the SF Outline caption title, the helper app, and the caption shortcut.
#
# There are two kinds of step. The title and the helper app are what the commands need: if one of them cannot be
# installed, the installer stops and says so. Everything after them is a convenience, and macOS may refuse it: such a
# step says what was not done and how to do it by hand, and never stops the rest. Until 3.4.1 any step could stop the
# installer. On a Mac that keeps Terminal out of other apps' settings the first convenience did, with "Could not write
# domain", before the helper app was installed.
#
# tests/test-installer.zsh runs this file through both kinds of trouble. Run it after changing anything here.
set -euo pipefail
cd -- "${0:A:h}"
label='SF Outline'
category='Outline Captions'
name='FCP Toolkit.app'
former='FCP Audio Master.app'
apps=('/Applications/Final Cut Pro Creator Studio.app' '/Applications/Final Cut Pro.app')
if [[ -n "${FINAL_CUT_APP:-}" ]]; then apps=("$FINAL_CUT_APP"); fi
if [[ "$EUID" == 0 ]]; then print -u2 'Run the installer as your normal macOS user.'; exit 1; fi

# The helper cannot run on anything older. Say so now, not with a helper that never starts.
if [[ "$(/usr/sbin/sysctl -n hw.optional.arm64 2>/dev/null)" != 1 ]]; then
  print -u2 'FCP Toolkit needs a Mac with Apple silicon. Nothing was installed.'
  exit 1
fi
system=$(/usr/bin/sw_vers -productVersion)
if (( ${system%%.*} < 26 )); then
  print -u2 "FCP Toolkit needs macOS 26 or later, and this Mac has $system. Nothing was installed."
  exit 1
fi

# Install.command works with the files beside it. They are missing when it was opened from inside the ZIP, and cannot be
# read when macOS keeps Terminal out of the folder they are in: it asks that once for Downloads, the desktop and
# Documents, and remembers a "Don't Allow". Running it again cannot help in either case, so say what does.
for part in Style/build-title.zsh Helper/install.zsh Helper/get-model.zsh; do
  why=$(/usr/bin/head -c 1 "$PWD/$part" 2>&1 >/dev/null) && continue
  if [[ "$why" == *'No such file'* ]]; then
    print -u2 'The files that belong to Install.command are not beside it. Nothing was installed.'
    print -u2 'Extract the whole ZIP first (double-click it), then open Install.command in the folder that appears.'
  else
    print -u2 'macOS does not let Terminal read the folder Install.command is in. Nothing was installed.'
    print -u2 'Move that whole folder into your home folder and open Install.command there, or allow Terminal in'
    print -u2 'System Settings → Privacy & Security → Files & Folders and open it again.'
  fi
  exit 1
done
# GitHub offers the source code beside every release, and it looks just as good. It holds no app, and one built from it
# here would never update itself and would lose its permission with every build. The archive for updates from versions up
# to 3.5.2 holds the app under its former name, and can be installed just as well.
if [[ ! -d "$PWD/Helper/$name" && ! -d "$PWD/Helper/$former" && -z "${FCP_TOOLKIT_SIGN_ID:-${FCP_AUDIO_MASTER_SIGN_ID:-}}" ]]; then
  print -u2 'This is the source code, which holds no app. Nothing was installed.'
  print -u2 'Download the file named FCP-Toolkit and a version number, not “Source code”, from:'
  print -u2 'https://github.com/channelramble/FCP-TOOLKIT/releases/latest'
  exit 1
fi

factory=''
for app in "${apps[@]}"; do
  provider="$app/Contents/PlugIns/MediaProviders/MotionEffect.fxp/Contents/Resources"
  for bundle in METemplates.localized PETemplates.localized; do
    candidate="$provider/$bundle/Titles.localized/Subtitles.localized/Subtitle.localized/Subtitle.moti"
    if [[ -f "$candidate" ]]; then factory="$candidate"; break 2; fi
  done
done
if [[ -z "$factory" ]]; then
  print -u2 'Install Final Cut Pro 12.3 or later in Applications, then run this installer.'
  exit 1
fi

# ---------------------------------------------------------------- What the commands need. A failure here stops it.
installed=0
work=$(/usr/bin/mktemp -d -t FCPToolkitStart)
stopped() {
  /bin/rm -rf -- "$work"
  if (( ! installed )); then
    print -u2 ''
    print -u2 'FCP Toolkit is not installed: the step above failed. Run Install.command again.'
    print -u2 'If it stops at the same place, report the text in this window:'
    print -u2 'https://github.com/channelramble/FCP-TOOLKIT/issues'
  fi
}
trap stopped EXIT

target="$HOME/Movies/Motion Templates.localized/Titles.localized/$category/$label"
"$PWD/Style/build-title.zsh" "$factory" "$target"
print "Installed $label in Titles → $category."
"$PWD/Helper/install.zsh" "$work/place"
installed=1

# ---------------------------------------------------------------- Conveniences. Nothing from here on may stop it.
set +e
# Which of the two Applications folders the helper is in is for Helper/install.zsh to say. Until 3.4.2 it was guessed
# here, and beside another account's copy that was the wrong one.
helper=$(/bin/cat "$work/place")
set +o pipefail
domain=$(/usr/bin/plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist" 2>/dev/null)
container="$HOME/Library/Containers/$domain"
settings="$container/Data/Library/Preferences/$domain"
[[ -f "$settings.plist" ]] || settings="$domain"

# Final Cut keeps its settings in a folder of its own, and macOS lets other programs in there only if the person agrees.
# It asks once, for Terminal, and remembers a "Don't Allow".
if [[ -d "$container" ]]; then
  print 'If macOS asks whether Terminal may access data from other apps: that is about two of Final Cut’s settings, and either answer is fine.'
fi
# Only reading the file tells whether macOS lets us in. `defaults` says "not found" both for a setting that was never
# made and for a file it may not read, and taking the second for the first would overwrite somebody's own choice.
closed=0
if [[ "$settings" == /* ]] && ! /usr/bin/head -c 1 "$settings.plist" >/dev/null 2>&1; then closed=1; fi

# SF Outline as the style Final Cut's own Generate Captions uses, unless another was chosen.
uid="~/Titles.localized/$category/$label/$label.moti"
current=''
if (( ! closed )); then current=$(/usr/bin/defaults read "$settings" FFDefaultSubtitleEffect 2>/dev/null); fi
if [[ -n "$current" && "$current" != "$uid" && "$current" != *'/Subtitles.localized/Subtitle.localized/Subtitle.moti' ]]; then
  print "Kept your own default subtitle. To switch, right-click $label in Titles and choose Make Default Subtitle."
elif (( ! closed )) && /usr/bin/defaults write "$settings" FFDefaultSubtitleEffect -string "$uid" 2>/dev/null; then
  print "Selected $label as the default subtitle for ${app:t:r}."
else
  print "Left Final Cut’s default subtitle as it is, because macOS keeps its settings private. The captions of FCP Toolkit do not need it."
  print "To use $label for Final Cut’s own subtitles too, right-click it in Titles → $category and choose Make Default Subtitle."
fi

# Give the caption command its shortcut. macOS keeps service shortcuts in the pbs domain, and AppKit can leave the menu
# item blank until there is an explicit binding too: in Final Cut's settings, or for all apps where those are private.
# No other app has a menu item of this name.
item='Generate Quoted Captions'
service="com.channelramble.sf-outline-captions.quotes - $item - quoteCaptions"
bound() { /usr/bin/defaults read "$1" "$2" 2>/dev/null | /usr/bin/grep -Fq "$3"; }
if ! bound pbs NSServicesStatus "$service"; then
  /usr/bin/defaults write pbs NSServicesStatus -dict-add "$service" '{key_equivalent = "@$j"; enabled_services_menu = 1; enabled_context_menu = 1;}' 2>/dev/null
  /System/Library/CoreServices/pbs -update 2>/dev/null
fi
if ! bound "$domain" NSUserKeyEquivalents "\"$item\"" && ! bound -g NSUserKeyEquivalents "\"$item\""; then
  /usr/bin/defaults write "$domain" NSUserKeyEquivalents -dict-add "$item" '@$j' 2>/dev/null ||
    /usr/bin/defaults write -g NSUserKeyEquivalents -dict-add "$item" '@$j' 2>/dev/null ||
    print "The ⇧⌘J shortcut could not be set. To set it, add “$item” under System Settings → Keyboard → Keyboard Shortcuts → App Shortcuts."
fi
# A build of 3.2.0 was tried for a day with a second caption command, "(Accuracy Mode)". It is the only mode now:
# what that trial left in the shortcut settings is taken out again.
trial='com.channelramble.sf-outline-captions.quotes - Generate Quoted Captions (Accuracy Mode) - quoteCaptions'
if bound pbs NSServicesStatus "$trial"; then
  /usr/bin/plutil -remove "NSServicesStatus.${trial//./\\.}" "$HOME/Library/Preferences/pbs.plist" 2>/dev/null
  /usr/bin/defaults read pbs >/dev/null 2>&1
  /System/Library/CoreServices/pbs -update 2>/dev/null
fi
if bound "$domain" NSUserKeyEquivalents 'Accuracy Mode'; then
  for file in "$settings.plist" "$HOME/Library/Preferences/$domain.plist"; do
    [[ -f "$file" ]] && /usr/bin/plutil -remove 'NSUserKeyEquivalents.Generate Quoted Captions (Accuracy Mode)' "$file" 2>/dev/null
  done
fi

# ---------------------------------------------------------------- Start the helper, and say what is left to do.
# The helper is asked a question, and its answer is what counts. `open` reports success also for an app that macOS is
# holding back, and there is a process of such an app too, frozen before its first instruction.
/usr/bin/open -gjn "$helper" --args --status "$work/answer" --check 2>/dev/null
for try in {1..40}; do
  [[ -s "$work/answer" ]] && break
  /bin/sleep 0.25
done
answer=$(/bin/cat "$work/answer" 2>/dev/null)

todo=()
if [[ -z "$answer" ]]; then
  if /usr/bin/xattr -p com.apple.quarantine "$helper" >/dev/null 2>&1; then
    todo+=("Approve the app. macOS holds it back because it was downloaded and Apple has not checked it. If a window says it was not opened, click Done. Then open System Settings → Privacy & Security, scroll down to Security, and click Open Anyway beside “${name:r}”.")
    /usr/bin/open 'x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension' 2>/dev/null
  else
    todo+=("The helper did not start. Open it once: $helper")
  fi
fi
if [[ "$answer" != *'Accessibility is on'* ]]; then
  todo+=("Turn on ${name:r} in System Settings → Privacy & Security → Accessibility. It needs this to read the timeline and paste captions.")
  # Started without a question, the helper has macOS ask for that permission.
  if [[ -n "$answer" ]]; then /usr/bin/open -gj "$helper" 2>/dev/null; fi
fi
todo+=('If Final Cut is open, quit it and open it again, so that it loads the commands and the shortcut.')
# The title is set in a font that does not come with macOS.
if [[ "$(/usr/bin/osascript -l JavaScript -e 'ObjC.import("AppKit"); $.NSFont.fontWithNameSize("SFProDisplay-Bold", 12).isNil()' 2>/dev/null)" == true ]]; then
  todo+=('Captions are set in SF Pro Display Bold, which is not on this Mac. Install SF Pro from https://developer.apple.com/fonts/, or pick another font with Customize Captions….')
fi

print ''
print "${name:r} is installed in ${helper:h}. What is left to do:"
number=0
for line in "${todo[@]}"; do (( number += 1 )); print "  $number. $line"; done
print ''
print 'In Final Cut, click a speaking clip and press Command–Shift–J for captions. In the menu Final Cut Pro → Services:'
print '  Customize Captions…      the font of new captions'
print '  Balance Project Audio    levels the voices of a project'
print '  Balance Project Music    sets its music under them'
print '  Reduce Project Echo      takes a room’s echo off the voices'
print '  Undo Audio Balance       puts every clip back'
print '  Editing Assistant        cuts raw footage into a new project, for a tech video or a vlog'
print ''

# Last: the speech model for Whisper, which hears every caption a second time. A big download, so it comes after
# everything else is in place, and the installation is complete without it.
"$PWD/Helper/get-model.zsh"
print ''
print 'Done. You can close this window.'
exit 0
