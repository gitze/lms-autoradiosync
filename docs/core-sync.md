# How Lyrion core keeps players in sync, and how AutoRadioSync differs

Read in Lyrion 9.1.1 (`/lms/Slim/...` in the spike's container), squeezelite (ralph-irving/squeezelite, master) and philippe44's bridges (LMS-Raop, LMS-uPnP, LMS-Cast, LMS-Groups, master), December 2026. Paths without a repository are core's.

## Short answer

Core does not keep players in sync by being clever about each player type. It relies on three things:

1. **One stream, the same bytes for everyone.** The server fetches the station once and hands every chunk to every player in the group, so all players hold exactly the same audio from the same first byte.
2. **A common start time in each player's own clock.** All players buffer with autostart off; once the last one has its buffer, the server sends each the same wall-clock moment, translated into that player's clock (`strm u` with jiffies). Since they all start at byte 0 of the same audio at the same moment, they are in sync from the first sample.
3. **A small, generic correction loop.** About once a second it compares where each player is and lets the ones that are behind skip a few milliseconds forward to the one furthest ahead. Every player type only has to implement four calls: report its play point, start at a time, pause for an interval, skip ahead.

The "works across all player types" part comes from that small interface: a Squeezebox, squeezelite, SqueezePlay and the AirPlay bridge all implement it properly. The UPnP and Chromecast bridges don't (they ignore the timed start, the short pause and the skip), so core cannot keep them in sync either.

## 1. Starting together

- **One source, no direct streaming.** A synced player never streams directly from the station: `Slim/Player/Protocols/HTTP.pm:425-434` ("so that the server can proxy a single stream for all players"). The group's `StreamingController` opens the song once (`_Stream`, `Slim/Player/StreamingController.pm:1250`) and every player gets the same stream controller (`:1292-1329`).
- **Chunks are shared.** The first player that asks reads a chunk and pushes a copy into every other active member's queue (`Slim/Player/Source.pm:139-155`). When any member's queue reaches the high-water mark, nobody reads further until it drains (`:128-137`), so the slowest player sets the pace.
- **Buffer with autostart off.** With more than one player, every player is told to buffer but not start (`paused`, `StreamingController.pm:1265`; autostart 0, `Slim/Player/Squeezebox.pm:570`). The buffer threshold for radio is `bufferSecs` of audio at the stream's bitrate (`Squeezebox.pm:160-181`). Each player reports `STMl` when it holds that much (`Slim/Player/Squeezebox2.pm:156-158`).
- **Wait for all, then one start time.** `_StartIfReady` (`StreamingController.pm:1519-1534`) waits until every player is buffer-ready, then `_syncStart` (`:1487-1517`) picks `startAt = now + max(startDelay + playDelay) + syncStartDelay` (server pref, default 200 ms) and sends each player `startAt − (its startDelay + playDelay)`.
- **In the player's clock.** `Squeezebox2::startAt` (`Squeezebox2.pm:1093-1100`) converts server time to the player's millisecond counter ("jiffies") with the per-player `jiffiesEpoch` and sends `strm u` with it.
- **squeezelite** stores that time (`slimproto.c:332-343`) and plays silence until its clock reaches it (`output.c:98-109`). Its own output delay (the ALSA buffer) is not counted at that moment, but it is counted in the elapsed time it reports (`slimproto.c:163-165`: frames played minus frames still in the device), so the loop below removes it within the first seconds.

### The clock offset

Each player sends status (`STAT`) with its jiffies. On every one, core computes `server receive time − jiffies` and keeps the **smallest** value ever seen as `jiffiesEpoch` (`Slim/Player/Player.pm:932-956`, called from `Slim/Networking/Slimproto.pm:779`). The smallest is the packet that travelled fastest, so it is the best estimate of the offset between the two clocks. If the offset grows (the player's clock runs slow against the server's), core moves the epoch later only when the minimum of the last 10 to 50 readings says so (`Player.pm:958-983`: at least 1 ms, more than 5 ms only with 50 readings). A play point's time is `jiffiesEpoch + jiffies − packetLatency` (`Player.pm:987-996`, `packetLatency` default 2 ms).

## 2. Staying together

`_CheckSync` (`StreamingController.pm:480-583`) runs on each status heartbeat while playing (`:242`), at most every 0.95 s. squeezelite sends a heartbeat (`STMt`) once a second while playing (`slimproto.c:734-737`).

- **Play point** of each player: `statusTime − elapsed` = the time this stream "apparently started" (`Squeezebox2.pm:1072-1091`), plus the player's `playDelay` (`:511`). For SB2/3, Boom, Receiver and Transporter (`needsWeightedPlayPoint` is 0, `Squeezebox.pm:47`) and for every player of class SqueezePlay that announces `AccuratePlayPoints` (`SqueezePlay.pm:280-288`; squeezelite does, `slimproto.c:123`) it is the **raw last STAT**: no averaging, no outlier test. SB1, SLIMP3, SoftSqueeze, SqueezeSlave and a SqueezePlay without that capability get the mean of 8 readings instead, published only while the newest one is within 15 ms of it (`Player.pm:998-1028`, `Slimproto.pm:865-876`, only while synced).
- **All or nothing:** if any player with `maintainSync` has no play point, or one older than 3 s, the round is skipped (`:499-522`).
- **Reference = the player furthest ahead** (`:535-548`). The players are sorted from most behind to most ahead, and the loop walks up from the most-behind one until it finds one that cannot skip. Every modern player can skip, so the walk ends at the last one: the player furthest ahead.
- **Correction:** every player behind the reference gets `skipAhead(delta)`: it drops delta ms of audio from its output buffer (`:564-570`; squeezelite `slimproto.c:322-331`, `output.c:69-83`). `pauseForInterval` (delta ms of silence, `:571-580`, `output.c:85-96`) is only used for players ahead of a reference that cannot skip (SB1, SLIMP3). So a group of modern players only ever skips; the spike's sync group logged `resync: skipAhead 15 … 26ms` right after its start.
- **Thresholds:** nothing below 10 ms or the `minSyncAdjust` of the player to be corrected (**10 ms** for Squeezebox2 and everything derived from it, squeezelite included, `Squeezebox2.pm:50`; 30 ms for the older classes, `Player.pm:68`, `SqueezeSlave.pm:31`), nothing above 10 s (`:480-483`, `:557-563`). The correction is the whole difference, not a part of it. After a skip the next check of the whole group waits 1 s longer (`:569`), after a pause that pause longer (`:579`), after a resume 2 s (`:1650`).
- **Against going back and forth there is nothing else.** One reading over the threshold is enough to correct. What keeps a group quiet is accurate play points, and `minSyncAdjust` where they are not. What looks calm is the direction: with noisy readings core never takes a skip back with a pause, it skips the *other* players after it, so the group creeps forward (measured below).
- **Underrun:** if any member runs dry (`STMo`), the whole group pauses, rebuffers and resumes with a common start time (`:231-237`, `_Rebuffer :1659-1671`, `_Resume :1620-1656`, which shifts each player's start by how far it had played past the pause point).

Consequences: a player whose clock runs slow falls behind until it is `minSyncAdjust` off (10 ms for squeezelite), then skips that much: a sawtooth. The group follows the fastest clock; every skip takes a little audio out of the lagging player's buffer, which the shared stream refills. Nothing ever waits, so the group never slides behind live.

## 3. Why it works across player types

- **A small interface per player class.** `startAt`, `resume($at)`, `pauseForInterval`, `skipAhead`, `playPoint` (`Squeezebox2.pm:1072-1124`; older classes have their own versions, e.g. `SLIMP3.pm:212-275`). The controller only calls these and asks `can('skipAhead')`.
- **Per-player settings for what the server can't see:** `playDelay` (output delay after the DAC, e.g. a TV or AV receiver; added to the play point and to the start lead), `startDelay` (how long the player needs to start; sent off that much earlier), `packetLatency` (network), `minSyncAdjust`, `maintainSync` (`Player.pm:60-71`). Defaults: 0 / 2 ms for `packetLatency` / 10 ms for `minSyncAdjust` on Squeezebox2-type players, 30 ms on older ones / on.
- **Same audio format for all:** transcoding is chosen for the whole group, e.g. the lowest `maxRate` of all members (`Slim/Player/TranscodingHelper.pm:673-684`).
- **The AirPlay bridge (squeeze2raop) maps the interface onto AirPlay.** `strm u` with jiffies becomes an AirPlay start at that NTP time minus the AirPlay latency (`LMS-Raop squeeze2raop.c:325-337`), so the speaker is heard at the given moment. Its elapsed time is frames sent minus the AirPlay latency (`LMS-Raop squeezelite/output_raop.c:100-104`, `slimproto.c:124`), i.e. what the speaker plays. Short pauses and skips work as in squeezelite. To core it looks like a native player; the bridge's own buffering is hidden behind the timed start.
- **UPnP and Chromecast bridges don't.** squeeze2upnp and squeeze2cast ignore the time in `strm u`, ignore pause intervals and log "skip ahead interval (ignored)" (`LMS-uPnP squeezelite/slimproto.c:264-291`, same in LMS-Cast). In a sync group they get the same stream and start roughly together, but core cannot correct them.

### The Groups plugin

LMS-Groups (philippe44) adds a virtual "group player" with no audio of its own (`plugin/Player.pm`: `isVirtual`, and `startAt`, `pauseForInterval`, `skipAhead` that do nothing). Its `StreamingController` subclasses core's: on play it puts the members into a normal core sync group (`doGroup`, `plugin/StreamingController.pm:240-318`) and on stop takes them out again; one real member stands in for the virtual one for heartbeats and track start (`:78-104`). A member that stops on its own leaves the group and the rest play on (`:136-161`). The synchronisation itself is core's, with all its properties. It makes groups convenient; it does not change how they sync.

## 4. What core does badly (for live radio)

- **A join interrupts everyone.** `sync` on a playing group restarts the stream for the whole group (`StreamingController.pm:1956-1960` → `_JumpToTime(restartIfNoSeek)` → stop, reopen the station, everyone buffers again, `:1092-1142`): silence for those already listening, 1.2 s in the spike. There is no mid-stream join; with `noRestart` the new player stays silent on a live stream.
- **Everything is shared:** playlist, pause, stop, station change, and volume if `syncVolume` is on. Pausing one room pauses all.
- **One player's problem is everyone's problem:** an underrun on one member pauses and rebuffers the whole group; the slowest member's queue throttles the shared stream.
- **Raw play points:** one noisy reading above `minSyncAdjust` triggers a skip. On the home Echos single readings are 10–21 ms off now and then, so at the default 10 ms core corrects them (17 skips in 7 min, see "Noisy play points").
- **UPnP and Cast bridges** are not kept in sync (see above).

## Measured (spike, 2026-12-20)

Local Docker spike (project `spikecore`), Lyrion 9.1.1 with the plugin, two squeezelite players on the spike's test station (`http://radio:8000/live.mp3`), `measure.py` 6 × 10 s per case, every reading quality 1.00. Both players share one host clock, so this says nothing about drift.

| Case | Offset | Silence for the player already playing | New player audible after |
|---|---|---|---|
| Core group, cold start | +0.1 ms | – | – |
| Core group, second player joins (2 runs) | −0.2 / +2.5 ms | **1.25 / 1.23 s** | ~1.4 s |
| ARS, second player joins (2 runs) | +4.6 / +0.6 ms, the same 2 min later | **none** | ~0.4 s |

Core corrected once after each start (`skipAhead` 15–26 ms). ARS started the joiner 75 and 104 ms off (learnt start-up 0.38 / 0.43 s) and removed that with one skip about 9 s later (it waits for 8 readings). Joining the core group also took the playing player off the ARS relay ("player in a sync group") and restarted it directly.

## 5. AutoRadioSync compared

AutoRadioSync (ARS) uses the same per-player primitives and settings, but no sync group. Each station is fetched once into a ring buffer (`AutoRadioSync/Station.pm`) and served to every player through the plugin's protocol handler (`ProtocolHandler.pm`), each from its own byte position.

- **Start:** a joining player gets the stream from the byte its reference will be playing once the joiner is ready, buffers with autostart off and is started with `startAt` at the moment the reference plays that byte (#51, `Plugin.pm:188-213`, `:244-270`): core's `_syncStart` for one player.
- **Staying together:** `_tick` (`Plugin.pm:292-402`), once a second. Point by point against `_CheckSync`:

| | Core (`StreamingController.pm`, unless named) | ARS (`Plugin.pm`, unless named) | Why it differs |
|---|---|---|---|
| Interval | 0.95 s, on a heartbeat (`:480`, `:493`) | 1 s timer, asks for a fresh status (`:26`, `:300`) | same |
| Reading | raw last play point + `playDelay` (`:502-511`) | the same call and `playDelay` (`:156-163`), plus the byte the player's stream started at | each player has its own stream |
| Too old | > 3 s (`:483`), the round is dropped for all (`:515-521`) | > 3 s (`:34`, `:158`), only that player sits out | one player's trouble is not the others' (#8) |
| Running dry | the whole group rebuffers (`:235`) | reading ignored below 0.25 s of output buffer (`:44`, `:161`) | no group to stop |
| Noise | none; older player types: mean of 8, newest within 15 ms (`Player.pm:998-1028`) | all types: median of 8, and the mean 3 standard errors from 0 (`:37-38`, `:335-349`) | **needed:** ARS can pause, so it would follow every outlier both ways; core's own remedy for bad play points, applied to all |
| First reading | none special, all start together | two that agree within 30 ms are enough after a join (`:36`, `:39`, `:321-326`) | joins happen while others play (#52) |
| Over 1 s | like any other offset | 4 agreeing readings (`:40-41`, `:327-331`) | wrong readings of seconds, and streams that start seconds apart (#53, #55) |
| Reference | the player furthest ahead (`:536-548`) | the oldest native listener (`:174-184`) | core's group creeps forward with noise and the fastest clock; a relay has only a few seconds to live |
| Reference stalled | the others are not affected, it skips | if all others read the same, the reference skips (`:280-290`, `:351-359`) | follows from the fixed reference (#57); the result is core's |
| Threshold | 10 ms and the player's `minSyncAdjust` (`:559-560`) | the same (`Align.pm:7`, `:118`, `Plugin.pm:361`) | **same** (#63) |
| Correction | the whole difference: skip if behind, pause only next to a player that cannot skip (`:564-580`) | the whole difference: skip if behind, pause if ahead (`Align.pm:115-121`) | follows from the fixed reference |
| Skip larger than the buffer | not checked | at most what the output buffer holds (`:363-375`) | a skip that empties it is an audible gap (#37) |
| Over 10 s | ignored (`:558`) | the player's stream is reopened (`Align.pm:120`) | own streams can be that far apart, a group cannot |
| After a correction | the group's next check 1 s later, or the pause (`:569`, `:579`) | that player 2 s, or the pause + 2 s, and its readings start afresh (`:35`, `:377-396`) | ARS needs eight readings from after the correction |

| | Lyrion sync group | AutoRadioSync |
|---|---|---|
| Source | one connection per group, chunks copied to every player | one connection per station, ring buffer, each player reads at its own byte offset |
| Start | all buffer with autostart off, then one `startAt` in each player's clock | the joiner buffers with autostart off, then `startAt` for the moment the reference plays its first byte; the loop removes the rest |
| Join while playing | restarts the stream for the whole group: silence for everyone (1.2 s in the spike, longer with a real station's connect) | silent for the others; the new player starts at the others' position |
| Drift over time | the lagging players skip: the group follows the fastest clock | pause and skip: group stays near its distance behind live (`bufferSecs` + 3.5 s) |
| One player stalls | whole group pauses and rebuffers | only that player is corrected |
| Pause / resume | group-wide; resume with a common start time | per player; resume rejoins the station's current position (radio, no timeshift) |
| Stop, volume, station | group-wide (volume only with `syncVolume`) | per player |
| Player types | anything implementing the interface; AirPlay bridge fully; UPnP/Cast start together but are never corrected | Squeezebox protocol and AirPlay bridge; UPnP/Cast play directly, unsynced (they ignore the corrections anyway) |
| Per-player settings | `playDelay`, `startDelay`, `packetLatency`, `minSyncAdjust`, `maintainSync` | the same, plus learnt start-up times |
| Accuracy (spike, two squeezelite, shared clock) | −0.2 … +2.5 ms, after one skip of 15–26 ms right after the start | first offset after a join −75 … −104 ms, one skip, then +0.6 … +4.6 ms |
| Costs | server proxies the stream; slowest member throttles | server proxies and keeps 60 s of each station in memory; a timer per second; more code (learning, noise filter, restart paths) |

The main difference in one line: **core gets the start right and corrects little; ARS gets the start roughly right and corrects early.** Core can do that because it controls the start of every player at once. ARS has to join a player into audio that is already playing, without touching the others, so it cannot wait for everybody.

### Noisy play points

What the home TECHO5 Echos report (#38), played through core's own `_CheckSync` (cut from 9.1.1) and the plugin's `_tick` by `spike/replay/replay.pl`, one reading a second. It simulates the players: a correction moves the real offset as asked, the reading error stays.

| Readings | `minSyncAdjust` | Core | ARS |
|---|---|---|---|
| Single outliers of 10-21 ms: 400 logged readings, 2 players | 10 ms | 17 skips | 0 |
| | 20 ms | 2 skips | 0 |
| Levels that step by ~10 ms: 8 h, 3 players, rebuilt from the logged corrections | 10 ms | 428 skips, the group moves 1.8 s forward | 100, 48 of them undo the one before |
| | 15 ms | 317 skips | 11 |
| | 20 ms | 55 skips | 4 |
| 40 min at home (2026-12-22): three Echos and an AirPlay bridge against a fourth Echo | 10 ms | 995 skips, the group moves 3.2 s forward | 6, 2 of them undo the one before |
| | 15 ms | 489 skips | 1 |
| | 20 ms | 232 skips | 0 |

The second trace is too quiet, as steps under 10 ms were never logged: at home ARS with a 10 ms threshold made 497 corrections between 19 Dec 23:46 and 20 Dec 11:28, 287 of them back and forth. So ARS does go back and forth at 10 ms on such players, and core corrects even more on the same readings, only always forward. No averaging helps against an error that holds its level for longer than the average. The remedy is the same in both: raise that player's `minSyncAdjust`.

The same on real players: `spike/pingpong.sh`, two squeezelite players on the spike's test station, ARS and a sync group of a Lyrion without the plugin side by side (2026-12-22). The error is emulated on one player: `playDelay` toggles 0/12 ms every 12 s, which moves its play point but not its audio.

| | ARS | Lyrion sync group |
|---|---|---|
| No error, 32 min | 0 corrections, −1.2 ms in all 95 readings | 0 corrections, +0.6 ms in all 95 |
| Error of 12 ms, `minSyncAdjust` 10 ms, 32 min | **161** (80 skips, 81 pauses), audio jumps between −0.2 and −12.2 ms | **160** (160 skips), audio jumps between +0.6 and −12.4 ms, the group moves about 1.8 s forward |
| The same, `minSyncAdjust` 20 ms, 12 min | 0, −1.2 ms in all 37 | 0, +0.6 ms in all 35 |

And on the home players (2026-12-22, ARS 1.1.0b2, no recording, offsets from the play points): four Echos (`minSyncAdjust` 20 ms) and an AirPlay bridge (10 ms) on one station for 40 min, an Echo as the reference. Three corrections right after the joins, then none. The single readings reach 10 ms and more off their middle in about 1 % of the seconds (28 of 2368 over 20 ms, up to 137 ms); the median of 8 stays within 9 ms. So a noisy Echo as the reference did not make the bridge correct at 10 ms. The Echos were calmer than in the night of 19 Dec, and the noisy Echo dot was not in the test. At the same time an AirPlay bridge followed a piCorePlayer on another station, both at 10 ms: one 10 ms skip in 40 min, no reading further than 7 ms from the middle.

So the plugin's loop behaves as core's here, in number and in size; only the direction differs. Nothing in it was changed.

#### Why some Echos step

Not random: block sizes that do not divide. On the Echos squeezelite does not see the sound card; the add-on tells it one fixed delay, worked out for full buffers (`delay.go` in the squeezelite add-on, `AudioDelay` in TECHO5's `addonhost/host.go`). squeezelite writes blocks of 2048 frames, the card takes periods of 768 or 1024. 2048 is a multiple of 1024 but not of 768, so on a 768 card the buffers are filled to one of three levels when squeezelite notes its position, 256 frames (5.33 ms) apart, 10.7 ms from lowest to highest. The position steps, the audio does not. On the piCorePlayer squeezelite asks ALSA for the delay each time (stdev 0.3 ms at home).

Measured from the plugin's DEBUG log at home, volume 0 (2026-12-22):

- 2-KücheEcho, 40 min: three levels (−5, 0, +6 ms), each a third of a cycle of 512.0 ms = 24576 frames, which explains 81 % of the variance (chance: 1 %). 24576 is the least common multiple of 768 and 8192, so squeezelite seems to get its blocks off four at a time.
- Echo show5a, predicted from the code before the run, 2.5 min: the same three levels (−5, 0, +6 ms), the cycle explains 44 % (chance: 10 %), plus some readings 9-20 ms low, not explained.
- 3-XanderEcho, 1-WohnzimmerEcho, 5-SchlafzimmerEcho: one level, stdev 1.2-2.2 ms, no such cycle.
- With a reading about every second a level can last: 1 s is not quite two cycles, so at an even 1.000 s the level changes only about every 7 s. That fits the levels held for 10 s in #38.

All devices TECHO5 supports (README and `echod/internal/hardware/speaker/paths_*.go` at 595907f, read, not run, except as above):

| Device | Period | Steps |
|---|---|---|
| Echo Show 5 1st and 2nd gen, Echo Show 8 1st and 2nd gen, Echo Spot 1st gen, Echo Dot 5th gen | 768 | three levels, 10.7 ms |
| Echo Dot 2nd, 3rd, 4th gen, 4th gen with clock, Echo 2nd and 4th gen, Echo Input, Echo Pop | 1024 | none |

**Fix, tried at home (2026-12-22):** the squeezelite add-on writes whole blocks of 3072 frames, a multiple of both periods (branch `block-3072`, d6cfc9d, not released). 2-KücheEcho and Echo dot5b (both Dot 5th gen, TECHO5 v1.0.112, card period 1536 at 96 kHz = 768 at 48 kHz), 10 min on a station of near silence, each player against the clock:

| Echo | Add-on | Readings within ±1 ms |
|---|---|---|
| 2-KücheEcho, Echo dot5b | 0.6.1, 5 min before | three levels (−5, 0, +6 ms) |
| 2-KücheEcho, Echo dot5b | 3072 | 95 % each, one level |
| Echo show5a (period 768), at the same time | 0.6.1 | 26 %, still three levels |

- The readings of the two, against 3-XanderEcho, replayed at 10 ms: core 57 corrections in 5 min before, 12 in 10 min after (single readings far off); ARS none in either.
- Simulated card, real ARM build: before, a sync pause of 5 or 7 ms moved the reported position by 0 or 21 ms on a 1024 card too; now by 5 and 7 ms.
- Downside: a start at a set time is heard 36 ms later on average (simulated card), 22 ms more audio wait in the socket (421 instead of 399 ms output delay, read on both Echos).

**Sync group of four Echos (2026-12-22, silent station):** 2-KücheEcho, Echo dot5b and 3-XanderEcho (period 1024) with 3072 or all with 0.6.1; 1-WohnzimmerEcho (1024) always with 0.6.1.

| | 0.6.1 | 3072 |
|---|---|---|
| Echo dot5b 10 ms or more from 2-KücheEcho, at 20 ms | 141 of 262 readings | 2 of 148 |
| Corrections at 20 ms | 19 in 5 min | 8 in 3 min, all after two wrong readings |
| Corrections at 10 ms | not measured | 0 in 3 min |
| First reading after a start, the three against each other | 15-128 ms (12 starts) | 27-35 ms (6 of 7 starts), once 296 ms |
| 1-WohnzimmerEcho starts before 2-KücheEcho by (mean) | 24 ms | 88 ms |

- Known pauses of 29-46 ms on a 1024 Echo (ARS, playDelay changed): off by 8.3 ms with 0.6.1, 0.6 ms with 3072; skips 1.0 and 1.3 ms.
- Mixed versions in one group start further apart; core corrects it in 2-4 s.
- **Single wrong readings, in both versions:** now and then one reading is wrong by 128 ms (0.6.1 also 47 and 85-92 ms). Core lets that player skip and then all others follow. ARS did not react to them.
  - Cause (shown with the unchanged player, slowed by 10 ms after each write): the player fills several blocks in a row and gave out its position at each one; in between it is up to 128 ms behind.
  - Fix in the add-on (0.6.2, gitze/techo5-squeezelite PR 6, not merged yet): the position counts once all blocks are written. Same group, 20 min at 20 ms: **0 corrections in 1135 readings**, sd 1.2-1.9 ms.
- Still open: at 2 of 14 starts with 3072 (0 of 12 with 0.6.1) the first reading of Echo dot5b was 293-296 ms off, put right after 4 s. Likely squeezelite itself: until more has been played than its delay (421 ms) it tells the time since the stream began instead.

**A night with the fix** (22-23 Dec 2026, 7 h, three Echos, ARS, near-silent station, about 25,000 readings each; a reading against the median of its 8 neighbours):

| | more than 10 ms off | largest | corrections after the start |
|---|---|---|---|
| Echo dot5b | 0.2 % | 19 ms | reference |
| 2-KücheEcho | 0.2 % | 18 ms | 0 |
| Echo show5a (Show 5) | 5.4 % | 38 ms | 1 (20 ms drift after 2.3 h), 1 dropout |

- No reading was 128 ms off. No player restart, no underrun logged while playing. 2-KücheEcho drifted 10 ms against dot5b in 7 h.
- Nearly all single readings off are 16 ms behind, one card period (768 frames). On the Show 5 that is 1 in 20 (0.6.1: a wider spread, 5-7 % beyond 10 ms, once 134 ms). Likely the player wakes up a period late there; not proven. With core's threshold of 10 ms it can still cause a correction.
- 03:00: show5a sent no status for 53 s and was 47 s behind. librespot on the same Echo lost its connection in the same minute, the other two played on: likely its Wi-Fi. ARS restarted it; it started 351 ms late, one skip, in step 5 s after the restart. That is the late start described above, seen a third time.
- **2-Kueche (Squeezebox Radio) gave no readings: its sound output had stopped.** It played in a trial at 23:29, 185-220 ms ahead, and five pauses 10 s apart changed nothing. After its stop at 23:30:19 it no longer started: `play`, time 0, also alone on the station and with its own station (`waitingToPlay`).
  - Read in the SqueezePlay source (8.5 and 9.0 are the same here), not seen on the radio: a separate process feeds the sound card, and every period it fills takes a pending pause into account (`decode_alsa_backend.c:306`). Five pauses without effect mean that it filled no more. `elapsed` runs on all the same, because the status adds the time since the last period (`decode.c:834-838`), and a new start waits for that process (`:284`).
  - The two small moves in the readings (+19, +14 ms) fit Lyrion's estimate of the radio's clock, which it corrected by 16-21 ms every 200 s or so that afternoon (`trackJiffiesEpoch`).
  - So it stopped by the first pause (23:29:32.5) at the latest, about a second after the start. **What stopped it is open.** One suspect was the change of sample rate: the test stream had 44.1 kHz, the radio's stream before it in our logs 48 kHz. At the start of a track with another rate the process drains, closes and reopens the card (`:485`, `:994`, `:535`). A pause only writes zeros in the same loop. The test stream's low level plays no part in that code.
  - ARS did nothing of its own here: core started the radio, and ARS pauses through core's `pauseForInterval`, the same command as core's sync. On 21 December the radio took four pauses and many skips and played on.
  - **Tried on 23 December after a power cycle, at volume 0: 82 starts, 38 of them from 48 to 44.1 kHz, no hang.**
    - Straight from Lyrion without ARS, SRF 1 and Radio Paradise in turn: 20 starts.
    - With ARS and two Echos, made to start early so that ARS pauses it at its first readings: 18 pauses (14-220 ms), 10 of them right after a change of rate, and 6 skips.
    - The night's near-silent stream, the first time straight from the group's SRF 3: 9 starts with a skip, then 8 with a pause (19-1181 ms), all right after the change of rate.
  - **Pauses work on this radio:** each of the 26 moved it by what ARS asked, within 10 ms, and so did the 15 skips. In the night five pauses of about 200 ms did not. That fits a sound output that had already stopped.
  - So neither the change of rate, nor the pause, nor the stream hangs it as a rule. A rare failure remains possible (for the change of rate up to about 8 %, for a pause right after it about 15 %, at 95 % confidence). The trigger stays open.

Not checked: music by ear, the fix on other models.

## 6. What ARS could adopt

1. **A timed start for joiners (`strm u` with a time) instead of guessing the start-up time** (#51). Give the joiner the stream with autostart off, wait for its `STMl`, then send `startAt` for the moment the reference will play the joiner's first byte (the station position it starts at, minus the reference's position, plus now), minus its `playDelay`/`startDelay`. That is exactly core's `_syncStart` for one player.
   - Benefit: the first offset would be close to core's (one 15–26 ms skip after the start in the spike, from the output delay squeezelite does not count at `startAt`) instead of today's per-join spread (−86 … +124 ms on the Echos, ±33 ms on the pCP, notes for #41), so no audible correction right after a join; no learnt start-up times; for the AirPlay bridge squeeze2raop turns it into an exact AirPlay start time. The same works for resume after pause.
   - Cost: core starts an unsynced player with autostart on (`paused` only for groups or fade-in, `StreamingController.pm:1265-1269`), so the plugin has to get autostart off without changing core, e.g. a `strm p` right after the stream opens and `strm u` with the time once `STMl` arrives, or another hook. Needs a spike first. The joiner must hold enough audio before its start time; ARS already checks that (`startByte`'s on-time test).
   - Risk: core's state machine sees an unexpected pause and buffer-ready on a single player; if the `strm u` gets lost the player stays silent (needs a timeout that falls back to autostart). Medium.
   - **Done (#51).** Autostart off comes from a fade-in under a second (core streams with autostart off for a fade-in, `StreamingController.pm:1268-1269`, and sends whole seconds, so no fade); the plugin takes the joiner's `STMl` from core's status handler (`Slimproto::addHandler`), passes core a heartbeat instead and sends `startAt` itself; core sees the start (`STMs`) as for a player with autostart. Spike: AirPlay bridge −5 … +4 ms at the join (learnt start-up: −57 … +72 ms), squeezelite −88 … +50 ms once it learnt how late its output buffer makes it (learnt start-up: −245 … +201 ms), no gap on the players already playing. See `spike/README.md`, "Timed start".
2. **Keep core's direction rule out.** Core's "the player furthest ahead is the reference, the others skip" never pauses anyone, but the group follows whoever runs fastest or got ahead by a wrong reading, and with radio it creeps towards the live edge and loses its margin against station stalls. ARS keeps a fixed reference (oldest native listener) at a fixed distance behind live and moves the others to it; that is right for radio. Not an issue.
3. **Clock offsets:** nothing to adopt; ARS already uses core's play points, which include `jiffiesEpoch` and `packetLatency`.
4. **UPnP/Cast bridges:** core can't keep them in sync either, so the direct fallback costs nothing in accuracy. Not an issue.

Side note: `DESIGN.md` lists `startAt` / `resume` (`strm u`) among the primitives ARS uses; since #51 a joiner is started with `startAt`.
