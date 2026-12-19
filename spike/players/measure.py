#!/usr/bin/env python3
"""Record both players (left = spike1, right = spike2) and print their offset.

Usage: measure.py [seconds] [repeats] [pause]
Positive offset: spike2 plays later than spike1.
"""
import subprocess, sys, time
import numpy as np

RATE = 44100


def record(seconds):
    # parec runs until killed: read exactly `seconds` of stereo s16 audio
    p = subprocess.Popen(["parec", "-d", "rec.monitor", "--format=s16le", f"--rate={RATE}",
                          "--channels=2", "--raw"], stdout=subprocess.PIPE)
    raw = p.stdout.read(seconds * RATE * 4)
    p.kill()
    a = np.frombuffer(raw, dtype="<i2").reshape(-1, 2).astype(np.float64)
    return a[:, 0], a[:, 1]


def offset_ms(left, right, max_ms=30000):
    """Lag of right vs left via FFT cross-correlation; also returns peak quality."""
    left = left - left.mean()
    right = right - right.mean()
    if left.std() < 1 or right.std() < 1:
        return None, 0.0
    n = 1 << (len(left) + len(right)).bit_length()
    corr = np.fft.irfft(np.fft.rfft(right, n) * np.conj(np.fft.rfft(left, n)), n)
    max_lag = min(int(max_ms / 1000 * RATE), len(left) - 1)    # beyond that, positive and negative lags overlap in corr
    lags = np.concatenate([corr[:max_lag + 1], corr[-max_lag:]])
    idx = int(np.argmax(lags))
    lag = idx if idx <= max_lag else idx - len(lags)
    quality = lags[idx] / (np.linalg.norm(left) * np.linalg.norm(right))
    return lag / RATE * 1000, quality


def _selftest():
    rng = np.random.default_rng(1)
    x = rng.standard_normal(RATE * 3) * 1000
    shift = int(0.1234 * RATE)
    y = np.concatenate([np.zeros(shift), x])[: len(x)]
    ms, q = offset_ms(x, y)
    assert abs(ms - 123.4) < 0.1 and q > 0.9, (ms, q)


if __name__ == "__main__":
    _selftest()
    seconds = int(sys.argv[1]) if len(sys.argv) > 1 else 20
    repeats = int(sys.argv[2]) if len(sys.argv) > 2 else 1
    pause = int(sys.argv[3]) if len(sys.argv) > 3 else 0
    for i in range(repeats):
        l, r = record(seconds)
        ms, q = offset_ms(l, r)
        stamp = time.strftime("%H:%M:%S")
        print(f"{stamp} offset={'n/a' if ms is None else f'{ms:+.1f} ms'} quality={q:.2f}", flush=True)
        if i + 1 < repeats:
            time.sleep(pause)
