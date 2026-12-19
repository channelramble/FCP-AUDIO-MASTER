# Echo: what was measured (2026-12-19)

The measure (`EchoMeter`, `Tools/Echo.swift`): the level between 300 and 4000 Hz every hundredth of a second; a phrase
ending is loud speech followed by 0.35 s that stays 12 dB under it; the figure is the middle level 100 ms after the
ending, against the level of the phrase. Also read at 150 and 200 ms.

All the recordings of a footage folder together, one row per folder of the user's (names left out):

| Recorded where | Endings | 100 ms | 150 ms | 200 ms | Verdict |
|---|---|---|---|---|---|
| Old room, 11 folders over two months | 16 to 1772 | -35 to -42 | -40 to -50 | -41 to -57 | dry |
| New room, first days | 17 | -31.1 | -35.4 | -45.2 | echo, 55 |
| New room | 19 | -27.6 | -33.4 | -41.7 | echo, 70 |
| A day in shops, handheld | 591 | -28.5 | -29.6 | -30.9 | background |
| Walking through a flat, handheld | 194 | -26.6 | -29.2 | -30.3 | background |
| Outdoors, handheld | 6 | -27.8 | -29.4 | -30.7 | background |

Two things hold the level up after a phrase. A room's echo: the level is high at 100 ms and goes on falling, 14 dB more
by 200 ms. Steady background sound: the level stops where the background is and stays, 2 to 5 dB more by 200 ms. Only
the first is what the command is for (`EchoPlanner.steady`).

The new room's recordings run through the system's Sound Isolation audio unit off line (the same unit Final Cut's
Voice Isolation uses; a mix of treated and untreated sound):

| Mix | 100 ms | 150 ms | 200 ms |
|---|---|---|---|
| untreated | -28.1 | -33.5 | -42.4 |
| 50 | -32.5 | -40.1 | -48.8 |
| 75 | -37.0 | -44.4 | -53.3 |
| 100 | -47.4 | -57.5 | -63.9 |

So 75 brings the new room to the old one's figures, and what a mix takes off is close to what it leaves of the
untreated sound: 6 dB at 50, 12 dB at 75. At 100 the voice is cut off between words. The high-quality voice model of
the unit took less of the room away than the standard one (-35 against -41 at 300 ms on one recording). The loud parts
of the speech come out about 1 dB lower at 75.

Not measured yet: the same through Final Cut itself (an export), and what Loudness after it does to the tail.
