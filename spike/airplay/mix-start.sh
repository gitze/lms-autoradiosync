#!/bin/sh
# Mixed setup (docker-compose.mix.yml): one paced 4-channel sound card "rec", one channel per recorded player:
# spike1, spike2 (squeezelite), air1, air2 (each an AirPlay speaker: shairport-sync, reached through one
# squeeze2raop bridge; air2's shairport-sync runs in its own container, see air2-start.sh). track.py records all four (REC).
set -e
mkdir -p /run/dbus && rm -f /run/dbus/pid && dbus-daemon --system
avahi-daemon -D --no-chroot
chmod 777 /out    # the players run as user player
su player -s /bin/sh -c '
rm -rf "$HOME/.config/pulse" /tmp/pulse-*
pulseaudio -D --exit-idle-time=-1 --log-target=stderr
sleep 1
pactl load-module module-native-protocol-tcp auth-anonymous=1 >/dev/null    # for air2
pactl load-module module-null-sink sink_name=rec rate=44100 channels=4 channel_map=front-left,front-right,rear-left,rear-right >/dev/null
i=1; for ch in front-left front-right rear-left rear-right; do
  pactl load-module module-remap-sink sink_name=p$i master=rec channels=2 \
    master_channel_map=$ch,$ch channel_map=front-left,front-right remix=no >/dev/null
  i=$((i + 1))
done
OPTS="-r 44100-44100 -R -Z 192000 -a ${ALSA:-400:4}"    # as players/start.sh
PULSE_SINK=p1 squeezelite -s lms -n spike1 -m 02:00:00:00:00:01 -o default $OPTS -f /out/spike1.log &
PULSE_SINK=p2 squeezelite -s lms -n spike2 -m 02:00:00:00:00:02 -o default $OPTS -f /out/spike2.log &
shairport-sync -c /etc/air1.conf > /out/air1.log 2>&1 &
sleep 2
cd /tmp && squeeze2raop -s lms -Z -k -d all=info -f /out/squeeze2raop.log &
wait'
