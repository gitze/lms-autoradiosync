#!/usr/bin/env python3
"""Record both players without a break and list their silent gaps (player stalls, pauses).

Usage: gaps.py [seconds] [min_gap_s]
A stalled player leaves exact digital silence on its channel (left = spike1, right = spike2).
Prints one line per gap (UTC start, player, length), then a summary per player.
"""
import subprocess, sys, time
import numpy as np

RATE = 44100


def gaps(silent, min_len):
    """(start, length) in samples of runs of True in `silent` that are at least min_len long."""
    d = np.diff(np.concatenate([[0], silent.astype(np.int8), [0]]))
    starts, ends = np.flatnonzero(d == 1), np.flatnonzero(d == -1)
    keep = ends - starts >= min_len
    return list(zip(starts[keep], (ends - starts)[keep]))


def _selftest():
    s = np.zeros(100, bool)
    s[10:20] = s[50:52] = s[95:] = True
    assert gaps(s, 5) == [(10, 10), (95, 5)], gaps(s, 5)


if __name__ == "__main__":
    _selftest()
    seconds = int(sys.argv[1]) if len(sys.argv) > 1 else 600
    min_len = int(float(sys.argv[2]) * RATE) if len(sys.argv) > 2 else RATE // 5
    p = subprocess.Popen(["parec", "-d", "rec.monitor", "--format=s16le", f"--rate={RATE}",
                          "--channels=2", "--raw"], stdout=subprocess.PIPE)
    t0 = time.time()
    a = np.frombuffer(p.stdout.read(seconds * RATE * 4), dtype="<i2").reshape(-1, 2)
    p.kill()
    for ch, name in enumerate(("spike1", "spike2")):
        found = gaps(a[:, ch] == 0, min_len)
        for start, n in found:
            print(f"{time.strftime('%H:%M:%S', time.gmtime(t0 + start / RATE))} {name} gap {n / RATE:.2f} s")
        long = [n for _, n in found if n >= RATE]
        print(f"{name}: {len(found)} gaps >= {min_len / RATE:.1f} s, {len(long)} >= 1 s, "
              f"{sum(n for _, n in found) / RATE:.1f} s silent in {len(a) / RATE:.0f} s", flush=True)
