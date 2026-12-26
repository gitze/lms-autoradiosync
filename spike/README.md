# Spike: measuring sync

Local Lyrion plus two squeezelite players (`spike1`, `spike2`) in Docker. Both players play into one virtual sound card: player 1 on the left channel, player 2 on the right. Recording that card and cross-correlating the channels gives the real audio offset between the players, independent of what Lyrion or the players report.

## Run

```bash
cd spike
docker compose up -d --build
./lms.sh 02:00:00:00:00:01 playlist play http://stream.srg-ssr.ch/srgssr/srf3/mp3/128
./lms.sh 02:00:00:00:00:02 playlist play http://stream.srg-ssr.ch/srgssr/srf3/mp3/128
docker compose exec players measure.py 20 10 10   # 20 s recordings, 10 times, 10 s apart
docker compose exec players gaps.py 600            # 10 min without a break: silent gaps per player (stalls, pauses)
```

Positive offset: `spike2` plays later than `spike1`. Web UI: http://localhost:9000. Stop with `docker compose down`.

Several spikes side by side (e.g. one per git worktree): give each its own project name and ports, and use the same `LMS_PORT` for `lms.sh`:

```sh
export COMPOSE_PROJECT_NAME=spike7 LMS_PORT=9007 CLI_PORT=9107
docker compose up -d --build
./lms.sh 02:00:00:00:00:01 status
```

