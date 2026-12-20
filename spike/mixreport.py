#!/usr/bin/env python3
"""Per event of a mixed.sh run: offsets once settled, time until in sync, gaps, Lyrion's view, plugin log.

Usage: mixreport.py <dir> <tag> [server.log]   (dir holds <tag>.events, <tag>.track, <tag>.status; all UTC)
One line per event:
  time event | settled offsets (median of the last 5 readings before the next event, vs the track's reference)
  | in sync after (s; all playing players within 20 ms and staying so until the next event)
  | gaps (player:seconds, from the event to the next one) | Lyrion (mode/title of the recorded players) | plugin lines
"""
import json, re, statistics, sys
from datetime import datetime, timedelta

SYNC_MS = 20


def t(s, day):
    h, m, sec = s.split(":")
    return day + timedelta(hours=int(h), minutes=int(m), seconds=float(sec))


def load(d, tag, log):
    day = datetime(2000, 1, 1)
    evs = [(t(l[:12], day), l[13:].strip()) for l in open(f"{d}/{tag}.events") if l[:2].isdigit()]
    offs, gaps = [], []
    for l in open(f"{d}/{tag}.track"):
        f = l.split()
        if len(f) < 3 or not f[0][:2].isdigit():
            continue
        if f[1] == "off":
            vals = {}
            for kv in f[3:]:
                k, v = kv.split("=")
                vals[k] = None if v in "-?" else (float(v.split("/")[0]), float(v.split("/")[1]))
                if v == "?":
                    vals[k] = "?"
            offs.append((t(f[0], day), f[2], vals))
        elif f[1] == "gap":
            gaps.append((t(f[0], day), f[2], float(f[3])))
    status = []
    for l in open(f"{d}/{tag}.status"):
        ts, name, js = l.split(" ", 2)
        try:
            r = json.loads(js)["result"]
        except Exception:
            r = {}
        status.append((t(ts, day), name, r))
    plug = []
    if log:
        for l in open(log, errors="replace"):
            m = re.match(r"\[\d\d-\d\d-\d\d (\d\d:\d\d:\d\d\.\d+)\] Plugins::AutoRadioSync::\S+ \(\d+\) (.*)", l)
            if m:
                plug.append((t(m.group(1)[:12], day), m.group(2).strip()))
    # the run crosses midnight: make times increase
    def fix(rows):
        out, add, last = [], timedelta(0), None
        for r in rows:
            x = r[0] + add
            if last and x < last - timedelta(hours=12):
                add += timedelta(days=1)
                x += timedelta(days=1)
            last = x
            out.append((x,) + tuple(r[1:]))
        return out
    return fix(evs), fix(offs), fix(gaps), fix(status), fix(plug)


def report(evs, offs, gaps, status, plug):
    rows = []
    for i, (te, what) in enumerate(evs):
        tn = evs[i + 1][0] if i + 1 < len(evs) else te + timedelta(seconds=60)
        win = [o for o in offs if te <= o[0] < tn]
        settled = {}
        if win:
            names = sorted({k for _, _, v in win for k in v} | {r for _, r, _ in win})
            for n in names:
                vals = [(v[n][0] if isinstance(v.get(n), tuple) else None) if r != n else 0.0 for _, r, v in win[-5:]]
                last = [x for x in vals if x is not None]
                q = [v.get(n) for _, r, v in win[-5:] if r != n]
                if len(last) >= 3:
                    settled[n] = statistics.median(last)
                elif q and all(x == "?" for x in q):
                    settled[n] = "?"
        ref = win[-1][1] if win else "-"
        # in sync: from the first reading on where every measured player is within SYNC_MS and stays so
        sync = None
        for j in range(len(win)):
            if all(all(abs(v[0]) < SYNC_MS for v in o[2].values() if isinstance(v, tuple)) for o in win[j:]):
                sync = (win[j][0] - te).total_seconds()
                break
        g = [f"{n}:{s:.2f}" for tg, n, s in gaps if te <= tg < tn]
        st = {}
        for ts, n, r in status:
            if te <= ts <= tn + timedelta(seconds=1):
                st[n] = f"{r.get('mode', '?')}{'' if r.get('player_connected', 1) else '(disc)'}:{(r.get('current_title') or '')[:16]}"
        pl = [p for tp, p in plug if te <= tp < tn and ("not relayed" not in p)]
        rows.append((te, what, ref, settled, sync, g, st, pl))
    return rows


def fmt(rows):
    for te, what, ref, settled, sync, g, st, pl in rows:
        s = " ".join(f"{n}={v:+.0f}" if isinstance(v, float) else f"{n}={v}" for n, v in settled.items() if n != ref)
        print(f"{te:%H:%M:%S} {what:<26} | ref {ref} {s} | sync {'-' if sync is None else f'{sync:.0f}s'} | gaps {' '.join(g) or '-'}"
              f" | {' '.join(f'{n}={v}' for n, v in st.items())}")
        for p in pl:
            print(f"      {p}")


if __name__ == "__main__":
    d, tag = sys.argv[1], sys.argv[2]
    fmt(report(*load(d, tag, sys.argv[3] if len(sys.argv) > 3 else None)))
