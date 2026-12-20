Title: Radio stops after the TuneIn pre-roll when the pre-roll's scan ends late with a redirect

### Describe the bug

Some TuneIn stations start with a short pre-roll (jingle/ad), then the station. Every now and then the player stops after the pre-roll. No station, no retry, just stopped.

I think this is the same thing as #1015 (closed in 2024 with a link to the forum thread about the new TuneIn jingle). Nobody found the cause back then.

### To Reproduce

No plugins installed, one squeezelite player.

**With TuneIn.** Radio Swiss Jazz gets a pre-roll on every play from LMS (`multi_bump_sonic_pre_pre.mp3`, 1.9 s).

1. `playlist play http://opml.radiotime.com/Tune.ashx?id=s6814&formats=aac,ogg,mp3`
2. Wait 12 s. Playing or stopped?
3. Stop, repeat.

6 of 80 plays stopped after the pre-roll. It depends on network timing.

**Every time, with a local server.** An m3u with two entries: `ad.mp3` (5 s, Content-Length), then a live MP3 stream. The server answers LMS's scan of the ad URL 2 s late with a 302, and sends the ad to the player in real time. That's a small Python script, I can attach it.

### Expected behavior

After the pre-roll the station plays.

### How often

| LMS | TuneIn s6814 | local, ad redirected late | local, no redirect |
|---|---|---|---|
| 9.1.2 | 4 of 40 stop | 10 of 10 stop | 0 of 20 |
| 9.2.0 nightly | 2 of 40 stop | 10 of 10 stop | 0 of 20 |

### Why it stops

1. `parsePlaylist` scans all entries at once and starts playing as soon as the first scan is done.
2. Here the station's scan is done first. Playback starts with the pre-roll, whose scan is still running.
3. The pre-roll's scan ends at a redirected URL. LMS replaces the entry with a new track ("Scanned track changed, updating playlist").
4. The Song still has the old track as `_currentTrack`.
5. After the pre-roll, `getNextEntry({after => old track})` looks for the old URL, doesn't find it, skips everything and returns nothing. "The next song is number 0", stop.

### Where in the code

public/9.2, same in 9.1:

- `Slim/Utils/Scanner/Remote.pm`, `parsePlaylist`: concurrent scan (1220-1234), entry replaced after a redirect (1237-1258, bug 10208), playback starts at the first finished scan (1264-1285)
- `Slim/Player/Song.pm`, `_getNextPlaylistTrack`: `getNextEntry({after => $self->_currentTrack()})` (209)
- `Slim/Schema/RemotePlaylist.pm`, `getNextEntry`: `after` matched by URL only (64)

### Possible fix

When `parsePlaylist` replaces an entry that the Song is already playing, move the Song to the new track too. Like this:

```diff
--- a/Slim/Utils/Scanner/Remote.pm
+++ b/Slim/Utils/Scanner/Remote.pm
@@ sub parsePlaylist {
 				if ( blessed($result) && $result->id != $entry->id ) {
 					main::DEBUGLOG && $log->is_debug && $log->debug('Scanned track changed, updating playlist');
 
+					# the Song may already be playing this entry, keep it in step
+					my $song = $args->{song};
+					if ( $song && $song->_currentTrack && $song->_currentTrack->id == $entry->id ) {
+						$song->_currentTrack($result);
+					}
+
 					my $i = 0;
```

### Tested

| LMS | Case | before | after |
|---|---|---|---|
| 9.1.2 | local, ad redirected late | 10 of 10 stop | 0 of 10 |
| 9.1.2 | TuneIn s6814 | 4 of 40 stop | 0 of 40 |
| 9.1.2 | local, no redirect | 0 of 20 | 0 of 10 |
| 9.2.0 (with the two-player fix too) | local, ad redirected late | 10 of 10 stop | 0 of 10 |

Two players sharing one playlist stop for a related reason (separate issue, I'll link it). That fix goes on top of this one.

### Log

9.1.2, TuneIn, `player.source`, `formats.metadata` and `scan.scanner` at DEBUG. I cut the ad URL's query, it has the listener's location in it.

```
19:53:45.4633 Scanned track changed, updating playlist          <- station done first
19:53:45.4635 Scanned 1/3 items in playlist
19:53:45.4643 Got next URL from playlist; track is: https://tunein-ondemand.cdnstream1.com/multi_bump_sonic_pre_pre.mp3?…
19:53:45.7003 Updating redirected URL https://tunein-ondemand.cdnstream1.com/multi_bump_sonic_pre_pre.mp3?…
19:53:45.8627 Scanned track changed, updating playlist          <- the playing pre-roll is replaced
19:53:46.5081 EndOfStream in BUFFERING-STREAMING -> _StartStreamout
19:53:46.5767 Getting next audio URL from playlist (after https://tunein-ondemand…)
19:53:46.5769 Skipping https://tunein-ondemand…, haven't seen https://tunein-ondemand… yet
19:53:46.5770 Skipping http://livestreaming-node-4.srg-ssr.ch/srgssr/rsj/aac/96, haven't seen … yet
19:53:46.5771 Skipping http://livestreaming-node-4.srg-ssr.ch/srgssr/rsj/mp3/128, haven't seen … yet
19:53:46.5772 The next song is number 0, was 0
19:53:48.5790 Stopped in PLAYING-IDLE -> _Stopped
```

### System Information

- LMS: Docker `lmscommunity/lyrionmusicserver` 9.1.2 (1796329041) and 9.2.0 (1797440642), fresh config, no plugins
- Host: x86_64, Debian 13
- Player: squeezelite 2.0.0-1517
- Skin/browser: n/a, all through the CLI

I found this while testing a sync plugin of mine. Everything above is with no plugin installed.
