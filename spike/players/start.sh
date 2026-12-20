#!/bin/sh
# One paced virtual sound card "rec" (stereo). Player 1 is mixed into its left
# channel, player 2 into its right, so one recording of rec.monitor holds both
# players sample-aligned. ALSA buffer 400 ms (default 40; from 500 on squeezelite reads bytes, not ms): a host hiccup underran the 40 ms
# buffer, squeezelite reopened its pulse stream ~10 times a second and played at 1/10 speed (#12).
set -e
rm -rf "$HOME/.config/pulse" /tmp/pulse-*  # stale runtime files break a container restart
pulseaudio -D --exit-idle-time=-1 --log-target=stderr
sleep 1
pactl load-module module-null-sink sink_name=rec rate=44100 channels=2 >/dev/null
pactl load-module module-remap-sink sink_name=p1 master=rec channels=2 \
  master_channel_map=front-left,front-left channel_map=front-left,front-right remix=no >/dev/null
pactl load-module module-remap-sink sink_name=p2 master=rec channels=2 \
  master_channel_map=front-right,front-right channel_map=front-left,front-right remix=no >/dev/null

PULSE_SINK=p1 squeezelite -s lms -n spike1 -m 02:00:00:00:00:01 -o default -a 400:4 &
PULSE_SINK=p2 squeezelite -s lms -n spike2 -m 02:00:00:00:00:02 -o default -a 400:4 -d slimproto=info -d output=info -f /out/spike2.log &
wait
