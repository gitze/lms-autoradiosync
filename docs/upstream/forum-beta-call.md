# Forum post: call for 1.1 beta testers (draft)

Where: our Announce thread, https://forums.lyrion.org/forum/user-forums/3rd-party-software/1847374-announce-autoradiosync-%E2%80%93-players-on-the-same-station-play-in-sync-without-grouping (no new thread). Not posted yet; the user approves the text and posts it after `v1.1.0b1` is tagged and `repo-beta.xml` offers it.

---

**AutoRadioSync 1.1 beta: looking for 3–5 testers**

Version 1.1.0b1 is ready for testing before it goes to everyone. What changed:

- A player alone on a station now plays it directly, as without the plugin: no extra delay, no load on the server. When a second player tunes in, the plugin takes over after a short gap of 1–1.5 seconds.
- Players that tune in, or play again after a pause, start in step with the others right away and are corrected sooner (about 3 s instead of 9).
- A player that stayed silent after a station restart (for example after a TuneIn ad) now starts again by itself.

To test it, add this URL under *Settings → Manage Plugins → Additional Repositories* and save:

`https://raw.githubusercontent.com/gitze/lms-autoradiosync/main/repo-beta.xml`

Lyrion then offers 1.1.0b1 as an update within a day. When 1.1.0 is released you get it as usual. To stop testing, remove the URL again (details in the README under "Try a beta").

Please reply here with your player types (squeezelite, piCorePlayer, Squeezebox hardware, AirPlay bridge, …) and how it went, especially when a second player joins or leaves a station. Problems: here or as a GitHub issue, with the server log if you can (README, FAQ).

The beta runs for at least a week.
