#!/usr/bin/env python3
"""Record every recorded player without a break (mixed setup): every 2 s the offset of each one against
a reference, and every silent gap.

Usage: track.py <seconds> [min_gap_s]
Env REC: the channel names in order (default "spike1 spike2"); the sink rec has that many channels.
Output (UTC):
  HH:MM:SS.s off <ref> <name>=<ms>/<quality> ...   + = plays later than ref; - = silent; ? = no match (other station)
  HH:MM:SS.s gap <name> <seconds>
An off line describes the moment it is stamped with, which is 15 s before it is printed: a 4-s piece of each
player from then is looked up in the last 30 s of the reference, so offsets of -13 … +13 s are found.
The reference is the first channel in REC that plays through the whole 30 s.
"""
import os, subprocess, sys, time
import numpy as np

RATE, STEP, WIN, SEG, BACK = 44100, 2, 30, 4, 17    # s; the piece is x[-BACK : -BACK+SEG]
DEC = 8    # samples in the moving mean offset() correlates
NAMES = os.environ.get("REC", "spike1 spike2").split()


def offset(ref, x):
    """(ms, quality): where the piece x (taken BACK s before the end of ref's window) lies in ref.
    On a moving mean of 8 samples: shairport-sync stretches its audio by a frame now and then, and unsmoothed
    one frame's shift already splits the peak of the noise (the bridges read quality 0.2-0.3 instead of 0.6-0.9)."""
    n0 = len(ref)
    ref, x = smooth(ref), smooth(x)    # both 7 samples shorter at their ends: the lag stays
    m = len(x)
    n = 1 << (len(ref) + m).bit_length()
    c = np.fft.irfft(np.fft.rfft(ref, n) * np.conj(np.fft.rfft(x, n)), n)[:len(ref) - m + 1]
    k = int(np.argmax(c))
    q = c[k] / (np.linalg.norm(x) * np.linalg.norm(ref[k:k + m]) + 1e-9)
    return ((n0 - BACK * RATE) - k) / RATE * 1000, q


def smooth(x):
    c = np.cumsum(np.concatenate([[0.0], x]))
    return (c[DEC:] - c[:-DEC]) / DEC


def runs(silent):
    d = np.diff(np.concatenate([[0], silent.astype(np.int8), [0]]))
    return zip(np.flatnonzero(d == 1), np.flatnonzero(d == -1))


def _selftest():
    rng = np.random.default_rng(1)
    s = rng.standard_normal(RATE * (WIN + 30))
    ref = s[15 * RATE:][:WIN * RATE]          # the last 30 s of the reference
    for lag in (0.1234, -2.5, 12.0):         # x plays s, lag s later
        x = s[15 * RATE - int(lag * RATE):][:WIN * RATE]
        ms, q = offset(ref, x[-BACK * RATE:][:SEG * RATE])
        assert abs(ms - lag * 1000) < 0.1 and q > 0.9, (lag, ms, q)
    assert list(runs(np.array([0, 1, 1, 0, 1], bool))) == [(1, 3), (4, 5)]


def stamp(t):
    return time.strftime("%H:%M:%S", time.gmtime(t)) + f"{t % 1:.1f}"[1:]


if __name__ == "__main__":
    _selftest()
    seconds = int(sys.argv[1])
    min_gap = int(float(sys.argv[2]) * RATE) if len(sys.argv) > 2 else RATE // 20
    nc = len(NAMES)
    p = subprocess.Popen(["parec", "-d", "rec.monitor", "--format=s16le", f"--rate={RATE}",
                          f"--channels={nc}", "--raw", "--no-remix",
                          "--channel-map=" + ",".join(["front-left", "front-right", "rear-left", "rear-right"][:nc])], stdout=subprocess.PIPE)
    t0 = time.time()
    buf = np.zeros((0, nc), np.float32)
    opened = [None] * nc     # sample index where the current silent run began
    base = 0
    while base < seconds * RATE:
        raw = p.stdout.read(STEP * RATE * 2 * nc)
        if not raw:
            break
        a = np.frombuffer(raw, dtype="<i2").reshape(-1, nc)
        for ch in range(nc):
            silent = a[:, ch] == 0
            if opened[ch] is not None and not silent[0]:
                if base - opened[ch] >= min_gap:
                    print(f"{stamp(t0 + opened[ch] / RATE)} gap {NAMES[ch]} {(base - opened[ch]) / RATE:.2f}", flush=True)
                opened[ch] = None
            for s, e in runs(silent):
                start = opened[ch] if s == 0 and opened[ch] is not None else base + s
                if e == len(a):
                    opened[ch] = start
                else:
                    opened[ch] = None
                    if base + e - start >= min_gap:
                        print(f"{stamp(t0 + start / RATE)} gap {NAMES[ch]} {(base + e - start) / RATE:.2f}", flush=True)
        base += len(a)
        buf = np.concatenate([buf, a.astype(np.float32)])[-WIN * RATE:]
        if len(buf) < WIN * RATE:
            continue
        lo, hi = len(buf) - BACK * RATE, len(buf) - BACK * RATE + SEG * RATE
        ref = next((ch for ch in range(nc) if buf[:, ch].std() > 1
                    and all(e - s < RATE // 100 for s, e in runs(buf[:, ch] == 0))), None)    # no silence of 10 ms
        if ref is None:
            continue
        out = []
        for ch in range(nc):
            if ch == ref:
                continue
            x = buf[lo:hi, ch]
            if x.std() < 1:
                out.append(f"{NAMES[ch]}=-")
                continue
            ms, q = offset(buf[:, ref], x)
            out.append(f"{NAMES[ch]}={ms:+.1f}/{q:.2f}" if q > 0.3 else f"{NAMES[ch]}=?")
        print(f"{stamp(t0 + (base - BACK * RATE + SEG * RATE / 2) / RATE)} off {NAMES[ref]} {' '.join(out)}", flush=True)
    p.kill()
