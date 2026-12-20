#!/bin/sh
# handover.sh <tag> [rounds]: spike1 alone on the local test station (as core plays it), then spike2 tunes in:
# the relay takes spike2 and restarts spike1 onto it. Then spike2 stops: spike1 goes back to core (#50).
# Each time handover.py records spike1 and prints its gap and how far the station's audio jumps.
# Output: out/<tag>.txt. Side by side with other spikes: set COMPOSE_PROJECT_NAME, LMS_PORT, CLI_PORT, LMS_CONFIG.
set -u
cd "$(dirname "$0")"
tag=$1 rounds=${2:-5}
p1=02:00:00:00:00:01 p2=02:00:00:00:00:02
live=http://radio:8000/live.mp3
out=out/$tag.txt
say() { echo "$(date -u +%H:%M:%S) $*" | tee -a $out; }
lms() { ./lms.sh "$@" > /dev/null; }
conns() { docker compose exec -T "$1" cat /proc/net/tcp /proc/net/tcp6 | awk '$3 ~ /:1F40$/ && $4 == "01"' | wc -l | tr -d ' '; }
streams() { say "  radio connections: relay=$(conns lms) direct=$(conns players)"; }
record() { docker compose exec -T players handover.py "$1" /out/noise.raw 1 | sed 's/^/  spike1 /' | tee -a $out; }

# the reference: the station's loop, decoded
[ -s out/noise.raw ] || docker compose exec -T radio sh -c 'lame --decode -t /noise.mp3 /tmp/noise.raw >/dev/null 2>&1 && cat /tmp/noise.raw' > out/noise.raw
: > $out
for i in $(seq $rounds); do
	say "round $i: spike1 plays alone"
	lms $p1 playlist play $live; sleep 20
	streams
	record 40 & sleep 10
	say "spike2 tunes in"
	lms $p2 playlist play $live
	wait
	streams
	docker compose exec -T players measure.py 10 2 3 | sed 's/^/  /' | tee -a $out
	record 25 & sleep 5
	say "spike2 stops"
	lms $p2 stop
	wait
	streams
	lms $p1 stop; sleep 35    # the station closes
done
say done
