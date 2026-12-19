# Echo: what was measured (2026-12-19)

The measure (`EchoMeter`, `Tools/Echo.swift`): the level between 300 and 4000 Hz every hundredth of a second; a phrase
ending is loud speech followed by 0.35 s that stays 12 dB under it; the figures are the middle level 100, 150 and
200 ms after the ending, against the level of the phrase. The command goes by the 150 ms figure (the reason is under
"Through Final Cut itself").

## The user's recordings

All the recordings of a footage folder together, one row per kind of place (names left out):

| Recorded where | Endings | 100 ms | 150 ms | 200 ms | Verdict |
|---|---|---|---|---|---|
| Old room, 14 folders over two months | 16 to 1772 | -34 to -42 | -41 to -50 | -46 to -57 | dry |
| New room, first days | 17 | -31.1 | -35.4 | -45.2 | echo, 60 |
| New room | 19 | -27.6 | -33.4 | -41.7 | echo, 70 |
| A day in shops, handheld | 591 | -28.5 | -29.6 | -30.9 | background |
| The same, second batch | 130 | -36.1 | -38.5 | -40.8 | background |
| Someone else's place, two people | 1679 | -35.3 | -40.3 | -41.3 | background |
| Walking through a flat, handheld | 194 | -26.6 | -29.2 | -30.3 | background |
| Outdoors, handheld | 6 | -27.8 | -29.4 | -30.7 | background |

Two things hold the level up after a phrase. A room's echo: the level is high at 100 ms and goes on falling, 14 dB more
by 200 ms. Steady background sound: the level stops where the background is and stays, 2 to 6 dB more by 200 ms. Only
the first is what the command is for (`EchoPlanner.steady`). A finished export with music under the talk reads as
background too.

## The audio unit, off line

The new room's recordings run through the system's Sound Isolation audio unit (`kAudioUnitSubType_AUSoundIsolation`,
the unit behind Final Cut's Voice Isolation; a mix of treated and untreated sound), standard voice model:

| Mix | 100 ms | 150 ms | 200 ms |
|---|---|---|---|
| untreated | -28.1 | -33.5 | -42.4 |
| 50 | -32.5 | -40.1 | -48.8 |
| 75 | -37.0 | -44.4 | -53.3 |
| 100 | -47.4 | -57.5 | -63.9 |

At 100 the voice is cut off between words. The unit's high-quality voice model took less of the room away than the
standard one (-35 against -41 at 300 ms on one recording).

## Through Final Cut itself

Final Cut does less with the same unit, and its Amount is not the unit's mix.

**Amount against mix** (probe `isomap`: move the slider, copy the clip, read the stored "Wet/Dry Mix"):

| Amount shown | 0 | 5 | 10 | 20 | 30 | 40 | 50 | 60 | 70 | 80 | 90 | 100 |
|---|---|---|---|---|---|---|---|---|---|---|---|---|
| Mix stored | 0 | 5 | 16.95 | 41.95 | 56.58 | 66.95 | 75 | 81.58 | 87.14 | 91.95 | 96.20 | 100 |

Every doubling of the Amount adds 25 to the mix (mix = 75 + 25 log2(Amount / 50)), and under about 8 the two are the
same number. `MixTimeline.isolationMix(amount:)` and `.isolationAmount(mix:)`.

**What each Amount does** (scratch project "Echo check", `Tools/qa/make-echo-fcpxml.py`: the new room's seven
recordings played six times over with different settings, exported, and read at the same 15 phrase endings each time;
dB against the phrase):

| Pass | 50 ms | 100 ms | 150 ms | 200 ms | 300 ms |
|---|---|---|---|---|---|
| untreated | -18.1 | -27.6 | -34.7 | -44.6 | -58.4 |
| Voice Isolation 25 | -19.2 | -30.4 | -38.2 | -49.0 | -62.0 |
| Voice Isolation 45 | -19.7 | -31.6 | -41.5 | -51.9 | -65.7 |
| Voice Isolation 70 | -20.1 | -32.5 | -44.2 | -53.6 | -68.7 |
| Loudness 30, Uniformity 100 | -18.0 | -26.4 | -33.2 | -43.1 | -56.0 |
| Voice Isolation 45 and that Loudness | -19.5 | -30.8 | -40.5 | -50.4 | -63.0 |

- The first tenth of a second hardly moves, whatever the Amount: 5 dB at 70. Those are the room's first reflections.
  The tail after them does move: 3.5 dB at 25, 6.8 at 45, 9.5 at 70, read at 150 ms. That is 13.3 dB for every
  tenfold of the Amount (`EchoPlanner.gain`), and it is why the command reads the room at 150 ms and not at 100.
- At 70 the new room's tail is where the old room's echoey edge was (-44 at 150 ms), not at its middle (-47). Final
  Cut's Voice Isolation cannot make the new room measure like the old one. Whether 70 sounds right or too processed
  is for the user's ears: copies of their project at 25, 45 and 70 were made for that.
- Less than the off-line unit at the same mix: off line a mix of 75 took 11 dB off at 150 ms, Final Cut at Amount 50,
  the same mix, about 7. Final Cut probably uses the unit's high-quality voice model.
- The speech itself keeps its level: the loud parts read the same in every pass, to a tenth of a dB. A balance made
  before Voice Isolation stands.
- Loudness at Amount 30 lifts the tail by 1.5 dB. Small beside what Voice Isolation takes off, and the same in both
  rooms.
- Read with each pass's own phrase endings, as the command would, the passes are not comparable: Voice Isolation
  uncovers more endings (13 untreated, 23 at 45), and the extra ones are less clean. Compare at the same endings.
