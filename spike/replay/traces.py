#!/usr/bin/env python3
"""traces.py <server.log>: reading errors of the home TECHO5 players (ms against 4-LineEcho) for replay.pl.

raw.txt:   2026-12-19 20:40-20:47, 1-WohnzimmerEcho's play points as logged (DEBUG), one per second, uncorrected.
night.txt: 2026-12-20 00:00-08:00, 2-KücheEcho and Echo dot5b. Only the corrections were logged. squeezelite lands them to
           the frame, so the sum of a player's corrections is the error level it was corrected to; a level begins 8 s
           (the 8 readings) before its correction. Steps under 10 ms were never logged: the trace is too quiet, not too loud.
"""
import re, sys

def sec(s): h, m, x = s.split(':'); return int(h) * 3600 + int(m) * 60 + float(x)

pos, raw, lev = {}, [], {'2-KücheEcho': [], 'Echo dot5b': []}
for l in open(sys.argv[1], errors='replace'):
    m = re.match(r'\[26-12-19 (20:4[0-6]\S+)\] \S+ \(\d+\) (\S+) pp: .* -> pos=(\S+)', l)
    if m:
        pos[m[2]] = (sec(m[1]), float(m[3]))
        if len(pos) == 2:
            (ta, a), (tb, b) = pos['1-WohnzimmerEcho'], pos['4-LineEcho']
            if abs(ta - tb) < .3: raw.append((a - b - (ta - tb)) * 1000); pos = {}
    m = re.match(r'\[26-12-20 (0[0-7]:\S+)\] .*\) (.+) is ([+-]\d+) ms vs 4-LineEcho: (skip|pause)', l)
    if m and m[2] in lev and abs(int(m[3])) < 40: 
        d = int(m[3]); lev[m[2]].append((sec(m[1]) - 8, d if abs(d) != 10 else d * 1.025))    # logged 10 is 10.0 ... 10.5: under 10 there was none

open('raw.txt', 'w').writelines(f'{x:.1f}\n' for x in raw)
net = {p: sum(d for _, d in v) for p, v in lev.items()}    # the players' clocks drift apart (1-4 ppm): real, not an error
base = sorted(raw)[len(raw) // 2]
jit = [x - base for x in raw if abs(x - base) < 6]
with open('night.txt', 'w') as f:
    at = {p: 0 for p in lev}; e = {p: 0 for p in lev}
    for t in range(8 * 3600):
        for p in lev:
            while at[p] < len(lev[p]) and lev[p][at[p]][0] <= t: e[p] += lev[p][at[p]][1]; at[p] += 1
        f.write(' '.join(f"{e[p] - net[p] * t / 28800 + jit[(t * (7 + k) + k) % len(jit)]:.1f}" for k, p in enumerate(lev)) + '\n')
    print(len(raw), 'raw;', {p: (len(v), 'net', round(net[p])) for p, v in lev.items()})
