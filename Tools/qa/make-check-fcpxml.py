#!/usr/bin/env python3
"""Writes an FCPXML that plays a recipe's clips with the recipe's Loudness and volume, in a scratch library,
and a list of where each clip is, for measuring an export. Every time is given in whole frames, and a movie file is declared with its picture: declared as sound only, or with a start between two frames, Final Cut dropped every clip without a word. Usage: check-fcpxml.py <recipe.tsv> <folder> <library> <project> <list.tsv> [folder of extracted WAV files] > x.fcpxml"""
import csv, sys
from urllib.parse import quote
recipe, root, library, project, listing = sys.argv[1:6]
rows = [r for r in csv.DictReader(open(recipe), delimiter='\t') if r['path'] and r['frames']]
# Final Cut will not use a file that sits inside another library's bundle, and drops such clips without a word.
# So the sound of each movie is extracted to a WAV file in a folder of its own first (afconvert), and named here.
import os
sounds = sys.argv[6] if len(sys.argv) > 6 else None
if sounds:
    for r in rows:
        if r['path'].lower().endswith('.mov'): r['path'] = sounds + '/' + os.path.splitext(os.path.basename(r['path']))[0] + '.wav'
def url(path): return "file://" + quote(path)
def t(frames): return f"{int(frames) * 100}/6000s"
assets = {}
for r in rows:
    if r['path'] not in assets: assets[r['path']] = (f"a{len(assets) + 1}", r['name'], float(r['media seconds']), r['channels'] or '2')
out = ['<?xml version="1.0" encoding="UTF-8"?>', '<!DOCTYPE fcpxml>', '<fcpxml version="1.10">',
       '  <import-options>', f'    <option key="library location" value="{url(root + "/" + library + ".fcpbundle")}" />', '  </import-options>', '  <resources>',
       '    <format id="r1" name="FFVideoFormat720p60" frameDuration="100/6000s" width="1280" height="720" colorSpace="1-1-1 (Rec. 709)" />',
       '    <format id="r2" frameDuration="100/6000s" width="3840" height="2160" colorSpace="1-1-1 (Rec. 709)" />']
for path, (identifier, name, seconds, channels) in assets.items():
    video = '' if path.lower().endswith(('.mp3', '.wav', '.m4a', '.aif', '.aiff', '.flac')) else ' hasVideo="1" format="r2"'
    out.append(f'    <asset id="{identifier}" name="{name}" start="0s" duration="{t(int(seconds * 60))}" hasAudio="1"{video} audioSources="1" audioChannels="{channels}" audioRate="48000"><media-rep kind="original-media" src="{url(path)}" /></asset>')
body = [f'    <project name="{project}">']
main = [r for r in rows if True]
position = 0
spine = []
lines = ["name\tstart\tseconds\tnumber\tamount\tvolume\ttreat"]
for r in rows:
    if r['treat'] != '1' and ((r.get('why') or '').startswith('not in') or float(r['media start']) > float(r['media seconds'])): continue
    frames = int(r['frames'])
    identifier, name, seconds, channels = assets[r['path']]
    source = "1, 2" if channels == '2' else "1"
    inner = ''
    if r['treat'] == '1':
        inner = f'<audio-channel-source srcCh="{source}"><adjust-loudness amount="{r["amount"]}" uniformity="{r["uniformity"]}"/><adjust-volume amount="{r["volume"]}dB"/></audio-channel-source>'
    elif r['old volume'] and float(r['old volume']) != 0:
        inner = f'<audio-channel-source srcCh="{source}"><adjust-volume amount="{max(-96.0, float(r["old volume"])):g}dB"/></audio-channel-source>'
    spine.append(f'          <asset-clip ref="{identifier}" offset="{t(position)}" start="{t(round(float(r["media start"]) * 60))}" duration="{t(frames)}" name="{r["number"]} {name}">{inner}</asset-clip>')
    lines.append(f'{r["number"]} {name}\t{position / 60:.4f}\t{frames / 60:.4f}\t{r["number"]}\t{r["amount"]}\t{r["volume"]}\t{r["treat"]}')
    position += frames
body += [f'      <sequence format="r1" duration="{t(position)}" tcStart="0s" tcFormat="NDF">', '        <spine>'] + spine + ['        </spine>', '      </sequence>', '    </project>']
out += ['  </resources>', f'  <event name="Toolkit {project}">'] + body + ['  </event>', '</fcpxml>']
open(listing, 'w').write("\n".join(lines) + "\n")
print("\n".join(out))
