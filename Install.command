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
if [[ ! -s "Style/$label.xsl" || ! -s "Title/$label/large.png" || ! -s "Title/$label/small.png" ]]; then
  print -u2 'Extract the entire release before running Install.command.'
  exit 1
fi

# Transform into a temporary file. Never modify the factory template.
staging=$(/usr/bin/mktemp -d -t SFOutlineInstall)
trap '/bin/rm -rf -- "$staging"' EXIT
generated="$staging/$label.moti"
print -r -- '<?xml version="1.0" encoding="UTF-8"?>' > "$generated"
print -r -- '<!DOCTYPE ozxmlscene>' >> "$generated"
/usr/bin/xsltproc --nonet "Style/$label.xsl" "$factory" >> "$generated"
/usr/bin/xmllint --noout "$generated"

target="$HOME/Movies/Motion Templates.localized/Titles.localized/$category/$label"
checksum_file="$target/.sf-outline-installed-sha256"
if [[ -f "$target/$label.moti" ]] && ! /usr/bin/cmp -s "$generated" "$target/$label.moti"; then
  current_hash=$(/usr/bin/shasum -a 256 "$target/$label.moti" | /usr/bin/cut -d' ' -f1)
  if [[ ! -f "$checksum_file" || "$(< "$checksum_file")" != "$current_hash" ]]; then
    print -u2 "A different or edited title already exists at $target. Rename that folder to keep your edits, then run the installer again."
    exit 1
  fi
fi
/bin/mkdir -p "$target"
/usr/bin/install -m 644 "Title/$label/large.png" "Title/$label/small.png" "$target/"
# An editor already using the title should always see a complete XML document.
if ! /usr/bin/cmp -s "$generated" "$target/$label.moti"; then
  pending=$(/usr/bin/mktemp "$target/.SFOutline.XXXXXXXX")
  /usr/bin/install -m 644 "$generated" "$pending"
  /bin/mv -f -- "$pending" "$target/$label.moti"
fi
/usr/bin/shasum -a 256 "$generated" | /usr/bin/cut -d' ' -f1 > "$checksum_file"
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
print 'Select a speaking clip in the timeline and press Shift-Command-S. Correct any words in the Text inspector.'
