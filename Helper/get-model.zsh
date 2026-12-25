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
folder="$support/FCP Toolkit/models"
# Until 3.5.2 the helper was called FCP Audio Master. Everything is still under that name until the app has been started for the first time
# and has carried it over. From then on that name is a link to today's. The app goes by the same rule (Helper/Sources/Toolkit.swift).
before="$support/FCP Audio Master"
if [[ -d "$before" && "$(/usr/bin/readlink "$before")" != 'FCP Toolkit' ]]; then folder="$before/models"; fi
model="$folder/$name"
part="$model.part"

have() { [[ -f "$1" && "$(/usr/bin/stat -f %z "$1" 2>/dev/null)" == "$size" ]]; }
if have "$model"; then print 'The speech model for captions is already here.'; exit 0; fi
if [[ "${FCP_TOOLKIT_NO_MODEL:-${FCP_AUDIO_MASTER_NO_MODEL:-}}" == 1 ]]; then print 'Skipped the speech model (FCP_TOOLKIT_NO_MODEL).'; exit 0; fi

/bin/mkdir -p "$folder"
free=$(/bin/df -k "$folder" | /usr/bin/awk 'NR == 2 { print $4 }')
# What an earlier download left counts too: it is carried on, not started over. One that is complete needs no room at all.
got=$(/usr/bin/stat -f %z "$part" 2>/dev/null) || got=0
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
if (( code == 33 )); then /bin/rm -f "$part"; fetch; code=$?; fi
if (( code )); then
  print 'The model could not be fetched just now. Captions work without it.'
  print "Run this again later to fetch it: ${0:A}"
  exit 0
fi
print 'Checking it…'
if have "$part" && [[ "$(/usr/bin/shasum -a 256 "$part" | /usr/bin/cut -d' ' -f1)" == "$sha" ]]; then
  /bin/mv -f "$part" "$model"
  print 'The speech model is in place. Captions will use Whisper from now on.'
else
  # A file that is not the model is of no use, and would stop the next try from starting afresh.
  /bin/mv -f "$part" "$part.bad" 2>/dev/null
  /bin/rm -f "$part.bad"
  print 'What arrived is not the model that was asked for, so it was not kept. Captions work without it.'
  print "Run this again to fetch it: ${0:A}"
fi
exit 0
