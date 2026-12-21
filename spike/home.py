#!/usr/bin/env python3
"""home.py <lyrion url> <tag> [rounds]: the #18 listening test on real players, run from a machine at home.

Saves each test player's power, volume and playlist, runs it at volume 0, plays the cases, puts everything back.
No audio capture: offsets and corrections come from the plugin's settings page (averaged offset per player,
read every second), gaps from each player's play time in `status` (read every 0.5 s: wall time that passed
without the play time moving on). Output (UTC): out/<tag>.events, out/<tag>.page, out/<tag>.time; home-report.py
turns them into a table. Refuses to run outside 09:00-22:00 local time (people sleep there).
"""
import json, re, sys, threading, time, urllib.request
from datetime import datetime
from zoneinfo import ZoneInfo

BASE, TAG = sys.argv[1].rstrip('/'), sys.argv[2]
ROUNDS = int(sys.argv[3]) if len(sys.argv) > 3 else 1
SWISS = 'http://opml.radiotime.com/Tune.ashx?id=s25582&formats=aac,ogg,mp3&partnerId=15'
SRF3 = 'http://stream.srg-ssr.ch/srgssr/srf3/mp3/128'
XMAS = 'https://christmas-high.rautemusik.fm/?ref=tunein'
NAMES = {'E1': '4-LineEcho', 'E2': '3-XanderEcho', 'P': '5-Schlafzimmer', 'B1': '1-Wohnzimmer', 'B2': 'DENON'}
out = {k: open(f'out/{TAG}.{k}', 'a') for k in ('events', 'page', 'time')}
stop = threading.Event()


def now(): return datetime.utcnow().strftime('%H:%M:%S.%f')[:12]


def rpc(pid, *cmd):
	req = json.dumps({'id': 1, 'method': 'slim.request', 'params': [pid, [str(c) for c in cmd]]}).encode()
	with urllib.request.urlopen(urllib.request.Request(BASE + '/jsonrpc.js', req), timeout=10) as r:
		return json.load(r).get('result') or {}


def ev(text):
	print(now(), text, file=out['events'], flush=True)


def open_hours():
	h = datetime.now(ZoneInfo('Europe/Zurich')).hour
	return 9 <= h < 22


def ids():
	byname = {p['name']: p['playerid'] for p in rpc('', 'players', 0, 50)['players_loop']}
	return {k: byname[n] for k, n in NAMES.items()}


def save(pid):
	s = rpc(pid, 'status', 0, 500, 'tags:u')
	return {'power': int(s.get('power') or 0), 'volume': s.get('mixer volume'), 'mode': s.get('mode'),
		'index': int(s.get('playlist_cur_index') or 0), 'urls': [t.get('url') for t in s.get('playlist_loop') or []]}


def restore(pid, st):
	rpc(pid, 'stop')
	rpc(pid, 'playlist', 'clear')
	for u in st['urls']:
		rpc(pid, 'playlist', 'add', u)
	if st['mode'] == 'play' and st['urls']:
		rpc(pid, 'playlist', 'index', st['index'])    # starts it, at the entry URL (a station is fetched anew)
	if st['volume'] is not None:
		rpc(pid, 'mixer', 'volume', st['volume'])
	rpc(pid, 'power', st['power'])


def sample_page():
	while not stop.is_set():
		try:
			with urllib.request.urlopen(BASE + '/plugins/AutoRadioSync/settings.html', timeout=5) as r:
				html = r.read().decode('utf-8', 'replace')
			sect = html.split('Sync players')[0]
			rows = []
			for row in re.findall(r'<tr>\s*<td>(.*?)</td>\s*<td>(.*?)</td>\s*<td>(.*?)</td>\s*</tr>', sect, re.S):
				for name, what in re.findall(r'<div>([^<:]+):(.*?)</div>', row[2], re.S):
					rows.append(f"{name.strip()}={' '.join(what.split())}")
			print(now(), ' | '.join(rows) or '-', file=out['page'], flush=True)
		except Exception as e:
			print(now(), 'error', e, file=out['page'], flush=True)
		stop.wait(1.0)


