#!/usr/bin/env python3
"""Record both players and show what one player's audio does at a restart: how long it is silent, and how far
the station's audio jumps (skipped or repeated). For the local test station only (radio:8000/live.mp3): it plays
/noise.mp3 in a loop and follows the wall clock, so the delay of a player behind the station is wall time minus
the position of what it plays in that loop (#50).

Usage: handover.py <seconds> <reference.raw> [player 1|2]
reference.raw: noise.mp3 decoded, s16le stereo 44.1 kHz (lame --decode -t in the radio container).
Prints the player's gaps, and its delay before and after each one.
"""
import subprocess, sys, time
import numpy as np

RATE = 44100
WIN = RATE          # 1 s of audio to find in the loop
STEP = RATE // 2


def find(ref, win, guess, span):
    """Position (samples) in `ref` (loop) where `win` matches best, within guess +- span; and its quality."""
    n = len(ref)
    idx = (np.arange(guess - span, guess + span + len(win)) % n)
    seg = ref[idx]
    size = 1 << int(np.ceil(np.log2(len(seg) + len(win))))
    c = np.fft.irfft(np.fft.rfft(seg, size) * np.conj(np.fft.rfft(win, size)), size)[:len(seg) - len(win) + 1]
    k = int(np.argmax(c))
    q = c[k] / (np.linalg.norm(win) * np.linalg.norm(seg[k:k + len(win)]) + 1e-9)
    return (guess - span + k) % n, q


def silent_runs(x, min_len):
    d = np.diff(np.concatenate([[0], (x == 0).astype(np.int8), [0]]))
    s, e = np.flatnonzero(d == 1), np.flatnonzero(d == -1)
    keep = e - s >= min_len
    return list(zip(s[keep], e[keep]))


def delays(x, ref):
    """(sample, delay in samples) for windows of non-silent audio: wall position minus loop position, mod the loop."""
    n, out, guess = len(ref), [], None
    for i in range(0, len(x) - WIN, STEP):
        w = x[i:i + WIN]
        if np.count_nonzero(w == 0) > WIN // 100:
            continue
        span = n // 2 - WIN if guess is None else RATE * 15
        pos, q = find(ref, w, (i - guess) % n if guess is not None else n // 2, span)
        if q < 0.5:
            continue
        d = (i - pos) % n
        out.append((i, d))
        guess = d
    return out


def _selftest():
    rng = np.random.default_rng(2)
    ref = rng.standard_normal(RATE * 40)
    # plays the loop from 5 s, silent 0.5 s, then from 3 s further on than continuous play would be
    x = np.concatenate([ref[5 * RATE:12 * RATE], np.zeros(RATE // 2), ref[15 * RATE + RATE // 2:22 * RATE]])
    d = delays(x, ref)
    assert {round(v / RATE, 2) for _, v in d} == {round((40 - 5) % 40, 2), round((40 - 8) % 40, 2)}, d
    assert silent_runs(x, RATE // 20) == [(7 * RATE, 7 * RATE + RATE // 2)]


if __name__ == "__main__":
    _selftest()
    seconds, refpath = int(sys.argv[1]), sys.argv[2]
    ch = int(sys.argv[3]) - 1 if len(sys.argv) > 3 else 0
    r = np.fromfile(refpath, dtype="<i2").reshape(-1, 2).astype(np.float64)
    ref = r[:, 0] + r[:, 1]    # start.sh mixes both channels of a player into its one channel
    p = subprocess.Popen(["parec", "-d", "rec.monitor", "--format=s16le", f"--rate={RATE}",
                          "--channels=2", "--raw"], stdout=subprocess.PIPE)
    t0 = time.time()
    a = np.frombuffer(p.stdout.read(seconds * RATE * 4), dtype="<i2").reshape(-1, 2)
    p.kill()
    x = a[:, ch].astype(np.float64)
    d = delays(x, ref)
    n = len(ref)
    at = lambda s: time.strftime('%H:%M:%S', time.gmtime(t0 + s / RATE))
    for s, e in silent_runs(a[:, ch], RATE // 20):
        before = [v for i, v in d if i + WIN <= s][-3:]
        after = [v for i, v in d if i >= e][:3]
        if not before or not after:
            print(f"{at(s)} gap {(e - s) / RATE:.2f} s (no audio on one side)")
            continue
        jump = ((np.median(after) - np.median(before) + n / 2) % n - n / 2) / RATE    # + plays later now
        gap = (e - s) / RATE
        print(f"{at(s)} gap {gap:.2f} s, delay {np.median(before) / RATE % 60:.2f} -> {np.median(after) / RATE % 60:.2f} s (mod 60), "
              f"jump {jump:+.2f} s: {'skipped' if gap - jump > 0 else 'repeated'} {abs(gap - jump):.2f} s of the station", flush=True)
