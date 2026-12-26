# Changelog

## Unreleased

### Fixed

- **No second round of ads:** some stations play an ad to every new listener, for example The Christmas Channel. When a second player tuned in to such a station, the first one heard the ad again, and once more when the second one left. Now it plays on and gets in step once the ad is over on the second player; when it is left alone, it stays on the plugin's stream. This works for stations that mark their ads in the stream (AdsWizz).
- **A group can take over a playing player:** when a sync group or a group player (Groups plugin) took over a player that was playing in step with others through the plugin, that player went quiet for about a second every 5 to 8 seconds, as long as the others played on. Now the plugin leaves it to the group.

## 1.1.0

### New

- **A player alone on a station plays it as without the plugin:** directly where it can, without the extra 3.5 s delay and without load on the server. The settings page shows it as *direct stream*. When a second player tunes in to the same station, the plugin takes over: the first one goes quiet once for 1 to 1.5 seconds and then plays in step with it. When it is left alone again, it goes back to playing directly the same way.
- **Players start in step.** A player that tunes in to a station others already play, or plays again after a pause, starts at the moment the others reach the same spot, as in a Lyrion sync group. AirPlay speakers start in step right away; other players start close enough that the correction a few seconds later is small or not needed.
- **Planet Radio stations** (for example Absolute Radio) now play in sync. Before, each player got its own stream.
- **Beta versions:** testers can get new versions before everyone else (see *Try a beta* in the README).
- **Settings page:** it shows a paused or switched-off player as such, and names the station of a player that plays alone.
- At startup, the server log names the plugin stations that play without sync, such as Times Radio (log level Info).

### Improved

- **Closer sync:** differences from 10 ms on are corrected, as in a Lyrion sync group, instead of only from 20 ms. In tests, players stay within a few milliseconds of each other.
- **Faster in step:** a player that tunes in, or plays again after a pause, is in step after about 3 seconds instead of about 9.
- **Faster back in step:** a player that falls more than a second behind (a short network or CPU hiccup) is back after about 5 seconds instead of about 15.
- **Short stalls:** when the player the others follow stalls for under a second, the others no longer go quiet with it, as long as three or more players share the station: it catches up with them instead.

### Changed

- **Lyrion 9 only.** The plugin is offered for Lyrion 9. A future Lyrion 10 will not install it until it has been tested there.
- **Sound starts about a quarter of a second later** than before after pressing play, so that the player starts in step.
- **The correction threshold comes from Lyrion:** the plugin uses each player's *Minimum sync adjustment* (Player settings → Synchronization), 10 ms by default. If the settings page shows a player's offset wandering by a few milliseconds and it is corrected back and forth, raise that value on it, for example to 20 ms.
- **No more *Player Audio Delay* for Echo devices:** if you set it to about 70 ms on Echo devices with the squeezelite add-on, as the README suggested, set it back to 0. Also update that add-on to [0.6.2](https://github.com/gitze/techo5-squeezelite/releases): older versions play up to 30 thousandths of a second late.

### Fixed

- **Out of a sync group, into step:** when a Lyrion sync group is dissolved, or its other players are switched off, the player that plays on now gets in step with the others on the station. Before, it stayed out of step until you started the station on it again.
- **Squeezebox Radio and Touch** no longer play MP3 stations about 25 thousandths of a second ahead of the other players. In one room you could hear that as a slight echo.
- **Squeezebox Radio and Touch** no longer play AAC stations 36 to 61 thousandths of a second behind the other players. That was a clear echo in one room.
- Echo devices with the squeezelite add-on, and other players that decode MP3 the same way, no longer play a few hundredths of a second late after tuning in.
- When the player the others follow stalls for a few seconds, an AirPlay speaker no longer pauses along with it and then jumps back.
- Rarely, a player stayed silent after the plugin had restarted its station (for example after a TuneIn ad). It is now started again by itself after 5 seconds.
- AAC stations are passed on to the players as AAC, no longer labelled as MP3.

### Not synced, on purpose

- **Times Radio** plays as without AutoRadioSync. Its plugin reads the stream itself for show titles and artwork, which would be lost behind the plugin.
- **Lyrion groups:** players you grouped in Lyrion, and group players of the Groups plugin, are left to Lyrion. A group player plays about 3 s apart from players this plugin syncs, so in rooms within earshot use either the plugin or one Lyrion group for a station.

### Known issues

- In about 1 of 10 starts of a TuneIn station with an ad before it, Lyrion itself stops the radio after the ad, with or without this plugin. Pressing play again helps. The fix is proposed to Lyrion.
- With only two players on a station, when one stalls for under a second the other may go quiet for up to a second too: the plugin cannot tell which of the two moved.
- An AirPlay speaker that tunes in to a station others already play can start about a second late on stations that send little audio at once when connected. It is put in step about 5 seconds later. SRF 3, for example, is not affected.

## 1.0.0

First public release. Install it from the plugin repository (see the [README](https://github.com/gitze/lms-autoradiosync#installation)).

What it does:

- Players that play the same live radio station play in sync, without grouping them. The plugin fetches the station once and passes it on to every player.
- Pause, stop, volume, power and station changes stay per player. After a pause, play brings the player back in step with the others.
- A player that tunes in later joins the others without interrupting them.
- Settings page: the stations playing right now, their players, how far each player is off and how often it was corrected, and a checkbox per player to leave it out. The same checkbox is on each player's own settings page.

Players and stations:

- Squeezebox hardware, squeezelite, piCorePlayer, SqueezeAMP, and AirPlay speakers through the AirPlay bridge.
- MP3 and AAC stations over HTTP or HTTPS, including TuneIn and the live stations of other plugins. If a station drops out, Lyrion reconnects as usual and the players carry on together.
- A player that Lyrion converts the stream for (for example with a bitrate limit) takes part, but sounds about 25 to 40 ms later. *Player Audio Delay* in its settings corrects that.
- These play as before, without sync: UPnP/DLNA and Chromecast bridges, players you grouped in Lyrion, HLS/DASH stations, and plugins that fetch the stream themselves.
- Needs Lyrion 9.0 or newer. Tested on 9.0, 9.1 and the 9.2 development version; new Lyrion versions are tested every week.

Good to know:

- Radio plays about 3.5 s further behind the live broadcast than without the plugin (6.5 s in all with Lyrion's default settings). The extra time covers short stalls of the station and gives AirPlay speakers time to start.
- The plugin learns how long each player takes to start, so a player that tunes in lands closer to the others each time.
- Differences under 20 ms are left alone: they are below what the players can measure.
- A player that is behind catches up by skipping a little audio. If it cannot, it restarts the station at the others' position: one short gap.
- TuneIn's ad before a station plays as usual, then the player goes on to the station in sync. Play after a pause returns to the station without a new ad.
- A TuneIn station offered in several formats plays in the same format on every player, so they stay in sync after stop and play.
