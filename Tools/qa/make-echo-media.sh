#!/bin/zsh
# Makes three test recordings of one synthetic voice for the echo command: dry, in an echoey room, and in a shop.
# Usage: make-echo-media.sh <folder>      Needs ffmpeg. Check them with Tools/Echo.swift: dry, echo, background.
set -euo pipefail
out=${1:A}; mkdir -p "$out"; tmp=$(mktemp -d)
text=""
for line in "This is the first thing I wanted to show you today." "It has a battery inside, and a small display on the front." "You can charge three devices at the same time." "I have used it for about two weeks now." "The cable is built in, which I really like." "It gets a little warm when it charges fast." "The price is fair for what you get." "Let me show you how the display works." "Press the button once and it lights up." "Hold it down and it turns off again." "That is pretty much everything." "Thanks for watching, and see you next time."; do
  text+="$line [[slnc 700]] "
done
# Three times over: a phrase ending only counts when it stops cleanly, and about a third of them do.
text="$text $text $text"
say -v Samantha -o "$tmp/voice.aiff" "$text"
ffmpeg -v error -y -i "$tmp/voice.aiff" -ar 48000 -ac 1 -af "volume=-6dB" "$out/voice-dry.wav"
# A room: an impulse response of noise that dies away over 0.6 s (ECHO_TAIL sets how strong it is, in dB).
ffmpeg -v error -y -f lavfi -i "anoisesrc=d=0.6:c=white:r=48000:a=1:s=7" -af "afade=t=out:st=0:d=0.6:curve=exp,volume=${ECHO_TAIL:--42}dB,highpass=f=200,lowpass=f=6000" "$tmp/tail.wav"
ffmpeg -v error -y -f lavfi -i "aevalsrc='if(eq(n,0),1,0)':d=0.6:s=48000" -i "$tmp/tail.wav" -filter_complex "[0][1]amix=inputs=2:normalize=0" "$tmp/ir.wav"
ffmpeg -v error -y -i "$out/voice-dry.wav" -i "$tmp/ir.wav" -lavfi "afir=dry=10:wet=10" -ar 48000 -ac 1 -c:a pcm_s16le "$out/voice-echo.wav"
# A shop: the dry voice over steady noise that holds the level about 38 dB under it after a phrase.
dur=$(ffprobe -v error -show_entries format=duration -of csv=p=0 "$out/voice-dry.wav")
ffmpeg -v error -y -i "$out/voice-dry.wav" -f lavfi -i "anoisesrc=d=${dur}:c=pink:r=48000:a=0.008:s=3" -filter_complex "[0][1]amix=inputs=2:normalize=0" -ac 1 -c:a pcm_s16le "$out/voice-shop.wav"
rm -rf "$tmp"
ls "$out"
