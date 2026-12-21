#!/bin/bash
# groups.sh <tag> [group player id]: Lyrion's own groups beside the relay (#24), on docker-compose.groups.yml.
#  a) sync group spike1+extra3 plays the station, spike2+extra4 play it through the relay
#  c) spike2 joins that sync group while it plays, then leaves it again
#  d) the group starts first, then a relay player; and the other way round
#  b) a Groups-plugin group player (its id as 2nd argument; members spike1+extra3) beside spike2+extra4
# After each step: measure.py (spike1 left, spike2 right: + = spike2 later), Lyrion's status of the players, the
# plugin's settings page (out/<tag>-<step>.html). gaps.py records spike1/spike2 the whole time.
# Output (UTC): out/<tag>.events, out/<tag>.measure, out/<tag>.status, out/<tag>.gaps; plugin log in server.log
set -u
cd "$(dirname "$0")"
tag=$1 group=${2:-}
C="docker compose -f docker-compose.yml -f docker-compose.load.yml -f docker-compose.groups.yml"
A=http://radio:8000/live.mp3
s1=02:00:00:00:00:01 s2=02:00:00:00:00:02 x3=02:00:00:00:01:03 x4=02:00:00:00:01:04
n=0
ev() { echo "$(date -u +%H:%M:%S.%N | cut -c1-12) $*" | tee -a out/$tag.events; }
lms() { ./lms.sh "$@" > /dev/null; }
look() {    # look <step>: after 25 s, where the players are, what they play, how far apart spike1 and spike2 are
	sleep 25; n=$((n + 1))
	for p in $s1 $s2 $x3 $x4 $group; do echo "$(date -u +%H:%M:%S) $1 $p $(./lms.sh $p status - 1)"; done >> out/$tag.status
	curl -s "http://127.0.0.1:${LMS_PORT:-9000}/plugins/AutoRadioSync/settings.html" > out/$tag-$n.html
	$C exec -T -u player players measure.py 10 3 0 | sed "s/^/$1 /" >> out/$tag.measure
}
stopall() { for p in $s1 $s2 $x3 $x4 $group; do lms $p stop; done; for p in $s1 $s2 $x3 $x4; do lms $p sync -; done; sleep 5; }

: > out/$tag.events; : > out/$tag.measure; : > out/$tag.status
lms "" debug plugin.autoradiosync INFO
stopall
$C exec -T -u player players gaps.py 600 0.05 > out/$tag.gaps &    # about the length of the run
gp=$!

ev "a: sync group spike1+extra3 plays, then spike2, extra4 on the relay"
lms $s1 sync $x3; sleep 2
lms $s1 playlist play $A; sleep 8
lms $s2 playlist play $A; sleep 3; lms $x4 playlist play $A
look a
ev "c: spike2 joins the sync group while playing"
lms $s2 sync $s1
look c-join
ev "c: spike2 leaves the sync group"
lms $s2 sync -; sleep 1; lms $s2 playlist play $A
look c-leave
ev "c: spike2 joins again, then leaves while the group plays (no new play)"
lms $s2 sync $s1; sleep 20; lms $s2 sync -
look c-leave2
stopall

ev "d1: group first, then a relay player"
lms $s1 sync $x3; sleep 2; lms $s1 playlist play $A; sleep 10
lms $s2 playlist play $A
look d1
stopall
ev "d2: relay players first, then the group"
lms $s2 playlist play $A; sleep 3; lms $x4 playlist play $A; sleep 10
lms $s1 sync $x3; sleep 2; lms $s1 playlist play $A
look d2
stopall

if [ -n "$group" ]; then
	ev "b: group player plays, then spike2, extra4 on the relay"
	lms $group playlist play $A; sleep 10
	lms $s2 playlist play $A; sleep 3; lms $x4 playlist play $A
	look b
	ev "b: group player stops, spike2 and extra4 play on"
	lms $group stop
	look b-stop
	ev "b: group player again while the relay plays"
	lms $group playlist play $A
	look b-again
	stopall
fi
wait $gp
ev done
