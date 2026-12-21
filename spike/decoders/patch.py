#!/usr/bin/env python3
"""Fix idea for #61: blank the side info of the frames a libmad decoder would lose (main_data_begin 0, no main data),
so every decoder plays them as silence. Both decoders must then put out all frames, in step, and the audio after them
must be what libmad plays without the patch."""
import subprocess, sys, numpy as np, random
sys.path.insert(0, '/w'); from cuts import data, frames, flen, pcm
def crc16(bs):
    c = 0xFFFF
    for b in bs:
        for i in range(8):
            bit = ((b >> (7 - i)) & 1) ^ ((c >> 15) & 1); c = (c << 1) & 0xFFFF
            if bit: c ^= 0x8005
    return c
def blank(buf, i, have):
    """no main data in the frame at i; main_data_begin at most the reservoir there is (libmad drops the rest
    when a frame asks for less than it holds). Returns the frame's main data space (what it adds to the reservoir)."""
    h = bytearray(buf[i:i+4]); crc = 0 if h[1] & 1 else 2
    si = 17 if (h[3] >> 6) == 3 else 32
    o = i + 4 + crc
    mdb = min(int.from_bytes(buf[o:o+2], 'big') >> 7, have)
    buf[o: o+si] = bytes(si)
    buf[o:o+2] = (mdb << 7).to_bytes(2, 'big')
    if crc: buf[i+4:i+6] = crc16(bytes(h[2:4]) + bytes(buf[o:o+si])).to_bytes(2, 'big')
    return flen(i0 + i) - 4 - crc - si
random.seed(1)
bad = 0
for k in sorted(random.sample(range(5, len(frames) - 400), 20)):
    cut = bytearray(data[frames[k]: frames[k + 300]])
    lost = int(subprocess.run(['perl', '-I/ars', '-MPlugins::AutoRadioSync::Align', '-e',
        'local $/; my $b = <STDIN>; print Plugins::AutoRadioSync::Align::lostFrames(\\$b, 0)'], input=bytes(cut), capture_output=True).stdout)
    orig = pcm(['madplay', '-Q', '-o', 'raw:-', '-'], bytes(cut))
    j = 0
    global i0; i0 = frames[k]; have = 0
    for f in range(lost): have += blank(cut, frames[k + f] - frames[k], have)
    mad = pcm(['madplay', '-Q', '-o', 'raw:-', '-'], bytes(cut))
    mpg = pcm(['mpg123', '-q', '--no-gapless', '-s', '-'], bytes(cut))
    n = lost * 1152
    head = max(np.abs(mad[:n]).max(initial=0), np.abs(mpg[:n]).max(initial=0))
    same = np.abs(mad[n + 1152:] - orig[1152:len(mad) - n]).max()    # after one frame of filter overlap
    step = np.abs(mad[n + 1152:] - mpg[n + 1152:len(mad)]).max()
    ok = len(mad) == len(mpg) == 300 * 1152 and head <= 8 and same <= 8 and step <= 8
    bad += not ok
    print(f"frame {k}: lost {lost}; frames out mad {len(mad)/1152:.0f} mpg {len(mpg)/1152:.0f}; blanked frames max {head:.0f}; "
          f"mad after them = mad unpatched: max diff {same:.0f}; mad vs mpg after them: max diff {step:.0f}")
print("all ok" if not bad else f"{bad} not ok")
