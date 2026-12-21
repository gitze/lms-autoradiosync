#!/usr/bin/env python3
"""Cut a captured MP3 stream at many frames; decode each cut with libmad (madplay) and libmpg123 (mpg123);
print ARS's lostFrames for the cut and how many frames mpg123's output leads madplay's (cross-correlation)."""
import subprocess, sys, numpy as np, random
data = open(sys.argv[1], 'rb').read()
KB = [0,32,40,48,56,64,80,96,112,128,160,192,224,256,320]; SR = [44100,48000,32000]
def flen(i):
    if i + 4 > len(data) or data[i] != 0xFF or (data[i+1] & 0xFE) != 0xFA: return None
    b = data[i+2] >> 4; s = (data[i+2] >> 2) & 3
    if not b or b == 15 or s == 3: return None
    return 144000 * KB[b] // SR[s] + ((data[i+2] >> 1) & 1)
i = 0
while not (flen(i) and flen(i + flen(i))): i += 1
frames = []
while flen(i): frames.append(i); i += flen(i)
rate = SR[(data[frames[0]+2] >> 2) & 3]
def pcm(cmd, cut):
    out = subprocess.run(cmd, input=cut, capture_output=True).stdout
    return np.frombuffer(out[: len(out) // 4 * 4], '<i2').reshape(-1, 2)[:, 0].astype(float)
if __name__ == '__main__':
  random.seed(1)
  for k in sorted(random.sample(range(5, len(frames) - 400), int(sys.argv[2]) if len(sys.argv) > 2 else 20)):
      cut = data[frames[k]: frames[k + 300]]
      lost = subprocess.run(['perl', '-I/ars', '-MPlugins::AutoRadioSync::Align', '-e',
          'local $/; my $b = <STDIN>; print Plugins::AutoRadioSync::Align::lostFrames(\\$b, 0)'], input=cut, capture_output=True).stdout.decode()
      mad = pcm(['madplay', '-Q', '-o', 'raw:-', '-'], cut)
      mpg = pcm(['mpg123', '-q', '--no-gapless', '-s', '-'], cut)
      # lag: where mad's sample 20000.. appears in mpg (mpg holds more at its start if it keeps lost frames)
      seg = mad[20000:40000]; best = max(range(-6000, 6001), key=lambda L: np.dot(seg, mpg[20000+L:40000+L]) if 20000+L >= 0 else -1e30)
      print(f"frame {k}: ARS lostFrames={lost} mad={len(mad)/1152:.2f} mpg={len(mpg)/1152:.2f} frames out; mpg leads by {best} samples = {best/1152:.2f} frames = {best/rate*1000:.1f} ms")
  print("rate", rate)
