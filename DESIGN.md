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
- **Every live stream of an eligible player goes through the relay**, even with a single listener, so that a second listener can align with the first without restarting it. Invisible to the user: station name, titles and artwork work as before.
- **Common play position:** all players of a station play at "live − (`bufferSecs` + 1 s)", using the existing server pref `bufferSecs` (default 3 s). About the same delay as today.
- **Alignment uses Lyrion's per-player primitives**, the same ones sync groups use, without a sync group:
  - timed start: `startAt` / `resume` (`strm u`)
  - position: `playPoint` (STMt jiffies + elapsed), requested more often via `requestStatus`
  - drift correction: `skipAhead` / `pauseForInterval`
- **Each player's existing sync settings apply** exactly as in a Lyrion sync group: `maintainSync`, `minSyncAdjust`, `startDelay`, `playDelay`, `packetLatency`. With `maintainSync` off the player starts aligned but is not corrected afterwards.
- **Serving bytes:** a protocol handler of the plugin provides the stream itself (`sysread` from the ring buffer) and returns false from `canDirectStream` so the bytes always pass through the server.
- **Joining** a station is silent for the others; there is no on-device message.
- **Pause, then play:** the player jumps back to the current position of the station (radio semantics, no timeshift).
- **Closing:** a station stays open for 30 s after its last listener leaves (zapping back is instant). Fixed in code, no setting.

### Success criterion

Two players on the relay stay as close as two players in a Lyrion sync group with the same per-player sync settings.

## Scope of the first version

- **Players:** Squeezebox protocol only (Squeezebox hardware, squeezelite, piCorePlayer, SqueezeAMP). All such players take part; per-player opt-out comes later (#1).
- **Players in a sync group** (created by the user) are left alone and sync among themselves as before.
- **Streams:** plain HTTP/ICY MP3 and AAC streams without transcoding (including those reached via TuneIn, Radio Browser or favorites).
- **Fallback:** anything else (bridge players, HLS/DASH, plugin protocols, transcoded streams), or a station the relay cannot open, plays directly as today, just without sync. Radio must never fail because of the plugin.
- **Station drop-out:** the relay reconnects; all listeners hear the same short gap and stay in sync.
- **Lyrion 9.0 or newer.** License GPL-2.0.

## Open risks (to be settled by the spike)

- Without a sync group the controller autostarts playback once the buffer threshold is reached and never calls `startAt`. The plugin has to control the start time through how fast it hands out bytes, or send `strm p`/`u` itself; whether that confuses the controller's state machine is unchecked.
- On players with `accuratePlayPoints` = 0 the averaged play point is only maintained for synced players; the plugin has to average `getPlayPointData` itself.
- Whether squeezelite reports accurate play points (`AccuratePlayPoints=1`) is not verified.
- `skipAhead` / `pauseForInterval` on a live stream drop or delay audio; fine for small corrections, audible for large ones.

## Plan

1. **Spike** on a local Lyrion server in Docker with two squeezelite instances without audio output: control the start time without a group, then measure the offset over hours via play points, compared with a real Lyrion sync group.
2. Build the relay properly if the spike meets the success criterion; otherwise revisit the architecture (v1 is in the git history).
3. Listening test on the real server at the end.

## Later

- Per-player opt-out (#1)
- Bridge players (UPnP/DLNA, Chromecast, AirPlay) (#3)
- HLS/DASH and plugin-protocol stations (#4)
