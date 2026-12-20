Title: Pause at the very end of a short first track: player goes silent, LMS shows "play"

### Describe the bug

A remote playlist starts with a short track (a few seconds of pre-roll), then a live stream. If I pause in the last half second of the short track, the player ends up in one of two bad states:

- **silent:** it plays on at volume 0, LMS shows "play" and the time runs
- **stuck:** it stays paused, LMS shows "play", time stays at 0

In both cases `pause 0` / play does nothing. Only stop + play helps.

### To Reproduce

No plugins installed, one squeezelite player. An m3u with two entries: a 5 s MP3 with Content-Length, then a live MP3 stream. I used a small local test server for that and can attach the script.

1. `playlist play http://<server>/preroll.m3u`
2. 4.9 to 5.3 s later: `pause 1`
3. 1.5 s later: `pause 0`
4. Wait 5 s and listen. Check `status`.

### Expected behavior

The station plays after `pause 0`.

### How often

Pause at a random point between 4.4 and 5.3 s, 24 tries each:

| LMS | silent | stuck | ok |
|---|---|---|---|
| 9.1.2 | 13 | 1 | 10 |
| 9.2.0 nightly | 8 | 3 | 13 |

Pauses after 4.85 s went wrong 22 times out of 24, earlier ones 3 out of 24.

### Why it happens

1. The short track is completely loaded before it starts. LMS gets `EndOfStream` while still buffering, goes `_StartStreamout` -> `_Start` -> `_Playing` and marks the pre-roll as started.
2. LMS streams the next entry. Then the player's track start for the pre-roll comes in, and LMS counts it for the station ("Song 0 is not longer in the queue"). LMS is now one track ahead of the player.
3. I pause near the end of the pre-roll. LMS goes to PAUSED and fades out (0.31 s); the `pause` to the player is sent when the fade is done.
4. The player's real track start for the station arrives. `Started` in PAUSED runs `_Playing`, which sets PLAYING again.
5. If that happens during the fade, the fade callback sees "not paused" and never sends the pause. The player plays on at volume 0 (**silent**). If it happens after the fade, the player is paused but LMS says playing (**stuck**).
6. `pause 0` is now a Resume in PLAYING. The state table says `_Invalid`, nothing is sent.

### Where in the code

`Slim/Player/StreamingController.pm`, public/9.2 (9.1 is the same):

- state table: `EndOfStream` in BUFFERING -> `_StartStreamout` (212), `Started` in PAUSED -> `_Playing` (201), `Resume` in PLAYING -> `_Invalid` (144)
- `_Start` calls `_Playing` right away (1431)
- `_Playing` sets PLAYING unless rebuffering (346-348)
- `_Pause`: fade callback returns if not paused any more (1576-1577)

### Possible fix

`_Playing` already leaves the state alone while rebuffering (bug 10681) and only moves the track info on. Doing the same while paused covers steps 4-6. Tested: 0 of 24 bad on 9.1.2 and on 9.2.0 (before 14 and 11 of 24).

```diff
--- a/Slim/Player/StreamingController.pm
+++ b/Slim/Player/StreamingController.pm
@@ sub _Playing {
-	if (!$self->{'rebuffering'}) {
+	if (!$self->{'rebuffering'} && !$self->isPaused()) {
 		_setPlayingState($self, PLAYING);
 	}
```

The real cause is step 2, the off-by-one after `_StartStreamout`. It also shows the station's title while the pre-roll still plays. That one looks harder.

### Log

9.1.2, silent case, `player.streaming` at INFO:

```
20:24:25.4168 EndOfStream in BUFFERING-STREAMING -> _StartStreamout
20:24:25.4802 ReadyToStream in PLAYING-STREAMOUT -> _RetryOrNext
20:24:25.6175 Started in PLAYING-STREAMING -> _Playing             <- player starts the pre-roll, counted as the station
20:24:30.3930 Pause in PLAYING-STREAMING -> _Pause
20:24:30.4937 Started in PAUSED-STREAMING -> _Playing              <- 0.1 s later, inside the fade
```

9.2.0, stuck case:

```
19:54:52.8220 Pause in PLAYING-STREAMING -> _Pause
19:54:52.8226 Pause - new state PAUSED-STREAMING
19:54:53.1816 Started in PAUSED-STREAMING -> _Playing              <- 0.36 s later, after the fade
19:54:53.1822 Started - new state PLAYING-STREAMING
```

### System Information

- LMS: Docker `lmscommunity/lyrionmusicserver` 9.1.2 (1796329041) and 9.2.0 (1797440642), fresh config, no plugins
- Host: x86_64, Debian 13
- Player: squeezelite 2.0.0-1517
- Skin/browser: n/a, all through the CLI

I found this while testing a sync plugin of mine. Everything above is with no plugin installed.
