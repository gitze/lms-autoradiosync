#!/usr/bin/env python3
"""heard.py <seconds>: record both players and print what each one plays, second by second:
the ad of radio:8000/live-ad.mp3 (a 1 kHz tone), the program (noise) or silence."""
import subprocess, sys
import numpy as np

RATE, STEP = 44100, 4410    # 0.1 s
secs = int(sys.argv[1])
raw = subprocess.run(["timeout", str(secs), "parec", "-d", "rec.monitor", "--format=s16le", f"--rate={RATE}", "--channels=2", "--raw"], stdout=subprocess.PIPE).stdout
a = np.frombuffer(raw[:len(raw) // 4 * 4], "<i2").reshape(-1, 2).astype(float)


def kind(x):
    p = np.abs(np.fft.rfft(x)) ** 2
    if x.std() < 30:
        return "silence"
    return "AD" if p[95:106].sum() > 0.5 * p.sum() else "program"    # 10 Hz a bin


for ch in 0, 1:
    runs = []
    for i in range(len(a) // STEP):
        k = kind(a[i * STEP:(i + 1) * STEP, ch])
        if not runs or runs[-1][0] != k:
            runs.append([k, i])
    print(f"spike{ch + 1}:", ", ".join(f"{i / 10:.1f}s {k}" for k, i in runs))
