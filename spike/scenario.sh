#!/bin/sh
# scenario.sh <tag> <station url> [minutes]
# Both players on one station, then rejoins, stop/start, pause/play and stalls (SIGSTOP of one
# squeezelite) in turn, while measure.py records the real offset. Times in UTC like the logs.
# Output: out/<tag>.events, out/<tag>.measure
set -u
cd "$(dirname "$0")"
tag=$1 url=$2 min=${3:-25}
p1=02:00:00:00:00:01 p2=02:00:00:00:00:02
ev() { echo "$(date -u +%H:%M:%S) $*" >> out/$tag.events; }
lms() { ./lms.sh "$@" > /dev/null; }
stall() {    # stall <player 1|2> <seconds>: freeze one squeezelite, like a network or CPU stall (STALLS=0: skip)
	[ "${STALLS:-1}" = 0 ] && return
	ev "stall spike$1 $2 s"
	docker compose exec -T players sh -c "for p in /proc/[0-9]*; do [ \"\$(cat \$p/comm 2>/dev/null)\" = squeezelite ] && grep -qa 'spike$1' \$p/cmdline && kill -STOP \${p#/proc/} && sleep $2 && kill -CONT \${p#/proc/}; done"
}

: > out/$tag.events
ev "spike1 play"; lms $p1 playlist play "$url"; sleep 15
ev "spike2 play"; lms $p2 playlist play "$url"; sleep 15
docker compose exec -T players measure.py 10 $((min * 4)) 5 > out/$tag.measure &
end=$(( $(date +%s) + min * 60 - 60 ))
i=0
while [ "$(date +%s)" -lt $end ]; do
	sleep 75
	case $((i % 8)) in
	0) stall 2 1.2 ;;
	1) ev "spike2 stop/play"; lms $p2 stop; sleep 10; lms $p2 playlist play "$url" ;;
	2) stall 2 0.4 ;;
	3) ev "spike2 pause/play"; lms $p2 pause 1; sleep 20; lms $p2 pause 0 ;;
	4) stall 1 2.5 ;;
	5) ev "spike1 stop/play"; lms $p1 stop; sleep 10; lms $p1 playlist play "$url" ;;
	6) stall 2 12 ;;
	7) ev "spike1 pause/play"; lms $p1 pause 1; sleep 20; lms $p1 pause 0 ;;
	esac
	i=$((i + 1))
done
wait
ev done
