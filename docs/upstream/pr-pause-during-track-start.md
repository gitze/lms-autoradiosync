Title: Don't undo a pause when a track start arrives late

Base: `public/9.2`. Branch: `gitze/slimserver:fix-pause-during-track-start` (6f0a3f6, pushed 2026-12-21). Open the PR: https://github.com/LMS-Community/slimserver/compare/public/9.2...gitze:slimserver:fix-pause-during-track-start?expand=1 Second PR, a few days after the remote playlist one.

---

### Problem

Pause a short track (like a 5 s radio pre-roll) in its last half second, and the player gets stuck:

- **silent:** LMS shows "playing", the player plays on at volume 0
- **stuck:** LMS shows "playing", the player stays paused

`pause 0` does nothing in either case.

The player's track start for the next track arrives while LMS is paused. `Started` in PAUSED runs `_Playing`, which sets PLAYING again. During the pause fade-out, the fade callback then sees "not paused" and never sends the pause to the player. After the fade, the player stays paused while LMS thinks it plays, and `Resume` in PLAYING is `_Invalid`.

### Fix

`_Playing` already keeps the state while rebuffering (bug 10681) and only moves the track info on. It now does the same while paused:

```perl
if (!$self->{'rebuffering'} && !$self->isPaused()) {
	_setPlayingState($self, PLAYING);
}
```

Resume isn't affected: `_Resume` sets PLAYING itself, and `_Start` only runs from BUFFERING / WAITING_TO_SYNC.

### Testing

Docker, no plugins, squeezelite. Local m3u: a 5 s mp3, then a live stream. Pause at a random point 4.4–5.3 s, `pause 0` 1.5 s later, then check that time moves and the audio isn't silent.

| LMS | before | after |
|---|---|---|
| 9.1.2 | 14 of 24 silent or stuck | 0 of 24 |
| 9.2.0 nightly | 11 of 24 silent or stuck | 0 of 24 |

Pauses after 4.85 s went wrong 22 of 24 times before. After the fix 21 pauses landed there, all fine.
