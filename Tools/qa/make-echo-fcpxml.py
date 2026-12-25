#!/usr/bin/env python3
"""Writes an FCPXML for a scratch project that plays the same sound files several times over, each time with another
setting of Voice Isolation and Loudness, and a list of where each pass is, for measuring an export with Tools/Echo.swift.

Usage: make-echo-fcpxml.py <library folder> <library> <project> <listing.tsv> <file.wav:seconds:channels> …
The files must not sit inside another library's bundle. Every time is in whole frames of a 60 fps timeline."""
import sys
from urllib.parse import quote
root, library, project, listing = sys.argv[1:5]
files = [a.rsplit(':', 2) for a in sys.argv[5:]]
# (Voice Isolation Amount or None, Loudness Amount or None)
PASSES = [(None, None), (25, None), (45, None), (70, None), (None, 30), (45, 30)]
def url(path): return "file://" + quote(path)
def t(frames): return f"{int(frames) * 100}/6000s"
out = ['<?xml version="1.0" encoding="UTF-8"?>', '<!DOCTYPE fcpxml>', '<fcpxml version="1.11">',
       '  <import-options>', f'    <option key="library location" value="{url(root + "/" + library + ".fcpbundle")}" />', '  </import-options>', '  <resources>',
       '    <format id="r1" name="FFVideoFormat720p60" frameDuration="100/6000s" width="1280" height="720" colorSpace="1-1-1 (Rec. 709)" />']
assets = []
for number, (path, seconds, channels) in enumerate(files, 1):
    frames = int(float(seconds) * 60)
    name = path.rsplit('/', 1)[-1].rsplit('.', 1)[0]
    assets.append((f"a{number}", name, frames, channels))
    out.append(f'    <asset id="a{number}" name="{name}" start="0s" duration="{t(frames)}" hasAudio="1" audioSources="1" audioChannels="{channels}" audioRate="48000"><media-rep kind="original-media" src="{url(path)}" /></asset>')
spine, lines, position = [], ["pass\tisolation\tloudness\tname\tstart\tseconds"], 0
for number, (isolation, loudness) in enumerate(PASSES, 1):
    for identifier, name, frames, channels in assets:
        source = "1, 2" if channels == '2' else "1"
        inner = ''
        if loudness is not None: inner += f'<adjust-loudness amount="{loudness}" uniformity="100"/>'
        if isolation is not None: inner += f'<adjust-voiceIsolation amount="{isolation}"/>'
        if inner: inner = f'<audio-channel-source srcCh="{source}">{inner}</audio-channel-source>'
        spine.append(f'          <asset-clip ref="{identifier}" offset="{t(position)}" start="0s" duration="{t(frames)}" name="{number} {name}">{inner}</asset-clip>')
        lines.append(f'{number}\t{isolation if isolation is not None else "off"}\t{loudness if loudness is not None else "off"}\t{name}\t{position / 60:.4f}\t{frames / 60:.4f}')
        position += frames
out += ['  </resources>', f'  <event name="Toolkit {project}">', f'    <project name="{project}">',
        f'      <sequence format="r1" duration="{t(position)}" tcStart="0s" tcFormat="NDF">', '        <spine>'] + spine + ['        </spine>', '      </sequence>', '    </project>', '  </event>', '</fcpxml>']
open(listing, 'w').write("\n".join(lines) + "\n")
print("\n".join(out))
