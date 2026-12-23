<p align="center"><img src="docs/logo.svg" alt="AutoRadioSync logo" width="128"></p>

# AutoRadioSync

A plugin for [Lyrion Music Server](https://lyrion.org) (formerly Logitech Media Server). Players that tune into the same radio station play in sync, automatically.

## Why

When the kitchen and the living room play the same station, you hear an echo: each player streams the station on its own and ends up slightly ahead or behind. Lyrion can sync players, but then you have to group them by hand every time, and grouped players also share pause, stop and the station.

AutoRadioSync makes this invisible:

- **Same station, same moment.** Start a station on any player. If another player is already playing it, the new one starts right in step with it. No grouping, no setup.
- **Nothing else is shared.** Pause, stop, volume, power and switching station only affect the player you use. The others keep playing.
- **Alone, nothing changes.** A player alone on a station plays it exactly as without the plugin. When a second room tunes in, the first one goes quiet once for 1 to 1.5 seconds and then plays in step with it; the same when it is left alone again. A third room tunes in without a gap for the others.
- **Pause, then play** brings you back in step with the others, like a radio.

## Requirements

- Lyrion Music Server 9 (9.0 or newer)
- Squeezebox-protocol players: Squeezebox hardware (Touch, Radio, Boom, Classic, Transporter), squeezelite, piCorePlayer, SqueezeAMP
- AirPlay speakers connected through the AirPlay bridge (squeeze2raop)
- Internet radio stations streamed as MP3 or AAC over HTTP/HTTPS (most stations, including those from TuneIn, Radio Browser, RadioNet and your favorites, the AAC and MP3 channels of Radio Paradise, and live stations of plugins such as SverigesRadio and Planet Radio)

A player Lyrion converts the stream for (a bitrate limit, or a format it cannot play) takes part too, but sounds about 25 to 40 ms later than the others: the time the converter needs. *Player settings → Synchronization → Player Audio Delay* on that player (e.g. 37 for a 112 kbps limit) brings it closer.

Everything else keeps playing exactly as today, just without sync:

- players connected through the UPnP/DLNA or Chromecast bridge (they cannot report or correct their position precisely enough)
- players you grouped yourself in Lyrion (they stay in sync with each other, as before)
- HLS/DASH stations, and stations of plugins that fetch or track the stream themselves (e.g. BBC Sounds, PlayHLS, Times Radio, Virgin Radio, the lossless channels of Radio Paradise). With *plugin.autoradiosync* logging set to *Info*, the server log lists such plugin stations when Lyrion starts.

## Installation

1. In Lyrion, open *Settings → Manage Plugins*.
2. At the bottom, under *Additional Repositories*, add this URL and click *Save Settings*:
   ```
   https://raw.githubusercontent.com/gitze/lms-autoradiosync/main/repo.xml
   ```
3. *Auto Radio Sync* now appears in the list of available plugins. Tick it, click *Save Settings* and restart Lyrion when asked.

Updates show up in the same list. To turn the plugin off, untick it there and restart Lyrion: it keeps syncing until the restart, because Lyrion cannot switch a plugin off while running. After the restart radio plays directly again.

*Settings → Auto Radio Sync* lists the stations it relays and their players, and players alone on a station as *direct stream*.

**Manual install (for testing a development version):** copy the `AutoRadioSync` folder (without `t/`) into Lyrion's folder for manually installed plugins and restart Lyrion. For the Debian package that is `/var/lib/squeezeboxserver/Plugins/` (create it, owner `squeezeboxserver`); for the Docker image `/config/cache/Plugins/`. To remove it, delete the folder and restart.

## Try a beta

New versions go to a few testers first. To be one of them:

1. In *Settings → Manage Plugins*, under *Additional Repositories*, add this URL and click *Save Settings*:
   ```
   https://raw.githubusercontent.com/gitze/lms-autoradiosync/main/repo-beta.xml
   ```
2. Lyrion offers the beta (a version like `1.1.0b1`) as an update of Auto Radio Sync within a day. Install it and restart Lyrion when asked.
3. Tell how it goes in the [forum thread](https://forums.lyrion.org/forum/user-forums/3rd-party-software/1847374-announce-autoradiosync-%E2%80%93-players-on-the-same-station-play-in-sync-without-grouping) or in an [issue](https://github.com/gitze/lms-autoradiosync/issues), with the version and your player types.

When the beta becomes a normal release, Lyrion offers that as usual. To stop testing, remove the URL again: you keep the beta until the next normal release. To go back at once, also untick Auto Radio Sync, restart, tick it again and restart: Lyrion then installs the normal version.

## Settings

*Settings → Auto Radio Sync* lists every player it can sync (Squeezebox-protocol players and AirPlay bridge players; not group players or UPnP/Chromecast bridges) with a checkbox, ticked by default. Untick a player to take it out of the relay; it then plays radio directly, as without the plugin, from the next time a station starts. The same switch is on each player's settings page (*Player settings → Auto Radio Sync → Don't sync this player*). Otherwise AutoRadioSync uses the sync settings each player already has (*Player settings → Synchronization*), such as keeping players in sync and the smallest correction. A player that tunes in is started together with the others, earlier by its start delay and by how late it played on its earlier joins, which the plugin learns. The learnt times are kept per player in the plugin's preferences (`late`, and `lateCold` for a start after 30 s or more without playing). To have a player learn afresh, set them to 0 with the CLI command `<player MAC> playerpref plugin.autoradiosync:late 0` (and the same for `lateCold`).

The same page shows, for each station, the players listening to it. A player alone on a station shows *direct stream*: it plays the station as without the plugin until a second player tunes in. Of two or more, one is the reference, the others show their averaged offset from it in milliseconds (+ ahead, − behind) and how often they were corrected. A few milliseconds are normal: offsets under 20 ms are not corrected, as the positions players report are not more exact than that. Each player usually needs one or two corrections when it joins and none after that.

AirPlay speakers need no start delay: AutoRadioSync allows for the AirPlay bridge's 1 s read-ahead itself. If a speaker still sounds slightly out of step, adjust its *Player Audio Delay*.

## FAQ

**Is the radio delayed?**
Not while a player is alone on a station: it plays as without the plugin. While two or more players share a station, by up to 3.5 s more than without the plugin: they play up to Lyrion's existing buffer time (`bufferSecs`, 3 s by default) plus 3.5 s behind the live broadcast, 6.5 s in all by default. Less when the first player tunes in, if the station has not sent that much yet. The extra time covers short station stalls and lets a joining AirPlay speaker start in time.

**What happens if the station drops out?**
All players listening to it stop at the same moment. Lyrion reconnects as it does for any radio station (after 5, 10 and 15 s, then every 30 s for up to 5 minutes), and the players come back in sync.

**Why does a player go quiet for a moment?**
When a second player tunes in to the station it plays alone, it switches to the shared stream: 1 to 1.5 seconds of silence, once. The same when the other player stops and it is left alone again. If the station greets every new listener with an ad and marks it in the stream, the first player plays on until the ad is over on the second one, and later stays on the shared stream, so it does not hear the ad again. A player that fell more than a second behind the others catches up by skipping what it holds in its buffer. If its buffer is too small for that, or it is more than 10 s behind (for example after a long stall), it restarts the station at the others' position instead: a short gap.

**What about Lyrion sync groups and group players?**
The plugin leaves them alone: players in a sync group, and group players of the Groups plugin, play the station as Lyrion does. They are not in step with players the plugin syncs: a sync group is about 0.1 s apart from them, a group player about 3 s (the plugin plays a little behind live, see above). In rooms within earshot, sync the same station either all through the plugin or all in one Lyrion group.

**Can I exclude a player?**
Yes: untick it on the Auto Radio Sync settings page (see Settings).

**Two players play the same station but echo, and the settings page shows each as *direct stream*.**
They play it from two different addresses, so the plugin sees two stations. This happens when one was started from a favourite and the other from an address of one of the station's servers, for example a favourite saved while the station was playing. Start both from the same favourite or menu entry.

**The settings page shows a few milliseconds, but I still hear a slight echo.**
The plugin only knows when a player says it plays, and some players put out the sound later than they say. Set *Player settings → Synchronization → Player Audio Delay* on the player that sounds later; the plugin then starts and corrects it that much earlier. Only values of 0 and up are allowed, so it always goes on the later player. Start at 0 and adjust in steps of 10 ms. If you set about 70 ms on squeezelite players for an earlier version, as this answer used to suggest, set it back to 0 first: since version 1.1 they start in step without it.

**The settings page shows a player corrected again and again by a few milliseconds.**
Its reports scatter more than its *Player settings → Synchronization → Minimum sync adjustment* (10 ms by default). Raise it on that player, for example to 20 ms. A Lyrion sync group uses the same setting.

**Two players still sound out of step. What can I send you?**
A screenshot of the Auto Radio Sync settings page and the server log with more detail: set *Settings → Logging → plugin.autoradiosync* to *Info*, play for a minute, and attach `server.log` to an [issue](https://github.com/gitze/lms-autoradiosync/issues). Say which player types they are.

## Help and feedback

Found a bug or have an idea? Open an [issue](https://github.com/gitze/lms-autoradiosync/issues). Want to build something yourself? See [DEVELOPER.md](DEVELOPER.md) and [CONTRIBUTING.md](CONTRIBUTING.md).

## License

[GPL-2.0](LICENSE), like Lyrion itself.
