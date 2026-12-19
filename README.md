<p align="center"><img src="docs/logo.svg" alt="AutoRadioSync logo" width="128"></p>

# AutoRadioSync

A plugin for [Lyrion Music Server](https://lyrion.org) (formerly Logitech Media Server). Players that tune into the same radio station play in sync, automatically.

> **Status: in development, not usable yet.** The design is settled ([DESIGN.md](DESIGN.md)); the first prototype is being built. Watch the repository or check the [issues](https://github.com/gitze/lms-autoradiosync/issues) for progress.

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
- Internet radio stations streamed as MP3 or AAC (most stations, including those from TuneIn, Radio Browser and your favorites)

Everything else keeps playing exactly as today, just without sync:

- players connected through a bridge (UPnP/DLNA, Chromecast, AirPlay)
- players you grouped yourself in Lyrion (they stay in sync with each other, as before)
- HLS/DASH stations and stations from plugins with their own protocol

## Installation

Once released, AutoRadioSync will be installable from Lyrion's plugin settings. Until then, for testing:

1. Download this repository and copy the `AutoRadioSync` folder into the `Plugins` folder inside Lyrion's cache folder. The cache folder is shown under *Settings → Information*. With the Docker image it is `/config/cache/Plugins/`.
2. Restart Lyrion.

## Settings

There are none. AutoRadioSync uses the sync settings each player already has (*Player settings → Synchronization*), such as start delay or keeping players in sync.

## FAQ

**Is the radio delayed?**
About as much as today: a few seconds behind the live broadcast, set by Lyrion's existing buffer setting.

**What happens if the station drops out?**
All players listening to it hear the same short gap and stay in sync.

**Can I exclude a player?**
Not yet; see [#1](https://github.com/gitze/lms-autoradiosync/issues/1).

## Help and feedback

Found a bug or have an idea? Open an [issue](https://github.com/gitze/lms-autoradiosync/issues). Want to build something yourself? See [DEVELOPER.md](DEVELOPER.md) and [CONTRIBUTING.md](CONTRIBUTING.md).

## License

[GPL-2.0](LICENSE), like Lyrion itself.
