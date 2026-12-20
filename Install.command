#!/bin/zsh
# Install FCP Audio Master: the SF Outline caption title, the helper app, and the caption shortcut.
set -euo pipefail
cd -- "${0:A:h}"
label='SF Outline'
category='Outline Captions'
apps=('/Applications/Final Cut Pro Creator Studio.app' '/Applications/Final Cut Pro.app')
if [[ -n "${FINAL_CUT_APP:-}" ]]; then apps=("$FINAL_CUT_APP"); fi
if [[ "$EUID" == 0 ]]; then print -u2 'Run the installer as your normal macOS user.'; exit 1; fi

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
target="$HOME/Movies/Motion Templates.localized/Titles.localized/$category/$label"
"$PWD/Style/build-title.zsh" "$factory" "$target"
print "Installed $label in Titles → $category."

uid="~/Titles.localized/$category/$label/$label.moti"
domain=$(/usr/bin/plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")
pref="$HOME/Library/Containers/$domain/Data/Library/Preferences/$domain"
[[ -f "$pref.plist" ]] || pref="$domain"
current=$(/usr/bin/defaults read "$pref" FFDefaultSubtitleEffect 2>/dev/null || true)
if [[ -z "$current" || "$current" == "$uid" || "$current" == *'/Subtitles.localized/Subtitle.localized/Subtitle.moti' ]]; then
  /usr/bin/defaults write "$pref" FFDefaultSubtitleEffect -string "$uid"
  print "Selected $label as the default subtitle for ${app:t:r}."
else
  print "To switch from your custom subtitle default, right-click SF Outline in Titles and choose Make Default Subtitle."
fi
"$PWD/Helper/install.zsh"

# Give the caption command its shortcut. macOS keeps service shortcuts in the pbs domain,
# and AppKit can leave the menu item blank until the app has an explicit binding too.
service='com.channelramble.sf-outline-captions.quotes - Generate Quoted Captions - quoteCaptions'
if ! /usr/bin/defaults read pbs NSServicesStatus 2>/dev/null | /usr/bin/grep -Fq "$service"; then
  /usr/bin/defaults write pbs NSServicesStatus -dict-add "$service" '{key_equivalent = "@$j"; enabled_services_menu = 1; enabled_context_menu = 1;}'
  /System/Library/CoreServices/pbs -update
fi
if ! /usr/bin/defaults read "$domain" NSUserKeyEquivalents 2>/dev/null | /usr/bin/grep -Fq '"Generate Quoted Captions"'; then
  /usr/bin/defaults write "$domain" NSUserKeyEquivalents -dict-add 'Generate Quoted Captions' '@$j'
fi
# Version 3.2.0 was tried for a day with a second caption command, "(Accuracy Mode)". It is the only mode now:
# what that test left in the shortcut settings is taken out again.
old='com.channelramble.sf-outline-captions.quotes - Generate Quoted Captions (Accuracy Mode) - quoteCaptions'
if /usr/bin/defaults read pbs NSServicesStatus 2>/dev/null | /usr/bin/grep -Fq "$old"; then
  /usr/libexec/PlistBuddy -c "Delete :NSServicesStatus:'$old'" "$HOME/Library/Preferences/pbs.plist" 2>/dev/null || true
  /usr/bin/killall -u "$USER" cfprefsd 2>/dev/null || true
  /System/Library/CoreServices/pbs -update
fi
if /usr/bin/defaults read "$domain" NSUserKeyEquivalents 2>/dev/null | /usr/bin/grep -Fq 'Accuracy Mode'; then
  file=$(/usr/bin/find "$HOME/Library/Preferences" "$HOME/Library/Containers" -maxdepth 5 -name "$domain.plist" 2>/dev/null | /usr/bin/head -1)
  [[ -n "$file" ]] && /usr/libexec/PlistBuddy -c "Delete :NSUserKeyEquivalents:'Generate Quoted Captions (Accuracy Mode)'" "$file" 2>/dev/null || true
fi
print 'If Final Cut was open during installation, reopen it once to load the shortcut.'
print 'In Final Cut, click a speaking clip and press Command–Shift–J for captions.'
print 'To level the voices of a project, choose Final Cut Pro → Services → Balance Project Audio.'
print 'To set its music under them, choose Final Cut Pro → Services → Balance Project Music.'
print 'To take a room’s echo off the voices, choose Final Cut Pro → Services → Reduce Project Echo.'
