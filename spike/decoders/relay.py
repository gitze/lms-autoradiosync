#!/usr/bin/env python3
"""#62 as shipped: the plugin's own Align::lostFrames and Align::blank on 20 cuts, as the relay sends a joiner its
first frames. Both decoders must put out all frames, in step, the blanked ones silent, the audio after them libmad's
without the blanking."""
import subprocess, sys, numpy as np, random
sys.path.insert(0, '/w'); from cuts import data, frames, pcm
PERL = r'''local $/; my $b = <STDIN>; my $n = Plugins::AutoRadioSync::Align::lostFrames(\$b, 0);
my $h = Plugins::AutoRadioSync::Align::blank(\$b, 0, $n); substr($b, 0, length $h) = $h; print pack('C', $n), $b'''
random.seed(2)
bad = 0
for k in sorted(random.sample(range(5, len(frames) - 400), 20)):
    cut = data[frames[k]: frames[k + 300]]
    out = subprocess.run(['perl', '-I/ars', '-MPlugins::AutoRadioSync::Align', '-e', PERL], input=cut, capture_output=True).stdout
    lost, sent = out[0], out[1:]
    orig = pcm(['madplay', '-Q', '-o', 'raw:-', '-'], cut)
    mad = pcm(['madplay', '-Q', '-o', 'raw:-', '-'], sent)
    mpg = pcm(['mpg123', '-q', '--no-gapless', '-s', '-'], sent)
    n = lost * 1152
    head = max(np.abs(mad[:n]).max(initial=0), np.abs(mpg[:n]).max(initial=0))
    same = np.abs(mad[n + 1152:] - orig[1152:len(mad) - n]).max()    # after one frame of filter overlap
    step = np.abs(mad[n + 1152:] - mpg[n + 1152:len(mad)]).max()
    ok = len(sent) == len(cut) and len(mad) == len(mpg) == 300 * 1152 and head <= 8 and same <= 8 and step <= 8
    bad += not ok
    print(f"frame {k}: blanked {lost}; frames out mad {len(mad)/1152:.0f} mpg {len(mpg)/1152:.0f}; blanked max {head:.0f}; "
          f"mad after them vs unblanked: {same:.0f}; mad vs mpg: {step:.0f}")
print("all ok" if not bad else f"{bad} not ok")
