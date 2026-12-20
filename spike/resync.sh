#!/bin/sh
# resync.sh <tag> [minutes] [station url]: how fast the loop sees and fixes an offset, and how it sounds.
# Both players on one station, then every 90 s in turn: spike2 stalls (SIGSTOP 0.4, 1.2, 2.5, 12 s), the
# station stalls (radio SIGSTOP 4 or 10 s, connection kept), spike2 pause/play, spike2 stop/play (a join).
# gaps.py records the whole run (silent gaps from 20 ms), the plugin logs play points at DEBUG.
# Output: out/<tag>.events (UTC), out/<tag>.gaps; corrections and pp lines in .lms-config/logs/server.log (UTC)
set -u
cd "$(dirname "$0")"
tag=$1 min=${2:-30} url=${3:-http://radio:8000/plain.mp3}
p1=02:00:00:00:00:01 p2=02:00:00:00:00:02
ev() { echo "$(date -u +%H:%M:%S.%N | cut -c1-12) $*" >> out/$tag.events; }
lms() { ./lms.sh "$@" > /dev/null; }
freeze() {    # freeze <container> <comm> <cmdline match> <seconds>
	docker compose exec -T "$1" sh -c "for p in /proc/[0-9]*; do [ \"\$(cat \$p/comm 2>/dev/null)\" = $2 ] && grep -qa '$3' \$p/cmdline && kill -STOP \${p#/proc/} && sleep $4 && kill -CONT \${p#/proc/}; done"
}
stall() { ev "stall spike2 $1 s"; freeze players squeezelite spike2 "$1"; }
radio() { ev "station stall $1 s"; freeze radio python3 radio.py "$1"; }

: > out/$tag.events
lms "" debug plugin.autoradiosync DEBUG
ev "spike1 play"; lms $p1 playlist play "$url"; sleep 15
ev "spike2 play"; lms $p2 playlist play "$url"; sleep 30
docker compose exec -T players gaps.py $((min * 60)) 0.02 > out/$tag.gaps &
end=$(( $(date +%s) + min * 60 - 90 ))
i=0
while [ "$(date +%s)" -lt $end ]; do
	sleep 90
	case $((i % 8)) in
	0) stall 0.4 ;;
	1) stall 1.2 ;;
	2) ev "spike2 pause/play"; lms $p2 pause 1; sleep 20; ev "spike2 play"; lms $p2 pause 0 ;;
	3) radio 4 ;;
	4) stall 2.5 ;;
	5) ev "spike2 stop/play"; lms $p2 stop; sleep 10; ev "spike2 play"; lms $p2 playlist play "$url" ;;
	6) radio 10 ;;
	7) stall 12 ;;
	esac
	i=$((i + 1))
done
wait
ev done
