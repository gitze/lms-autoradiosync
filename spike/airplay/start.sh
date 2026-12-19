#!/bin/sh
# Like players/start.sh, but the right channel is an AirPlay speaker reached
# through the AirPlay bridge: spike1 (squeezelite) left, airspike right.
set -e
mkdir -p /run/dbus && rm -f /run/dbus/pid && dbus-daemon --system
avahi-daemon -D --no-chroot
su player -s /bin/sh -c '
rm -rf "$HOME/.config/pulse" /tmp/pulse-*
pulseaudio -D --exit-idle-time=-1 --log-target=stderr
sleep 1
pactl load-module module-null-sink sink_name=rec rate=44100 channels=2 >/dev/null
pactl load-module module-remap-sink sink_name=p1 master=rec channels=2 \
  master_channel_map=front-left,front-left channel_map=front-left,front-right remix=no >/dev/null
pactl load-module module-remap-sink sink_name=p2 master=rec channels=2 \
  master_channel_map=front-right,front-right channel_map=front-left,front-right remix=no >/dev/null
PULSE_SINK=p1 squeezelite -s lms -n spike1 -m 02:00:00:00:00:01 -o default &
shairport-sync -c /etc/shairport-sync.conf &
sleep 2
cd /tmp && squeeze2raop -s lms -Z -k -d all=info -f /out/squeeze2raop.log &
wait'
