#!/bin/bash
# mixed.sh <tag> [rounds] [chaos minutes] [seed]: the 1.1 test in the mixed setup (docker-compose.mix.yml).
# Recorded: spike1, spike2 (squeezelite), air1, air2 (AirPlay bridges); unrecorded: extra3, extra4.
# Stations: A = http://radio:8000/live.mp3, B = http://radio:8000/two.mp3.
# First `rounds` scripted rounds (~24 min each: solo, hand-over, bridges joining, pause/stop, stalls, station
# change, drop-out, simultaneous start), then `chaos` minutes of random events (seeded) for edge cases.
# track.py records the whole run (offsets every 2 s, gaps from 50 ms); after each event and its settling
# time the Lyrion status of the recorded players is saved. Stops the containers at the end.
# Output (UTC): out/<tag>.events, out/<tag>.track, out/<tag>.status; plugin log in .lms-config/logs/server.log
set -u
cd "$(dirname "$0")"
tag=$1 rounds=${2:-6} chaos=${3:-240} seed=${4:-1}
C="docker compose -f docker-compose.yml -f docker-compose.load.yml -f docker-compose.mix.yml"
A=http://radio:8000/live.mp3 B=http://radio:8000/two.mp3
declare -A ID=([spike1]=02:00:00:00:00:01 [spike2]=02:00:00:00:00:02 [extra3]=02:00:00:00:01:03 [extra4]=02:00:00:00:01:04)
REC="spike1 spike2 air1 air2"
ev() { echo "$(date -u +%H:%M:%S.%N | cut -c1-12) $*" | tee -a out/$tag.events; }
lms() { ./lms.sh "$@" > /dev/null; }
snap() {    # Lyrion's view of the recorded players after an event has settled
	for n in $REC; do echo "$(date -u +%H:%M:%S) $n $(./lms.sh ${ID[$n]} status - 1 tags:a)"; done >> out/$tag.status
}
settle() { sleep "$1"; snap; }
url() { [ "$1" = A ] && echo $A || echo $B; }
play() { ev "$1 play $2"; lms ${ID[$1]} playlist play "$(url $2)"; }
stop() { ev "$1 stop"; lms ${ID[$1]} stop; }
pause() { ev "$1 pause $2 s"; lms ${ID[$1]} pause 1; sleep "$2"; ev "$1 resume"; lms ${ID[$1]} pause 0; }
stopplay() { ev "$1 stop $2 s"; lms ${ID[$1]} stop; sleep "$2"; play "$1" "$3"; }
power() { ev "$1 power off $2 s"; lms ${ID[$1]} power 0; sleep "$2"; ev "$1 power on"; lms ${ID[$1]} power 1; }
freeze() {    # freeze <container> <comm> <cmdline match> <seconds>
	$C exec -T "$1" sh -c "for p in /proc/[0-9]*; do [ \"\$(cat \$p/comm 2>/dev/null)\" = $2 ] && grep -qa '$3' \$p/cmdline && kill -STOP \${p#/proc/} && sleep $4 && kill -CONT \${p#/proc/}; done"
}
stall() {    # a player stops taking audio for a while
	ev "$1 stall $2 s"
	case $1 in
	spike*) freeze players squeezelite "$1" "$2" ;;
	air*) freeze "$1" shairport-sync "$1.conf" "$2" ;;    # each in its own container
	bridge) freeze players squeeze2raop squeeze2raop "$2" ;;
	esac
}
rstall() { ev "station stall $1 s"; freeze radio python3 radio.py "$1"; }
rdown() { ev "station down $1 s"; $C exec -T radio touch /tmp/down; sleep "$1"; $C exec -T radio rm /tmp/down; ev "station back"; }
at_once() {    # at_once <station> <player>...: all start at the same moment (a bare `wait` would wait for track.py)
	local s=$1 pids=(); shift
	for x in "$@"; do lms ${ID[$x]} playlist play "$(url $s)" & pids+=($!); done
	wait "${pids[@]}"
}
stopall() { for n in "${!ID[@]}"; do lms ${ID[$n]} stop; done; }

: > out/$tag.events; : > out/$tag.status
$C up -d --build; $C restart lms; sleep 60    # Lyrion loads the plugin as it is now; the players announce themselves
lms "" debug plugin.autoradiosync INFO
stopall; sleep 3

# which bridge plays on which recorded channel: name them air1 (channel 3) and air2 (channel 4).
# Right after Lyrion's restart a bridge may not play yet (cold AirPlay session): up to 3 tries
for try in 1 2 3; do
[ -n "${ID[air1]:-}" ] && [ -n "${ID[air2]:-}" ] && break
for id in $(./lms.sh "" players 0 50 | python3 -c 'import json,sys; [print(p["playerid"]) for p in json.load(sys.stdin)["result"]["players_loop"] if p["playerid"].startswith("aa:aa") and p["connected"]]'); do
	lms $id playlist play $A; sleep 12
	ch=$($C exec -T -u player players sh -c 'timeout 3 parec -d rec.monitor --format=s16le --rate=44100 --channels=4 --no-remix --channel-map=front-left,front-right,rear-left,rear-right --raw | python3 -c "import numpy as n,sys; print(int(n.argmax(n.frombuffer(sys.stdin.buffer.read(),\"<i2\").reshape(-1,4).astype(float).std(0))))"')
	lms $id stop; sleep 2
	case $ch in 2) ID[air1]=$id; lms $id name air1 ;; 3) ID[air2]=$id; lms $id name air2 ;; esac