Local test station that can drop out: `http://radio:8000/live.mp3` (MP3 128k, ICY, noise, follows the wall clock like a live stream). `docker compose exec radio touch /tmp/down` takes it away (connections end, new ones are refused), `docker compose exec radio rm /tmp/down` brings it back. `http://radio:8000/plain.mp3` is the same station without any ICY header or metadata. `http://radio:8000/preroll.m3u` is a TuneIn-like playlist: a 5 s ad file (Content-Length, a new URL on every fetch), then the station (#35).

### On ars-spike (home server)

Long runs (soak, matrix) should not depend on the laptop staying awake. `ars-spike` is a Debian LXC with Docker on the home Proxmox (CT 122, 8 cores, 4 GB, `ssh ars-spike` as root). A spike takes about 250 MB and one core under load, so up to four can run at once; check `ssh ars-spike docker ps` before starting one, and use local Docker only when four already run. `remote.sh` copies this worktree to `ars-spike:/srv/spikes/$COMPOSE_PROJECT_NAME/` (without `.git`, `.lms-config*`, `out/`, `check-out/`), then runs the command in its `spike/` with `COMPOSE_PROJECT_NAME`, `LMS_PORT`, `CLI_PORT`, `LMS_TAG` and `LMS_CONFIG` as set locally. `COMPOSE_PROJECT_NAME` is required; give each spike its own name and ports, as above.

```sh
export COMPOSE_PROJECT_NAME=spike7 LMS_PORT=9007 CLI_PORT=9107
spike/remote.sh docker compose up -d --build
spike/remote.sh ./lms.sh 02:00:00:00:00:01 playlist play http://radio:8000/live.mp3
spike/remote.sh ./check.sh 9.1.1
spike/remote.sh -d ./soak.sh 12       # detached, 12 h: keeps running when the laptop sleeps
spike/remote.sh tail -f remote.log    # output of the detached run
spike/remote.sh docker compose down
```

Ports are bound to localhost on ars-spike; for the web UI: `ssh -N -L 9007:localhost:9007 ars-spike`, then http://localhost:9007. Results stay there (`ssh ars-spike cat /srv/spikes/spike7/spike/check-out/9.1.1/result.txt`).

More players for a load test (`extra3`, `extra4`, …, on their own unrecorded sound card; `spike1`/`spike2` are still measured):

```sh
EXTRA=10 docker compose -f docker-compose.yml -f docker-compose.load.yml up -d --build
```

## Limits

- Both players share the host clock, so this measures start alignment and stalls, **not clock drift**, unless `DRIFT_RATE` gives `spike2` a clock of its own (see "Drift and re-sync").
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

Not explained at the time: one skip of 1.15 s (after 15 agreeing readings) left no trace in the audio, and the last reading of the run was −1447 ms (quality 0.80). Explained below (#7).

## Offsets of seconds and skips "without effect" (#7, 2026-12-19, plugin at a56fc20)

`scenario.sh <tag> <url> [minutes]` plays both players on one station and then, every 75 s in turn: stalls one squeezelite (SIGSTOP for 0.4, 1.2, 2.5 or 12 s), stop/play, pause/play, on either player. `measure.py` records 10 s every 15 s; `STALLS=0` leaves out the stalls. Both players log slimproto/output (`out/spike1.log`, `out/spike2.log`), the plugin logs at DEBUG. A sampler noted each player's pulse sink input once a second (`pactl list sink-inputs`).

| Run (25 min each) | Corrections | Skips done in full | Readings with quality ≥ 0.9 | Behind live at the end |
|---|---|---|---|---|
| SRF 3 MP3, with stalls, a56fc20 | 20 pause, 9 skip, 17 restart | 9 of 9 | 24 of 26 within 30 ms | 74 s (restart loop) |
| Swiss Classic AAC, no stalls, a56fc20 | 18 pause, 13 skip | 13 of 13 | 61 of 61 within 30 ms | 33 s |
| SRF 3 MP3, with stalls, reference fix | 17 pause, 20 skip, 2 restart | 20 of 20 | 48 of 48 within 30 ms | 16 s |
| Swiss Classic AAC, with stalls, both fixes | 17 pause, 19 skip, 1 restart | 17 of 19 | 43 of 45 within 30 ms¹ | 25 s |

¹ The other two: −32.3 ms, and +2190.9 ms at the very end, during a stall the loop had not yet acted on.

**The jumps of seconds are xrun storms in the spike's audio chain, not the plugin.** squeezelite plays through ALSA's pulse plugin with a 40 ms buffer. On an underrun `snd_pcm_recover` makes the pulse plugin open a new stream, which underruns again at once. squeezelite logs nothing (each recover succeeds), but its pulse stream is re-created ten times a second for up to 12 s, and it plays almost nothing meanwhile. Example: spike1 21:02:56–21:03:01, sink input #1339 → #1390, elapsed +0.6 s in 5 s, measured −4703.3 ms. In the AAC run all seven jumps over 1 s without an event of the script (1.1 … 7.0 s either way) followed such a storm on the player that fell behind. Docker Desktop ran four spikes at the time, so pulse got CPU late. Real players have no pulse in between. The 5.5 s jump on AAC was most likely one of these, and so were the baseline's +4.97 and +14.6 s.

The play points follow these stalls exactly (plugin −5013 ms / audio +5013.8 ms, −4703 / −4703.3, −3679 / +3680.0), and one skip removes them.

**`strm a` does what Lyrion assumes.** `Squeezebox2::skipAhead` sends the interval in ms; squeezelite (`slimproto.c`, `output.c` `_output_frames`) drops that many frames from its output buffer and adds them to `frames_played`, so elapsed and audio move together. Of 61 skips in the four runs, 59 logged `skip N of N frames` (up to 375744 frames = 7.8 s), and the audio was within a few ms afterwards; the other two hit the first limit below. Limits: a skip beyond the output buffer content (about 9 s at 48 kHz with the default `-b`) drops the rest silently, and `strm a` cancels a running `strm p` pause.

The 1.15 s skip "without effect" was most likely such a stall on that player plus the skip that removed it, both between two measurements (25 s apart in that run). The final −1447 ms was a stall on the reference that the loop had not yet acted on. The announced bitrate (icy-br) was not the cause: it matches the real rate of both stations (SRF 3 CBR 128, Swiss Classic AAC-LC 48 kHz at 95.99 kbit/s).

Two plugin faults came out of these runs (fixed, tests in `t/align_loop.t`):

- **A stalled reference dragged everyone behind live.** The loop only ever corrected the newer listener: when the reference stalled, the healthy players were paused (6.9 s at once) or restarted back to it. In the MP3 run the group drifted 74 s behind live; the reference then lay outside the 60 s station buffer, a restarted player could only start at the buffer's oldest frame (14 s ahead), and was restarted every 15 s, 11 times. Now a reference more than 1 s behind is skipped forward, or restarted beyond 10 s.
- **Small steps took two skips.** After a 0.4 s stall the offset jumped to −382 ms; the loop acted once 5 of 8 readings showed it and skipped the mean, 241 ms, the rest 9 s later. Now it skips the median of the window.

Verification (last two rows of the table): every correction over 1 s now acts on the player that fell behind (22 of 22; 18 of them on the reference, which the old code would have followed back), there is no restart loop, and the group stays within 16–25 s of live. A second correction in the same direction within 12 s, the sign of a split step, went from 7 (mean) to 1 (median) in the same scenario.

Also seen: two skips of 9.1 and 9.5 s were done only up to 9.05 s, the output buffer content at 48 kHz (`skip 434592 of 456000 frames`). The loop removed the rest at the next correction. In one case (21:45:35) a full 3.02 s skip brought the offset to 0, and 4 s later a new storm on the same player put it at −4.55 s. Every 10 s recording spanned stall, skip and stall, so the audio never showed the fix: a skip "without effect" as in the first run. Skips do not cause storms: 1 of 25 skips over 0.5 s was followed by one within 10 s, against 8 % of all 10 s windows.

A spike with fewer artefacts would give squeezelite a larger ALSA buffer (`-a`), so that pulse hiccups no longer end in xrun storms: done in #33, see "Player stalls" below.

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
| Material Skin | loads, shows title and station | same; its source list (`material-skin protocols`) also named `arsync:` as Auto-Radio-Sync (the spike's test scheme, removed in #21) | yes |
| Disable at runtime | – | Lyrion only marks the plugin `needs-disable` ("takes effect at next restart"); it keeps relaying until then. After the restart core's handlers are in place and radio plays directly; at shutdown `shutdownPlugin` restores them (`routing.t`) | as Lyrion does for every plugin |

Other plugins that look up the http handler: in core only `Slim::Music::Info::isPlaylistURL` (`handlerForProtocol`), which our subclass inherits unchanged; core checks handlers with `isa`, never by class name. Material Skin names a scheme's plugin by the second part of the handler's class name; relay wrappers of plugin stations were `Plugins::AutoRadioSync::HTTP::<handler>`, so Material would have shown Auto-Radio-Sync as the source of e.g. `sverigesradio://`. Fixed. A GitHub code search for `handlerForProtocol` in Perl found no other plugin (it hit the rate limit before `handlerForURL` was searched).

Known difference that stays: an https station that a scan redirects to http keeps core's HTTPS handler without the plugin and gets our HTTP handler with it (`currentTrackHandler` re-evaluates for both of our classes). Both read plain http the same way.

Bugs found and fixed:

- Core's scan lets a plain http MP3 start before it knows the duration (`Scanner::Remote`: "we can begin playing it now"), so `relays()` saw no duration and took a file for a live station. The relay then fetched it faster than real time, kept only the last 60 s, and ended the player's stream when the download ended. Now a response with `Content-Length` sends the file back to core before the player gets any of it.
- Material Skin's track source for plugin stations (above). Wrappers are now `<handler>::AutoRadioSync`.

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
- **Stalls depend on the sample rate.** 48 kHz stations lost 21–72 s per player pair in 10 min, 44.1 kHz stations 0–13 s. The sink is 44.1 kHz, so PulseAudio resamples every 48 kHz stream. The Docker VM's load was 0.65 at the time, so CPU is not the cause. A spike artefact: see "Player stalls" below (#33).
- **Stall times** (start, UTC): SRF 3 21:52:19, 21:53:19, 21:53:32, 21:55:34, 21:55:52 (10.9 s), 21:56:04, 21:56:09, 21:58:39; FIP 22:14:03–22:14:22 (four), 22:20:30, 22:23:00; Swiss Classic 22:25:11, 22:28:16–22:28:29 (four), 22:31:02–22:32:02 (four), 22:32:46, 22:33:51; local 22:35:59, 22:37:28, 22:42:07, 22:43:13; TuneIn 22:47:01–22:47:55 (six, one of 10.5 s), 22:50:04, 22:51:23, 22:54:29–22:57:03 (seven, one of 10.5 s); RP AAC 23:07:48.
- **Small corrections the audio did not need.** On the local station and RP AAC the plugin corrected 10–90 ms back and forth while the audio stayed within a few ms. On RP AAC, after skips of 45 and 18 ms (23:02:10, 23:02:19), `spike2` measured +36 ms, then +27 ms for 3 min, i.e. *later*, although a skip moves it earlier. Two skips at 23:05:55 and 23:06:04 brought it back to +1.7 ms. See "Play points against the audio" below (#34).
- **TuneIn −22.7 ms.** The six clean readings all lie at −22 … −24 ms; the plugin did not see it as an offset. One MP3 frame lost at the join, see "Play points against the audio" below (#34).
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

## Player stalls (#33, 2026-12-20)

The players now run without the stalls of the runs above. squeezelite resamples every station to 44.1 kHz itself (`-r 44100-44100 -R`, libsoxr), so PulseAudio no longer resamples and only copies; the ALSA buffer is 400 ms instead of 40 (`-a 400:4`, from #12). Both in `players/start.sh` and `players/extra.sh`. (`-r 44100` alone is not enough: squeezelite then picks the "sync" rate 24 kHz for a 48 kHz station, and PulseAudio resamples again.)

`gaps.py` records both channels for 10 min without a break and lists runs of digital silence: a player whose pulse stream gets no data leaves exact zeros on its channel. Both players on one station, plugin at 703668e, spike12 (soak test) running beside it on the same Mac.

| Run (10 min each) | Silent gaps ≥ 0.2 s (spike1 / spike2) | of them ≥ 1 s | Silent in total | `pcm wait timeout` | Corrections |
|---|---|---|---|---|---|
| SRF 3 (48 kHz), as before | 24 / 47 | 7 / 7 | 17.8 / 25.5 s | 7 / 7 | 24 |
| SRF 3, `-r 44100-44100 -R` | 1 / 1 | 1 / 1 | 2.0 / 2.0 s | 1 / 1 | 7 |
| SRF 3, `-r 44100-44100 -R -a 400:4` | 0 / 0 | 0 / 0 | 0 | 0 / 0 | 1 (the join) |
| RP MP3 320 (44.1 kHz), `-r 44100-44100 -R -a 400:4` | 0 / 0 | 0 / 0 | 0 | 0 / 0 | 1 (the join) |

- **What stalled.** With PulseAudio resampling (speex, 48 → 44.1 kHz), the sink input of each player was re-created about 200 times in the first minute (`pactl list sink-inputs`): the xrun storms of #7/#12. Every `pcm wait timeout` hit both players within 10 ms and left 2 s of silence on both channels while PulseAudio went on writing silence into the sink, so the pulse server stopped serving its clients, not the host.
- **Play points in a stall.** squeezelite's elapsed runs on through the stall and then jumps back (23:53:02: +1.08 s, +0.81 s, then −0.87 s): one wrong reading of nearly a second per stall.
- **Now.** In both clean runs the play-point offset of the two players stayed within −4 … +3 ms over 600 ticks after the one correction at the join. Offsets measured in a spike from before this change (#7, #12, #14, #15) include these stalls.

## Play points against the audio (#34, 2026-12-20)

On the spike without stalls (#33), the play-point offset the loop works with (`pp:` lines, `plugin.autoradiosync` at DEBUG: position of `spike1` minus `spike2`) against `measure.py` on the same recording window. Plugin with the fix below unless noted (the local station, RP AAC and stall runs with an earlier form of it, which differs only at the join).

| Run | Readings | Audio | Play points − audio | Corrections |
|---|---|---|---|---|
| Local test station `plain.mp3` (MP3, 44.1 kHz), 10 min | 29 of 29 q = 1.00 | +2.0 ms, all | −1 … 0 ms | 1 (the join) |
| RP AAC 128 (44.1 kHz), 10 min | 29 of 29 q = 1.00 | +1.6 ms, all | −1.6 … +0.4 ms | 1 (the join) |
| RP AAC 128, 9 stalls of spike2 (SIGSTOP 440–480 ms) | 18 | +0.9 … +6.6 ms | −2.0 … +0.1 ms | 5 skips of 118–178 ms |
| Swiss Jazz (MP3, 48 kHz), 12 rejoins of spike2, plugin at 703668e | 12 | +0.6 … +26.0 ms | −0.7 ms (7×), **−25 ms (5×)** | 1 skip per join |
| Swiss Jazz, 12 rejoins, with the fix (lost frames counted) | 12 | +0.7 … +2.4 ms | −1.8 … −0.4 ms (joins lost 1 frame 4×, 2 frames 9×) | 1 per join |
| Swiss Classic (HE-AAC, 48 kHz), 10 min, **players as before #33** | 29 | stalls of 50 ms … 3.9 s | about −1 ms outside the stall windows | 13 |

**Stable −22 ms the loop did not see (TuneIn): a real fault, fixed.** Stations fill every MP3 frame's bit reservoir: no frame of SRF 3, Swiss Jazz or RP MP3 320 had `main_data_begin` 0. A player that starts on such a frame cannot decode it. squeezelite decodes MP3 with libmad (before mpg123), which drops each frame whose main data begins before the first frame's (`layer3.c`; squeezelite's `mad.c` skips it without output). Elapsed counts decoded audio only, so the play point says the player is where the loop expects, and the player is one or two frames (24 ms each at 48 kHz) ahead. Which of the two depends on the join frame: on Swiss Jazz 63 % of frames are followed by one whose reservoir reaches back past them (SRF 3 34 %, RP MP3 320 0 %, the test station 99 %). In the rejoin series above, 5 of 12 joins sat one frame off the other player while the play points said 0. Now the relay counts those frames into the stream's start: elapsed 0 is the first frame the decoder can play (`Align::lostFrames`, `ProtocolHandler::sysread`, tests in `t/relay.t`). A first version picked a start frame that loses only one frame; that cannot work on the test station, where nearly every frame loses two (it played that station directly, "no MP3/AAC frames"). Not covered: a decoder that plays lost frames as silence instead of dropping them (mpg123 may) would now be 1–2 frames behind where the loop thinks; not tested.

**Back-and-forth corrections of 10–90 ms (local station, RP AAC): a spike artefact.** With the stalls gone, both stations got one correction at the join and none after, and the audio stayed at one value for 10 min. With the players set up as before #33, the same loop made 13 corrections in 10 min, pause and skip in turn; the play points matched the audio in every window without a stall. The offsets were real: short stalls (14 gaps of 0.2–1.1 s on spike2) put one player or the other behind, and the loop removed them. The clean readings of #14 (quality ≥ 0.9) were the windows without such a stall.

**A skip that made the player later (RP AAC, 23:02): not seen again.** On the clean spike, 13 skips (5 after stalls, 8 at joins) left the audio within 2 ms of where the play points put it, also when an underrun re-created the player's pulse stream (sink input #4 → #8). With the old players, play points and audio still agreed outside stall windows. The #14 run had stalls on both players and its logs are gone, so the 3 min at +27 … +36 ms cannot be replayed; most likely they came from those stalls. No plugin change.

## Soak test (2026-12-20, #12)

`./soak.sh [hours] [station]` plays both players on one station. Every 10 min it records three offset readings (`measure.py 10 3 2`), Lyrion's CPU and memory, the RSS of its perl process and the open relay stations. Every 2 h it stops both players, waits 60 s and starts them again. Output goes to `out/soak.csv`; the plugin logs corrections and play points at DEBUG in `.lms-config/logs/server.log` (UTC). The run below is `soak-12.csv`: Swiss Classic AAC 96k, 8 h (00:49–08:39), plugin at commit 98c7db3, 4 starts.

| | Result |
|---|---|
| Offset, 123 readings (3 per sample, first sample after each start left out) | min +1.2 ms, median +1.5 ms, max +2.8 ms |
| First sample after a start | +200, +37, +1.2 ms on the first start (still settling); +1.5 … +2.8 ms after the three restarts |
| Corrections | 8 in 8 h: −164 and −161 ms right after a start, the other six 12–37 ms (6 skips, 2 pauses); no restarts, no warnings |
| Lyrion CPU | 0.5–1.7 %, idle 0.02 % with players stopped |
| Stations with players stopped 60 s | 0 every time: stations close |
| RSS during play | flat to the KB within each 2-h period (e.g. 142,184 KB from 04:01 to 04:55) |
| RSS with players stopped | 141.1 → 142.2 → 143.3 MB, then 144.7 MB playing: **+0.9 … 1.4 MB per stop/start** |

The memory steps were a leak: `_tick` keeps the reference listener in `$station->{ref}`, and the listener holds the station, so no closed station (60 s of audio plus frame index, ~1 MB) was ever freed. Fixed in 794311a. Eight stop/start cycles, 3.5 min apart, after the fix: RSS with players stopped 141.0, 141.3, 141.3, 142.0, 142.1, 142.1, 142.1 MB (cycles 2–8), 0 stations each time.

Verdict for #12: offset passes (max 2.8 ms < 20 ms). Memory failed in the soak run because of the leak; after the fix it no longer grows per station. An 8-h run with the fix is still to be done.

Spike findings on the way (two earlier runs discarded):

- **Players crawled at 1/10 speed.** With squeezelite's default ALSA buffer (40 ms) a short host hiccup underran it; squeezelite then recovered, the ALSA pulse plugin opened a new pulse stream, `snd_pcm_delay` on the not-yet-ready stream returned `-EIO`, squeezelite slept 100 ms and wrote one 10-ms period, which underran again. One player played at ~0.08× for 10–25 s several times an hour (pulse sink-input id +10/s), and the plugin rightly restarted it at −20 … −30 s. `handle_underrun false` did not stop it. `players/start.sh` now opens ALSA with 400 ms (`-a 400:4`; from 500 on squeezelite reads the value as frames, not ms): 15 min with a reading every 15 s, no stream reopened, play points within 3–5 ms of the audio.
- **squeezelite-pulseaudio (native output) is not usable here**: with the default 2-s pulse buffer its play points jump by up to 2 s; with `PULSE_LATENCY_MSEC=60` they are steady, but small skips and pauses barely move the audio while they move the play points: the audio sat at +50 ms while the plugin saw −3 ms.
- **Restart loop (plugin bug, fixed in 98c7db3).** A reference that fell more than the 60-s ring buffer behind live could not be joined: the other player started on the oldest frame, ran ahead and was restarted every 15 s. A listener behind the buffer is no longer the reference, so it rejoins the others.
- A skip larger than the audio the player holds empties its output buffer (squeezelite drops the frames at once). In the spike that was one trigger of the crawl above; on a real player it would be a dropout. The loop only checks for 0.5 s in the output buffer before it measures, not before it skips.

## Small corrections back and forth (#38, 2026-12-20)

On the home server TECHO5 players got 10–14 ms corrections, pause and skip in turn, the second one at the first window after the first (10–14 s: SETTLE plus 8 readings), and several players the same one in the same second (the reference's reading moved). The readings' error holds a level for many seconds and then steps by ~10 ms, so 8 readings in a row agree and a 10 ms level passes the 3-standard-error test. squeezelite lands pause and skip to the frame (`output.c`), so each correction moved the audio, and the next step of the error undid it. The loop now acts on small offsets only from 20 ms (`ACT`), and still corrects them to 0.

Spike, Swiss Classic AAC, 12 min each: `spike2`'s `playDelay` toggled 0/12 ms every 12 s (`playerpref`), which moves its play point but not its audio, like the TECHO5 error.

| | Corrections after the join | Audio (`measure.py`, 48 readings) |
|---|---|---|
| Before (d5f27ad) | 59, skip −10 … −12 and pause +10 … +12 in turn, every ~12 s | 0 or −10 … −13 ms, back and forth |
| With `ACT` | 0 | −1.9 ms, all 48 |
| With `ACT`, `playDelay` held at 25 ms, then back to 0 | 1 each way: skip 28 ms, pause 24 ms | +3.1 → −23.9 → −0.9 ms |

## Lyrion 9.0 (2026-12-20, #19)

`install.xml` allows 9.0 and later; everything above ran on 9.1.1. The image `lmscommunity/lyrionmusicserver` has 9.0.0 (earliest), 9.0.1, 9.0.2, 9.0.3 and 9.0.4 (latest). `LMS_TAG=9.0.0 docker compose up -d` runs the spike on one of them (fresh `.lms-config` per version). Per station: `spike1` plays, `spike2` joins 75 s later, `measure.py 10 4 5`, `spike2` pause 15 s / play, `measure.py 10 3 5`, both stop. Connections counted in the LMS container (`/proc/net/tcp`, established to port 80/443/8000). Plugin as of d5f27ad (before the 20-ms threshold of #38, which adds no core call), `plugin.autoradiosync` at DEBUG.

| Check | 9.0.0 | 9.0.4 |
|---|---|---|
| Plugin loads, no warning or error in `server.log` | yes | yes |
| `/plugins/AutoRadioSync/settings.html` | 200, player list shown | 200, player list shown |
| SRF 3 MP3 (http, redirect): one radio connection for both | yes | yes |
| SRF 3: offset after a join at 75 s / after pause-play | +2.4 / +1.8 ms | +2.2 / +1.0 ms |
| RP AAC 128 (https): one radio connection for both | yes | yes |
| RP AAC: offset after a join at 75 s / after pause-play | +1.2 / +2.1 ms | +1.7 / +1.0 ms |
| Both players stopped: station closed, radio connection gone | yes, after `CLOSE_AFTER` (30 s) | yes, after 30 s |

All readings had quality ≥ 0.99.

**Core API.** Every `Slim::` call and every core method the plugin calls on a client, song, track or controller exists in 9.0.0 and 9.0.4 with the same arguments (`isLive` and `retryData` are `Song` accessors). The core files the plugin touches differ from 9.1.1 only where it does not reach: replay gain and a second `_getNextTrack` in `StreamingController`, artwork in `HTTP::parseMetadata` (the plugin calls core's, so it gets whichever core has), the keep-alive test at the end of an `Async::HTTP` body (reached only when the relay stops a stream itself, which closes the connection anyway) and a `getRequestString` typo in 9.0's SqueezePlay-direct branch. Perl 5.36 and Net::HTTP 6.19 are the same in all three images. Nothing to change in the plugin.

**Pre-roll playlist (`preroll.m3u`, #35), an extra case.** 9.0's `StreamingController` differs at the step from one track to the next, so `spike1` played the playlist 10 times per version, the station closed before each try. 9.1.1 and 9.0.4 behave the same: 8 of 10 times the station after the ad went through the relay. The other 2 times core gave the player `live.mp3` to fetch itself (it played, unsynced) and the relay was never asked. Not a 9.0 matter; the plugin does not log why `relays()` said no. Once on 9.0.4 (11:44:54 UTC, an earlier run) the relay opened `live.mp3` and Async::HTTP ended the stream 5 ms later (the radio saw LMS close the socket), so `Plugin::fail` played the station directly for `FAILED_FOR` (600 s). It did not recur in 10 more tries on 9.0.4 or 14 on 9.1.1, and the core code on that path is identical in both, so it is not attributed to 9.0. Radio played in every case.

Not tested: 9.0.1–9.0.3 (core between the two tested ends), Windows and macOS installs, real players on 9.0.

## Lyrion 9.2 (2026-12-20, #42)

The image has one 9.2 tag, `9.2.0` (digest the same as `dev` and `9.2.0-dev`): a nightly of the `public/9.2` branch built 2026-12-17 (revision 1797440642). No 9.2 release exists yet. `latest` is still 9.1.1; 9.1.2 came out on 2026-12-04. 9.2.0 runs on Perl 5.40.1 and Net::HTTP 6.23 (9.0 and 9.1: Perl 5.36, Net::HTTP 6.19). Same method as for 9.0 (`spike1` plays, `spike2` joins 75 s later, `measure.py 10 4 5`, `spike2` pause 15 s / play, `measure.py 10 3 5`, both stop), fresh `.lms-config`, plugin as of f8e1578, `plugin.autoradiosync` at DEBUG.

| Check | 9.2.0 |
|---|---|
| Plugin loads, no warning or error in `server.log` | yes |
| `/plugins/AutoRadioSync/settings.html` | 200, player list shown |
| SRF 3 MP3 (http): one radio connection for both | yes |
| SRF 3: offset after a join at 75 s / after pause-play | +2.2 / +3.0 ms |
| RP AAC 128 (https): one radio connection for both | yes |
| RP AAC: offset after a join at 75 s / after pause-play | +5.1 / +2.1 ms |
| Both players stopped: station closed, radio connection gone | yes, after 30 s |
| `preroll.m3u`: station after the ad relayed | 9 of 10 |

All readings had quality ≥ 0.99. After each join and each resume the loop made one skip (50 to 273 ms), as on 9.1.

**Core API.** Every `Slim::` call and every core method the plugin calls on a client, song, track or controller exists in 9.2.0 with the same arguments. Of the core files the plugin touches, 9.2 changes:

- `Networking::Async::HTTP`: the body reader is rewritten. It reads body bytes that came with the headers at once and drains IO::Socket::SSL's buffer in a loop (`Async::Socket::HTTPS::can_read`). The `onStream`/`onBody`/`onError` contract the station uses is unchanged: a false return from `onStream` still ends the body and calls `onBody`; new is only that it returns quietly when `onStream` dropped the connection itself, where 9.1 called `onBody` once more.
- `Protocols::HTTP`: the enhanced (persistent) HTTP path no longer leaks a connection that is closed while connecting, and the title split moves into `splitTitleArtist`. Both are on core's own streams; the plugin overrides neither, and `wrap` compares only the connection methods.
- `Protocols::HTTPS::close` removes the socket from its `IO::Select`. Only core's sockets have one; the relay stream does not.
- `StreamingController` no longer counts a song that failed to resolve as taking room in the queue (`_roomInQueue`). It changes when core asks for the next track, which is the pre-roll path below.
- `Song` sets sample rate and size for transcoded streams and has `handleSampleAndBitrate`; `Source` wakes a full transcoding pipeline when it drains. Both only matter to a transcoding player; the relay still reports its bitrate.
- `Squeezebox2`, `SqueezePlay`, `Client`, `Info`, `Prefs`: new prefs and helpers (local replay gain, per-player time zone, `isLossy`, prefs namespace check); `playPoint`, `skipAhead`, `pauseForInterval` and the accessors the plugin reads are unchanged. `plugin.autoradiosync` passes the new namespace check.

Nothing to change in the plugin.

**Pre-roll playlist (`preroll.m3u`, #35).** `spike1` played the playlist 10 times, the station closed before each try, for comparison with #39. 9 of 10 times the station after the ad went through the relay (9.0.4 and 9.1.1: 8 of 10). Each time the ad was opened in the relay, failed as `not live (Content-Length)` and was played directly, as on 9.1. The miss was the first try (12:24:18 UTC): after the ad the plugin opened no station and the player fetched `live.mp3` itself (it played, unsynced), the same as the misses on 9.0.4 and 9.1.1. One run of 10 cannot tell whether 9.2's `_roomInQueue` changes the rate. Radio played in every case.

Not tested: a 9.2 release (none exists; the nightly can still change), 9.1.2, Windows and macOS installs, real players on 9.2.

## Pre-roll bypass (2026-12-20, #39)

`relays()` now logs at INFO why it leaves a stream to core. With that, `preroll.m3u` on 9.1.1 (`spike1`, 10 tries, station closed before each) showed two causes for the station after the ad playing directly:

- **First play after a server start: `format ''`.** The playlist's next stream is a clone of the playlist Song, which core does not scan, so the fresh track has no content type. Core's `Song::open` takes the format from `Slim::Music::Info::contentType` (the URL's suffix then); `relays()` read `content_type` and refused. This was the miss on the first try on 9.2 as well.
- **"ended" 2–3 ms after opening.** `Async::HTTP` (9.1) reads the body at once when the headers came without a `Connection` header and with no body bytes after them. `Net::HTTP::NB::can_read` always says yes, so the non-blocking read gets EAGAIN and `onStream` is handed undef. The station returned 0 for it, which ends the stream, and the station was then marked failed for 600 s. It happened twice in about 13 relayed tries, then every try went direct until the mark expired. The ad has nothing to do with it; it only needs the headers to arrive alone.

After the fix (undef means "no data yet", as in core's `Scanner::Remote`; the format is asked as `Song::open` asks it): 10 of 10 tries relayed, the first one right after a server start. With the radio temporarily sending its audio 50 ms after the headers (headers alone every time), 3 of 3 relayed; the first body read came 51 ms after the headers and the stream went on.

Not tested: 9.0.4 and 9.2.0 after the fix (same plugin path).

**Real TuneIn pre-rolls (same day, 9.1.1, plugin at 2d69fb7).** `spike1` played TuneIn stations through Lyrion, 25 s each, `player.source`, `scan.scanner` and `formats.metadata` at DEBUG. Of nine stations (Radio Swiss Jazz `s6814`, SRF 3, Radio Swiss Pop, Radio 24, Energy, Radio Paradise, KEXP, 1LIVE, Absolut relax), only Radio Swiss Jazz got an ad: `tunein-ondemand.cdnstream1.com/multi_bump_sonic_pre_pre.mp3` (1.9 s), on every play. The others had none in about 22 plays. Radio 24 did not play at all: its stream server's TLS certificate does not verify (curl exit 60), so core's scan fails before the plugin is asked.

| Radio Swiss Jazz | Plays | Station after the ad relayed | Player stopped after the ad |
|---|---|---|---|
| Plugin on | 45 | 40 | 5 |
| `spike1` excluded (core alone) | 40 | – (core plays it) | 3 |

- When Lyrion knows the ad's duration before playing it (40 of 45), the ad plays directly without the relay detour, and the station after it is relayed every time.
- The stops are core's. TuneIn's list has two entries; `Scanner::Remote::parsePlaylist` scans them in parallel and starts playing as soon as one is done. Usually the ad is done first. If the station is done first, core starts the ad before its scan has finished (so its duration is unknown and the plugin takes the #35 detour). Some 40 ms later the ad's scan ends at another URL and core swaps the entry (`Scanned track changed`). After the ad, `RemotePlaylist::getNextEntry` looks for the entry after the old ad URL, does not find it ("haven't seen …"), and core stops: no station, no retry. The same happens with the plugin out of the way. The plugin's restart comes after the swap and does not change the outcome.

## Checks against Lyrion versions (#45)

`check.sh <tag>` runs the checks of the 9.0 and 9.2 sections unattended on one image tag, with the local test radio only: `spike1` plays `live.mp3`, `spike2` joins 75 s later, `measure.py 10 4 5`, `spike2` pause 15 s / play, `measure.py 10 3 5`, both stop. It fails unless the server log has no line from the plugin (default level WARN), the settings page answers 200 with both players, the radio has exactly one connection and it comes from Lyrion, every reading is under 20 ms, and the station is still open 10 s after the stop and gone 45 s after it (`CLOSE_AFTER` is 30 s). Last, as an extra that never fails the run, `spike1` plays `preroll.m3u` and the result says whether the station after the ad went through the relay and whether its play time still moves (a stuck player, #44). Connections are counted in `/proc/net/tcp` of the LMS container (relay) and of the players container (direct). Each run gets a fresh config in `check-out/<tag>/config` (compose variable `LMS_CONFIG`) and stops its containers at the end.

```sh
COMPOSE_PROJECT_NAME=spike45 LMS_PORT=9045 CLI_PORT=9145 ./check.sh 9.1.1
cat check-out/9.1.1/result.txt      # also measure-*.txt, server.log, spike?.log
```

GitHub Actions runs it weekly for every current Lyrion version (`.github/workflows/lyrion-versions.yml`, see [DEVELOPER.md](../DEVELOPER.md#checks-against-lyrion-versions)). The players need no sound card there either: they play into a PulseAudio null sink inside their container.

## Where a joining player lands (#41, 2026-12-20)

Local test station, Lyrion 9.1.1. `spike1` plays, the other player stops for 4 s and joins again, 7–12 times per row. "At the join": `measure.py` 2–6 s after `playlist play`, before the loop's first correction (+ = the joiner plays later). AirPlay: `docker-compose.airplay.yml`, the bridge in place of `spike2`. "Reference behind live": how far `spike1` played behind the station's live edge.

| Player | Plugin | Reference behind live | At the join | Under 20 ms |
|---|---|---|---|---|
| squeezelite | fixed 0.3 s lead | 3.3 s | −34 … +232 ms, mean \|x\| 97 | 2/10 |
| squeezelite | learnt lead | 3.3 s | −114 … +221 ms, mean \|x\| 71 (joins 3–12: 52) | 2/12 |
| squeezelite | learnt lead | 4.0 s | −117 … +128 ms, mean \|x\| 62 | 3/10 |
| squeezelite | learnt lead, first listener 6.5 s behind live | 6.9 s | −117 … +90 ms, mean \|x\| 55 | 1/10 |
| AirPlay bridge | fixed 1.3 s lead | 3.3 s | +1116 … +1151 ms | 0/3 |
| AirPlay bridge | learnt lead (1.3 → 5.3 s) | 3.3 s | +983 … +1225 ms | 0/7 |
| AirPlay bridge | fixed 1.3 s lead | 4.0 s | +294 … +407 ms | 0/4 |
| AirPlay bridge | learnt lead, first listener 6.5 s behind live | 6.9 s | −84 … +21 ms, mean \|x\| 41 | 3/7 |

- A player plays once it holds its buffer threshold (core: `bufferSecs` of audio, 3 s); the bridge (squeeze2raop to shairport-sync) holds about 4.5 s. A joiner gets the audio from its start byte to the live edge at once. With less than it holds, it waits for the live edge and lands at (reference behind live) − 4.5 s **whatever its lead**: the bridge's error, and the runaway when it was learnt. The first listener now starts 2.5 s further behind live (`JOIN_ROOM`); with that the bridge's start-up is 1.23–1.31 s, the fixed 1.3 s lead.
- squeezelite's start-up varies by itself from join to join: 0.32–0.60 s from the stream's open to audible output, of which 0.11–0.37 s until its output starts and 0.20–0.31 s in the output (PulseAudio here). Not a lack of audio: the same with 3.95 s ahead. Learning removes the bias (mean −10 ms in the last row), not the spread.
- What core knows before the start predicts none of it: `playDelay` and `startDelay` are 0 on every player at home, and the STAT timing arrives after the start.

## Stuck after the pre-roll restart (2026-12-20, #44)

`preroll.m3u` on 9.1.1, `spike1` on the station in most runs. One loop gave `spike2` random stop/play, play/play, stop/play/play and pause/play cycles (delays 0.5–5 s; a hang: play mode, time still for 15 s). A second loop only played: `playlist play`, check at 3 s that it plays, stop, wait 0.3–1.5 s. Core at `player.streaming` and `player.streaming.direct` INFO, squeezelite with `-d stream=info`.

Two different hangs:

- **After `fail`'s `+0` (the one in #44).** `spike2` stays waiting to play (`waitingToPlay=1`, time 0, buffer 0) on the ad for good. Seen in 2 of about 140 random cycles and on the 7th try of the play loop. Core sends `strm s` for the relayed ad; the player connects to Lyrion's `/stream.mp3` and has its response headers 4 ms later, just before `fail`'s `strm q` arrives. It reports them (RESP) after core has restarted it on the direct ad. Core cannot tell whose headers a RESP carries: it takes them for the ad's and sends `cont`. squeezelite counts that `cont` (autostart 3 → 1) while it still waits for the ad's own headers, and ignores the second `cont` that core sends for them. Normally `strm q` reaches the player before Lyrion's headers, and nothing goes wrong.
- **Pause just before the ad ends (core).** Core starts a short file when the player reports its end of stream, then counts the player's track start for it as the station's and drops the ad's Song. A pause in the last ~0.5 s of the ad turns into play again when the player's real track start for the station arrives after it; `pause 0` then does nothing: the player stays paused, core shows play at time 0. It also happens with `spike2` excluded from the relay (1 in 4 cycles with the pause at 4.4–5.3 s), so it is core's, not the plugin's.

Fix for the first: a player `restart()` sent to a new stream that 5 s later still waits to play with an empty buffer is restarted once more (its `+0` is direct from the start, so no stale headers). Ruled out: `handlesStreamHeaders` on the plugin's handler to drop Lyrion's own headers. Core then sets autostart +2 on every proxied stream of that handler (`Squeezebox::stream_s`) and waits for the handler's `cont`, so relayed stations stalled.

With the fix: 150 plays (play loop), then, rebased on #48, 100 plays and 30 random cycles of `spike2` alone: no hang. The stale headers came twice (play 130 of the 150, play 51 of the 100); each time the player started 5 s later, after the second restart. With `spike1` on the station, 30 random cycles of `spike2`: no hang either, but #48 sent `spike2` straight to the station on every play (34 of 34), so there was no ad and no restart.

Starting both players on `preroll.m3u` at the same moment stops one of them for good after its ad in almost every try (29 of 30). The same happens with both excluded from the relay (8 of 8): core gives both players one playlist track, and the second scan replaces the entries the first player still plays from. That is core's behaviour, not the plugin's.

## A player alone, then a second one (#50, 2026-12-20)

Since #50 a player alone on a station plays it as core does (here: direct, squeezelite fetches it itself). A second player on the station gets the relay, and the first one is restarted once onto it; when the second one stops, the first is restarted after 3 s and plays as core does again. `handover.sh <tag> [rounds]` runs this on the test station, and `players/handover.py` measures spike1 at each restart: the station's noise loop follows the wall clock, so locating 1 s windows of spike1's audio in the decoded loop gives its delay behind the station before and after the gap.

squeezelite, 5 rounds (`handover.sh squeezelite 5`, Lyrion 9.1.1, plugin at 7178653):

| | gap (silent) | delay after − before | station audio skipped | offset spike1/spike2 after |
|---|---|---|---|---|
| hand-over (spike2 tunes in) | 1.25–1.35 s | +0.17 … +0.32 s | 0.93–1.08 s | −12 … +11 ms |
| back to core (spike2 stops) | 1.02–1.25 s | −0.09 … −0.17 s | 1.19–1.36 s | – |

- Nothing is heard twice: the gap is longer than the change in delay, so the player skips about a second of the station each time.
- On the relay spike1 plays only 0.2–0.3 s later than directly: the test station sends a 2 s burst, and squeezelite plays a direct stream once it holds its buffer threshold. A station with a larger burst puts a direct player closer to live, and the hand-over then skips less and the switch back more.
- Real players (LXC 108, SRF 3 MP3, piCorePlayer `5-Schlafzimmer` restarted, TECHO5 `4-LineEcho` the newcomer): 1.5 s silent each way (from its play time sampled every 0.1 s; no audio capture there, so no skip figure), −13 ms after the hand-over. After a server restart the 9 house players came back on Swiss Classic: the first played alone, the second took it over to the relay.
- Option B of #50 (fetch the station while a player is alone, so the hand-over can place it near the bytes it was playing) would only shrink the skip. The gap is the restart itself, so B does not look needed.


### Stations that start every connection with an ad

`preroll.sh <tag>` plays `http://radio:8000/live-ad.mp3` (each connection hears a 15 s tone first, marked in the ICY metadata as AdsWizz does it), lets spike2 come and go, and prints what each player is heard playing (`heard.py`). `SYNC=1`: spike2 joins a Lyrion sync group instead. Lyrion 9.1.1:

| | spike1 hears the ad |
|---|---|
| no plugin, spike2 plays the station by itself | at its start only |
| no plugin, spike2 joins spike1's sync group | again when spike2 joins: Lyrion reopens the stream for the group |
| plugin 1.1.0 | again when spike2 comes, and again when it leaves |
| plugin, first player joins after the ad and stays on the relay | at its start only |

## Drift and re-sync (2026-12-20, #52, #53)

How fast players drift apart, how noisy their readings are, and how fast the loop brings a player back after a start, a stall or a pause. Plugin at fbf9887 unless noted, Lyrion 9.1.1.

**Method.** At home: the plugin's own log on the home server (INFO: `joins`, `started … off`, `is … ms vs …: pause/skip`), 19 Dec 19:16 to 20 Dec 18:22, and its settings page read every 2 s for an hour (averaged offset per player). Drift is the sum of the corrections a player got against the same reference over the night: noise corrections cancel, drift adds up. Spike on ars-spike: `DRIFT_RATE=44101 docker compose up -d` plays `spike2` on its own clock (squeezelite to stdout, `pacat` plays it as 44101 Hz: 23 ppm fast) beside `spike1`, `soak.sh` records the audio. `resync.sh <tag> [minutes]` freezes `spike2` (SIGSTOP 0.4, 1.2, 2.5, 12 s) or the station (SIGSTOP of the radio, 4 or 10 s, connection kept), pauses and restarts `spike2`, every 90 s in turn, while `gaps.py` records silent gaps from 20 ms. `startup.sh <tag> [rounds] [gap]` starts `spike1`, then `spike2` `gap` s later (home: 5 s), and records 2-s windows for 30 s.

**Drift once the players run: small.** Overnight (11 h, the reference 4-LineEcho):

| Player | Type | Drift vs 4-LineEcho |
|---|---|---|
| 2-KücheEcho, Echo dot5b, 1-WohnzimmerEcho, 3-XanderEcho | squeezelite on TECHO5 | +4 … +8 ms/h (−4 for Xander over 1.8 h) |
| 5-Schlafzimmer | piCorePlayer | +15 ms/h |
| 1-Wohnzimmer | AirPlay bridge | −5 ms/h |

That is 1–4 ppm. The settings page over an hour on 20 Dec agrees: +3 … −11 ms/h. With the 20 ms threshold (#38) a player needs 1.5–5 h to get there: from 12:00 to 18:22 the loop made 4 corrections that were not joins, 20–34 ms, for 8 players (14:50–15:41 and 16:01–18:12 without a start in between). The spike's players share one clock (0 drift); the 23 ppm player drifted 82 ms/h (audio −1.9 ms per 85 s) and got a 20 ms pause every 19 min. Learning each player's drift rate to correct it in smaller steps would save one 20-ms correction every few hours per player: not worth it.

**Noise of the readings.**

| Player | Reading to reading | Larger steps |
|---|---|---|
| squeezelite in the spike | 0.6 ms (sd) | none in 2 min |
| TECHO5 pair at home (DEBUG, 7.5 min, 19 Dec) | 4.1 ms (sd), offset sd 3.0 ms | 19 of 452 over 10 ms, single readings up to 21 ms; the 8-reading median stayed within −1 … +4 ms |
| spike2 through the stdout pipe | 11 ms (sd) | 84 of 1020 over 20 ms; still no needless correction |

Before #38 (threshold 10 ms) 2-KücheEcho and Echo dot5b got about 200 corrections each overnight, pause and skip in turn every ~35 s; 1-WohnzimmerEcho 33. With 20 ms none of that is left, and what remains between two players is under 20 ms: not heard between rooms. 20 ms stays.

**The start is the slow part.** At home players join one after the other, 5.0 s apart (10 of 12 starts with 4–8 players; once 3–7 s, once 1.6 s apart). 47 of 50 joins were corrected 7–11 s after the join (the others after 14, 21 and 90 s), until then 20–120 ms off (the bridges up to 1.6 s). With 7–8 players the last one joined 30–35 s after the first and was in sync 37–44 s after the first one started. Lyrion does not stagger the players: started at the same moment, the spike's two players open their streams 10–35 ms apart (local station and Swiss Classic AAC), so the 5 s come from the way the players are started at home.

The readings of a joiner agree to 1 ms from the first or second one on (−412, −412, −412 …; −101, −102, −102 …; the first can be off by 0.3 s: +357, then +42, +45, +42), and the audio confirms them (+101.5 ms, +0.5 ms after the skip). The loop now acts on the first two readings of a joiner that agree within 30 ms and are under 3 s off (#52):

| `startup.sh`, spike2 5 s after spike1 | Correction after spike2's start | Audio in sync (< 20 ms) | Audio afterwards |
|---|---|---|---|
| fbf9887, 8 rounds | 8.5–9.6 s (mean 9.0) | after 10–12 s | −0.8 … +1.2 ms |
| #52, 9 rounds | 2.2–3.6 s (mean 3.0) | after 2–6 s | −1.0 … +0.9 ms (2 rounds under 20 ms off, left alone: −17.9, +11.6) |

The start miss itself (spike −412 … +42 ms; home Echos and piCorePlayer −119 … +119, bridges −1559 … +103 ms) and its audible correction go away only with a timed start as in Lyrion's sync groups (#51).

**After a stall, a pause, a join** (`resync.sh`, fbf9887, 3 rounds each):

| Event | Offset | Fixed after the event | Audible |
|---|---|---|---|
| spike2 stalls 0.4 s | none (2 of 3; the 400-ms ALSA buffer covers it) or −162 ms | 5.9 s | 230 ms gap from the stall |
| spike2 stalls 1.2 s | −0.81 … −0.90 s | 6.4–6.9 s | one skip |
| spike2 stalls 2.5 s | −2.19 … −2.28 s | 18.0–18.6 s (15 readings for over 1 s) | 2 s echo for about 14 s, one skip |
| spike2 stalls 12 s | −11.7 s | 27.3–27.9 s: restart | 50–140 ms gap, then a second skip of 56–96 ms 9 s later |
| spike2 pause 20 s / play (rejoins) | −139, +47, +87 ms | 8.6–9.2 s after play | a skip or pause |
| spike2 stop 10 s / play (a join) | −15 (left alone), −75, −39 ms | 9.0–9.4 s after play | a skip |
| station stalls 4 or 10 s | none in 4 of 6; when both players ran dry (2.6 or 5.0 s silent on both): −0.86 s / +180 ms | 9.5–10.2 s after the station came back | a skip or pause |

A pause correction is silence of its own length (`gaps.py`: 50–180 ms for pauses of 47–180 ms). Since #52 a rejoin after pause/play, stop/play or a restart is corrected like a join, after about 3 s.

**Offsets over 1 s after 4 readings (#53).** The readings after a stall agree from the first one on; the 15 readings were a rule from the bursts of wrong readings in #7, which were the spike's own audio chain (#33). Since #53 the loop acts once the last 4 readings agree within 30 ms; one wrong reading (squeezelite's elapsed running on through the stall and jumping back) breaks the agreement. Same `resync.sh`, 40 min, local Docker (ars-spike was busy), Lyrion 9.1.1, plugin at 34022ba, 3 rounds each:

| Event | Offset | Fixed after the event, before | #53 | Afterwards |
|---|---|---|---|---|
| spike2 stalls 1.2 s | −0.83 … −0.86 s | 6.4–6.9 s | 6.8–7.3 s | one skip (round 1: spike1 paused instead, spike2 was the reference) |
| spike2 stalls 2.5 s | −2.25 … −2.30 s | 18.0–18.6 s | 7.4–7.7 s | one skip, nothing more for 90 s |
| spike2 stalls 12 s | −11.7 … −11.8 s | 27.3–27.9 s | 15.8–16.9 s: restart | round 1 a 23 ms pause 3 s later (the restarted player's start miss, as a joiner), rounds 2–3 nothing |
| station stalls 4 s | +139 ms (1 of 3), else none | 9.5–10.2 s after it came back (4 or 10 s, 2 of 6) | 6.8 s after it came back | a pause |
| station stalls 10 s | +29, −81, −83 ms | as above | 3.4–4.0 s after it came back | a pause or skip |

21 corrections in 40 min, none undone by a later one. The station stalls left no offset over 1 s this time, so they did not exercise the new rule. `gaps.py` left no output in this run (it works on its own; not chased), so there are no gap figures.

**Core's sync tools.** Lyrion's `checkSync` (`StreamingController::_CheckSync`) uses the same two corrections (`pauseForInterval`, `skipAhead`), on each player's raw last play point once a second (the 8-point mean of `Player::publishPlayPoint` is only for players without accurate play points: SB1, SliMP3, SoftSqueeze). It takes the player furthest ahead as the reference and skips the others forward, from `minSyncAdjust` (default 30 ms) on; it pauses only when the reference cannot skip (SB1, SliMP3). The group follows its fastest clock, and a slower one falls up to 30 ms behind between skips. There is no rate adjustment in slimproto or squeezelite. The one tool that fits is the timed start of a sync group (`startAt`, `strm u`): #51.

## Timed start (#51, 2026-12-20)

A joiner buffers with autostart off and is started (`startAt`, `strm u`) at the moment its reference plays its first byte, as Lyrion starts a sync group. `join.sh`: a third player (`extra3`, `EXTRA=1` with `docker-compose.load.yml`) keeps the station on the relay, `spike1` plays, the joiner stops (or pauses) for 4 s and plays again, 6–16 times per row. "At the join": the loop's first offset after the join (the play points agree with `measure.py` to 1–3 ms; − = the joiner plays later). Local Docker, Lyrion latest, `plain.mp3`; `BURST=10` (the station sends 10 s at once, so the reference plays ~10 s behind live and a bridge has the audio to start on time) except the first two rows of each player.

| Joiner | Start | Rounds | At the join | Under 20 ms |
|---|---|---|---|---|
| squeezelite | learnt start-up (1.0.x) | stop/play, 10 + 11 | −152 … +115 ms, mean \|x\| 72 | 2/21 |
| squeezelite | learnt start-up (1.0.x) | pause/play, 7 | −245 … +201 ms, mean \|x\| 95 | 0/7 |
| squeezelite | start time, nothing learnt | stop/play, 12 | −394 … −257 ms (mean −326, sd 48) | 0/12 |
| squeezelite | start time, nothing learnt | pause/play, 6 | −396 … −292 ms (mean −337, sd 38) | 0/6 |
| squeezelite | start time − learnt lateness (final) | stop/play, 16 | joins 1–2: −353, −287; then −88 … +50 ms, mean \|x\| 26 | 7/15 |
| AirPlay bridge | learnt start-up (1.0.x) | stop/play, 10 | −51 … +55 ms, mean \|x\| 33 (audio −61 … +45) | 3/10 |
| AirPlay bridge | learnt start-up (1.0.x) | pause/play, 6 | −57 … +72 ms, mean \|x\| 38 | 1/6 |
| AirPlay bridge | start time | stop/play, 10; pause/play, 6 | −5 … +4 ms (audio, stop/play: −3 … +2) | 16/16 |
| AirPlay bridge | start time − learnt lateness (final) | stop/play, 11 | −3 … +3 ms (audio −7 … 0) | 11/11 |

- **AirPlay bridge: exact.** squeeze2raop turns the start time into an AirPlay start time; the join needs no correction at all.
- **squeezelite: late by its output buffer.** It starts writing at its start time, behind what its output (here ALSA → PulseAudio, 400 ms buffer) already holds, and counts that only in the elapsed time it reports, so the loop sees it at once. Here that is 257–396 ms and varies from start to start; with `-a 40:4` (`ALSA=40:4`) the same. The plugin learns it like the start-up before (the first offset after each join, halfway each time, client prefs `late`/`lateCold`) and starts the player that much earlier: the mean goes, the spread (±70 ms here) stays, still about a third of the learnt start-up's. On a sound card with squeezelite's default 40 ms buffer it should be smaller; not measured. `PULSE_LATENCY_MSEC=30` to get closer to one made the spike's players stall (the reference ended up 45–59 s behind live): no numbers.
- **The players already playing: no gap.** `gaps.py` on `spike1` (the reference): 0 gaps in 450 + 450 + 274 + 362 + 274 s. In the AirPlay variant `spike1` had 2 gaps of 0.23–0.26 s, not at a join (its own underruns, as in "AirPlay bridge" above).
- **The joiner starts a little later:** its start time comes 0.25–0.33 s (squeezelite) or 1.25–1.33 s (bridge) after its buffer-ready; with nothing learnt, squeezelite was silent 4.6–4.9 s for a 4 s stop instead of 4.0–4.3 s.
- **Core's state machine:** Lyrion shows the joiner playing while it waits and after its start; pause, play (a timed join again), a station change and stop work as usual. Autostart off comes from a fade-in under a second (`StreamingController::_Stream`, the same in 9.0.0, 9.1 and 9.2.0); the start time never got lost (no "has not started at its start time" in any run).
- A first listener (alone it plays directly, #50) still starts as Lyrion starts it.

## Lyrion alone: pre-roll bugs in core (2026-12-20, #47, #49)

Lyrion with no AutoRadioSync installed at all (`docker compose -f docker-compose.yml -f docker-compose.core.yml up -d --build`), 9.1.2 and the 9.2.0 nightly, on ars-spike. `core-preroll.py <one|two|pause> <url> <runs> [gap]` plays a pre-roll playlist and counts the bad outcomes; each run gets a new playlist URL (`?run=`), since core keeps a scanned playlist. Drafts of the bug reports: `docs/upstream/`.

| Case | 9.1.2 | 9.2.0 |
|---|---|---|
| TuneIn s6814, one player: stops after the ad | 4 of 40 | 2 of 40 |
| `preroll-redirect.m3u` (ad's scan redirected 2 s late), one player: stops | 10 of 10 | 10 of 10 |
| `preroll.m3u`, one player: stops | 0 of 20 | 0 of 20 |
| `preroll.m3u`, two players, the second 0.2 s later: the first stops | 7 of 10 | 10 of 10 |
| same, 0.5 s later / at the same moment | 0 / 0 of 10 | 0 / 0 of 10 |
| TuneIn s6814, two players, the second 0.3 s later: both stop | 3 of 10 | 1 of 10 |
| `preroll.m3u`, pause at 4.4–5.3 s, resume 1.5 s later: silent or stuck | 14 of 24 | 11 of 24 |

- **#47** is core's: the ad's scan ends after playback started, at a redirected URL; core swaps the entry and `getNextEntry` no longer finds the playing one. `/preroll-redirect.m3u` forces that order (redirect only for the first fetch, then the ad in real time, so the player is still loading it at the swap).
- **Two players** share core's one playlist object per URL; a second scan with new ad URLs replaces the first player's entries. It needs the second start while the first player still loads its ad: at the very same moment both pick from the second list, 0.5 s later the first already has its next entry.
- **Fix for #47 and two players** (`docs/upstream/fix-remote-playlist.diff`, PR branch `fix-remote-playlist-next-entry` in gitze/slimserver): each Song walks the list of its own scan, and follows a redirect swap of the entry it plays. Patched into the containers: 9.1.2 (#47 part) TuneIn 0 of 40, redirect 0 of 10, plain 0 of 10; 9.2.0 (both) redirect 0 of 10, two players 0.2 s 0 of 10, 0 s / 0.5 s 0 / 0 of 10, TuneIn two players 0 of 10, TuneIn one 0 of 15, plain 0 of 10.
- **Fix for #49** (`_Playing` keeps PAUSED, PR branch `fix-pause-during-track-start`): 0 of 24 on 9.1.2 and 0 of 24 on 9.2.0, 21 of the 48 pauses after 4.85 s.
- **#49** is core's too, and has two outcomes. A track start that arrives while paused sets PLAYING again (`_Playing`). Inside the pause's 0.31 s fade, the fade callback then never sends the pause: the player plays on at volume 0 ("silent"; `core-preroll.py` checks the recorded audio). After the fade the player stays paused at time 0 ("stuck"). Pauses after 4.85 s: 22 of 24 bad.

## Mixed setup: squeezelite and AirPlay bridges together (1.1, 2026-12-21)

`docker-compose.mix.yml` records four players on one 4-channel sound card: `spike1`, `spike2` (squeezelite) and `air1`, `air2` (squeeze2raop bridges, each to its own shairport-sync). `extra3`, `extra4` play unrecorded. Station A is `http://radio:8000/live.mp3`, station B `http://radio:8000/two.mp3`.

```sh
export COMPOSE_PROJECT_NAME=spikemix LMS_PORT=9130 CLI_PORT=9230
EXTRA=2 BURST=10 docker compose -f docker-compose.yml -f docker-compose.load.yml -f docker-compose.mix.yml up -d --build
./mixed.sh run6 2 150 6              # 2 scripted rounds (~24 min each), then 150 min of random events, seed 6
python3 mixreport.py out run6 .lms-config/logs/server.log --sum   # one line per step over all rounds
python3 mixreport.py out run6 .lms-config/logs/server.log         # one line per event, chaos part included
```

`dropout.sh` repeats only the station drop-out with six players (#56).

Scripted rounds on ars-spike with local `main` and the fixes for #55 and #56: run6 has 2 rounds; run5 had 4 rounds with an earlier #56 fix and gave the same numbers. The offset is the settled offset against the reference. "In sync" means every playing player is within 20 ms and stays there.

| Step | Offset | In sync after | Gaps on players already playing |
|---|---|---|---|
| spike1 alone, then spike2 (#50) | 0–1 ms | 16 s | spike1 0.14 s (hand-over) |
| air1 joins, then air2 (#51) | 0–7 ms | 1–2 s | none |
| air1 stop 6 s, play again | 0–6 ms | 1 s | none |
| air2 pause 20 s, resume | 0–6 ms | 5–7 s | none |
| spike2 pause 20 s, resume | 0–4 ms | 4 s | none |
| spike1 (the reference) stop 10 s, play again | 0–3 ms | 3–5 s | none |
| spike2 stalls 1.2 s | 0–6 ms | 10 s | spike1 0.8–1.0 s (#57) |
| spike2 stalls 2.5 s / 12 s (#53) | 0–8 ms | 8–10 / 18–22 s | none |
| spike1 (the reference) stalls 2.5 s | 0–10 ms | 8 s | none |
| air1 stalls 2 s | 0–12 ms | 0–1 s | none |
| both bridges stall 3 s | 0–9 ms | 1 s | none (the bridges' own gap: 1.8–1.9 s) |
| station stalls 4 s | 0–11 ms | 1 s | none |
| one by one to station B | 1–12 ms | 1–5 s | 0.14 s on the player that was alone on B (hand-over) |
| extra3, extra4 join B | 0–2 ms | 2 s | none |
| station B down 8 s, back (#56) | 0–5 ms | 24 s | all four 5.1–5.4 s after it is back; all come back |
| air2 to A and back to B | 0–6 ms | 0–1 s | none |
| air1 power off 10 s, on | 1–5 ms | 1 s | none |
| all stop one by one | 1–6 ms | 0–2 s | 0.14 s on the last one when it is alone again |
| all four start at once | 0–4 ms | 16 s | 0.1 s once |

- Lyrion's view (mode, title) matched the audio after every step. server.log has no warning or error.
- On `main` before the #56 fix, players stayed stopped after the drop-out.
- The chaos part of run6: 150 min, 250 random events. They include pause, stop, power, stalls of a player, a bridge or the station, the station down for 11–22 s, all four restarting at once, and station changes.
  - No playing player was more than 20 ms off for 30 s or longer. The same holds for run5.
  - A station stall of 11 s gave 1.5–2.3 s gaps, and the players took 28 s to get back in sync.
  - A 0.8 s stall of spike2 also gave spike1 a 0.5 s gap (#57).

`ROUND=ref57 ./mixed.sh <tag> 3 0` runs only the reference's short stalls (#57, 2026-12-21, ars-spike). spike1 is the reference there. In these runs air1 dropped off (Lyrion: disconnected, on `main` too), so spike1, spike2 and air2 played: its shairport-sync ran beside squeeze2raop, which dropped it about 2 min after adding it. It now runs in its own container, as air2's.

| Step | `main` (3 rounds) | #57 fix (5 rounds) |
|---|---|---|
| spike1 (the reference) stalls 1.2 s, 9 / 15 times | spike2 and air2 pause 0.88–0.95 s each time; spike2's gap 0.88–0.95 s | spike1 skips 0.79–0.95 s; no other player is touched, no gap |
| In sync after it | 10–11 s | 6–9 s |
| spike2 reads 0.5 s ahead (the others' playDelay 500 ms), then right again | spike2 pauses 0.5 s, then skips 0.5 s | the same |
| spike1 stalls 2.5 s / 12 s | spike1 skips 2.27 s / restarts | the same |

Settled offsets after the 1.2 s stalls: 0–7 ms on `main`, 0–11 ms with the fix.

With air1 in its own container, all four played (`main` with the fix, 3 rounds, run main6): at 9 stalls of spike1 it skipped 0.80–1.00 s, and spike2, air1 and air2 were not touched and had no gap. In sync after 7–9 s, settled offsets 0–6 ms. The 0.5 s reading, the 2.5 s and the 12 s stall behaved as above.

## Groups and other players beside the relay (#24, 2026-12-21)

`docker-compose.groups.yml` adds extra squeezelite for sync groups and a UPnP renderer (gmediarender, fake sink). Groups, UPnPBridge, PlanetRadio, SverigesRadio and TimesRadio come from Manage Plugins, as a user installs them. Each script ran with the plugin enabled, then disabled with a server restart, as in #10. ars-spike, Lyrion latest, local `main` with #55/#56.

```sh
export COMPOSE_PROJECT_NAME=spikegrp LMS_PORT=9132 CLI_PORT=9232
EXTRA=3 docker compose -f docker-compose.yml -f docker-compose.load.yml -f docker-compose.groups.yml up -d --build
./groups.sh g-on <group player id>    # sync groups, a Groups player
./outside.sh o-on                     # UPnP bridge, radio plugins, app calls
```

Sync groups (spike1 + extra3) and a Groups player beside two relay players (spike2, extra4), offset spike1/spike2:

| Case | Plugin on | Plugin off |
|---|---|---|
| sync group, then two relay players | +128 ms | −130 ms |
| spike2 joins the sync group while playing | +0.1 ms; spike1 1.2 s gap | +3.9 ms; same gap |
| spike2 leaves and plays again | +28 ms | −174 ms |
| spike2 leaves without a new play | spike2 silent | spike2 silent |
| group first, then a relay player / the other way round | −71 / +44 ms | −89 / −88 ms |
| Groups player beside two relay players | +3.3 s, +3.4 s | −0.26 s, −0.23 s |

- Synced players and Groups players stay with core ("player in a sync group", "player not supported (Group)"). Gaps are the same on and off, except the #50 hand-over gap (1.3 s) when a lone relay player gets a second one. The 1.2 s gap on a join is core restarting the group.
- The Groups player is 3.3 s ahead because the relay was still open from the case before: a newcomer joins at its oldest listener's position.
- The settings page lists only players the relay can serve; the Groups player and the UPnP bridge are not there.

A group takes a player that plays on the relay (2026-12-26, `./groups.sh <tag> <group player id> take`, Lyrion 9.1.1, one run each on 1.1.0 and 1.1.1b1, same result; then two with the fix). spike2 and extra4 stay on the relay. Expected: a group in use wins, the plugin neither lists nor corrects its players.

| Case | 1.1.0, 1.1.1b1 | Fixed |
|---|---|---|
| f: spike1 on the relay, extra3 of its static group is switched on / off again | ok / ok, back in sync with spike2 | same |
| g: extra3 plays another station and takes spike1 into its sync group | **FAIL** | ok |
| e: the Groups player starts and takes spike1; spike1 pauses and resumes the group | **FAIL** | ok |
| e: the Groups player stops or pauses, spike1 plays the station on its own | ok, in sync with spike2 | same |
| e: the paused Groups player resumes and takes spike1 back | **FAIL** | ok |

- FAIL: spike1 plays with the group, but the plugin still lists it and restarts it as out of step: 1.2 to 1.4 s of silence every 5 to 8 s, 30 (1.1.0) and 35 (1.1.1b1) restarts in all.
- Cause: core stops the player it takes, but does not close its old relay stream (`StreamingController::sync` drops the old controller); the station released a listener only on that close. Now `_tick` releases a player that is in an active group. No restarts of spike1 in either run; the takeover itself is one gap of 1.2 to 1.3 s, core's restart. The cases a to d and b ran again too: no restarts there either.
- `stopall` stops the Groups player first: a member stopped on its own is not taken back while it plays (Groups, unless "greedy").

Other players and plugins, offset spike1/spike2 where two play:

| Case | Plugin on | Plugin off |
|---|---|---|
| UPnP bridge | plays, "not supported (UPnPBridge)" | plays |
| Sveriges Radio P1 live | 403 (geo block), stops | same |
| Sveriges Radio on demand | plays, 181 s, "not live" | plays, 181 s |
| Times Radio live | plays, +237 ms, not wrapped (#59) | plays, +62 ms |
| Planet Radio live MP3 / AAC | plays, −383 / +142 ms, each "alone" (#58) | plays, +176 / −24 ms |
| Planet Radio podcast | plays, 2682 s | plays, 2682 s |
| Favourite, preset button (app calls) | relayed, −1.2 / −0.7 ms | +39 / −12 ms |
| Add to the queue and play it; play next and skip | plays, relayed (+3.4 ms) | plays (+16 ms) |
| Browse (`radios`, `apps`, `sverigesradio items`, `favorites items`) | 11 / 3 / 3 / 1 | same |

- At startup the plugin wraps `pr://` and `sverigesradio://`, not `times://` (its handler overrides `readMetaData`).
- Planet Radio builds each stream URL with the current Unix time (`skey`), so every player is alone on its own station (#58).
- Not covered: Chromecast, a real phone app (the app calls were sent as JSON-RPC), Material's UI (not installed; the track source follows from the handler names, #10).

## MP3 decoders: libmad and mpg123 at a join (#61, 2026-12-21)

The TECHO5 Echos' squeezelite is built with mpg123 only. ARS counts the frames a join loses as libmad loses them (`Align::lostFrames`, #34). Offline, without players: 20 s of SRF 3 (MP3 128k, 48 kHz), cut at 20 frames, each cut decoded with madplay (libmad) and mpg123.

```sh
cd spike/decoders && docker build -t dec61 . && curl -sL -m 25 -o srf3.mp3 http://stream.srg-ssr.ch/srgssr/srf3/mp3/128
docker run --rm -v "$PWD":/w -v "$PWD/../../AutoRadioSync/..":/ars dec61 python3 -I /w/cuts.py /w/srf3.mp3 20    # /ars must hold Plugins/AutoRadioSync/Align.pm
docker run --rm -v "$PWD":/w -v "$PWD/../../AutoRadioSync/..":/ars dec61 python3 -I /w/patch.py /w/srf3.mp3
```

| | Result |
|---|---|
| mpg123 against libmad, 20 cuts | mpg123 puts out exactly `lostFrames` frames more at the start, 20 of 20: 1 frame (24 ms) 11×, 2 frames (48 ms) 9× |
| Those frames' side info blanked (no main data; `main_data_begin` at most the reservoir there is) | both put out all frames, the blanked ones silent (≤ 2 LSB dither), the audio after them as libmad's without the patch (≤ 6 LSB) and the two in step (≤ 4 LSB), 20 of 20 |

mpg123 decodes a frame whose bit reservoir is missing with what it has and pads it to full length (`layer3.c` 174, `libmpg123.c` 954); libmad drops it. So an mpg123 player on the relay plays 1–2 frames later than the loop thinks, a new amount at each join. A Lyrion sync group starts all its players on the same byte: equal players lose the same frames there.

`codec.sh` (spike1 libmad, spike2 libmad or with `SPIKE2_OPTS="-c mpg"` mpg123; 8 joins each): both libmad, relay: −0.4 … +1.5 ms, once −14.1 ms (the page showed +14, under the 20 ms the loop acts on); sync group: +7.6 / +0.5 / −6.6 ms in turn. With `-c mpg`, Debian's squeezelite had gaps of seconds also outside the relay, so its runs say nothing.

## Blanked join frames and Lyrion's threshold (#62, #63, 2026-12-21)

Plugin at 613850a, Lyrion 9.1.1, ars-spike. "Before" is c18361d (or the #61 runs above).

```sh
docker run --rm -v "$PWD":/w -v "$PWD/../../AutoRadioSync/..":/ars dec61 python3 -I /w/relay.py /w/srf3.mp3   # in decoders/, as above
./check.sh 9.1.1
EXTRA=1 docker compose -f docker-compose.yml -f docker-compose.load.yml up -d --build; ./codec.sh mad62 ars 8
EXTRA=1 docker compose -f docker-compose.yml -f docker-compose.airplay.yml -f docker-compose.load.yml up -d --build
P2=<bridge id> ./codec.sh air62srf ars 6; P2=<bridge id> ./codec.sh air62live ars 6 http://radio:8000/live.mp3
```

| Check | Result |
|---|---|
| `decoders/relay.py`: the plugin's `Align::blank` on 20 SRF 3 cuts, madplay and mpg123 | 20/20: all 300 frames out of both, blanked frames silent (≤ 2 LSB), after them libmad's unblanked audio (≤ 6 LSB), the two in step (≤ 4 LSB) |
| `check.sh 9.1.1` (test station, every frame 460 bytes back: 2 blanked frames per start) | PASS; −0.2 ms after the late join, +0.3 ms after pause/play |
| SRF 3, two libmad squeezelite, 8 joins, 25 s after each | −1.7 … +0.3 ms (before: −0.4 … +1.5 ms, once −14.1 ms left alone under 20 ms) |
| SRF 3, the same, 10 min steady (`measure.py 15 40 0`) | +0.2 ms throughout, no correction |
| SRF 3, AirPlay bridge joins spike1, 6 joins | −5.9 … +2.0 ms; timed start −1 / +3 ms off |
| Test station, AirPlay bridge, 6 joins | −8.2 … +2.8 ms after the loop's correction |

- Corrections with the threshold at the players' `minSyncAdjust` (10 ms on squeezelite, 30 on the bridge): `extra3` (unrecorded) got a 17 ms pause and two 10 ms skips in 28 min, in the same direction, no back and forth. The spike's play points are clean; TECHO5's (#38) are not, see the README FAQ.
- On the test station the bridge gets no timed start (no "is ready" in the log), lands 1.1–1.2 s late and is skipped 5 s later. The same on c18361d (4 joins, −1106 … −1194 ms): not from #62/#63; on SRF 3 its timed start works (#64). Cause: the test radio's 2 s connect burst leaves the first listeners on a fresh relay about 5 s behind live, less than the bridge's 5.8 s; with `BURST=6` 4 of 4 bridge joins got their timed start (−3.5 … +0.7 ms, no skip). Documented, not changed.

## Back and forth at 10 ms, ARS against a sync group (2026-12-22)

`./pingpong.sh ars` and `./pingpong.sh group` (each its own project and ports, both at once on ars-spike), 3 × 32 min; `replay/replay.pl` plays the reading errors of the home Echos through core's `_CheckSync` and `_tick`:

```sh
cd replay && perl replay.pl <Lyrion's Slim/Player/StreamingController.pm> raw.txt 10    # trace (raw, night, home), minSyncAdjust in ms
```

With TECHO5's error (#38) emulated, both correct every ~12 s at `minSyncAdjust` 10 ms (161 and 160 corrections in 32 min) and never at 20 ms (stopped after 12 min); without the error neither corrects at all. Numbers and what they mean: `docs/core-sync.md`, "Noisy play points".

## Next

Listening test on real players (own clocks, so drift is included).