def sample_time(pids):
	while not stop.is_set():
		line = []
		for k, pid in pids.items():
			try:
				s = rpc(pid, 'status', '-', 1)
				line.append(f"{k}={s.get('mode')}:{float(s.get('time') or 0):.2f}")
			except Exception:
				line.append(f'{k}=?')
		print(now(), ' '.join(line), file=out['time'], flush=True)
		stop.wait(0.5)


def wait(sec):
	time.sleep(sec)


def play(pid, k, url, sec=0):
	ev(f'{k} play {url}')
	rpc(pid, 'playlist', 'play', url)
	wait(sec)


def main():
	if not open_hours():
		sys.exit('not now: only 09:00-22:00 local time')
	P = ids()
	while any(rpc(pid, 'status', '-', 1).get('mode') == 'play' for pid in P.values()):    # someone listens: not now
		if not open_hours():
			sys.exit('a test player was playing until 22:00')
		ev('a test player is playing: waiting 10 min'); time.sleep(600)
	saved = {k: save(pid) for k, pid in P.items()}
	ev('saved ' + json.dumps(saved))
	for pid in P.values():
		rpc(pid, 'stop')
		rpc(pid, 'mixer', 'volume', 0)
		rpc(pid, 'power', 1)
	threading.Thread(target=sample_page, daemon=True).start()
	threading.Thread(target=sample_time, args=(P,), daemon=True).start()
	try:
		wait(40)    # a station of the save still closing
		for r in range(1, ROUNDS + 1):
			if not open_hours():
				ev('stopped: 22:00'); break
			ev(f'=== round {r}')
			play(P['E1'], 'E1', SWISS, 40)                                  # alone: direct (#50)
			play(P['E2'], 'E2', SWISS, 60)                                  # second: E1 handed over
			play(P['P'], 'P', SWISS, 60)                                    # the pCP joins
			ev('P pause 10 s'); rpc(P['P'], 'pause', 1); wait(10)
			ev('P resume'); rpc(P['P'], 'pause', 0); wait(45)
			ev('E2 pause 10 s'); rpc(P['E2'], 'pause', 1); wait(10)
			ev('E2 resume'); rpc(P['E2'], 'pause', 0); wait(45)
			ev('E2 power off 15 s'); rpc(P['E2'], 'power', 0); wait(15)
			ev('E2 power on'); rpc(P['E2'], 'power', 1); wait(5)
			if rpc(P['E2'], 'status', '-', 1).get('mode') != 'play':
				play(P['E2'], 'E2', SWISS)    # power on did not resume it
			wait(40)
			play(P['B1'], 'B1', SWISS, 60)                                  # bridge, timed start (#51)
			play(P['B2'], 'B2', SWISS, 60)
			ev('B1 stop 6 s'); rpc(P['B1'], 'stop'); wait(6)
			play(P['B1'], 'B1', SWISS, 50)
			ev('B2 pause 10 s'); rpc(P['B2'], 'pause', 1); wait(10)
			ev('B2 resume'); rpc(P['B2'], 'pause', 0); wait(50)
			for k in ('E1', 'E2', 'P', 'B1', 'B2'):                         # station change, one after the other
				play(P[k], k, SRF3, 5)
			wait(55)
			for k in ('E1', 'E2', 'P', 'B1', 'B2'):                         # and at once
				rpc(P[k], 'playlist', 'play', XMAS)
			ev('all play ' + XMAS); wait(60)
			for k in ('B2', 'B1', 'P', 'E2'):                               # leaving: E1 alone goes back to direct
				ev(f'{k} stop'); rpc(P[k], 'stop'); wait(10)
			wait(30)
			ev('E1 stop'); rpc(P['E1'], 'stop'); wait(35)
	finally:
		ev('restore')
		for k, pid in P.items():
			try:
				restore(pid, saved[k])
			except Exception as e:
				ev(f'restore {k} failed: {e}')
		ev('restored ' + json.dumps({k: save(pid) for k, pid in P.items()}))
		stop.set()
		ev('done')


if __name__ == '__main__':
	main()
