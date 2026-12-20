#!/usr/bin/env python3
"""core-preroll.py <one|two|pause> <url> <runs> [gap]: pre-roll playlist stops in Lyrion core (#47, #49).
Run with Lyrion alone (docker-compose.core.yml) and LMS_PORT set, e.g. via remote.sh.
  one:   spike1 plays <url>; 12 s later it must play the station (mode play, time moving).
  two:   spike1 starts <url>, spike2 the same URL [gap] s later (default 0: at the same moment);
         both must play the station 12 s later.
  pause: spike1 plays <url>, pauses 4.4-5.3 s in (last half second of the 5 s ad), resumes 1.5 s later;
         5 s later core must not say "play" while the play time stands still, nor play silence.
Prints one line per run and a count; times are UTC, for finding the run in server.log."""
import array, json, os, random, subprocess, sys, threading, time, urllib.request

URL = f"http://127.0.0.1:{os.environ.get('LMS_PORT', '9000')}/jsonrpc.js"
P1, P2 = "02:00:00:00:00:01", "02:00:00:00:00:02"


def lms(player, *cmd):
    body = json.dumps({"id": 1, "method": "slim.request", "params": [player, list(cmd)]}).encode()
    return json.load(urllib.request.urlopen(URL, body, timeout=10))["result"]


def state(player):
    s = lms(player, "status", "-", 1, "tags:u")
    return s.get("mode"), float(s.get("time") or 0), s.get("remoteMeta", {}).get("url") or ""


def plays(player):
    """'ok' when core says play and the play time moves, else what it looks like."""
    m1, t1, u = state(player)
    time.sleep(2)
    m2, t2, u = state(player)
    if m2 == "play" and t2 - t1 > 1:
        return "ok", f"{m2} t={t2:.1f} {u}"
    return ("stuck" if m2 == "play" else m2), f"{m2} t={t1:.1f}->{t2:.1f} {u}"


def audible():
    """Loudest sample of spike1 (left channel) in 2 s recorded from the players' sound card; 0 is silence."""
    raw = subprocess.run(["docker", "exec", f"{os.environ['COMPOSE_PROJECT_NAME']}-players-1", "timeout", "2", "parec",
                          "-d", "rec.monitor", "--format=s16le", "--rate=44100", "--channels=2", "--raw"],
                         capture_output=True).stdout
    return max(map(abs, array.array("h", raw[:len(raw) // 4 * 4])[0::2]), default=0)


def utc():
    return time.strftime("%H:%M:%S", time.gmtime())


mode, base, runs = sys.argv[1], sys.argv[2], int(sys.argv[3])
gap = float(sys.argv[4]) if len(sys.argv) > 4 else 0
for cat, lvl in [("player.source", "DEBUG"), ("formats.metadata", "DEBUG"), ("scan.scanner", "DEBUG"), ("player.streaming", "INFO")]:
    lms("", "debug", cat, lvl)
bad = 0
for i in range(1, runs + 1):
    for p in (P1, P2):
        lms(p, "stop")
    time.sleep(2)
    t0 = utc()
    url = f"{base}{'&' if '?' in base else '?'}run={time.time():.0f}"    # a new playlist each run: core keeps scanned ones
    if mode == "two":
        t = threading.Thread(target=lms, args=(P1, "playlist", "play", url))
        t.start()
        time.sleep(gap)
        lms(P2, "playlist", "play", url)
        t.join()
        time.sleep(12)
        res = [plays(P1), plays(P2)]
        fail = [r for r in res if r[0] != "ok"]
        line = " | ".join(r[1] for r in res)
    elif mode == "pause":
        lms(P1, "playlist", "play", url)
        d = random.uniform(4.4, 5.3)
        time.sleep(d)
        lms(P1, "pause", "1")
        time.sleep(1.5)
        lms(P1, "pause", "0")
        time.sleep(5)
        r = plays(P1)
        if r[0] == "ok" and audible() < 100:    # plays, but faded out to silence and never faded in
            r = ("silent", r[1])
        fail = [r] if r[0] != "ok" else []
        line = f"pause at {d:.2f} s: {r[1]}"
    else:
        lms(P1, "playlist", "play", url)
        time.sleep(12)
        r = plays(P1)
        fail = [r] if r[0] != "ok" else []
        line = r[1]
    bad += bool(fail)
    print(f"{i:3d} {t0} {'FAIL ' + fail[0][0] if fail else 'ok'}  {line}", flush=True)
for p in (P1, P2):
    lms(p, "stop")
print(f"{mode} {base}{f' gap {gap}' if gap else ''}: {bad} of {runs} failed")
