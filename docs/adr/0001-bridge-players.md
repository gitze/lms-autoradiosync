# Bridge players: relay AirPlay, leave UPnP/DLNA and Chromecast to core

The relay keeps players in step with three Slimproto primitives: the play point in STAT (jiffies + elapsed), `strm p` with an interval (play silence) and `strm a` (skip ahead). The bridges by philippe44 all register as model `squeezelite`, but only the AirPlay bridge (squeeze2raop, model name `RaopBridge`) implements all three for the real device. So `relays()` takes `RaopBridge` players into the relay. `UPnPBridge` and `CastBridge` players keep playing radio directly, as without the plugin (#3).

## What the bridges do (source read 2026-12-19)

Repositories: philippe44/LMS-Raop `437ff68`, LMS-uPnP `1e77c3e`, LMS-Cast `2fb72de`, libraop `3f3cda5`. Each bridge contains its own copy of squeezelite's `slimproto.c`; the HELO of all three says `AccuratePlayPoints=0`.

| | AirPlay (squeeze2raop) | UPnP/DLNA (squeeze2upnp) | Chromecast (squeeze2cast) |
|---|---|---|---|
| `elapsed` in STAT | frames sent to the device minus the RAOP latency, extrapolated to the moment of the STAT (`slimproto.c` `sendSTAT`) | device's `RelTime` from `GetPositionInfo`, parsed to **whole seconds** (`ConvertTime` reads `%u` per field), polled every 1 s, sent unextrapolated; 0 from the device: wall clock since track start | device's `currentTime` (float), polled about every 1 s, sent unextrapolated |
| device clock | AirPlay device plays each packet at an NTP time the bridge sets; the bridge is the NTP master | none | none |
| latency | `raopcl_latency` = max(`read_ahead`, device's `Audio-Latency`) + 11025 frames (250 ms); `read_ahead` defaults to 1000 ms | unknown, the renderer buffers on its own | unknown, the receiver buffers on its own |
| `strm p` with interval | sends that many frames of silence (`OUTPUT_PAUSE_FRAMES`) | ignored (only interval 0 pauses) | ignored |
| `strm a` | drops that many frames (`OUTPUT_SKIP_FRAMES`) | ignored: "skip ahead interval (ignored)" | ignored, same code |
| `strm u` at jiffies | `raopcl_start_at` at that NTP time minus the latency | unpauses at once, the time is not passed on | unpauses at once |

The UPnP bridge's own changelog says of core sync: "continuous synchro does not work". Community reports agree: only the AirPlay bridge can join a Lyrion sync group. Users tune it with *Player Audio Delay* (typically 350–375 ms for real AirPlay speakers, up to about 2 s reported) and *Start Delay*. Some also report drift over hours.

## Verdict per bridge type

- **AirPlay:** realistic. The play point describes the device's real output, corrections reach the device, and the existing per-player settings cover the rest: *Player Audio Delay* (`playDelay`) for the speaker's own output latency. The bridge's read-ahead is allowed for automatically (below). No new setting is needed.
- **UPnP/DLNA:** not realistic. The play point has 1 s resolution plus up to 1 s age. The renderer's buffer is unknown. Corrections are ignored, so the only lever would be restarting the stream, which costs the listener seconds of silence each time.
- **Chromecast:** same as UPnP, with a finer `currentTime` but the same 1 s polling, no timestamp and no corrections.

## Measured: AirPlay bridge in the Docker spike

Setup: `spike/docker-compose.airplay.yml`, with squeezelite `spike1` on the left channel. The right channel is squeeze2raop sending to shairport-sync, a software AirPlay 1 receiver that honours RAOP timing. SRF 3 MP3 at 48 kHz, which the bridge resamples to 44.1 kHz.

- The bridge joins the relay and the loop drives it with `strm a` and `strm p` as intended.
- Steady state, audio offset to squeezelite: −0.4 … −33 ms, most readings within ±15 ms (two squeezelites: −2.0 … +3.1 ms). The loop makes a pause correction of 10–40 ms every 10–60 s. On a real speaker each one is a short silence; if they are audible, raise *Minimum Sync Adjust* (`minSyncAdjust`) for that player.
- Without a start delay the bridge starts 1049 ms late, exactly its `read_ahead`, and the loop skips 1048 ms about 15 s later. With *Start Delay* 1000 ms it started within 20 ms.
- Large jumps of 9–12 s came from the squeezelite reference stalling, not from the bridge: the bridge's position stayed steady to a few ms, and it followed the reference with a pause or a restart.

Not covered: a real AirPlay speaker (its own output latency, Wi-Fi), AirPlay 2–only devices (squeeze2raop speaks RAOP, AirPlay 1), drift over hours.

## Measured: real AirPlay speakers (LXC 108, 2026-12-19, commit dcc2b6f)

Swiss Classic (AAC, HTTPS), reference a native player; offsets are the loop's first correction after a join (negative: the bridge was behind).

| Player | Join | First correction |
|---|---|---|
| 1-Wohnzimmer | speaker switched on | −421 ms (skip) |
| DENON | speaker switched on | −2506 ms (skip) |
| DENON | resume after pause, speaker connected | −28 ms (skip) |
| DENON | station change and back, speaker connected | +37 ms (pause) |

Afterwards both stayed within a few ms of the native players (DENON −2 ms, 1-Wohnzimmer +1 … +2 ms). With the speaker already connected, the 1 s read-ahead lead is right. Switching a speaker on adds the time the bridge needs to set up the AirPlay session, which differs per device (0.4 s and 2.5 s here). A start lead learned per player would carry that set-up time into every later station change, so the lead stays fixed: switching on costs one skip on that speaker, nothing for the others.

## Considered options

- **Coarse mode for UPnP/Chromecast** ("same start point, no fine correction"): rejected. The relay decides which byte a player gets first, but the renderer's unknown buffer decides when it plays it. The play point is too coarse to see offsets under about 1–2 s, and the only correction left is a restart. The result would still be an audible echo between rooms, and every restart costs the listener seconds of silence.
- **Start lead learned per player** from its first correction, one value: rejected, see the measurements above (switching on and station changes need different leads). Since #41 it is learnt twice per player, see Consequences.
- **Keep all bridges out**, as in the first version: rejected for AirPlay, because the bridge behaves like a squeezelite towards Lyrion and the spike shows it syncing.

## Consequences

- AirPlay bridge players take part from the next stream start, unless excluded on their player settings page.
- An AirPlay bridge player whose *Start Delay* is 0 (Lyrion's default) gets the bridge's default `read_ahead`, 1 s, as extra start lead (`startByte`), so users need not set it. A *Start Delay* the user sets is taken as it is. A different `read_ahead` is corrected by the loop. From #41 that is only the first join's lead: each player learns its start-up from the loop's first offset after its joins (half of each new one), one value for a join less than 30 s after it last played (squeeze2raop's `idle_timeout`: the speaker is still connected) and one for a join after longer (the bridge sets up the AirPlay session first).
- A bridge holds about 4.5 s of audio before it plays (spike, shairport-sync: the 3-s buffer threshold plus ~1.5 s). A joiner gets the audio from its start byte to the live edge at once; when that is less than it holds before playing, it waits for the live edge and lands at (the others' distance behind live) − 4.5 s, whatever its lead. In the spike the others were 3.3 s behind live and the bridge landed −0.99 … −1.23 s on every join, with leads from 1.3 to 5.3 s. With the others 4.0 s behind live it landed −297 … −411 ms, again whatever its lead. 1-Wohnzimmer's −397 … −636 ms at home fits that: its references were about 4 s behind live, where the first listener started. So the first listener now starts 2.5 s further behind live (`JOIN_ROOM`), and the bridge in the spike landed −84 … +21 ms (start-up 1.23-1.31 s, the fixed 1.3 s lead was right). A join with less audio ahead than the player holds before it plays is not learnt from (`BRIDGE_NEEDS`). Still short: a bridge joining a station whose first listener started on a relay that had just opened (no buffer yet, about 3.3 s behind live in the spike).
- *Player Audio Delay* is still tuned per speaker if needed, as for Lyrion sync groups with AirPlay.
- The reference is a native player whenever one listens (`reference()`): a bridge that is still off at its start must not pull the others along. That happened on the real server when an AirPlay player became the reference after a restart: the others were paused by about 1 s.
- If real speakers show trouble, add `RaopBridge` back to the exclusion in `relays()`; nothing else depends on it.
