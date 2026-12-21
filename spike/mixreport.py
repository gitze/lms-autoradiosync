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
    rows, station = [], {}
    for i, (te, what) in enumerate(evs):
        m = re.match(r"(\S+) play ([AB])$", what)
        if m:
            station[m.group(1)] = m.group(2)
        m = re.match(r"(?:burst: )?all four (?:play )?(?:at once)?\s*([AB])?", what)
        if m:
            for n in ("spike1", "spike2", "air1", "air2"):
                station[n] = m.group(1) or "A"
        tn = evs[i + 1][0] if i + 1 < len(evs) else te + timedelta(seconds=60)
        win = [o for o in offs if te <= o[0] < tn - timedelta(seconds=2.5)]    # a reading covers 2 s either side of its time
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
        sl = timedelta(seconds=1)    # a gap is stamped up to a block (~0.5 s) before the command that caused it
        g = [f"{n}:{s:.2f}" for tg, n, s in gaps if te - sl <= tg < tn - sl]
        st, raw = {}, {}
        for ts, n, r in status:
            if te <= ts <= tn + timedelta(seconds=1):
                raw[n] = r
                st[n] = f"{r.get('mode', '?')}{'' if r.get('player_connected', 1) else '(disc)'}:{(r.get('current_title') or '')[:16]}"
        # Lyrion against the audio: playing but silent, or stopped but heard; a title of the other station
        last = win[-1] if win else None
        for n, r in raw.items():
            heard = last is not None and (last[1] == n or last[2].get(n) is not None)
            if last is not None and (r.get("mode") == "play") != heard:
                st[n] += " <-- " + ("silent" if not heard else "heard")
            title = r.get("current_title") or ""
            if station.get(n) and r.get("mode") == "play" and not title.startswith(("Two" if station[n] == "B" else "Spike")):
                st[n] += f" <-- title, on {station[n]}"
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


def summary(rows):
    """The scripted rounds, one line per step over all rounds: offsets once settled, time to sync, gaps on the
    players the step does not touch, what Lyrion showed wrong."""
    steps, k, inround = {}, {}, False
    for row in rows:
        what = row[1]
        if what.startswith("=== round"):
            inround, k = True, {}
            continue
        if what.startswith("=== chaos"):
            break
        if not inround:
            continue
        k[what] = k.get(what, 0) + 1
        steps.setdefault((what, k[what]), []).append(row)
    for (what, _), rs in steps.items():
        offs = [abs(v) for r in rs for n, v in r[3].items() if n != r[2] and isinstance(v, float)]
        syncs = [r[4] for r in rs if r[4] is not None]
        actor = what.split()[0]
        others = [g for r in rs for g in r[5] if not g.startswith(actor + ":")]
        wrong = sorted({f"{n}: {v.split('<-- ')[1]}" for r in rs for n, v in r[6].items() if "<--" in v})
        print(f"{what:<26} n={len(rs)} | |offset| {'-' if not offs else f'{min(offs):.0f}-{max(offs):.0f} ms'}"
              f" | sync {'-' if not syncs else f'{min(syncs):.0f}-{max(syncs):.0f} s'} ({len(syncs)}/{len(rs)})"
              f" | gaps on others {len(others)} {' '.join(others[:6])} | {', '.join(wrong)}")


if __name__ == "__main__":
    d, tag = sys.argv[1], sys.argv[2]
    rows = report(*load(d, tag, sys.argv[3] if len(sys.argv) > 3 and sys.argv[3] != "--sum" else None))
    summary(rows) if "--sum" in sys.argv else fmt(rows)
