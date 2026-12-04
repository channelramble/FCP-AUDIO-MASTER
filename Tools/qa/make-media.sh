#!/bin/zsh
# Makes small test clips for the balancer: one voice through different channel layouts and levels, noise, and music.
# Needs ffmpeg and the `say` command. Usage: make-media.sh output-folder
# Each clip is made twice, at 29.97 and at 23.976 frames per second, to go with the two projects make-fcpxml.py writes.
set -euo pipefail
if (( $# != 1 )); then print -u2 'Usage: make-media.sh output-folder'; exit 2; fi
/bin/mkdir -p "$1"
cd "$1"
say -o s1.aiff "This is the first test sentence for the audio balancer, spoken at a normal level, and it keeps going for a while."
say -o s2.aiff "Here is another sentence with different words, so that speech recognition has something real to hear in this clip."
say -o s3.aiff "The third recording talks about cameras, microphones, and the weather outside, for no particular reason at all."
say -o s4.aiff "Number four is a quiet one, recorded far from the microphone, but the words are still perfectly clear to follow."
say -o s5.aiff "This loud clip was recorded much too hot, right next to the microphone, and it needs to come down a lot."
say -o s6.aiff "The beginning of this clip is very quiet."
say -o s7.aiff "And then the second half of the same clip is suddenly much louder than before."
peak() { ffmpeg -hide_banner -i "$1" -af volumedetect -f null - 2>&1 | awk '/max_volume/ {print $5}'; }
# Bring every sentence to a peak of -6 dBFS, mono, 48 kHz.
for n in 1 2 3 4 5 6 7; do
  p=$(peak s$n.aiff)
  ffmpeg -hide_banner -loglevel error -y -i s$n.aiff -af "aresample=48000,volume=$(( -6 - p ))dB" -ac 1 n$n.wav
done
# Quiet sentence, a pause, then loud sentence in one file.
ffmpeg -hide_banner -loglevel error -y -i n6.wav -i n7.wav -filter_complex "[0:a]volume=-14dB,apad=pad_dur=0.4[a];[a][1:a]concat=n=2:v=0:a=1" uneven.wav
make() { # name rate source filter channels
  local rate=$2
  ffmpeg -hide_banner -loglevel error -y -f lavfi -i "testsrc2=s=640x360:r=$r" -i "$3" -filter_complex "[1:a]$4,apad[a]" -map 0:v -map "[a]" \
    -frames:v $frames -t 8.008 -c:v libx264 -preset veryfast -pix_fmt yuv420p -c:a pcm_s16le -ac $5 "qa$rate-$1.mov"
}
for rate in 2997 2398; do
  if [[ $rate == 2997 ]]; then r=30000/1001; frames=240; else r=24000/1001; frames=192; fi
  make mono   $rate n1.wav "anull" 1
  make dual   $rate n2.wav "pan=stereo|c0=c0|c1=c0" 2
  make left   $rate n3.wav "pan=stereo|c0=c0|c1=0*c0" 2
  make anti   $rate n1.wav "pan=stereo|c0=c0|c1=-1*c0" 2
  make quiet  $rate n4.wav "volume=-26dB,pan=stereo|c0=c0|c1=c0" 2
  make loud   $rate n5.wav "volume=5.5dB,pan=stereo|c0=c0|c1=c0" 2
  make soft   $rate n2.wav "volume=-10dB,pan=stereo|c0=c0|c1=c0" 2
  make uneven $rate uneven.wav "pan=stereo|c0=c0|c1=c0" 2
  ffmpeg -hide_banner -loglevel error -y -f lavfi -i "testsrc2=s=640x360:r=$r" -f lavfi -i "anoisesrc=color=pink:amplitude=0.02:r=48000" -map 0:v -map 1:a \
    -frames:v $frames -t 8.008 -c:v libx264 -preset veryfast -pix_fmt yuv420p -c:a pcm_s16le -ac 2 "qa$rate-noise.mov"
done
# One long take the way a camera records it: six sentences at very different levels with pauses between, one channel,
# and a click at full level in the quietest sentence. This is the clip for evening out the parts inside a clip.
ffmpeg -hide_banner -loglevel error -y -i n1.wav -i n2.wav -i n3.wav -i n4.wav -i n5.wav -i n7.wav -filter_complex \
  "[0:a]volume=-14dB,apad=pad_dur=0.7[a];[1:a]apad=pad_dur=0.6[b];[2:a]volume=-9dB,apad=pad_dur=0.8[c];[3:a]volume=-20dB,apad=pad_dur=0.6[d];[4:a]apad=pad_dur=0.7[e];[5:a]volume=-6dB[f];[a][b][c][d][e][f]concat=n=6:v=0:a=1" -ac 1 take.wav
ffmpeg -hide_banner -loglevel error -y -i take.wav -f lavfi -i "aevalsrc='if(between(t,22.0,22.0003),0.99,0)':s=48000:d=40" -filter_complex "[0:a][1:a]amix=inputs=2:normalize=0:duration=first" -ac 1 -c:a pcm_s16le rides.wav
for rate in 2997 2398; do
  if [[ $rate == 2997 ]]; then r=30000/1001; frames=1440; else r=24000/1001; frames=1152; fi
  ffmpeg -hide_banner -loglevel error -y -f lavfi -i "testsrc2=s=640x360:r=$r" -i rides.wav -filter_complex "[1:a]apad[a]" -map 0:v -map "[a]" \
    -frames:v $frames -t 48.048 -c:v libx264 -preset veryfast -pix_fmt yuv420p -c:a pcm_s16le -ac 1 "qa$rate-rides.mov"
done
# A voice-over: three sentences with pauses, as a sound file with no picture.
ffmpeg -hide_banner -loglevel error -y -i n1.wav -i n3.wav -i n2.wav -filter_complex "[0:a]apad=pad_dur=0.6[a];[1:a]apad=pad_dur=0.6[b];[a][b][2:a]concat=n=3:v=0:a=1,volume=-6dB" -ac 1 -c:a pcm_s16le qa-narration.wav
# Stereo music: a few notes with slow movement, different left and right.
ffmpeg -hide_banner -loglevel error -y -f lavfi -i "sine=f=220:r=48000" -f lavfi -i "sine=f=277.18:r=48000" -f lavfi -i "sine=f=329.63:r=48000" -f lavfi -i "sine=f=880:r=48000" \
  -filter_complex "[0:a]tremolo=f=2:d=0.6[a];[1:a]tremolo=f=3:d=0.7[b];[2:a]tremolo=f=1.5:d=0.5[c];[3:a]tremolo=f=4:d=0.8,volume=-8dB[d];[a][c]amix=inputs=2[l];[b][d]amix=inputs=2[r];[l][r]join=inputs=2:channel_layout=stereo,volume=6dB" \
  -t 70 -c:a pcm_s16le qa-music.wav
/bin/rm -f s1.aiff s2.aiff s3.aiff s4.aiff s5.aiff s6.aiff s7.aiff n1.wav n2.wav n3.wav n4.wav n5.wav n6.wav n7.wav uneven.wav take.wav rides.wav
ls
