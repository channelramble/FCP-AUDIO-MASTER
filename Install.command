#!/bin/zsh
# Install a user-owned Motion title beside the editor's other custom titles.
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
# AppKit can leave the service shortcut blank until an explicit app binding exists.
if ! /usr/bin/defaults read "$domain" NSUserKeyEquivalents 2>/dev/null | /usr/bin/grep -Fq '"Generate Quoted Captions"'; then
  /usr/bin/defaults write "$domain" NSUserKeyEquivalents -dict-add 'Generate Quoted Captions' '@$j'
fi
print 'If Final Cut was open during installation, reopen it to load the shortcut.'
print 'In Final Cut, select a speaking clip and press Command–Shift–J. Edit the quoted words in the Text inspector.'
