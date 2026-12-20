#!/bin/sh
# air2 (mixed setup): a second AirPlay speaker in a container of its own. Two shairport-sync on one host
# share its mDNS name, and squeeze2raop then dropped one of them a few seconds after the other started.
# It plays into the players container's sound card (channel 4) over PulseAudio's TCP protocol.
set -e
mkdir -p /run/dbus && rm -f /run/dbus/pid && dbus-daemon --system
avahi-daemon -D --no-chroot
exec su player -s /bin/sh -c 'PULSE_SERVER=tcp:players:4713 exec shairport-sync -c /etc/air2.conf'
