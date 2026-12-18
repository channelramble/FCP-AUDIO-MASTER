#!/usr/bin/env python3
"""Works out, per clip, the Loudness Amount that brings its speech to the level Final Cut's Loudness tops out at.
Reads the calibration measurements (level in -> level out at each Amount) and the clip levels of a saved timeline.
Usage: recipe.py <levels.tsv> <cal-measured.tsv> <out recipe.tsv> [target] [overrides.tsv]"""
import csv, sys, math
levels, cal, out = sys.argv[1], sys.argv[2], sys.argv[3]
TARGET = float(sys.argv[4]) if len(sys.argv) > 4 else -7.2   # peak out, on the meter of a one-channel clip at volume 0
NOISE = -24.0     # the background of a clip is not brought up past this, measured like the louder moments, as it plays
CREST = 11.5      # how far a voice's peaks stand above its louder moments, measured per channel
# The curve: a steady tone's level in the file -> its level on the meter (one-channel file), at Uniformity 100.
curve = {}
for r in csv.DictReader(open(cal), delimiter='\t'):
    if 'step' in r['name'] and r['uniformity'] == '100':
        curve.setdefault(int(r['amount']), {})[int(r['level in'])] = float(r['loud'])
amounts = sorted(curve)
def at(amount, level):
    """Level out for a level in at one of the measured amounts."""
    table = curve[amount]; xs = sorted(table)
    if level <= xs[0]: return table[xs[0]] + (level - xs[0])
    if level >= xs[-1]: return table[xs[-1]]
    for a, b in zip(xs, xs[1:]):
        if a <= level <= b: return table[a] + (table[b] - table[a]) * (level - a) / (b - a)
def predict(level, amount):
    amount = max(0, min(100, amount))
    for a, b in zip(amounts, amounts[1:]):
        if a <= amount <= b:
            return at(a, level) + (at(b, level) - at(a, level)) * (amount - a) / (b - a)
def amount_for(level, target):
    for amount in range(0, 101):
        if predict(level, amount) >= target: return amount
    return 100
def tc(frame, rate=60):
    frame = int(frame); return "%02d:%02d:%02d:%02d" % (frame // (3600 * rate), frame // (60 * rate) % 60, frame // rate % 60, frame % rate)
if __name__ == '__main__':
    rows = list(csv.DictReader(open(levels), delimiter='\t'))
    # A recording's own background: the middle floor of the clips cut from it. A clip with no pause in it has no floor of its own.
    import statistics, collections
    floors = collections.defaultdict(list)
    for r in rows:
        if r['floor'] and r['row'] == 'main' and float(r['loud']) > -50: floors[r['name']].append(float(r['floor']))
    over = {}
    if len(sys.argv) > 5:
        for r in csv.DictReader(open(sys.argv[5]), delimiter='\t'): over[r['number']] = r
    fields = ['number', 'start', 'timecode', 'frames', 'name', 'channels', 'treat', 'why', 'loud', 'floor', 'trimmed', 'level used', 'peak in', 'amount', 'uniformity', 'volume', 'gain', 'predicted peak', 'old volume', 'old gain', 'old loudness', 'media start', 'media seconds', 'path']
    w = csv.DictWriter(open(out, 'w'), fieldnames=fields, delimiter='\t', lineterminator='\n')
    w.writeheader()
    for r in rows:
        o = {k: r.get(k, '') for k in ('number', 'start', 'frames', 'name', 'channels', 'loud', 'floor', 'trimmed', 'media start', 'media seconds', 'path')}
        o['timecode'] = tc(r['start']); o['old volume'] = r['volume']; o['old gain'] = r['gain']; o['old loudness'] = r['loudness']
        why = ''
        if r['row'] != 'main': why = 'not in the main storyline'
        elif 'retimed' in r['flags']: why = 'speed change'
        elif not r['loud']: why = 'no sound'
        elif float(r['volume']) < -90: why = 'muted'
        elif float(r['loud']) < -50: why = 'silent'
        elif float(r['loud']) - float(r['floor']) < 6 and float(r['frames']) > 60: why = 'steady sound, not speech'
        if why:
            o['treat'] = '0'; o['why'] = why; w.writerow(o); continue
        loud = float(r['loud'])
        # The quietest real stretch of speech decides, so the lows come up too, but no more than 8 dB under the clip's level.
        parts = []
        for piece in r['stretches'].split():
            span, level = piece.rsplit(':', 1); a, b = span.split('-')
            if float(b) - float(a) >= 1.0: parts.append(float(level))
        used = max(min(parts + [loud]), loud - 8)
        channels = int(r['channels'] or 2)
        # Level per channel in the file: a two-channel clip's loudness adds both sides, a one-channel clip plays 3 dB under its file.
        per_channel = used - 3.01 if channels >= 2 else used + 3.01
        peak = per_channel + CREST
        amount = amount_for(peak, TARGET)
        # Loudness tops out near -5.0 on the meters for two channels at volume -5 (measured), and 6 dB lower for one channel.
        volume = -4 if channels >= 2 else 1
        played = (6.02 if channels >= 2 else 0) + volume
        # Hold the amount back where it would lift the background too far. As a steady tone, the background per channel
        # stands at the floor (two channels) or 6 dB above it (one channel).
        background = min(float(r['floor']), statistics.median(floors[r['name']])) + (0 if channels >= 2 else 6.02)
        wanted = amount
        while amount > 0 and predict(background, amount) + played > NOISE: amount -= 1
        o['why'] = '' if amount == wanted else 'held back for its background, wanted %d' % wanted
        o.update({'treat': '1', 'level used': '%.1f' % used, 'peak in': '%.1f' % peak, 'amount': amount, 'uniformity': 100, 'volume': volume, 'gain': '0' if r['gain'] else '',
                  'predicted peak': '%.1f' % (predict(peak, amount) + (6.02 if channels >= 2 else 0) + volume)})
        if r['number'] in over:
            for key in ('amount', 'volume'):
                if over[r['number']].get(key): o[key] = over[r['number']][key]
        w.writerow(o)
