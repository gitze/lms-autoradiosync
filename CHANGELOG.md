# Changelog

## 1.0.0

First public release. Install it from the plugin repository (see the [README](https://github.com/gitze/lms-autoradiosync#installation)).

What it does:

- Players that play the same live radio station play in sync, without grouping. The station is fetched once and relayed to every player.
- Pause, stop, volume, power and station changes stay per player. Pause, then play brings a player back in step.
- A player that tunes in later joins without a gap for the others.
- Settings page: active stations with their players, each player's offset from the reference and its number of corrections, and a checkbox per player to take it out of sync. The same switch is on each player's settings page.

Players and stations:

- Squeezebox hardware, squeezelite, piCorePlayer, SqueezeAMP, and AirPlay speakers through the AirPlay bridge.
- MP3 and AAC stations over HTTP/HTTPS, including live stations of plugins with their own URL scheme. If a station drops out, Lyrion retries it as for any radio station, and the players resume together.
- Players Lyrion transcodes for take part, about 25 to 40 ms late (correct it with *Player Audio Delay*).
- Not synced, but play as before: UPnP/DLNA and Chromecast bridges, players grouped in Lyrion, HLS/DASH stations and plugins that fetch the stream themselves.
- Lyrion 9.0 or newer; tested on 9.0, 9.1 and the 9.2 development build (#19, #42). New Lyrion versions are checked every week (#45).

Behaviour worth knowing:

- Players play `bufferSecs` + 3.5 s behind live (6.5 s with Lyrion's default buffer), about 3.5 s more than without the plugin. That leaves room for short station stalls and for an AirPlay bridge to start in time.
- Each player's start-up time is learnt from its joins, so later joins land closer to the others (#41).
- Offsets under 20 ms are left alone: they are within the measuring error of the players' positions (#38).
- A player that has to catch up skips no more than it holds in its buffer, so it does not drop out. A player with too small a buffer restarts its stream at the others' position instead: one short gap (#37).
- Joining works however long the station has been playing (#36).
- TuneIn's pre-roll ad plays, then the player goes on to the station in sync. Play after pause goes back to the station without a new ad (#35, #39, #40).
- A TuneIn station that comes in several formats (AAC and MP3) plays in the format the other players already get, so all of them stay on one stream. Lyrion would otherwise switch to the next format on every stop and play (#48).
