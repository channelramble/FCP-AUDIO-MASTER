#!/usr/bin/env python3
"""Writes an FCPXML with two small test projects for the audio balancer, in a scratch library of its own.

Usage: make-fcpxml.py <folder> <library name> [project prefix] > qa.fcpxml
<folder> is on the Mac that runs Final Cut and holds `media/` from make-media.sh. The library is created there.
Import with: open -g -a "Final Cut Pro" qa.fcpxml   (no dialog appears when the XML is valid)
Importing again adds a second event and projects, so give a new prefix each time.

The projects: "<prefix> 2997DF" (29.97 drop-frame) and "<prefix> 2398" (23.976), both starting at 01:00:00:00.
The prefix is "QA" unless given. Each has a mono voice, the same voice in two matching channels, on the left only,
and out of phase, a quiet, a loud and a soft voice, room noise, a clip with a quiet half and a loud half, a 46-second take with six sentences at very
different levels, stereo music underneath, a one-second piece of that music, and a voice-over that is a sound file with no picture.
"""
import sys
from urllib.parse import quote
root = sys.argv[1]            # folder on the Mac that runs Final Cut, holding media/ and the scratch library
library = sys.argv[2]         # scratch library name, without extension
prefix = sys.argv[3] if len(sys.argv) > 3 else "QA"
def url(path): return "file://" + quote(path)
clips = [("mono", 1, 180, ""), ("dual", 2, 180, ""), ("left", 2, 180, ""), ("anti", 2, 180, ""), ("quiet", 2, 180, ""),
         ("loud", 2, 180, ""), ("noise", 2, 180, ""), ("soft", 2, 180, ""), ("uneven", 2, 216, ""), ("rides", 1, 1380, ""), ("trimmed", 1, 900, "")]
# A clip that starts partway into another clip's media: name -> (media of, first frame at 29.97).
cut_from = {"trimmed": ("rides", 300)}
long_media = {"rides": 1440}   # frames of media at 29.97 for clips longer than the usual eight seconds
projects = [  # name, tag, timebase, media frames, sequence format, timecode format, start frame count
    (f"{prefix} 2997DF", "2997", 30000, 240, "FFVideoFormat1080p2997", "DF", 107892),
    (f"{prefix} 2398", "2398", 24000, 192, "FFVideoFormat1080p2398", "NDF", 86400),
]
out = ['<?xml version="1.0" encoding="UTF-8"?>', '<!DOCTYPE fcpxml>', '<fcpxml version="1.10">',
       '  <import-options>', f'    <option key="library location" value="{url(root + "/" + library + ".fcpbundle")}" />', '  </import-options>', '  <resources>']
body = []
for index, (name, tag, base, media_frames, fmt, tc, start_frames) in enumerate(projects):
    t = lambda frames: f"{frames * 1001}/{base}s"
    seq, med = f"r{index * 2 + 1}", f"r{index * 2 + 2}"
    out.append(f'    <format id="{seq}" name="{fmt}" frameDuration="1001/{base}s" width="1920" height="1080" colorSpace="1-1-1 (Rec. 709)" />')
    out.append(f'    <format id="{med}" frameDuration="1001/{base}s" width="640" height="360" colorSpace="1-1-1 (Rec. 709)" />')
    for clip, channels, _, _ in clips:
        if clip in cut_from: continue
        length = round(long_media[clip] * base / 30000) if clip in long_media else media_frames
        out.append(f'    <asset id="a{tag}{clip}" name="QA {clip} {tag}" start="0s" duration="{t(length)}" hasAudio="1" hasVideo="1" format="{med}" audioSources="1" audioChannels="{channels}" audioRate="48000"><media-rep kind="original-media" src="{url(f"{root}/media/qa{tag}-{clip}.mov")}" /></asset>')
    scale = base / 30000
    total = sum(round(frames * scale) for _, _, frames, _ in clips)
    out.append(f'    <asset id="a{tag}music" name="QA music {tag}" start="0s" duration="70s" hasAudio="1" audioSources="1" audioChannels="2" audioRate="48000"><media-rep kind="original-media" src="{url(f"{root}/media/qa-music.wav")}" /></asset>')
    out.append(f'    <asset id="a{tag}narration" name="QA narration {tag}" start="0s" duration="20s" hasAudio="1" audioSources="1" audioChannels="1" audioRate="48000"><media-rep kind="original-media" src="{url(f"{root}/media/qa-narration.wav")}" /></asset>')
    body.append(f'    <project name="{name}">')
    body.append(f'      <sequence format="{seq}" duration="{t(total)}" tcStart="{t(start_frames)}" tcFormat="{tc}">')
    body.append('        <spine>')
    position = start_frames
    for number, (clip, channels, frames, extra) in enumerate(clips):
        frames = round(frames * scale)
        inner = extra
        if number == 0:
            # Music under most of the project, stopping before the last two clips.
            inner += f'<asset-clip ref="a{tag}music" lane="-1" offset="0s" start="0s" duration="{t(round(1200 * scale))}" name="QA music {tag}"/>'
        if number == 2:
            # A voice-over as a sound file: about eighteen seconds of talking with pauses.
            inner += f'<asset-clip ref="a{tag}narration" lane="-2" offset="0s" start="0s" duration="{t(round(510 * scale))}" name="QA narration {tag}"/>'
        if number == 8:
            # One second cut from later in the same music file, under the clip with a quiet half and a loud half:
            # a clip to even out that has another clip connected to it.
            inner += f'<asset-clip ref="a{tag}music" lane="-1" offset="{t(round(60 * scale))}" start="{t(round(1500 * scale))}" duration="{t(round(30 * scale))}" name="QA music {tag}"/>'
        source, first = cut_from.get(clip, (clip, 0))
        body.append(f'          <asset-clip ref="a{tag}{source}" offset="{t(position)}" start="{t(round(first * scale))}" duration="{t(frames)}" name="QA {clip} {tag}">{inner}</asset-clip>')
        position += frames
    body += ['        </spine>', '      </sequence>', '    </project>']
out += ['  </resources>', f'  <event name="Toolkit {prefix}">'] + body + ['  </event>', '</fcpxml>']
print("\n".join(out))
