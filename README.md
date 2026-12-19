<p align="center"><img src="docs/logo.svg" alt="AutoRadioSync logo" width="128"></p>

# AutoRadioSync

A plugin for [Lyrion Music Server](https://lyrion.org) (formerly Logitech Media Server). Players that tune into the same radio station play in sync, automatically.

> **Status: beta (0.9).** It is tested on a real server, but expect rough edges. Please report what you find in the [issues](https://github.com/gitze/lms-autoradiosync/issues).

## Why

When the kitchen and the living room play the same station, you hear an echo: each player streams the station on its own and ends up slightly ahead or behind. Lyrion can sync players, but then you have to group them by hand every time, and grouped players also share pause, stop and the station.

AutoRadioSync makes this invisible:

- **Same station, same moment.** Start a station on any player. If another player is already playing it, both play in step. No grouping, no setup.
- **Nothing else is shared.** Pause, stop, volume, power and switching station only affect the player you use. The others keep playing.
- **No interruption for others.** When another room tunes in, the people already listening hear no gap.
- **Pause, then play** brings you back in step with the others, like a radio.

## Requirements

- Lyrion Music Server 9.0 or newer
- Squeezebox-protocol players: Squeezebox hardware (Touch, Radio, Boom, Classic, Transporter), squeezelite, piCorePlayer, SqueezeAMP
- AirPlay speakers connected through the AirPlay bridge (squeeze2raop)
- Internet radio stations streamed as MP3 or AAC over HTTP/HTTPS (most stations, including those from TuneIn, Radio Browser, RadioNet and your favorites, the AAC and MP3 channels of Radio Paradise, and live stations of plugins such as SverigesRadio)

A player Lyrion converts the stream for (a bitrate limit, or a format it cannot play) takes part too, but sounds about 25 to 40 ms later than the others: the time the converter needs. *Player settings → Synchronization → Player Audio Delay* on that player (e.g. 37 for a 112 kbps limit) brings it closer.

Everything else keeps playing exactly as today, just without sync:

- players connected through the UPnP/DLNA or Chromecast bridge (they cannot report or correct their position precisely enough)
- players you grouped yourself in Lyrion (they stay in sync with each other, as before)
- HLS/DASH stations, and stations of plugins that fetch or track the stream themselves (e.g. BBC Sounds, PlayHLS, Times Radio, Virgin Radio, the lossless channels of Radio Paradise)

## Installation

1. In Lyrion, open *Settings → Manage Plugins*.
2. At the bottom, under *Additional Repositories*, add this URL and click *Save Settings*:
   ```
   https://raw.githubusercontent.com/gitze/lms-autoradiosync/main/repo.xml
   ```
3. *Auto Radio Sync* now appears in the list of available plugins. Tick it, click *Save Settings* and restart Lyrion when asked.

Updates show up in the same list. To turn the plugin off, untick it there and restart Lyrion: it keeps syncing until the restart, because Lyrion cannot switch a plugin off while running. After the restart radio plays directly again.

*Settings → Auto Radio Sync* lists the stations it relays and their players.

**Manual install (for testing a development version):** copy the `AutoRadioSync` folder (without `t/`) into Lyrion's folder for manually installed plugins and restart Lyrion. For the Debian package that is `/var/lib/squeezeboxserver/Plugins/` (create it, owner `squeezeboxserver`); for the Docker image `/config/cache/Plugins/`. To remove it, delete the folder and restart.

## Settings

*Settings → Auto Radio Sync* lists every player it can sync (Squeezebox-protocol players and AirPlay bridge players; not group players or UPnP/Chromecast bridges) with a checkbox, ticked by default. Untick a player to take it out of the relay; it then plays radio directly, as without the plugin, from the next time a station starts. The same switch is on each player's settings page (*Player settings → Auto Radio Sync → Don't sync this player*). Otherwise AutoRadioSync uses the sync settings each player already has (*Player settings → Synchronization*), such as start delay or keeping players in sync.

The same page shows, for each station, the players listening to it: one is the reference, the others show their averaged offset from it in milliseconds (+ ahead, − behind) and how often they were corrected. A few milliseconds are normal; each player usually needs one or two corrections when it joins and none after that.

AirPlay speakers need no start delay: AutoRadioSync allows for the AirPlay bridge's 1 s read-ahead itself. If a speaker still sounds slightly out of step, adjust its *Player Audio Delay*.

## FAQ

**Is the radio delayed?**
About as much as today: a few seconds behind the live broadcast, set by Lyrion's existing buffer setting.

**What happens if the station drops out?**
All players listening to it stop at the same moment. Lyrion reconnects as it does for any radio station (after 5, 10 and 15 s, then every 30 s for up to 5 minutes), and the players come back in sync.

**Can I exclude a player?**
Yes: untick it on the Auto Radio Sync settings page (see Settings).

**Two players still sound out of step. What can I send you?**
A screenshot of the Auto Radio Sync settings page and the server log with more detail: set *Settings → Logging → plugin.autoradiosync* to *Info*, play for a minute, and attach `server.log` to an [issue](https://github.com/gitze/lms-autoradiosync/issues). Say which player types they are.

## Help and feedback

Found a bug or have an idea? Open an [issue](https://github.com/gitze/lms-autoradiosync/issues). Want to build something yourself? See [DEVELOPER.md](DEVELOPER.md) and [CONTRIBUTING.md](CONTRIBUTING.md).

## License

[GPL-2.0](LICENSE), like Lyrion itself.
