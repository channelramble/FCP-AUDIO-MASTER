#!/bin/zsh -f
# Fetch the speech model that Whisper, the second listener for captions, needs: 1.1 GB, once.
# The installer runs this as its last step. Run it by itself to fetch the model later, or again after a download
# that was cut short: it carries on where it stopped. Captions work without the model, only less accurately.
set -uo pipefail
name='ggml-large-v3-q5_0.bin'
size=1081140203
sha='d75795ecff3f83b5faa89d1900604ad8c780abd5739fae406de19f23ecd98ad1'
url="${FCP_TOOLKIT_MODEL_URL:-${FCP_AUDIO_MASTER_MODEL_URL:-https://huggingface.co/ggerganov/whisper.cpp/resolve/main/$name}}"
support="$HOME/Library/Application Support"
preferred="$support/FCP Toolkit/models"
folder="$preferred"
# Until 3.5.2 the helper was called FCP Audio Master. Everything is still under that name until the app has been started for the first time
# and has carried it over. From then on that name is a link to today's. The app goes by the same rule (Helper/Sources/Toolkit.swift).
before="$support/FCP Audio Master"
if [[ -d "$before" || -L "$before" ]] && [[ "$(/usr/bin/readlink "$before")" != 'FCP Toolkit' ]]; then folder="$before/models"; fi
model="$folder/$name"
part="$model.part"

verified() {
  [[ -f "$1" && "$(/usr/bin/stat -L -f %z "$1" 2>/dev/null)" == "$size" ]] &&
    [[ "$(/usr/bin/shasum -a 256 < "$1" | /usr/bin/cut -d' ' -f1)" == "$sha" ]]
}
if verified "$model"; then print 'The speech model for captions is already here.'; exit 0; fi
if [[ "${FCP_TOOLKIT_NO_MODEL:-${FCP_AUDIO_MASTER_NO_MODEL:-}}" == 1 ]]; then print 'Skipped the speech model (FCP_TOOLKIT_NO_MODEL).'; exit 0; fi

cannot_store() {
  print "The speech model could not be put in $folder. Captions work without it."
  print "Check that the drive is connected and the folder can be written to, then run this again: ${0:A}"
  exit 0
}
finish() {
  /bin/mv -f "$part" "$model" && [[ -f "$model" ]] || cannot_store
  print 'The speech model is in place. Captions will use Whisper from now on.'
  exit 0
}
# Do not write through a dangling link, or let mv put the part inside a folder of the same name.
/bin/mkdir -p "$folder" 2>/dev/null || cannot_store
[[ -w "$folder" && ! -d "$model" && ! -L "$model" && ! -L "$part" && ! -d "$part" ]] || cannot_store
# The transfer can have finished just before installation stopped. No network or free space is needed.
if verified "$part"; then finish; fi
# A previous install may already have the verified model in the other folder. Link it under a
# temporary name first so a failed repair never leaves the active folder without its old file.
if [[ "$folder" != "$preferred" && ! -L "$preferred/$name" ]] && verified "$preferred/$name"; then
  share=$(/usr/bin/mktemp -d "$folder/.fcp-toolkit-model.XXXXXXXX" 2>/dev/null) || share=''
  if [[ -n "$share" ]]; then
    if /bin/ln "$preferred/$name" "$share/model" 2>/dev/null && [[ ! -d "$model" && ! -L "$model" ]] &&
       /bin/mv -f "$share/model" "$model" 2>/dev/null; then
      /bin/rmdir "$share"
      print 'The speech model for captions is already here.'
      exit 0
    fi
    /bin/rm -f "$share/model"
    /bin/rmdir "$share"
  fi
fi
free=$(/bin/df -k "$folder" | /usr/bin/awk 'NR == 2 { print $4 }')
# Keep an interrupted download. A full but invalid part cannot be resumed.
got=$(/usr/bin/stat -f %z "$part" 2>/dev/null) || got=0
if (( got >= size )); then /bin/rm -f "$part" || cannot_store; got=0; fi
if [[ -n "$free" ]] && (( got < size && free + got / 1024 < 1500000 )); then
  print 'There is not enough room on this disk for the speech model (1.1 GB). Captions work without it.'
  print "Free some space and run this again to fetch it: ${0:A}"
  exit 0
fi
print 'Fetching the speech model that makes captions more accurate (1.1 GB, once).'
print 'This is the last step. Control-C stops it: everything else is installed, and running the installer again carries on.'
# --silent would hide the progress bar as well, and a window that shows nothing for minutes looks stuck.
fetch() { /usr/bin/curl --location --fail --progress-bar --retry 3 "$@" --output "$part" "$url"; }
fetch --continue-at -
code=$?
# 33: something on the way cannot carry on where a download stopped, so this one starts afresh.
if (( code == 33 )); then /bin/rm -f "$part" || cannot_store; fetch; code=$?; fi
if (( code )); then
  print 'The model could not be fetched just now. Captions work without it.'
  print "Run this again later to fetch it: ${0:A}"
  exit 0
fi
print 'Checking it…'
if verified "$part"; then finish; fi
# Discard just this bad download, never a neighbouring file.
/bin/rm -f "$part" || cannot_store
print 'What arrived is not the model that was asked for, so it was not kept. Captions work without it.'
print "Run this again to fetch it: ${0:A}"
exit 0
