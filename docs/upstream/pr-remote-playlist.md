Title: Don't stop a remote playlist when the playing entry gets replaced

Base: `public/9.2`. Branch: `gitze/slimserver:fix-remote-playlist-next-entry` (f0e7f86, pushed 2026-12-20). Open the PR: https://github.com/LMS-Community/slimserver/compare/public/9.2...gitze:slimserver:fix-remote-playlist-next-entry?expand=1

The exact PR code also ran on the 9.2 spike: redirect 0 of 10, two players 0.2 s 0 of 10, TuneIn 0 of 10.

---

### Problem

Some TuneIn stations play a short pre-roll first. Every now and then LMS stops after the pre-roll instead of going on to the station (probably what #1015 was).

`getNextEntry` finds the next entry by the URL of the one playing. In two cases that URL is no longer in the list:

- **Redirect:** the scan of the pre-roll finishes after playback started and ends at a redirect. `parsePlaylist` replaces the entry (bug 10208), but the Song still has the old one.
- **Two players:** a second player plays the same playlist URL shortly after the first. Its scan gets a new pre-roll URL and replaces the shared list.

Either way nothing follows, and the player stops.

### Fix

- The Song keeps the list of its own scan (`_entries`, cloned with the Song) and `getNextEntry` walks that one.
- When the scan replaces the entry the Song is playing, the Song moves to the new track too.

Songs that don't come from `parsePlaylist` work as before.

### Testing

Docker, no plugins, squeezelite:

| | before | after |
|---|---|---|
| TuneIn s6814, one player (9.1.2) | 4 of 40 stop | 0 of 40 |
| local m3u, pre-roll redirected late | 10 of 10 stop | 0 of 10 |
| local m3u, 2nd player 0.2 s later (9.2) | 10 of 10 stop | 0 of 10 |
| TuneIn, 2nd player 0.3 s later (9.2) | 1 of 10 stop | 0 of 10 |

Plain pre-roll playlists and two players starting together still play. `t/remote_playlist_next_entry.t` covers `getNextEntry` with a Song's own list.

To reproduce without TuneIn: an m3u with a short mp3 and a live stream, where the server answers the first request for the mp3 2 s late with a 302. I can share the small Python server I used.
