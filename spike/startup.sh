#!/bin/sh
# startup.sh <tag> [rounds] [gap s] [station url]: how long two players take to be in sync after a start.
# Each round: both stop, the station closes (35 s), spike1 plays, spike2 plays <gap> s later (home: 5 s apart;
# 0 = both at once), then measure.py records 2 s windows back to back for 30 s.
# Output: out/<tag>.events and out/<tag>.measure (UTC); joins, corrections and pp lines in .lms-config/logs/server.log
set -u
cd "$(dirname "$0")"
tag=$1 rounds=${2:-10} gap=${3:-5} url=${4:-http://radio:8000/plain.mp3}
p1=02:00:00:00:00:01 p2=02:00:00:00:00:02
ev() { echo "$(date -u +%H:%M:%S.%N | cut -c1-12) $*" >> out/$tag.events; }
lms() { ./lms.sh "$@" > /dev/null; }

: > out/$tag.events; : > out/$tag.measure
lms "" debug plugin.autoradiosync DEBUG
for r in $(seq "$rounds"); do
	lms $p1 stop; lms $p2 stop; sleep 35
	ev "round $r spike1 play"; lms $p1 playlist play "$url"
	sleep "$gap"
	ev "round $r spike2 play"; lms $p2 playlist play "$url"
	docker compose exec -T players measure.py 2 15 0 | sed "s/^/round $r /" >> out/$tag.measure
done
lms $p1 stop; lms $p2 stop
ev done
