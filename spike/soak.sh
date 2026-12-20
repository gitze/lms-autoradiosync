#!/bin/sh
# soak.sh [hours] [station]: long run of both spike players on one station (#12).
# Every 10 min: 3 offset readings (measure.py), Lyrion CPU/memory, RSS of the server's
# perl process, open relay stations. Every 2 h: stop both players, wait 60 s (a station
# closes 30 s after its last listener), sample, start them again.
# Output: out/soak.csv (one row per reading). Corrections and play points: the plugin logs them at
# DEBUG in .lms-config/logs/server.log (times in UTC there).
# Uses COMPOSE_PROJECT_NAME / LMS_PORT like the rest of the spike.
cd "$(dirname "$0")"
HOURS=${1:-24}
URL=${2:-https://stream.srg-ssr.ch/m/rsc_de/aacp_96}
INTERVAL=${INTERVAL:-600}
CYCLE=${CYCLE:-12}    # samples between stop/start cycles
LMS=${COMPOSE_PROJECT_NAME:-spike}-lms-1
P1=02:00:00:00:00:01 P2=02:00:00:00:00:02
CSV=out/soak.csv

play() { ./lms.sh $P1 playlist play "$URL" >/dev/null; sleep 8; ./lms.sh $P2 playlist play "$URL" >/dev/null; }
stopall() { ./lms.sh $P1 stop >/dev/null; ./lms.sh $P2 stop >/dev/null; }
mode() { ./lms.sh $1 mode '?' | sed -n 's/.*"_mode":"\([a-z]*\)".*/\1/p'; }

# one CSV row per offset reading; $1 = phase, $2 = "offset quality" lines (or "n/a 0")
sample() {
	stats=$(docker stats --no-stream --format '{{.CPUPerc}},{{.MemUsage}}' $LMS | sed 's/%//; s/MiB.*//')
	rss=$(docker top $LMS -o pid,rss,args | awk '$3=="/usr/bin/perl" && $4=="/lms/slimserver.pl" {print $2}')
	stations=$(curl -s -m 10 "http://127.0.0.1:${LMS_PORT:-9000}/plugins/AutoRadioSync/settings.html" | grep -c '<td>http')
	m="$(mode $P1),$(mode $P2)"
	echo "$2" | while read off q; do
		echo "$(date '+%F %T'),$1,$off,$q,$stats,$rss,$stations,$m" >>$CSV
	done
}

measure() {
	docker compose exec -T players measure.py 10 3 2 2>/dev/null |
		sed -n 's/.*offset=\([^ ]*\)\( ms\)\{0,1\} quality=\(.*\)/\1 \3/p'
}

mkdir -p out
[ -f $CSV ] || echo "time,phase,offset_ms,quality,cpu_pct,mem_mib,rss_kb,stations,mode1,mode2" >$CSV
./lms.sh "" debug plugin.autoradiosync DEBUG >/dev/null

[ "$(mode $P1)" = play ] || play
end=$(( $(date +%s) + HOURS * 3600 ))
i=0
while [ "$(date +%s)" -lt $end ]; do
	sample play "$(measure)"
	i=$((i + 1))
	if [ $((i % CYCLE)) -eq 0 ]; then
		stopall; sleep 60
		sample stopped "n/a 0"
		play
	fi
	sleep $INTERVAL
done