done
done
[ -n "${ID[air1]:-}" ] && [ -n "${ID[air2]:-}" ] || { ev "bridges not found"; exit 1; }
ev "start: air1=${ID[air1]} air2=${ID[air2]} rounds=$rounds chaos=$chaos seed=$seed"

$C exec -T -u player players track.py 36000 0.05 > out/$tag.track 2>&1 &

round() {
	play spike1 A; settle 40                 # alone: direct (#50)
	play spike2 A; settle 45                 # hand-over to the relay
	play air1 A; settle 45                   # a bridge joins (timed start, #51)
	play air2 A; settle 45                   # all four on A
	stopplay air1 6 A; settle 45
	pause air2 20; settle 45
	pause spike2 20; settle 45
	stopplay spike1 10 A; settle 45
	stall spike2 1.2; settle 45              # #53
	stall spike2 2.5; settle 45
	stall spike2 12; settle 60
	stall spike1 2.5; settle 45
	stall air1 2; settle 45                  # an AirPlay speaker stalls
	stall bridge 3; settle 45                # the bridge stalls: both bridges at once
	rstall 4; settle 45
	play spike2 B; settle 45                 # alone on B: direct
	play air2 B; settle 45                   # B to the relay
	play air1 B; settle 45
	play spike1 B; settle 45                 # all four on B, A closes
	play extra3 B; play extra4 B; settle 45
	rdown 8; settle 60                       # drop-out with six players on the relay
	play air2 A; settle 45                   # alone on A
	play air2 B; settle 45
	play spike2 A; sleep 2; play spike2 B; settle 45    # quick change there and back
	power air1 10; settle 45
	stop extra3; stop extra4; stop air1; settle 45
	stop air2; settle 45
	stop spike2; settle 60                   # spike1 alone on the relay: back to direct
	stop spike1; settle 10
	ev "all four at once"; at_once A spike1 spike2 air1 air2; settle 60
	stopall; settle 10
}
ref57() {    # ROUND=ref57: only the reference stalling under a second, and what must stay as it is (#57)
	# spike2 alone first, spike1 joins: spike1 ends up the reference (its stream is the older one after the hand-over)
	play spike2 A; settle 40; play spike1 A; settle 45; play air1 A; settle 45; play air2 A; settle 45
	for i in 1 2 3; do stall spike1 1.2; settle 45; done
	# spike2 alone reads 0.5 s ahead: the others' playDelay goes up (Lyrion's playDelay is >= 0)
	ev "spike2 reads 0.5 s ahead"; for p in spike1 air1 air2; do lms ${ID[$p]} playerpref playDelay 500; done; settle 30
	ev "spike2 reads right"; for p in spike1 air1 air2; do lms ${ID[$p]} playerpref playDelay 0; done; settle 30
	stall spike1 2.5; settle 45
	stall spike1 12; settle 60
	stopall; settle 10
}
for r in $(seq "$rounds"); do ev "=== round $r"; ${ROUND:-round}; done

# chaos: random events on random players for edge cases nobody scripted
ev "=== chaos"
RANDOM=$seed
end=$(( $(date +%s) + chaos * 60 ))
players=(spike1 spike2 air1 air2 extra3 extra4)
recs=(spike1 spike2 air1 air2)
st=(A B)
while [ "$(date +%s)" -lt $end ]; do
	n=${players[RANDOM % 6]} m=${recs[RANDOM % 4]} s=${st[RANDOM % 2]}
	case $((RANDOM % 16)) in
	0|1|2|3) play $n $s ;;
	4|5) stop $n ;;
	6) pause $m $((2 + RANDOM % 30)) ;;
	7) stopplay $m $((1 + RANDOM % 10)) $s ;;
	8) stall $m "$((RANDOM % 4)).$((RANDOM % 10))" ;;
	9) stall $m $((5 + RANDOM % 15)) ;;
	10) stall bridge $((1 + RANDOM % 5)) ;;
	11) rstall $((2 + RANDOM % 10)) ;;
	12) rdown $((3 + RANDOM % 20)) ;;
	13) power $m $((3 + RANDOM % 20)) ;;
	14) ev "burst: all four play $s"; at_once $s "${recs[@]}" ;;
	15) play $n $s; sleep $((RANDOM % 3)); play $m $s ;;
	esac
	settle $((15 + RANDOM % 60))
done

stopall; sleep 5
ev done
$C exec -T players sh -c 'for p in /proc/[0-9]*; do [ "$(cat $p/comm 2>/dev/null)" = python3 ] && grep -qa track.py $p/cmdline && kill ${p#/proc/}; done'; wait
$C stop
