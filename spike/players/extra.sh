#!/bin/sh
# Load test: $EXTRA more squeezelite players (extra3, extra4, ...) on a paced null sink, not recorded.
set -e
rm -rf "$HOME/.config/pulse" /tmp/pulse-*
pulseaudio -D --exit-idle-time=-1 --log-target=stderr
sleep 1
pactl load-module module-null-sink sink_name=x rate=44100 channels=2 >/dev/null
i=3
while [ $i -lt $((EXTRA + 3)) ]; do
  PULSE_SINK=x squeezelite -s lms -n extra$i -m 02:00:00:00:01:$(printf %02x $i) -o default -r 44100-44100 -R -Z 192000 -a 400:4 &  # as in start.sh
  i=$((i + 1))
done
wait
