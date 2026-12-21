#!/bin/sh
# air1, air2 (mixed setup): an AirPlay speaker ($AIR) in a container of its own. Beside squeeze2raop in the
# players container, air1 was announced on 127.0.0.1 and the container address in turn, and squeeze2raop
# dropped it 2 min after adding it; two shairport-sync on one host share its mDNS name, and one was dropped too.
# It plays into the players container's sound card (air1: channel 3, air2: channel 4) over PulseAudio's TCP protocol.
set -e
mkdir -p /run/dbus && rm -f /run/dbus/pid && dbus-daemon --system
avahi-daemon -D --no-chroot
exec su player -s /bin/sh -c "PULSE_SERVER=tcp:players:4713 exec shairport-sync -c /etc/$AIR.conf"
