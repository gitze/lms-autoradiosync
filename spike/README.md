# Spike: measuring sync

Local Lyrion plus two squeezelite players (`spike1`, `spike2`) in Docker. Both players play into one virtual sound card: player 1 on the left channel, player 2 on the right. Recording that card and cross-correlating the channels gives the real audio offset between the players, independent of what Lyrion or the players report.

## Run

```bash
cd spike
docker compose up -d --build
./lms.sh 02:00:00:00:00:01 playlist play http://stream.srg-ssr.ch/srgssr/srf3/mp3/128
./lms.sh 02:00:00:00:00:02 playlist play http://stream.srg-ssr.ch/srgssr/srf3/mp3/128
docker compose exec players measure.py 20 10 10   # 20 s recordings, 10 times, 10 s apart
```

Positive offset: `spike2` plays later than `spike1`. Web UI: http://localhost:9000. Stop with `docker compose down`.

Several spikes side by side (e.g. one per git worktree): give each its own project name and ports, and use the same `LMS_PORT` for `lms.sh`:

```sh
export COMPOSE_PROJECT_NAME=spike7 LMS_PORT=9007 CLI_PORT=9107
docker compose up -d --build
./lms.sh 02:00:00:00:00:01 status
```

Local test station that can drop out: `http://radio:8000/live.mp3` (MP3 128k, ICY, noise, follows the wall clock like a live stream). `docker compose exec radio touch /tmp/down` takes it away (connections end, new ones are refused), `docker compose exec radio rm /tmp/down` brings it back.

## Limits

- Both players share the host clock, so this measures start alignment and stalls, **not clock drift**. Drift needs real players with their own clocks.
- The capture adds about 0.4 ms of bias (measured with a Lyrion sync group).

## Baseline results (2026-12-19, Lyrion 9.1.1, SRF 3 MP3 128k)

| Case | Offset | Note |
|---|---|---|
| Lyrion sync group | +0.4 ms, stable for 1 min | validates the measurement |
| Unsynced, second player started 7 s later | −6.0 … −6.7 s | the later player was *ahead*: different CDN node and buffer |
| Unsynced, both started at once | −104.6 ms, stable for 2.5 min | then +4.97 s, later +14.6 s |

The jumps in the last case were buffer underruns on `spike2` (its elapsed time fell 14.7 s behind `spike1`): the stream stalled, the player paused and resumed where it stopped. Lyrion logs nothing at WARN level.

## What this means for the relay

- Starting at the same moment is not enough: CDN node and buffer decide the offset (100 ms to several seconds).
- One shared source (the relay) removes the node differences, but **a stall on one player still pushes it seconds behind**. Small `skipAhead`/`pauseForInterval` steps cannot fix that; the relay needs a large-offset path (restart that player at the current station position).

## Relay results (2026-12-19, same setup, plugin at commit 400e49f)

| Case | Offset |
|---|---|
| second player joins | +1 … +25 ms |
| second player stops and rejoins (6 times) | −0.8 … +24 ms |
| 8 min steady after that, every 25 s | −2.0 … +3.1 ms |

Findings that shaped the code:

- `Slim::Networking::Async::HTTP` always sends `Icy-Metadata: 1`; unstripped metadata reached the decoder (+70 … +220 ms errors).
- Load balancers (SRF: `livestreaming-node-N`) redirect each player elsewhere; stations are keyed by the URL before the redirect.
- Play points come in bursts that are off by 0.4 … 13 s for several seconds while the audio is fine. The loop therefore needs 3 agreeing readings for small steps and 15 for steps over 1 s.
- `measure.py` reported −1 ms as +23776 ms until its lag range was limited to the recording length.

Not explained yet: one skip of 1.15 s (after 15 agreeing readings) left no trace in the audio, and the last reading of the run was −1447 ms (quality 0.80). Watch for this on real players.

### Station drop-out (#8, test station above)

| Case | Players afterwards | Offset after recovery |
|---|---|---|
| gone 5 s, after 25 s of play | both play again ~15 s after the drop (core retries after 5 and 10 s) | +0.8, +0.8, +7.2, +1.0, −0.2 ms (one −96 ms at quality 0.56) |
| gone 75 s | both play again at core's 4th retry (~90 s) | −3.2 ms, stable (first reading +140 ms at quality 0.58) |
| gone 330 s | core retries every 30 s, gives up after 5 min: both stop | – |
| gone 5 s (or ~0 s), 5 s after the station opened | both stop, station played directly for 10 min | – |

Without the plugin (players opted out) core behaves the same: back after ~15 s; stops when the drop comes in the first 10 s of play.

Bugs found and fixed:

- After a drop the plugin restarted its players (`playlist jump`). Core then rescans the URL, which fails while the station is down, and the players **stopped for good**. Now the relay's streams just end and core's own retry (`StreamingController::_RetryOrNext`, `_willRetry`) restarts them.
- Core retries only songs it knows are live, and it learns that only from headers it reads itself. The relay now marks its songs live.
- A retry that found the station still down marked it failed (played directly, unsynced, for 10 min), and a connection error (not a clean end) after a long run did too. Both now leave it to core's retry.

