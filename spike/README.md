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

Local test station that can drop out: `http://radio:8000/live.mp3` (MP3 128k, ICY, noise, follows the wall clock like a live stream). `docker compose exec radio touch /tmp/down` takes it away (connections end, new ones are refused), `docker compose exec radio rm /tmp/down` brings it back. `http://radio:8000/plain.mp3` is the same station without any ICY header or metadata.

More players for a load test (`extra3`, `extra4`, …, on their own unrecorded sound card; `spike1`/`spike2` are still measured):

```sh
EXTRA=10 docker compose -f docker-compose.yml -f docker-compose.load.yml up -d --build
```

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

## Station matrix (2026-12-19, #14)

Two players per station, `spike2` joining 3 s after `spike1`, then `measure.py 15 20 15` (20 readings over 10 min). Plugin at ed2d27c, `plugin.autoradiosync` at DEBUG. Times are UTC. Four other spikes and the 24-h soak test ran on the same Mac at the time.

| Station | Format | Route | Relayed | Offset (readings with quality ≥ 0.9) | Corrections | Player stalls > 1 s (spike1 / spike2) |
|---|---|---|---|---|---|---|
| SRF 3, `http://stream.srg-ssr.ch/srgssr/srf3/mp3/128` | MP3 128k, 48 kHz | http, redirect to `livestreaming-node-N` | yes | −8.3 … +4.7 ms (13 of 20) | 10 pause, 2 skip, 1 restart | 5 / 4, longest 10.9 s |
| Radio Paradise, `https://stream.radioparadise.com/mp3-320` | MP3 320k, 44.1 kHz | direct https | yes | −6.1 … +2.3 ms (17 of 20) | 2 pause, 1 skip | 0 / 0 |
| FIP hifi, `http://icecast.radiofrance.fr/fip-hifi.aac` | AAC-LC 192k, 48 kHz, no ICY metadata | direct http | yes (page shows 195 kbit/s) | −3.9 … +6.6 ms (12 of 20) | 9 pause, 4 skip | 4 / 4, longest 4.0 s |
| Swiss Classic, `https://stream.srg-ssr.ch/m/rsc_de/aacp_96` | HE-AAC 96k, 48 kHz | https → http → `livestreaming-node-N` | yes | −0.1 … +4.0 ms (13 of 20) | 6 pause, 6 skip, 2 restart | 2 / 10, longest 5.2 s |
| Local test station, `http://radio:8000/plain.mp3` | MP3 128k, 44.1 kHz, no ICY header at all | direct http | yes (page shows 128 kbit/s, measured) | −9.6 … +4.9 ms (8 of 20) | 12 pause, 8 skip, 19 of them 10–90 ms | 4 / 3, ~1.9 s, both at once |
| TuneIn Radio Swiss Jazz, `http://opml.radiotime.com/Tune.ashx?id=s6814` | MP3 128k, 48 kHz | m3u → https → http → `livestreaming-node-N` | yes, as `https://stream.srg-ssr.ch/m/rsj/mp3_128` (the playlist entry) | −23.9 … −22.0 ms (6 of 20) | 8 pause, 14 skip | 10 / 14, longest 10.5 s |
| Radio Paradise, `https://stream.radioparadise.com/aac-128` | AAC-LC 128k, 44.1 kHz | direct https | yes | +1.1 … +36.4 ms (14 of 20), median +2.1 | 5 pause, 8 skip | 1 / 1, 1.8 s, both at once |

All seven went through the relay; the admin page listed each station with both players. The plugin logged no warning. Stalls are counted from the plugin's DEBUG play points (station position lost against the wall clock, intended pauses left out).

