Title: Two players starting the same remote playlist: the first one stops after the pre-roll

### Describe the bug

Two players (not synced) start the same remote playlist shortly after each other, e.g. a TuneIn station with a pre-roll. The first one plays the pre-roll and then stops. The second one is fine.

Both players use the same playlist object. The second player's scan replaces its entries, and the first player can't find its place in the list any more.

### To Reproduce

No plugins installed, two squeezelite players, not synced.

1. Player A: `playlist play <url>`
2. 0.2-0.3 s later, player B: `playlist play <url>` (same URL)
3. Wait 12 s. A is stopped, B plays the station.

`<url>` needs entries that change on every fetch, like TuneIn's pre-roll URLs (`...skey=<timestamp>`). With Radio Swiss Jazz: `http://opml.radiotime.com/Tune.ashx?id=s6814&formats=aac,ogg,mp3`. I also used a local m3u with `ad.mp3?skey=<time>` (5 s) and a live MP3 stream.

### Expected behavior

Both players play the station after the pre-roll.

### How often

10 tries each:

| LMS | local m3u, B 0.2 s after A | B 0.5 s after A | both at once | TuneIn s6814, B 0.3 s after A |
|---|---|---|---|---|
| 9.1.2 | 7 of 10 stop | 0 of 10 | 0 of 10 | 3 of 10 both stop |
| 9.2.0 nightly | 10 of 10 stop | 0 of 10 | 0 of 10 | 1 of 10 both stop |

It only happens while A is still loading its pre-roll and hasn't asked for the next entry yet. Started at the very same moment, both scans finish before either player picks an entry, so both play the second list.

With TuneIn both players stopped. Both were looking for a pre-roll URL that was no longer in the list, so there it mixes with the redirect issue #<redirect issue>.

### Why it stops

1. A's Song scans the playlist. `parsePlaylist` calls `setTracks` on the playlist object, which is looked up by URL, so there's only one per URL.
2. A starts with entry 1 (`ad.mp3?skey=…5569`).
3. B's Song scans the same URL. The server returns a new pre-roll URL (`…7540`). `setTracks` replaces the entries of the same object.
4. A asks for the entry after `…5569`. `getNextEntry` matches by URL, doesn't find it and returns nothing. A stops.

### Where in the code

public/9.2, same in 9.1:

- `Slim/Utils/Scanner/Remote.pm`, `parsePlaylist`: `objectForUrl({url => $playlist->url, playlist => 1})` and `setTracks` (1201-1207, again 1252-1257)
- `Slim/Player/Song.pm`, `_getNextPlaylistTrack`: gets the same object by URL (207) and calls `getNextEntry({after => $self->_currentTrack()})` (209)
- `Slim/Schema/RemotePlaylist.pm`, `getNextEntry`: `after` matched by URL only (64)

### Possible fix

Each Song walks the list of its own scan. `parsePlaylist` already has that list (`@results`), and a redirect swap changes it in place. So the Song keeps a reference to it, and `getNextEntry` takes it.

```diff
--- a/Slim/Utils/Scanner/Remote.pm
+++ b/Slim/Utils/Scanner/Remote.pm
@@ sub parsePlaylist {
 	# Link the found tracks with the playlist
 	$playlist->setTracks( \@results );
 
+	# The Song walks this scan's entries. Another player's scan of the same URL replaces the shared list.
+	if ( my $song = $args->{song} ) {
+		$song->_entries( \@results ) unless $song->_entries;
+	}
+
--- a/Slim/Player/Song.pm
+++ b/Slim/Player/Song.pm
@@ my @_playlistCloneAttributes = qw(
-	_playlist _scanDone
+	_playlist _scanDone _entries
@@ sub _getNextPlaylistTrack {
-	my $track = $playlist->getNextEntry($self->_currentTrack() ? {after => $self->_currentTrack()} : undef);
+	my $track = $playlist->getNextEntry({
+		($self->_entries() ? (tracks => $self->_entries()) : ()),
+		($self->_currentTrack() ? (after => $self->_currentTrack()) : ()),
+	});
--- a/Slim/Schema/RemotePlaylist.pm
+++ b/Slim/Schema/RemotePlaylist.pm
@@ sub getNextEntry {
-	for my $track ( $playlist->tracks ) {
+	# a Song brings the entries of its own scan, see Scanner::Remote::parsePlaylist
+	for my $track ( $args->{tracks} ? @{ delete $args->{tracks} } : $playlist->tracks ) {
```

`_entries` is cloned with the Song, so the next entry comes from the same list. Songs that never went through `parsePlaylist` work as before. Together with the fix in #<redirect issue> (the swap moves the Song to the new track), the Song's list and its current track stay in step.

### Tested

9.2.0 nightly with both fixes, Docker, no plugins:

| Case | before | after |
|---|---|---|
| local m3u, B 0.2 s after A | 10 of 10 stop | 0 of 10 |
| TuneIn s6814, B 0.3 s after A | 1 of 10 stop | 0 of 10 |
| local, ad redirected late (one player) | 10 of 10 stop | 0 of 10 |

### Log

9.1.2, local m3u, B started 0.2 s after A, `player.source` and `formats.metadata` at DEBUG:

```
20:31:04.5585 Found 2 items in playlist http://radio:8000/preroll.m3u?run=1797798665      <- A
20:31:04.5608 Got next URL from playlist; track is: http://radio:8000/ad.mp3?skey=1797798664.5569484
20:31:04.7556 Found 2 items in playlist http://radio:8000/preroll.m3u?run=1797798665      <- B
20:31:04.7577 Got next URL from playlist; track is: http://radio:8000/ad.mp3?skey=1797798664.7540674
20:31:04.7988 Getting next audio URL from playlist (after http://radio:8000/ad.mp3?skey=1797798664.5569484)
20:31:04.7989 Skipping http://radio:8000/ad.mp3?skey=1797798664.7540674, haven't seen http://radio:8000/ad.mp3?skey=1797798664.5569484 yet
20:31:04.7989 Skipping http://radio:8000/live.mp3, haven't seen http://radio:8000/ad.mp3?skey=1797798664.5569484 yet
20:31:04.7990 The next song is number 0, was 0                                             <- A stops
20:31:04.9917 Got next URL from playlist; track is: http://radio:8000/live.mp3            <- B goes on
```

### System Information

- LMS: Docker `lmscommunity/lyrionmusicserver` 9.1.2 (1796329041) and 9.2.0 (1797440642), fresh config, no plugins
- Host: x86_64, Debian 13
- Players: 2 x squeezelite 2.0.0-1517
- Skin/browser: n/a, all through the CLI

I found this while testing a sync plugin of mine. Everything above is with no plugin installed.
