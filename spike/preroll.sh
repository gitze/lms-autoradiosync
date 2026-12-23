#!/bin/sh
# preroll.sh <tag> [url]: spike1 plays a station that sends every new connection an ad first; once it is over spike2
# tunes in, plays, and stops. Prints what each player is heard playing: spike1 must hear the ad only once, at its start.
# SYNC=1: spike2 joins spike1's Lyrion sync group instead. WAIT: seconds spike2 plays (default 23).
# Output: out/<tag>.txt
set -u
cd "$(dirname "$0")"
out=out/$1.txt url=${2:-http://radio:8000/live-ad.mp3}
p1=02:00:00:00:00:01 p2=02:00:00:00:00:02
say() { echo "$(date -u +%H:%M:%S) $*" >> $out; }
lms() { ./lms.sh "$@" > /dev/null; }
: > $out
lms "" debug plugin.autoradiosync INFO
lms $p2 sync -; lms $p2 stop
docker compose exec -T players heard.py $((57 + ${WAIT:-23})) | sed 's/^/  /' >> $out & sleep 2
say "2 s: spike1 plays"
lms $p1 playlist play "$url"; sleep 26
say "28 s: spike2 comes"
if [ -n "${SYNC:-}" ]; then lms $p1 sync $p2; else lms $p2 playlist play "$url"; fi
sleep ${WAIT:-23}
docker compose exec -T players measure.py 5 | sed 's/^/  /' >> $out
say "spike2 stops"
if [ -n "${SYNC:-}" ]; then lms $p2 sync -; fi
lms $p2 stop
wait
lms $p1 stop
grep -a AutoRadioSync ${LMS_CONFIG:-.lms-config}/logs/server.log | tail -12 | cut -c1-200 >> $out
cat $out
