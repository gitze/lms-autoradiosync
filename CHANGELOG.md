# Changelog

## 0.9.0 (beta)

First public beta. Install it from the plugin repository (see [README.md](README.md#installation)).

- Players that play the same live radio station play in sync, without grouping. The station is fetched once and relayed to every player.
- Pause, stop, volume, power and station changes stay per player. Pause, then play brings a player back in step.
- A player that tunes in later joins without a gap for the others.
- Supported players: Squeezebox hardware, squeezelite, piCorePlayer, SqueezeAMP, and AirPlay speakers through the AirPlay bridge (its read-ahead is allowed for).
- Stations: MP3 and AAC over HTTP/HTTPS, including live stations of plugins with their own URL scheme. If a station drops out, Lyrion retries it as for any radio station, and the players resume together.
- Players Lyrion transcodes for take part, about 25 to 40 ms late (correct it with *Player Audio Delay*).
- Settings page: active stations with their players, each player's offset from the reference and its number of corrections, and a checkbox per player to take it out of sync. The same switch is on each player's settings page.
- Not synced, but play as before: UPnP/DLNA and Chromecast bridges, players grouped in Lyrion, HLS/DASH stations and plugins that fetch the stream themselves.
