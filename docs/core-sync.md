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

- **Play point** of each player: `statusTime − elapsed` = the time this stream "apparently started" (`Squeezebox2.pm:1072-1091`), plus the player's `playDelay` (`:511`). For squeezelite, SB2/3, Touch, Radio and Boom it is the **raw last STAT**, no averaging (`needsWeightedPlayPoint` is 0, `Squeezebox.pm:47`). Only SB1, SLIMP3, SoftSqueeze and SqueezeSlave get a mean of 8 readings that must agree within 15 ms (`Player.pm:998-1028`).
- **All or nothing:** if any player with `maintainSync` has no play point, or one older than 3 s, the round is skipped (`:499-522`).
- **Reference = the player furthest ahead** (`:535-548`). The players are sorted from most behind to most ahead, and the loop walks up from the most-behind one until it finds one that cannot skip. Every modern player can skip, so the walk ends at the last one: the player furthest ahead.
- **Correction:** every player behind the reference gets `skipAhead(delta)`: it drops delta ms of audio from its output buffer (`:564-570`; squeezelite `slimproto.c:322-331`, `output.c:69-83`). `pauseForInterval` (delta ms of silence, `:571-580`, `output.c:85-96`) is only used for players ahead of a reference that cannot skip (SB1, SLIMP3). So a group of modern players only ever skips; the spike's sync group logged `resync: skipAhead 15 … 26ms` right after its start.
- **Thresholds:** nothing below 10 ms or the player's `minSyncAdjust` (default 30 ms, `Player.pm:67`), nothing above 10 s (`:480-483`, `:557-563`). After a skip the next check waits 1 s longer (`:569`), after a pause that pause longer (`:579`).
- **Underrun:** if any member runs dry (`STMo`), the whole group pauses, rebuffers and resumes with a common start time (`:231-237`, `_Rebuffer :1659-1671`, `_Resume :1620-1656`, which shifts each player's start by how far it had played past the pause point).

Consequences: a player whose clock runs slow falls behind until it is 30 ms off, then skips 30 ms: a sawtooth of up to `minSyncAdjust`. The group follows the fastest clock; every skip takes a little audio out of the lagging player's buffer, which the shared stream refills. Nothing ever waits, so the group never slides behind live.

## 3. Why it works across player types

- **A small interface per player class.** `startAt`, `resume($at)`, `pauseForInterval`, `skipAhead`, `playPoint` (`Squeezebox2.pm:1072-1124`; older classes have their own versions, e.g. `SLIMP3.pm:212-275`). The controller only calls these and asks `can('skipAhead')`.
- **Per-player settings for what the server can't see:** `playDelay` (output delay after the DAC, e.g. a TV or AV receiver; added to the play point and to the start lead), `startDelay` (how long the player needs to start; sent off that much earlier), `packetLatency` (network), `minSyncAdjust`, `maintainSync` (`Player.pm:60-71`). All default to 0 / 30 ms / on.
- **Same audio format for all:** transcoding is chosen for the whole group, e.g. the lowest `maxRate` of all members (`Slim/Player/TranscodingHelper.pm:673-684`).
- **The AirPlay bridge (squeeze2raop) maps the interface onto AirPlay.** `strm u` with jiffies becomes an AirPlay start at that NTP time minus the AirPlay latency (`LMS-Raop squeeze2raop.c:325-337`), so the speaker is heard at the given moment. Its elapsed time is frames sent minus the AirPlay latency (`LMS-Raop squeezelite/output_raop.c:100-104`, `slimproto.c:124`), i.e. what the speaker plays. Short pauses and skips work as in squeezelite. To core it looks like a native player; the bridge's own buffering is hidden behind the timed start.
- **UPnP and Chromecast bridges don't.** squeeze2upnp and squeeze2cast ignore the time in `strm u`, ignore pause intervals and log "skip ahead interval (ignored)" (`LMS-uPnP squeezelite/slimproto.c:264-291`, same in LMS-Cast). In a sync group they get the same stream and start roughly together, but core cannot correct them.

### The Groups plugin

LMS-Groups (philippe44) adds a virtual "group player" with no audio of its own (`plugin/Player.pm`: `isVirtual`, and `startAt`, `pauseForInterval`, `skipAhead` that do nothing). Its `StreamingController` subclasses core's: on play it puts the members into a normal core sync group (`doGroup`, `plugin/StreamingController.pm:240-318`) and on stop takes them out again; one real member stands in for the virtual one for heartbeats and track start (`:78-104`). A member that stops on its own leaves the group and the rest play on (`:136-161`). The synchronisation itself is core's, with all its properties. It makes groups convenient; it does not change how they sync.

## 4. What core does badly (for live radio)

- **A join interrupts everyone.** `sync` on a playing group restarts the stream for the whole group (`StreamingController.pm:1956-1960` → `_JumpToTime(restartIfNoSeek)` → stop, reopen the station, everyone buffers again, `:1092-1142`): silence for those already listening, 1.2 s in the spike. There is no mid-stream join; with `noRestart` the new player stays silent on a live stream.
- **Everything is shared:** playlist, pause, stop, station change, and volume if `syncVolume` is on. Pausing one room pauses all.
- **One player's problem is everyone's problem:** an underrun on one member pauses and rebuffers the whole group; the slowest member's queue throttles the shared stream.
- **Raw play points:** one noisy reading above 30 ms triggers a skip. On the home Echos play points scatter by about ±20 ms, so the default 30 ms mostly hides that.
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

- **Start:** a joining player gets the stream from the byte the others will be playing when it has started up: the reference listener's position plus its start-up time, learnt per player from its earlier joins (`Plugin.pm:165-201`). It starts on its own (autostart) when it holds its buffer threshold; no `startAt`.
- **Staying together:** once a second (`Plugin.pm:217-311`) it asks every listener for a fresh status, takes the raw play point like core (`:126-145`), keeps the last 8 to 15 offsets per player and acts on the median, only from the player's `minSyncAdjust` and when it stands out from that player's noise, over 1 s only after 15 agreeing readings (`:237-260`). The reference is the oldest native listener (`:151-161`), not the one furthest ahead. A player ahead pauses, a player behind skips (no more than its output buffer holds), beyond 10 s it restarts its stream (`Align.pm:82-88`, `Plugin.pm:270-303`). If the reference itself stalled, the reference is moved forward instead of everyone following it back (`:262-268`).

| | Lyrion sync group | AutoRadioSync |
|---|---|---|
| Source | one connection per group, chunks copied to every player | one connection per station, ring buffer, each player reads at its own byte offset |
| Start | all buffer with autostart off, then one `startAt` in each player's clock | start byte = reference position + learnt start-up time; player autostarts; the loop removes the rest |
| Join while playing | restarts the stream for the whole group: silence for everyone (1.2 s in the spike, longer with a real station's connect) | silent for the others; the new player starts at the others' position |
| Keeping in step | every ~1 s, raw last play point, the player furthest ahead is the reference, the others skip forward to it | every 1 s, median of 8 readings plus noise test, oldest native player is the reference, ahead pauses, behind skips, > 10 s restart |
| Drift over time | the lagging players skip: the group follows the fastest clock | pause and skip: group stays near its distance behind live (`bufferSecs` + 3.5 s) |
| One player stalls | whole group pauses and rebuffers | only that player is corrected |
| Pause / resume | group-wide; resume with a common start time | per player; resume rejoins the station's current position (radio, no timeshift) |
| Stop, volume, station | group-wide (volume only with `syncVolume`) | per player |
| Player types | anything implementing the interface; AirPlay bridge fully; UPnP/Cast start together but are never corrected | Squeezebox protocol and AirPlay bridge; UPnP/Cast play directly, unsynced (they ignore the corrections anyway) |
| Per-player settings | `playDelay`, `startDelay`, `packetLatency`, `minSyncAdjust`, `maintainSync` | the same, plus learnt start-up times |
| Accuracy (spike, two squeezelite, shared clock) | −0.2 … +2.5 ms, after one skip of 15–26 ms right after the start | first offset after a join −75 … −104 ms, one skip, then +0.6 … +4.6 ms |
| Costs | server proxies the stream; slowest member throttles | server proxies and keeps 60 s of each station in memory; a timer per second; more code (learning, noise filter, restart paths) |

The main difference in one line: **core gets the start right and corrects little; ARS gets the start roughly right and corrects early.** Core can do that because it controls the start of every player at once. ARS has to join a player into audio that is already playing, without touching the others, so it cannot wait for everybody.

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
