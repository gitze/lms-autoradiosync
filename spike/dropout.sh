#!/bin/bash
# dropout.sh <tag> [rounds] [seconds down]: six players on the relay (mixed setup), the station drops out, then
# who plays again and when (#56). Output (UTC): out/<tag>.events, out/<tag>.track; Lyrion's view in out/<tag>.status.
set -u
cd "$(dirname "$0")"
tag=$1 rounds=${2:-5} down=${3:-8}
C="docker compose -f docker-compose.yml -f docker-compose.load.yml -f docker-compose.mix.yml"
B=http://radio:8000/two.mp3
ev() { echo "$(date -u +%H:%M:%S.%N | cut -c1-12) $*" | tee -a out/$tag.events; }
lms() { ./lms.sh "$@" > /dev/null; }
ids() { ./lms.sh "" players 0 50 | python3 -c 'import json,sys; [print(p["playerid"]) for p in json.load(sys.stdin)["result"]["players_loop"] if p["connected"]]'; }
: > out/$tag.events; : > out/$tag.status
$C up -d --build; $C restart lms; sleep 60    # Lyrion loads the plugin as it is now
lms "" debug plugin.autoradiosync INFO
$C exec -T -u player players track.py $((rounds * 120 + 60)) 0.05 > out/$tag.track 2>&1 &
track=$!
for r in $(seq "$rounds"); do
	ev "round $r: all play B"; for id in $(ids); do lms $id playlist play $B; sleep 1; done; sleep 40
	ev "station down $down s"; $C exec -T radio touch /tmp/down; sleep "$down"; $C exec -T radio rm /tmp/down; ev "station back"
	sleep 45
	for id in $(ids); do echo "$(date -u +%H:%M:%S) $id $(./lms.sh $id status - 1)" >> out/$tag.status; done
	ev "stop all"; for id in $(ids); do lms $id stop; done; sleep 10
done
wait $track
ev done