## AirPlay bridge (2026-12-19, #3)

Right channel replaced by an AirPlay path: squeeze2raop (pinned LMS-Raop build) sending to shairport-sync, a software AirPlay 1 receiver, in the same container. No real speaker needed.

```sh
export COMPOSE_PROJECT_NAME=spike3 LMS_PORT=9003 CLI_PORT=9103
docker compose -f docker-compose.yml -f docker-compose.airplay.yml up -d --build
./lms.sh 02:00:00:00:00:01 playlist play http://stream.srg-ssr.ch/srgssr/srf3/mp3/128
./lms.sh "" players 0 9                          # the bridge player's id (aa:aa:...)
./lms.sh <bridge id> playlist play http://stream.srg-ssr.ch/srgssr/srf3/mp3/128
docker compose exec -u player players measure.py 15 8 10
```

Bridge log: `out/squeeze2raop.log`. Results and verdict: `docs/adr/0001-bridge-players.md`. In this run `spike1` stalled for 9–12 s several times (its pulse stream had been reopened over 1500 times); the bridge followed it each time. The cause is not known.

## Playback outside the relay (2026-12-19, #10)

Same spike plus a music folder, a plain file server and a throttled one (64 KB/s, about 4× real time for 128k MP3), the Podcast plugin with a local feed, and Material Skin from its git repo. Compose override and media were local to the run (`spike/out/`, not committed). Each case was played with the plugin enabled, then disabled in the server settings and the server restarted. Compared: `status` (mode, elapsed time advancing, duration, title, type, bitrate, seekable), the playlist, and whether the plugin opened a station.

| Case | Without plugin | With plugin | Same? |
|---|---|---|---|
| Local MP3 (`file://`) | plays, 60 s, seekable | same, no station | yes |
| Podcast episode (`podcast://`, Podcast plugin) | plays, 120 s, title from feed, seekable | same, no station | yes |
| Live radio, player excluded on its settings page | plays, ICY title, not seekable | same, not relayed | yes |
| Non-live MP3 over http (120 s file, `Content-Length`) | plays, 120 s, seekable | before fix: relayed, restarted ~20 ms later; after fix: station hands it back before the player gets audio, then as without | yes (after fix) |
| Same, 300 s file from the throttled server | plays to the end (300 s) | before fix: **stopped at 230 s**; after fix: direct, plays to the end (300 s) | yes (after fix) |
| Ogg Vorbis stream | plays, no duration | same, no station | yes |
| FLAC stream | plays, 120 s, seekable | same, no station | yes |
| Opus stream | plays | same, no station | yes |
| Alarm with a radio station | starts on time, plays the station | same (relayed, as intended) | yes |
| Favourite: radio station / FLAC stream | plays / plays, 120 s | same (radio relayed, FLAC not) | yes |
| Preset button (`button preset_1.single`) | plays the station | same; on an excluded player not relayed | yes |
| Don't Stop the Music (random tracks) | local track: adds 3 tracks; radio: adds none | same | yes |
| Material Skin | loads, shows title and station | same; its source list (`material-skin protocols`) also names `arsync:` as Auto-Radio-Sync | yes |
| Disable at runtime | – | Lyrion only marks the plugin `needs-disable` ("takes effect at next restart"); it keeps relaying until then. After the restart core's handlers are in place and radio plays directly; at shutdown `shutdownPlugin` restores them (`routing.t`) | as Lyrion does for every plugin |

Other plugins that look up the http handler: in core only `Slim::Music::Info::isPlaylistURL` (`handlerForProtocol`), which our subclass inherits unchanged; core checks handlers with `isa`, never by class name. Material Skin names a scheme's plugin by the second part of the handler's class name; relay wrappers of plugin stations were `Plugins::AutoRadioSync::HTTP::<handler>`, so Material would have shown Auto-Radio-Sync as the source of e.g. `sverigesradio://`. Fixed. A GitHub code search for `handlerForProtocol` in Perl found no other plugin (it hit the rate limit before `handlerForURL` was searched).

Known difference that stays: an https station that a scan redirects to http keeps core's HTTPS handler without the plugin and gets our HTTP handler with it (`currentTrackHandler` re-evaluates for both of our classes). Both read plain http the same way.

Bugs found and fixed:

- Core's scan lets a plain http MP3 start before it knows the duration (`Scanner::Remote`: "we can begin playing it now"), so `relays()` saw no duration and took a file for a live station. The relay then fetched it faster than real time, kept only the last 60 s, and ended the player's stream when the download ended. Now a response with `Content-Length` sends the file back to core before the player gets any of it.
- Material Skin's track source for plugin stations (above). Wrappers are now `<handler>::AutoRadioSync`.

## Next

Listening test on real players (own clocks, so drift is included).