- **The players stall, not the relay.** Squeezelite's output stops for 1–11 s (`pcm wait timeout` in `out/spike2.log`, no underrun), sometimes for both players at once (they share one PulseAudio). Most readings below quality 0.9 fall into such a stall. The plugin followed every stall: a stalled reference makes the others pause (e.g. SRF 3, 21:52:19, `spike1` lost 9.5 s, `spike2` paused 9.4 s); a stalled follower is skipped or restarted.
- **Stalls depend on the sample rate.** 48 kHz stations lost 21–72 s per player pair in 10 min, 44.1 kHz stations 0–13 s. The sink is 44.1 kHz, so PulseAudio resamples every 48 kHz stream. The Docker VM's load was 0.65 at the time, so CPU is not the cause. Probably a spike artefact; a 48 kHz sink would show it.
- **Stall times** (start, UTC): SRF 3 21:52:19, 21:53:19, 21:53:32, 21:55:34, 21:55:52 (10.9 s), 21:56:04, 21:56:09, 21:58:39; FIP 22:14:03–22:14:22 (four), 22:20:30, 22:23:00; Swiss Classic 22:25:11, 22:28:16–22:28:29 (four), 22:31:02–22:32:02 (four), 22:32:46, 22:33:51; local 22:35:59, 22:37:28, 22:42:07, 22:43:13; TuneIn 22:47:01–22:47:55 (six, one of 10.5 s), 22:50:04, 22:51:23, 22:54:29–22:57:03 (seven, one of 10.5 s); RP AAC 23:07:48.
- **Small corrections the audio did not need.** On the local station and RP AAC the plugin corrected 10–90 ms back and forth while the audio stayed within a few ms. On RP AAC, after skips of 45 and 18 ms (23:02:10, 23:02:19), `spike2` measured +36 ms, then +27 ms for 3 min, i.e. *later*, although a skip moves it earlier. Two skips at 23:05:55 and 23:06:04 brought it back to +1.7 ms. Cause not known.
- **TuneIn −22.7 ms.** The six clean readings all lie at −22 … −24 ms; the plugin did not see it as an offset. Only six clean readings in the stalliest run, so this may be chance; re-check on real players.
- TuneIn's chain of playlist and two redirects needs nothing special: the station is keyed by the playlist entry, before the redirects.
- A station without `icy-br` falls back to 128 kbit/s for the size of its 60 s buffer (`Station::bps`); at 320 kbit/s that would hold 24 s. No such station found in the wild, so not tested.

## Load (2026-12-19, #15)

Three stations with four players each at once: SRF 3 (`spike1`, `spike2`, `extra3`, `extra4`), RP MP3 320 (`extra5`–`extra8`), Swiss Classic HE-AAC (`extra9`–`extra12`), 23:11–23:27 UTC. `plugin.autoradiosync` at INFO. CPU from the Perl process's CPU time, RSS from `ps`, both inside the LMS container, sampled every 30 s.

| | 12 players connected, idle | 3 stations × 4 players, 16 min |
|---|---|---|
| Lyrion CPU | ~0 % | 31 CPU-s in 946 s = **3.3 % of one core** (`docker stats` 2.2–6.7 %) |
| Lyrion RSS | 157 MB | **163 MB**, flat after the start |
| Container memory (`docker stats`) | 158 MiB | 165 MiB |
| Measured pair (`spike1`/`spike2`, SRF 3) | – | −6.5 … +4.0 ms (11 of 30 readings with quality ≥ 0.9) |
| Corrections | – | 271 across the 9 followers (SRF 3: 122, RP: 79, Swiss Classic: 70), 23 of them over 1 s |

The clean readings stay within a few ms as with two players. The rest are stalls again, now also in the extra container (RP at 44.1 kHz had 79 corrections here against 3 with two players). Large ones: 23:16:32 `spike1` (reference) lost 8.5 s and its three followers paused 8.5 s together; `spike2` was silent through the whole 23:16:46–23:17:01 recording and was restarted at 23:17:33 (−36.3 s); `extra3`/`extra4` were restarted at 23:14:46 (+10.5 s).

What it means for a small LXC: this is one Apple-silicon core inside the Docker VM, and the CPU figure includes the INFO lines of 271 corrections. A small LXC (one or two cores of an N100/J4125 class CPU) is perhaps 2–3 times slower per core for Perl, so expect roughly 5–10 % of one core for 12 relayed players on 3 stations, and about +6 MB of RSS over idle (the ring buffers are 60 s per station: 0.7–2.4 MB). A 512 MB LXC is enough. Not measured: the same 12 players without the plugin, so how much of the 3.3 % is core's own streaming.

## Next

Listening test on real players (own clocks, so drift is included).
