#!/bin/bash
# pingpong.sh <ars|group> [minutes]: spike1 and spike2 on the test station, through AutoRadioSync or as a Lyrion sync group
# without the plugin. Counts the corrections and measures the audio offset in three phases of [minutes] (default 32):
#   clean  the players as they are
#   fault  spike2's play point steps by 12 ms every 12 s, its audio does not: the TECHO5 reading error of #38, emulated
#          with playDelay, which core and the plugin add to the play point alike
#   fault20  the same with minSyncAdjust 20 ms on both players
# Results: out/<ars|group>.txt, server log in out/<ars|group>.server.log
set -u
cd "$(dirname "$0")"
mode=${1:?usage: pingpong.sh <ars|group> [minutes]} min=${2:-32}
export LMS_TAG=${LMS_TAG:-9.1.1} LMS_CONFIG=./.lms-config-pingpong
[ "$mode" = group ] && export COMPOSE_FILE=docker-compose.yml:docker-compose.core.yml
p1=02:00:00:00:00:01 p2=02:00:00:00:00:02 url=http://radio:8000/live.mp3
R=out/$mode.txt
lms() { ./lms.sh "$@" > /dev/null; }
say() { echo "$(date -u +%H:%M:%S) $*" | tee -a "$R"; }
log() { docker compose exec -T lms cat /config/logs/server.log; }
corrections() { log | grep -E 'vs .*: (skip|pause|restart)|resync: (skipAhead|pauseFor)'; }

rm -rf "$LMS_CONFIG"; mkdir -p "$LMS_CONFIG" out; chmod a+w out; : > "$R"
trap 'log > out/$mode.server.log; kill $(jobs -p) 2>/dev/null; docker compose down > /dev/null 2>&1' EXIT
docker compose up -d --build > out/compose.txt 2>&1 || { cat out/compose.txt; exit 1; }
for i in $(seq 90); do ./lms.sh "" player count ? 2>/dev/null | grep -q '"_count":2' && break; sleep 2; done
lms "" debug plugin.autoradiosync INFO
lms "" debug player.sync INFO
for p in $p1 $p2; do say "minSyncAdjust $p: $(./lms.sh $p playerpref minSyncAdjust ? | sed 's/.*"_p2"://')"; done

if [ "$mode" = group ]; then
	lms $p1 sync $p2; sleep 2; lms $p1 playlist play $url
else
	lms $p1 playlist play $url; sleep 20; lms $p2 playlist play $url
fi
sleep 45    # started and corrected

phase() {    # name; the fault runs beside the measuring
	local name=$1 before end fault=
	before=$(corrections | wc -l) end=$((SECONDS + min * 60))
	say "== $name, $min min"
	if [ "$name" != clean ]; then
		(while :; do lms $p2 playerpref playDelay 12; sleep 12; lms $p2 playerpref playDelay 0; sleep 12; done) & fault=$!
	fi
	while [ $SECONDS -lt $end ]; do docker compose exec -T players measure.py 8 1 0 >> out/$mode.$name.offsets; sleep 12; done
	[ -n "$fault" ] && { kill $fault; wait $fault 2>/dev/null; lms $p2 playerpref playDelay 0; }
	corrections | tail -n +$((before + 1)) > out/$mode.$name.corrections
	say "corrections: $(wc -l < out/$mode.$name.corrections) (skip $(grep -c skip out/$mode.$name.corrections), pause $(grep -c pause out/$mode.$name.corrections))"
	say "audio offset: $(awk '{ v = substr($2, 8) + 0; if ($2 ~ /n\/a/) { na++; next } if (!n++ || v < lo) lo = v; if (n == 1 || v > hi) hi = v; if (n > 1 && (v - was > 5 || was - v > 5)) steps++; was = v }
		END { printf "%d readings, %+.1f ... %+.1f ms, %d steps over 5 ms, %d without audio", n, lo, hi, steps, na }' out/$mode.$name.offsets)"
	sleep 20
}
rm -f out/$mode.*.offsets
phase clean
phase fault
lms $p1 playerpref minSyncAdjust 20; lms $p2 playerpref minSyncAdjust 20
phase fault20
