#!/bin/zsh -f
# Build a native title folder from the user's installed Final Cut template.
set -euo pipefail
if (( $# != 2 )); then print -u2 'Usage: build-title.zsh factory.moti output-folder'; exit 2; fi
factory=${1:A}
target=${2:A}
cd -- "${0:A:h:h}"
label='SF Outline'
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
