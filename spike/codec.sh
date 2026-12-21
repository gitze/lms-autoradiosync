#!/bin/sh
# codec.sh <tag> <ars|core> [rounds] [station url]: spike1 and spike2 on one station, again and again, via the relay
# (ars: spike2 stops and plays again) or as a Lyrion sync group (core: the group stops and plays again).
# Each round: measure.py 3 windows of 4 s after the start settled, and in ars mode the offset the settings page shows.
# With SPIKE2_OPTS="-c mpg" spike2 decodes MP3 with mpg123, as the TECHO5 Echos (#61). Needs extra3 (as join.sh):
# P2=<player id> joins in place of spike2, e.g. the AirPlay bridge (docker-compose.airplay.yml).
#   EXTRA=1 docker compose -f docker-compose.yml -f docker-compose.load.yml up -d --build
# Output: out/<tag>.measure (positive: spike2 plays later)
set -u
cd "$(dirname "$0")"
tag=$1 mode=$2 rounds=${3:-10} url=${4:-http://stream.srg-ssr.ch/srgssr/srf3/mp3/128}
p1=02:00:00:00:00:01 p2=${P2:-02:00:00:00:00:02} p3=02:00:00:00:01:03
lms() { ./lms.sh "$@" > /dev/null; }
page() { curl -s -m 10 http://127.0.0.1:${LMS_PORT:-9000}/plugins/AutoRadioSync/settings.html | tr -d '\n' |
	grep -o 'spike2.\{0,400\}' | grep -o -- '[-+]\{0,1\}[0-9]\{1,5\} ms' | head -1; }

: > out/$tag.measure
lms "" debug plugin.autoradiosync INFO
lms $p2 sync -; lms $p1 stop; lms $p2 stop
if [ "$mode" = core ]; then lms $p1 sync $p2; else lms $p3 playlist play "$url"; sleep 8; lms $p1 playlist play "$url"; sleep 8; fi
for r in $(seq "$rounds"); do
	if [ "$mode" = core ]; then lms $p1 stop; sleep 3; lms $p1 playlist play "$url"
	else lms $p2 stop; sleep 4; lms $p2 playlist play "$url"; fi
	sleep 25
	m=$(docker compose exec -T -u player players measure.py 4 3 1 | awk '{print $2, $3}' | tr '\n' ' ')
	echo "round $r $(date -u +%H:%M:%S) $m ars=$( [ "$mode" = ars ] && page)" | tee -a out/$tag.measure
done
lms $p1 stop; lms $p2 stop; lms $p3 stop; lms $p2 sync -
