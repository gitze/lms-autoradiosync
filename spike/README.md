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

## Next

Control the start time of an ungrouped player from a plugin (the open risk in DESIGN.md) and measure a relay-fed pair with this setup.
