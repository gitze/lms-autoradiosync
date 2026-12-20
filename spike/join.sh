#!/bin/sh
# join.sh <tag> [rounds] [stop|pause] [station url]: where a player lands when it joins others on the relay (#51).
# The loop's first offset after each join is in .lms-config/logs/server.log ("started ... ms off").
# Needs a third player so spike1 is never alone (alone it plays the station directly, #50):
#   EXTRA=1 docker compose -f docker-compose.yml -f docker-compose.load.yml up -d --build
# Each round: spike2 (or P2, e.g. the AirPlay bridge's id) stops (or pauses) for 4 s and plays again; measure.py
# records 2 s windows back to back for 10 s.
# gaps.py records spike1 (the reference) the whole time: a timed start must not interrupt the players already playing.
# Output: out/<tag>.events, out/<tag>.measure, out/<tag>.gaps (UTC)
set -u
cd "$(dirname "$0")"
tag=$1 rounds=${2:-20} mode=${3:-stop} url=${4:-http://radio:8000/plain.mp3}
p1=02:00:00:00:00:01 p2=${P2:-02:00:00:00:00:02} p3=02:00:00:00:01:03
ev() { echo "$(date -u +%H:%M:%S.%N | cut -c1-12) $*" >> out/$tag.events; }
lms() { ./lms.sh "$@" > /dev/null; }

: > out/$tag.events; : > out/$tag.measure
lms "" debug plugin.autoradiosync INFO
lms $p3 playlist play "$url"; sleep 8
lms $p1 playlist play "$url"; sleep 8
lms $p2 playlist play "$url"; sleep 15
docker compose exec -T -u player players gaps.py $((rounds * 22 + 10)) > out/$tag.gaps &
for r in $(seq "$rounds"); do
	if [ "$mode" = pause ]; then lms $p2 pause 1; else lms $p2 stop; fi
	sleep 4
	ev "round $r $mode/play"
	if [ "$mode" = pause ]; then lms $p2 pause 0; else lms $p2 playlist play "$url"; fi
	docker compose exec -T -u player players measure.py 2 5 0 | sed "s/^/round $r /" >> out/$tag.measure
	sleep 6
done
wait
lms $p1 stop; lms $p2 stop; lms $p3 stop
ev done
