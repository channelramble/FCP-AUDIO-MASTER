#!/bin/zsh
# Makes the test clips for measuring what Final Cut's Loudness enhancement (Amount and Uniformity) does to a voice.
# Needs ffmpeg and the `say` command. Usage: make-loudness-media.sh output-folder
# Goes with make-loudness-fcpxml.py, which puts each clip in a project many times with different settings.
set -euo pipefail
if (( $# != 1 )); then print -u2 'Usage: make-loudness-media.sh output-folder'; exit 2; fi
/bin/mkdir -p "$1"
cd "$1"
say -o v.aiff "This is a test sentence for the loudness control, spoken at a steady level, with a short pause here, and then it keeps going for a little while longer."
peak=$(ffmpeg -hide_banner -i v.aiff -af volumedetect -f null - 2>&1 | awk '/max_volume/ {print $5}')
# The voice with its highest sample at 0 dBFS, one channel, 48 kHz, six seconds.
ffmpeg -hide_banner -loglevel error -y -i v.aiff -af "aresample=48000,volume=$(( 0 - peak ))dB,apad" -t 6 -ac 1 voice.wav
video() { # name seconds audio-file channels
  ffmpeg -hide_banner -loglevel error -y -f lavfi -i "testsrc2=s=640x360:r=30" -i "$3" -map 0:v -map 1:a -t "$2" \
    -c:v libx264 -preset veryfast -pix_fmt yuv420p -c:a pcm_s16le -ac "$4" "$1.mov"
}
# The same voice at six levels: its highest sample at -6, -12, -18, -24, -30 and -36 dBFS.
for level in 6 12 18 24 30 36; do
  ffmpeg -hide_banner -loglevel error -y -i voice.wav -af "volume=-${level}dB" -c:a pcm_s16le a.wav
  video "cal-voice-m$level" 6 a.wav 1
done
# Two matching channels at -18, to see whether the channel count matters.
ffmpeg -hide_banner -loglevel error -y -i voice.wav -af "volume=-18dB,pan=stereo|c0=c0|c1=c0" -c:a pcm_s16le a.wav
video cal-voice-s18 6 a.wav 2
# A quiet voice with one click at nearly full level three seconds in, a third of a millisecond long: what a
# cheap lapel microphone does.
for level in 18 30; do
  ffmpeg -hide_banner -loglevel error -y -i voice.wav -f lavfi -i "aevalsrc='if(between(t,3.0,3.0003),0.95,0)':s=48000:d=6" \
    -filter_complex "[0:a]volume=-${level}dB[v];[v][1:a]amix=inputs=2:normalize=0:duration=first" -ac 1 -c:a pcm_s16le a.wav
  video "cal-click-m$level" 6 a.wav 1
done
# A 1 kHz tone in steps of 3 dB from -60 to 0 dBFS, half a second each: the control's curve, level in against level out.
ffmpeg -hide_banner -loglevel error -y -f lavfi -i "aevalsrc='0.999*pow(10,(-60+3*floor(t/0.5))/20)*sin(2*PI*1000*t)':s=48000:d=10.5" -ac 1 -c:a pcm_s16le a.wav
video cal-steps 10.5 a.wav 1
/bin/rm -f v.aiff voice.wav a.wav
ls
