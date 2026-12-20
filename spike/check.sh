#!/bin/sh
# check.sh <lms tag>: the #19/#42 checks against one Lyrion image, unattended, local test radio only.
# Exits 1 if a check fails. Output in check-out/<tag>/: result.txt, measure-*.txt, server.log, squeezelite logs.
# Side by side with other spikes: set COMPOSE_PROJECT_NAME, LMS_PORT and CLI_PORT as for docker compose.
set -u
cd "$(dirname "$0")"
tag=${1:?usage: check.sh <lms tag>}
export LMS_TAG=$tag COMPOSE_PROJECT_NAME=${COMPOSE_PROJECT_NAME:-check}
R=check-out/$tag
export LMS_CONFIG=./$R/config
p1=02:00:00:00:00:01 p2=02:00:00:00:00:02
live=http://radio:8000/live.mp3
rc=0

say() { echo "$(date -u +%H:%M:%S) $*" | tee -a $R/result.txt; }
ok() { if [ "$1" = 0 ]; then say "ok   $2"; else say "FAIL $2"; rc=1; fi; }
lms() { ./lms.sh "$@" > /dev/null; }
# established TCP connections to the radio's port 8000 (hex 1F40) seen from inside one container
conns() { docker compose exec -T "$1" cat /proc/net/tcp /proc/net/tcp6 | awk '$3 ~ /:1F40$/ && $4 == "01"' | wc -l | tr -d ' '; }
# relay = from the LMS container, direct = players fetching the station themselves
streams() { r=$(conns lms) d=$(conns players); say "     radio connections: relay=$r direct=$d"; }
# measure.py <seconds> <repeats> <pause>, ok only if every reading is under 20 ms
measure() {
	docker compose exec -T players measure.py "$@" > $R/measure-$name.txt
	sed 's/^/     /' $R/measure-$name.txt | tee -a $R/result.txt
	awk '{ n++; v = substr($2, 8) + 0 } $2 ~ /n\/a/ || v > 20 || v < -20 { bad++ } END { exit !(n && !bad) }' $R/measure-$name.txt
}

rm -rf $R && mkdir -p $R/config out || exit 1
chmod a+w out    # squeezelite logs there as uid 1000; on Linux the dir is the caller's or root's
trap 'cp out/spike?.log $R/ 2>/dev/null; docker compose down > /dev/null 2>&1' EXIT
docker compose up -d --build > $R/compose.txt 2>&1 || { cat $R/compose.txt; exit 1; }
say "Lyrion $tag"

# server up and both players connected
for i in $(seq 90); do ./lms.sh "" player count ? 2>/dev/null | grep -q '"_count":2' && break; sleep 2; done
./lms.sh "" player count ? | grep -q '"_count":2'; ok $? "server up, both players connected"
./lms.sh "" version ? | sed 's/^/     /' >> $R/result.txt

page=$(curl -s -m 10 -w '%{http_code}' http://127.0.0.1:${LMS_PORT:-9000}/plugins/AutoRadioSync/settings.html)
case $page in *"sync_$p1"*"sync_$p2"*200) ok 0 "settings page 200, lists both players" ;; *) ok 1 "settings page 200, lists both players (got ${page##*[!0-9]})" ;; esac

lms $p1 playlist play $live; sleep 75
lms $p2 playlist play $live; sleep 10
streams; [ "$r" = 1 ] && [ "$d" = 0 ]; ok $? "both players on live.mp3 share one radio connection"
name=join; measure 10 4 5; ok $? "offset under 20 ms after spike2 joined 75 s late"

lms $p2 pause 1; sleep 15; lms $p2 pause 0; sleep 10
name=pause; measure 10 3 5; ok $? "offset under 20 ms after spike2 pause/play"

lms $p1 stop; lms $p2 stop; sleep 10
streams; [ "$r" = 1 ]; ok $? "station still open 10 s after both stopped (grace period)"
sleep 35
streams; [ "$r" = 0 ] && [ "$d" = 0 ]; ok $? "station closed 45 s after both stopped"

# default log level is WARN, so any line from the plugin is a warning or an error
docker compose exec -T lms cat /config/logs/server.log > $R/server.log
! grep -i autoradiosync $R/server.log | tee -a $R/result.txt | grep -q .; ok $? "no warning or error from the plugin in server.log"

# extra, reports only: TuneIn-like pre-roll playlist (#35, #39); spike1 alone plays the station after the ad as core does (#50)
lms $p1 playlist play http://radio:8000/preroll.m3u; sleep 25
streams; say "     extra: preroll.m3u station after the ad, alone: $([ "$d" = 1 ] && echo direct || echo NOT direct)"
t() { ./lms.sh $p1 time ? | sed -n 's/.*"_time":"*\([0-9.]*\).*/\1/p'; }    # a stuck player (#44) shows no change
t1=$(t); sleep 5; say "     extra: spike1 play time ${t1:-?} s, 5 s later $(t) s"
lms $p1 stop

say "$([ $rc = 0 ] && echo PASS || echo FAIL) Lyrion $tag"
exit $rc
