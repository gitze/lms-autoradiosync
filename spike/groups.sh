#!/bin/bash
# groups.sh <tag> [group player id] [take]: Lyrion's own groups beside the relay (#24), on docker-compose.groups.yml.
#  a) sync group spike1+extra3 plays the station, spike2+extra4 play it through the relay
#  c) spike2 joins that sync group while it plays, then leaves it again
#  d) the group starts first, then a relay player; and the other way round
#  f) spike1 plays on the relay, its group partner extra3 is switched on, then off again
#  b) a Groups-plugin group player (its id as 2nd argument; members spike1+extra3) beside spike2+extra4
#  e) that group player takes spike1 from the relay: on play, and on resume after spike1 played on its own; spike1
#     plays on its own once the group stopped; spike1 pauses and resumes the group
#  g) extra3, playing another station, takes spike1 from the relay into its sync group
# take: only f, g and e. They check that a group in use wins (ok/FAIL in out/<tag>.events, exit 1 on a FAIL; only with the plugin on).
# After each step: measure.py (spike1 left, spike2 right: + = spike2 later), Lyrion's status of the players, the
# plugin's settings page (out/<tag>-<step>.html). gaps.py records spike1/spike2 the whole time.
# Output (UTC): out/<tag>.events, out/<tag>.measure, out/<tag>.status, out/<tag>.gaps; plugin log in server.log
set -u
cd "$(dirname "$0")"
tag=$1 group=${2:-} only=${3:-}
C="docker compose -f docker-compose.yml -f docker-compose.load.yml -f docker-compose.groups.yml"
A=http://radio:8000/live.mp3
B=http://radio:8000/two.mp3
log=${LMS_CONFIG:-.lms-config}/logs/server.log
s1=02:00:00:00:00:01 s2=02:00:00:00:00:02 x3=02:00:00:00:01:03 x4=02:00:00:00:01:04
n=0 rc=0
ev() { echo "$(date -u +%H:%M:%S.%N | cut -c1-12) $*" | tee -a out/$tag.events; }
lms() { ./lms.sh "$@" > /dev/null; }
look() {    # look <step>: after 25 s, where the players are, what they play, how far apart spike1 and spike2 are
	sleep 25; n=$((n + 1))
	for p in $s1 $s2 $x3 $x4 $group; do echo "$(date -u +%H:%M:%S) $1 $p $(./lms.sh $p status - 1)"; done >> out/$tag.status
	curl -s "http://127.0.0.1:${LMS_PORT:-9000}/plugins/AutoRadioSync/settings.html" > out/$tag-$n.html
	$C exec -T -u player players measure.py 10 3 0 | sed "s/^/$1 /" >> out/$tag.measure
}
mark() { sleep 1; from=$(($(wc -l < $log) + 1)); }    # grouped looks at the plugin's log from here on
res() { if [ -z "$2" ]; then ev "ok   $1"; else ev "FAIL $1: $2"; rc=1; fi; }
heard() { awk -v s="$1" '$1 == s { v = substr($3, 8) } END { print v }' out/$tag.measure; }    # last offset, n/a if one is silent
# grouped <step>: spike1 plays in a group with extra3, and the plugin neither lists nor touches them
grouped() {
	./lms.sh $s1 status - 1 | grep -q '"sync_master"' || res "$1" "spike1 is in no group"
	[ "$(heard $1)" != n/a ] || res "$1" "spike1 or spike2 is silent"
	res "$1: spike1 is the group's" "$(grep -oE '<div>(spike1|extra3):' out/$tag-$n.html
		tail -n +$from $log | grep -E '(spike1|extra3) (is|resumes|started)|vs (spike1|extra3):')"
}
# relayed <step>: spike1 is on the relay, in sync with spike2
relayed() {
	grep -q '<div>spike1:' out/$tag-$n.html || res "$1" "spike1 is not on the settings page"
	res "$1: spike1 is in sync with spike2" "$(heard $1 | awk '!/^[-+0-9.]+$/ || $1 > 20 || $1 < -20 { print "offset " $1 }')"
}
# the group player first: Groups does not take back a playing member that was stopped on its own
stopall() { for p in $group $s1 $s2 $x3 $x4; do lms $p stop; done; for p in $s1 $s2 $x3 $x4; do lms $p sync -; done; sleep 5; }

: > out/$tag.events; : > out/$tag.measure; : > out/$tag.status
lms "" debug plugin.autoradiosync INFO
stopall
$C exec -T -u player players gaps.py $([ -n "$group" ] && [ -z "$only" ] && echo 1300 || echo 600) 0.05 > out/$tag.gaps &    # about the length of the run
gp=$!

if [ -z "$only" ]; then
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
fi

ev "f: spike1 on the relay, extra3 of its sync group is switched on"
lms $x3 power 0; lms $s1 sync $x3; sleep 2
lms $s2 playlist play $A; sleep 3; lms $x4 playlist play $A; sleep 3; lms $s1 playlist play $A; sleep 15
lms $x3 power 1; mark
look f-on; grouped f-on
ev "f: extra3 is switched off again"
lms $x3 power 0
look f-off; relayed f-off
lms $x3 power 1; stopall

ev "g: extra3 plays another station and takes spike1 from the relay into its sync group"
lms $s2 playlist play $A; sleep 3; lms $x4 playlist play $A; sleep 3; lms $s1 playlist play $A; sleep 5
lms $x3 playlist play $B; sleep 10
lms $x3 sync $s1; mark
look g; grouped g
stopall

if [ -n "$group" ]; then
	ev "e: spike2, extra4, spike1 on the relay, then the group player plays"
	lms $s2 playlist play $A; sleep 3; lms $x4 playlist play $A; sleep 3; lms $s1 playlist play $A; sleep 15
	lms $group playlist play $A; mark
	look e-play; grouped e-play
	ev "e: spike1 pauses and resumes the group"
	lms $s1 pause 1; sleep 5; lms $s1 pause 0; mark
	look e-member; grouped e-member
	ev "e: the group player stops, spike1 plays the station on its own"
	lms $group stop; sleep 3; lms $s1 playlist play $A
	look e-stop; relayed e-stop
	ev "e: the group player plays and pauses, spike1 plays on its own, the group player resumes"
	lms $group playlist play $A; sleep 10; lms $group pause 1; sleep 3
	lms $s1 playlist play $A
	look e-paused; relayed e-paused
	lms $group pause 0; mark
	look e-resume; grouped e-resume
	stopall
fi
wait $gp
ev done
exit $rc
