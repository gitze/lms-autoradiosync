#!/usr/bin/env python3
"""home-report.py <dir> <tag>: one line per event of home.py.

offsets: the plugin's averaged offset per player (settings page) at the last reading before the next event;
sync: seconds from the event until every relayed player reads under 20 ms (or reference/direct) and stays so;
corr: corrections the plugin made meanwhile; gaps: per player, wall time its play time fell behind (> 0.3 s).
"""
import re, sys
from collections import defaultdict

d, tag = sys.argv[1], sys.argv[2]
NAMES = {'4-LineEcho': 'E1', '3-XanderEcho': 'E2', '5-Schlafzimmer': 'P', '1-Wohnzimmer': 'B1', 'DENON': 'B2'}


def secs(ts):
	h, m, s = ts.split(':')
	return int(h) * 3600 + int(m) * 60 + float(s)


events = []
for line in open(f'{d}/{tag}.events'):
	ts, text = line.rstrip('\n').split(' ', 1)
	if not text.startswith(('saved', 'restored')):
		events.append((secs(ts), ts[:8], text))

page = []    # (t, {key: (state, offset ms or None, corrections)})
for line in open(f'{d}/{tag}.page'):
	ts, rest = line.rstrip('\n').split(' ', 1)
	row = {}
	for part in rest.split(' | '):
		if '=' not in part:
			continue
		name, what = part.split('=', 1)
		k = NAMES.get(name, name)
		m = re.search(r'([+-]?\d+) ms', what)
		c = re.search(r'\(\D*?(\d+)\)', what)
		row[k] = ('ms' if m else what.split(' (')[0].strip(), int(m.group(1)) if m else None, int(c.group(1)) if c else 0)
	page.append((secs(ts), row))

times = []    # (t, {key: (mode, time)})
for line in open(f'{d}/{tag}.time'):
	ts, rest = line.rstrip('\n').split(' ', 1)
	row = {}
	for part in rest.split():
		k, v = part.split('=')
		if ':' in v:
			mode, t = v.rsplit(':', 1)
			row[k] = (mode, float(t))
	times.append((secs(ts), row))


def gaps(a, b):
	"""per player: stretches in [a, b) where the play time did not keep up with the wall clock"""
	out = defaultdict(list)
	run = defaultdict(float)
	prev = None
	for t, row in times:
		if t < a - 1 or t > b:
			prev = (t, row) if t <= b else prev
			continue
		if prev:
			dw = t - prev[0]
			for k, (mode, x) in row.items():
				if k not in prev[1] or mode != 'play' or prev[1][k][0] != 'play':
					continue
				x0 = prev[1][k][1]
				lost = dw - (x - x0) if x >= x0 else dw - x
				if lost > 0.15:
					run[k] += lost
				elif run[k]:
					if run[k] > 0.3:
						out[k].append(run[k])
					run[k] = 0.0
		prev = (t, row)
	for k, v in run.items():
		if v > 0.3:
			out[k].append(v)
	return out


def ok(row):
	rel = [v for v in row.values() if v[0] in ('ms', 'reference', 'measuring')]
	return len(rel) >= 2 and all(v[0] == 'reference' or (v[0] == 'ms' and abs(v[1]) < 20) for v in rel)


for i, (t, ts, text) in enumerate(events):
	end = events[i + 1][0] if i + 1 < len(events) else t + 60
	span = [(pt, row) for pt, row in page if t <= pt < end]
	if text.startswith(('===', 'restore', 'done')):
		print(f'{ts} {text}')
		continue
	last = span[-1][1] if span else {}
	offs = ' '.join(f"{k}={'ref' if v[0] == 'reference' else ('%+d' % v[1] if v[1] is not None else v[0])}" for k, v in sorted(last.items()))
	sync = '-'
	for j, (pt, row) in enumerate(span):
		if all(ok(r) for _, r in span[j:]) and span[j:]:
			sync = '%.0f s' % (pt - t)
			break
	first = span[0][1] if span else {}
	corr = ' '.join(f'{k}+{v[2] - first.get(k, (0, 0, 0))[2]}' for k, v in sorted(last.items()) if v[2] > first.get(k, (0, 0, 0))[2])
	g = gaps(t, end)
	gtext = ' '.join(f"{k}:{','.join('%.1f' % x for x in v)}" for k, v in sorted(g.items()))
	print(f'{ts} {text[:34]:34} | {offs or "-"} | sync {sync} | corr {corr or "-"} | gaps {gtext or "-"}')
