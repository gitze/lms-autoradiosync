#!/bin/sh
# One paced virtual sound card "rec" (stereo). Player 1 is mixed into its left
# channel, player 2 into its right, so one recording of rec.monitor holds both
# players sample-aligned.
# squeezelite resamples to 44.1 kHz itself (-r 44100-44100 -R), so PulseAudio only copies: resampling 48 kHz
# stations in PulseAudio stalled the players for 1-11 s (#33). ALSA buffer 400 ms (default 40; from 500 on
# squeezelite reads bytes, not ms): a host hiccup underran the 40 ms buffer and squeezelite reopened its
# pulse stream ~10 times a second (#12).
set -e
rm -rf "$HOME/.config/pulse" /tmp/pulse-*  # stale runtime files break a container restart
pulseaudio -D --exit-idle-time=-1 --log-target=stderr
sleep 1
pactl load-module module-null-sink sink_name=rec rate=44100 channels=2 >/dev/null
pactl load-module module-remap-sink sink_name=p1 master=rec channels=2 \
  master_channel_map=front-left,front-left channel_map=front-left,front-right remix=no >/dev/null
pactl load-module module-remap-sink sink_name=p2 master=rec channels=2 \
  master_channel_map=front-right,front-right channel_map=front-left,front-right remix=no >/dev/null

# SPIKE2_OPTS: more squeezelite options for spike2 only, e.g. "-c mpg": MP3 with mpg123 as on the TECHO5 Echos (#61)
OPTS="-r 44100-44100 -R -Z 192000 -a ${ALSA:-400:4}"    # -Z: still announce 48 kHz and more, or Lyrion refuses 48-kHz AAC stations
PULSE_SINK=p1 squeezelite -s lms -n spike1 -m 02:00:00:00:00:01 -o default $OPTS -d slimproto=info -d output=info -f /out/spike1.log &
if [ -n "${DRIFT_RATE:-}" ]; then
  # spike2 on its own clock (drift test): squeezelite writes to stdout, pacat plays that as DRIFT_RATE Hz,
  # so 44101 plays 23 ppm fast. Its play point leads its audio by the pipe and pacat buffer (constant)
  squeezelite -s lms -n spike2 -m 02:00:00:00:00:02 -o - -r 44100-44100 -R -Z 192000 -a 16 -d slimproto=info -d output=info -f /out/spike2.log |
    pacat -d p2 --rate="$DRIFT_RATE" --format=s16le --channels=2 --raw --latency-msec=100 &
else
  PULSE_SINK=p2 squeezelite -s lms -n spike2 -m 02:00:00:00:00:02 -o default $OPTS ${SPIKE2_OPTS:-} -d slimproto=info -d output=info -f /out/spike2.log &
fi
wait
