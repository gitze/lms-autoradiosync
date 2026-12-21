#!/bin/bash
# outside.sh <tag>: playback beside the relay on docker-compose.groups.yml (#24), run once with the plugin enabled and
# once disabled. Real radio plugins from the plugin repository (live: on spike1 and spike2; on demand: spike1), the
# UPnP bridge, and what the phone apps (Squeezer, iPeng) send: favourites, presets, play next / add, browse.
# Per case after 25 s: Lyrion's status of the players (mode, time twice 5 s apart, duration, title, url), the plugin's
# log lines meanwhile, and measure.py (spike1 vs spike2) where both play. Output: out/<tag>.cases (UTC)
set -u
cd "$(dirname "$0")"
tag=$1
C="docker compose -f docker-compose.yml -f docker-compose.load.yml -f docker-compose.groups.yml"
A=http://radio:8000/live.mp3 B=http://radio:8000/two.mp3
s1=02:00:00:00:00:01 s2=02:00:00:00:00:02 up=$(./lms.sh "" players 0 50 | python3 -c 'import json,sys; print(next(p["playerid"] for p in json.load(sys.stdin)["result"]["players_loop"] if p.get("modelname") == "UPnPBridge"))')
log=.lms-config/logs/server.log
out=out/$tag.cases
lms() { ./lms.sh "$@" > /dev/null; }
st() {    # mode time duration title url of a player
	./lms.sh $1 status - 1 tags:dlu | python3 -c 'import json,sys; r=json.load(sys.stdin)["result"]; t=(r.get("playlist_loop") or [{}])[0]
print(r.get("mode"), "%.1f" % float(r.get("time") or 0), t.get("duration", "-"), repr((r.get("current_title") or t.get("title") or "")[:40]), (t.get("url") or "")[:70])'
}
case_() {    # case_ <name> <players...>: after its commands ran
	local name=$1; shift
	sleep 25
	{
		echo "== $(date -u +%H:%M:%S) $name"
		for p in "$@"; do echo "  $p a: $(st $p)"; done
		sleep 5
		for p in "$@"; do echo "  $p b: $(st $p)"; done
		awk -v from="$mark" 'index($0, "AutoRadioSync") && substr($0, 11, 12) >= from' $log |
			sed -E 's/^\[[^ ]+ ([0-9:.]+)\] Plugins::AutoRadioSync::[A-Za-z:_]+ \([0-9]+\) /  log \1 /' | head -n 12
		[ $# -ge 2 ] && [ "$1" = $s1 ] && [ "$2" = $s2 ] && $C exec -T -u player players measure.py 10 1 0 | sed 's/^/  /'
	} >> $out
	for p in "$@"; do lms $p stop; done; sleep 3
}
start() { mark=$(date -u +%H:%M:%S); }
both() { start; lms $s1 "$@"; sleep 4; lms $s2 "$@"; }

: > $out
lms "" debug plugin.autoradiosync INFO
for p in $s1 $s2 $up; do lms $p stop; done; sleep 3

start; lms $up playlist play $A; case_ "UPnP bridge plays the station" $up
both sverigesradio playlist play item_id:0.0.0; case_ "Sveriges Radio P1 live" $s1 $s2
both timesradio playlist play item_id:0; case_ "Times Radio live" $s1 $s2
both planetradio playlist play item_id:ce581a26.0.0.0.1; case_ "Planet Radio Absolute live (mp3)" $s1 $s2
both planetradio playlist play item_id:ce581a26.0.0.0.0; case_ "Planet Radio Absolute live (AAC)" $s1 $s2
start; lms $s1 sverigesradio playlist play item_id:1.2.0.0; case_ "Sveriges Radio on demand (news)" $s1
start; lms $s1 planetradio playlist play item_id:ce581a26.2.0.0.1.0; case_ "Planet Radio podcast episode" $s1

# what the apps send
lms $s1 favorites add url:$A title:SpikeFav
fav=$(./lms.sh $s1 favorites items 0 50 | python3 -c 'import json,sys; print(next(i["id"] for i in json.load(sys.stdin)["result"]["loop_loop"] if i["name"] == "SpikeFav"))')
both favorites playlist play item_id:$fav; case_ "favourite, played as the apps do" $s1 $s2
for p in $s1 $s2; do lms $p jivefavorites set_preset key:1 favorites_url:$A favorites_title:SpikePreset; done
both button preset_1.single; case_ "preset 1 (button)" $s1 $s2
start; lms $s1 playlist play $A; lms $s2 playlist play $B; sleep 8; lms $s1 playlist add $B; sleep 2; lms $s1 playlist index 1
case_ "add to the queue, then play it (spike1 to B beside spike2)" $s1 $s2
start; lms $s1 playlist play $A; sleep 8; lms $s1 playlist insert $B; sleep 2; lms $s1 playlist index +1
case_ "play next, then skip to it" $s1
{
	echo "== browse (counts)"
	for c in "radios 0 100" "apps 0 100" "tunein items 0 100" "sverigesradio items 0 100" "favorites items 0 100"; do
		echo "  $c: $(./lms.sh $s1 $c | python3 -c 'import json,sys; print(json.load(sys.stdin)["result"].get("count"))')"
	done
} >> $out
lms $s1 favorites delete item_id:$fav
echo done >> $out
