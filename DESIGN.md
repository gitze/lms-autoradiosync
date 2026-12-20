# AutoRadioSync – Design

## Goal

Squeezebox players that are not in a sync group and play the same live radio station play in sync automatically. Nothing else is shared: pause, stop, station change, power and volume stay per player.

## Problem

Each player opens its own connection to the radio server at a different moment, gets a different point of the live stream and buffers differently, so players on the same station are slightly out of sync. Joining them manually into a Lyrion sync group every time is unrealistic.

## Why not Lyrion sync groups

The first idea (v1, commit `2001c5d`, never tested) put players on the same station into a Lyrion sync group automatically. That was dropped:

- Adding a player to a *playing* sync group restarts the stream for the whole group (`StreamingController::sync` → `_JumpToTime(restartIfNoSeek)`): 2–5 s of silence for everyone already listening. Lyrion has no mid-stream join; `noRestart` leaves the new player silent forever on a live stream.
- Sync group members share the playlist and transport (pause, stop, station change), so every such command had to be intercepted and the player taken out first.
- A virtual anchor player as in [LMS-Groups](https://github.com/philippe44/LMS-Groups) does not help: joins still go through core sync and restart the group. (That repo has no license; ideas only, no code.)

## Architecture: station relay

- **The station is the anchor.** The plugin fetches each station once (same station = exactly the same track URL) into a ring buffer. There are no Lyrion sync groups.
- **The relay takes a station from its second player on** (#50). A player alone on a station plays it as without the plugin: direct if the player and its settings allow, else through core's proxy; no extra delay, no extra load on the server. `HTTP::whyNot` says *alone on the station* when no stream of the station is open on the relay and no other player plays it; such players are kept per station key (`HTTP::solos`), and dropped once they stop or play something else (checked with their streaming song). When a second player tunes in, the relay opens, the newcomer starts on it and the first player is restarted once (`Plugin::restart`) onto it: one short gap for that player (about 1.3 s silent and about 1 s of the station skipped on squeezelite in the spike, 1.5 s silent on a piCorePlayer). A player paused while alone joins when it plays again. When only one player is left on the relay, it is restarted after 3 s (`Station::_alone`; a restart of the other player reopens its stream within that time) and plays as core does again; a paused one stays until its next start. Invisible to the user otherwise: station name, titles and artwork work as before; the settings page shows a player alone on a station as *direct stream*.
- **Common play position:** while two or more players share a station, all of them play at "live − (`bufferSecs` + 3.5 s)", using the existing server pref `bufferSecs` (default 3 s): 1 s against short station stalls, 2.5 s so an AirPlay bridge that joins has the audio it holds before it plays (#41). A few seconds more delay than today.
- **Alignment uses Lyrion's per-player primitives**, the same ones sync groups use, without a sync group:
  - timed start: `startAt` / `resume` (`strm u`)
  - position: `playPoint` (STMt jiffies + elapsed), requested more often via `requestStatus`
  - drift correction: `skipAhead` / `pauseForInterval`
- **Each player's existing sync settings apply** as in a Lyrion sync group: `maintainSync` (off: starts aligned, not corrected afterwards), `minSyncAdjust` (smallest correction), `playDelay` (output delay, added to its position), `startDelay` (added to its start lead; 0 on an AirPlay bridge means its 1 s read-ahead), `packetLatency` (already in core's play point timestamps).
- **Serving bytes:** the plugin registers its own handlers for `http`/`https` (subclasses of core's). For a relayed stream `canDirectStreamSong` returns false and `new` returns a stream object that `sysread`s from the ring buffer; for everything else both defer to core. Core's handlers are restored on shutdown.
- **Start:** a new listener starts on the MP3 frame at the reference listener's position plus its start-up time: learnt from its earlier joins (the loop's first offset after each; client prefs `startup` and `startupCold` of `plugin.autoradiosync`), apart for a join after 30 s idle, else 0.3 s (+ 1 s read-ahead on an AirPlay bridge); the first listener starts `bufferSecs` + 3.5 s behind live. The correction loop removes the rest.
- **Joining** a station the relay already serves is silent for the others; the player that had the station to itself has its one short gap. There is no on-device message.
- **Pause, then play:** the player jumps back to the current position of the station (radio semantics, no timeshift).
- **Closing:** a station stays open for 30 s after its last listener leaves (zapping back is instant). Fixed in code, no setting.

### Success criterion

Two players on the relay stay as close as two players in a Lyrion sync group with the same per-player sync settings.

## Scope of the first version

- **Players:** Squeezebox protocol (Squeezebox hardware, squeezelite, piCorePlayer, SqueezeAMP) and AirPlay bridge players (squeeze2raop, see `docs/adr/0001-bridge-players.md`); `supported()` in `HTTP.pm` decides. All such players take part unless unticked on the plugin settings page or excluded on their player settings page (client pref `exclude` of `plugin.autoradiosync`, checked in `relays()`; takes effect at the next stream start) (#1).
- **Players in a sync group** (created by the user) are left alone and sync among themselves as before.
- **Streams:** plain HTTP/HTTPS (ICY) MP3 and AAC (ADTS) streams (including those reached via TuneIn, Radio Browser, RadioNet or favorites; TuneIn asks for AAC first), and live stations of plugins with their own scheme on core's HTTP(S) handler that leave the connection to core (e.g. SverigesRadio); the plugin's handler gets our `new` and `canDirectStreamSong` in a generated subclass (ADR 0002). A player Lyrion transcodes for reads the relay too: core pipes the relay's bytes into that player's own transcoder (stream mode `I`). Its play points do not include the transcoder's delay, so it plays about 25 ms (lame, 64 kbps) to 37 ms (112 kbps) late; its `playDelay` makes up for most of that (ADR 0002).
- **Fallback:** anything else (UPnP/DLNA and Chromecast bridge players, HLS/DASH, plugins that keep state on their connection, FLAC/Ogg; see `docs/adr/0002-stations-beyond-plain-icy.md`), or a station the relay cannot open, plays directly as today, just without sync. Radio must never fail because of the plugin.
- **Station drop-out:** the relay's streams end and core retries them like any radio stream that drops (after 5, 10, 15 s, then every 30 s, for up to 5 minutes), which opens the station again. Like core, it retries only players that played more than 10 s. A station that fails at once, is not live (sends a Content-Length), or has no two MP3 or ADTS frames in a row within the first 64 KB a player would get (`ProtocolHandler::sysread`), is played directly for 10 minutes.
- **Lyrion 9.0 or newer.** License GPL-2.0.

## Risks: what the spike settled

- **Start time:** no `startAt` needed. The start position comes from *which byte* a listener gets first, not from *when* it starts; the loop corrects the start-up time.
- **Play points:** the plugin reads the raw last STAT (`Squeezebox2::playPoint`), which Lyrion keeps for unsynced players too. Single readings can be off by seconds in bursts while the audio is fine, and hold an error of up to ~14 ms for seconds. So the loop takes the median of a player's last 8 readings and acts on it only from 20 ms and when their mean stands out from their noise (#38); an offset above 1 s needs 15 readings within 30 ms of each other. It ignores readings from before the stream started, from paused players and from players whose output buffer is nearly empty.
- **ICY metadata:** `Slim::Networking::Async::HTTP` always asks for it (`Icy-Metadata: 1`); the relay strips it, otherwise players decode it as audio (+70 … +220 ms errors).
- **Large offsets** (> 1 s, e.g. after a stall): the player that fell behind catches up, by `skipAhead` or, beyond 10 s, by restarting its stream at the others' position. A skip takes no more than the player holds in its output buffer, as squeezelite drops the rest and plays a gap; the remainder follows on a later tick, and a player that holds less than 1 s restarts its stream instead (#37). That holds for the reference listener too; the others following it back would drift behind live with every stall (#7).
- **Core stops a stream like a socket** (`Select::removeRead` reads `${*$fh}{...}`), so the stream object is a glob.
- **Still open:** clock drift between real players (the spike's players share one clock), and how audible `skipAhead`/`pauseForInterval` are on real hardware.

## Plan

1. ~~Spike~~ on a local Lyrion server in Docker with two squeezelite instances (done, see `spike/README.md`).
2. ~~Build the relay~~ (done, MP3 and AAC).
3. Listening test on the real server: running for hours with real players, incl. drift.

## Later

- HLS/DASH and plugin-protocol stations (#4)
