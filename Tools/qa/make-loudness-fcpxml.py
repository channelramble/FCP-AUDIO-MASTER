#!/usr/bin/env python3
"""Writes an FCPXML with one project that plays the same voice through Final Cut's Loudness enhancement at many
settings, and a list of what is where. Exporting that project and measuring the export against the list shows what
Amount and Uniformity do. Loudness cannot be measured any other way: it is Final Cut's own effect.

Usage: make-loudness-fcpxml.py <folder> <library name> <list.tsv> > loudness.fcpxml
<folder> is on the Mac that runs Final Cut and holds `media/` from make-loudness-media.sh. The library is created there.
Import with: open -g -a "Final Cut Pro" loudness.fcpxml

The project "Loudness check" runs at 30 frames a second and starts at zero. The list has one line per stretch to
measure: name, seconds from the start, seconds long, media file, seconds into the media, amount, uniformity
(both empty for a clip with Loudness off), and for the tone in steps the level of that step in the file.
"""
import sys
from urllib.parse import quote
root, library, listing = sys.argv[1], sys.argv[2], sys.argv[3]
def url(path): return "file://" + quote(path)
def t(frames): return f"{frames * 100}/3000s"
media = {  # name: (frames, channels)
    **{f"voice-m{level}": (180, 1) for level in (6, 12, 18, 24, 30, 36)},
    "voice-s18": (180, 2), "click-m18": (180, 1), "click-m30": (180, 1), "steps": (315, 1),
}
plan = []  # (media, amount, uniformity); None for Loudness off
voices = [f"voice-m{level}" for level in (6, 12, 18, 24, 30, 36)]
for name in voices + ["voice-s18", "click-m18", "click-m30", "steps"]: plan.append((name, None, None))
# Uniformity at 100, the setting the balancer uses, at every tenth of Amount.
for amount in range(0, 101, 10):
    for name in voices: plan.append((name, amount, 100))
for uniformity in (0, 50):
    for amount in (0, 50, 100):
        for name in ("voice-m12", "voice-m24", "voice-m36"): plan.append((name, amount, uniformity))
for amount in (0, 30, 60, 100):
    for name in ("click-m18", "click-m30"): plan.append((name, amount, 100))
for amount in (0, 50, 100): plan.append(("voice-s18", amount, 100))
for amount, uniformity in ((0, 100), (25, 100), (50, 100), (75, 100), (100, 100), (50, 0), (50, 50), (0, 0)): plan.append(("steps", amount, uniformity))

out = ['<?xml version="1.0" encoding="UTF-8"?>', '<!DOCTYPE fcpxml>', '<fcpxml version="1.10">',
       '  <import-options>', f'    <option key="library location" value="{url(root + "/" + library + ".fcpbundle")}" />', '  </import-options>', '  <resources>',
       '    <format id="r1" name="FFVideoFormat720p30" frameDuration="100/3000s" width="1280" height="720" colorSpace="1-1-1 (Rec. 709)" />',
       '    <format id="r2" frameDuration="100/3000s" width="640" height="360" colorSpace="1-1-1 (Rec. 709)" />']
for name, (frames, channels) in media.items():
    out.append(f'    <asset id="a-{name}" name="CAL {name}" start="0s" duration="{t(frames)}" hasAudio="1" hasVideo="1" format="r2" audioSources="1" audioChannels="{channels}" audioRate="48000"><media-rep kind="original-media" src="{url(f"{root}/media/cal-{name}.mov")}" /></asset>')
total = sum(media[name][0] for name, _, _ in plan)
body = ['    <project name="Loudness check">', f'      <sequence format="r1" duration="{t(total)}" tcStart="0s" tcFormat="NDF">', '        <spine>']
rows = ["name\tstart\tseconds\tmedia\tmedia start\tamount\tuniformity\tlevel in"]
position = 0
for name, amount, uniformity in plan:
    frames, channels = media[name]
    label = f"CAL {name}" + ("" if amount is None else f" a{amount} u{uniformity}")
    source = "1" if channels == 1 else "1, 2"
    inner = "" if amount is None else f'<audio-channel-source srcCh="{source}"><adjust-loudness amount="{amount}" uniformity="{uniformity}"/></audio-channel-source>'
    body.append(f'          <asset-clip ref="a-{name}" offset="{t(position)}" start="0s" duration="{t(frames)}" name="{label}">{inner}</asset-clip>')
    setting = ("", "") if amount is None else (str(amount), str(uniformity))
    if name == "steps":
        # One line per step, leaving out the first and last tenth of a second of each, where the level is moving.
        for step in range(21):
            rows.append(f"{label} step {step}\t{position / 30 + step * 0.5 + 0.1:.3f}\t0.300\tcal-steps.mov\t{step * 0.5 + 0.1:.3f}\t{setting[0]}\t{setting[1]}\t{-60 + 3 * step}")
    else:
        rows.append(f"{label}\t{position / 30:.3f}\t{frames / 30:.3f}\tcal-{name}.mov\t0.000\t{setting[0]}\t{setting[1]}\t")
    position += frames
body += ['        </spine>', '      </sequence>', '    </project>']
out += ['  </resources>', '  <event name="Toolkit Loudness">'] + body + ['  </event>', '</fcpxml>']
open(listing, "w").write("\n".join(rows) + "\n")
print("\n".join(out))
