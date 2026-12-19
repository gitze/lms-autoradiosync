# Plugins that take core's HTTP handler (#25)

With AutoRadioSync, `http` and `https` are registered to `Plugins::AutoRadioSync::HTTP(S)`. Any plugin that looks up the handler for an http(s) URL, or the handler of a song that plays one, gets our class. Two of its methods differ from core: `new` returns a relay stream and `canDirectStreamSong` returns 0. Both happen only when `relays()` says yes: a live MP3/AAC song on a supported, unsynced, not excluded player. Everything else is inherited unchanged (`getMetadataFor`, `isRepeatingStream`, `audioScrobblerSource`, `canDoAction`, …). A plugin breaks only if it calls `new` or `canDirectStreamSong` for such a song, or if it checks the handler's class name.

Scanned on 2026-12-19.

## What was searched

- **Community list:** every plugin in `extensions.xml` of LMS-Community/lms-plugin-repository (197 plugins, every version listed). 196 of them were read. SqueezeScrobbler 1.2.8 could not be fetched (its SourceForge mirror is gone). The 18 plugins by Erland Isaksson point to `downloads.isaksson.info`, which serves an HTML page, so they were taken from his GitHub repositories (`erland/lms-*`, default branch). Perl inside `.par` archives (xAP, iPeng) was unpacked and included.
- **Lyrion core 9.2** (`LMS-Community/slimserver`, `public/9.2`, c76cf63): the 52 built-in plugins in `Slim/Plugin`, plus `scanner.pl`. The rest of core was checked in #10 (`spike/README.md`, "Playback outside the relay").
- **Third-party, not in the list:** bpa's own repository (PlayHLS 2.12, BBCiPlayer 1.6.10, BBCiPlayerExtra 3.04, Xplay 1.01), and Perl repositories found on GitHub as LMS/Lyrion/Squeezebox plugins with 3 or more stars that are not in the list: lyrion-audiomuseai-plugin, squeezebox-googlemusic, lms-plugin-pandoradirect, phkehl/lms-plugins, Spotify-Soloist-LMS, lyr-radio-browser, LMS_REST_API_Plugin, lms-sugarcube, vban-squeeze, sbcloudplayer, squeezebox-youtube, SrvrPowerCtrl, squeeze-remote-hass, SqueezeBoxEQ.

All sources were downloaded and searched locally with `grep -rn` (nothing was run):

- `handlerForURL(` and `handlerForProtocol(`, the calls #25 asks about;
- `currentTrackHandler` and `$song->handler`, the other way to get a song's handler. Our class returns itself from `currentTrackHandler`, so this finds the same thing;
- `->canDirectStream(`, `->canDirectStreamSong(` and `$handler->new(` on any object, to catch code that copies `Song::open`;
- comparisons of a handler with a class name (`eq` / `ne`), the bug of #10.

## Results

Only the newest listed version of a plugin is shown. Older versions in the list (PlayLog 2.1.44/2.1.45, SyncOptions 2.1.28/2.2.0/2.2.1) have the same code.

| Plugin | File:line | Call | Assessment |
|---|---|---|---|
| **C-3PO 2.03.02** | `C3PO/LMSSongHelper.pm:129, 216, 232` (repo: `LMSSongHelper.pm`), called from `C3PO/Plugin.pm:261` on every `playlist newsong` | `$song->currentTrackHandler`, `$client->canDirectStream`, then `$handler->new({url, client, song, transcoder})` | **Risky, #27.** A copy of `Song::open` that opens a probe stream on every new song and title change, for every player, and then closes it. With our class, a live MP3/AAC song is no longer direct-streamed, so the probe becomes a relay stream. It replaces the player's entry in the station's listeners, and its `close` releases it. The player then gets no more titles, and if no other player is listening the station closes 30 s later (`CLOSE_AFTER`) and its stream ends. Reproduced in the spike: the reopened stream fires `newsong` again, so the station closes every 30–40 s and two players drift apart by up to 3.6 s; without C-3PO they stay within 10 ms (#27). |
| PlanetRadio 0.0.30 | `ProtocolHandler.pm:102` | `handlerForURL($streamUrl)->new({url, song, client})` | Harmless. Taken only when the stream URL is an `hlspl` playlist, a type that only PlayHLS 2.x registers. PlayHLS turns its entries into `hlsplay(s)://`, so the handler is PlayHLS's, not ours. Planet Radio's own scheme goes through `wrap` (relayed, as intended in ADR 0002). |
| HQPlayerBridge 1.0.56 | `HQPlayerBridge/Player.pm:269, 297` | `$song->currentTrackHandler->canDirectStreamSong` | Harmless. Asked only for HQPlayer clients (`model` `hqplayer`), which `supported()` rejects, so our class answers as core does. |
| HQPlayerBridge 1.0.56 | `HQPlayerBridge/Player.pm:935` | `handlerForURL` → `getMetadataFor` | Harmless (metadata). |
| MaterialSkin 6.5.2 | `Plugin.pm:1715` | `handlerForProtocol($prot)`, class name split on `::` | Harmless. `http`/`https` are in `%IGNORE_PROTOCOLS`. The plugin-scheme wrappers were fixed in #10. |
| RadioParadise 3.7.1 | `RadioParadise/Plugin.pm:305` | `handlerForURL` → `eq 'Plugins::RadioParadise::ProtocolHandler'` | Harmless today. Class-name check, but RP's handler overrides `parseHeaders`, so `wrap` leaves it alone. It would break if `wrap` ever took it. |
| SiriusXM 1.1.0 | `SiriusXM/ProtocolHandler.pm:300, 306` | `currentTrackHandler ne 'Plugins::SiriusXM::ProtocolHandler'`; `handlerForURL('sxm:…')` | Harmless. `sxm:` scheme; the URL it handles is a local HLS playlist, which `relays()` refuses. SiriusXM's handler overrides `requestString`, so it is not wrapped. |
| PlayHLS 2.12 (bpa) | `PlayHLS/ScanHLS.pm:81` | `handlerForURL('hlsplay://…')` | Harmless. Not http, and the result is unused. |
| C-3PO, BBCiPlayer 1.6.10 (bpa), TIDAL 1.11.1 | `BBCiPlayer/RTMP.pm:1418`, `ProtocolHandler.pm:131` | `Slim::Player::Protocols::HTTP->canDirectStream`, `…::DASH->canDirectStreamSong` | Harmless. They name core's class directly, so they never get ours. |
| CastBridge 3.5.7, UPnPBridge 3.5.1 | `Plugin.pm:100` / `Plugin.pm:98` | `currentTrackHandler` → `isRepeatingStream`, `getMetadataFor` | Harmless (metadata; bridges are not relayed anyway). |
| Core: DontStopTheMusic | `Slim/Plugin/DontStopTheMusic/Plugin.pm:263, 431` | `currentTrackHandler` → `isRepeatingStream`; `handlerForURL` → `getMetadataFor` | Harmless. |
| Core: UPnP MediaRenderer | `Slim/Plugin/UPnP/MediaRenderer/AVTransport.pm:1075` | `currentTrackHandler` → `canDoAction` | Harmless. |
| Core: AudioScrobbler | `Slim/Plugin/AudioScrobbler/Plugin.pm:313, 485, 645, 718` | `handlerForURL` → `getMetadataFor`, `audioScrobblerSource` | Harmless (inherited). |
| Core: TuneIn | `Slim/Plugin/InternetRadio/TuneIn/Metadata.pm:400` | `handlerForURL` → `getMetadataFor` | Harmless. |
| Core: xPL | `Slim/Plugin/xPL/Plugin.pm:352` | `handlerForURL` → `getMetadataFor` | Harmless. |
| Core: scanner | `scanner.pl:395` | `handlerForProtocol` defined? | Harmless (separate process; only asks whether a scheme exists). |
| PlayLog 2.1.49 | `PlayLog/Plugin.pm:552, 605` | `handlerForURL` → `getMetadataFor` | Harmless. |
| SaverSwitcher 2.1.33 | `SaverSwitcher/Plugin.pm:901` | `handlerForURL` → `getMetadataFor` | Harmless. |
| SyncOptions 2.2.6 | `SyncOptions/Plugin.pm:637` | `handlerForURL` → `getMetadataFor` | Harmless. |
| ListenLater 1.0.7 | `ListenLater/Sources.pm:218, 970, 1522` | `handlerForURL` → `getMetadataFor`; "is there a handler" | Harmless. |
| AlbumMix 2.2.1 | `AlbumMix/Plugin.pm:1392` | `handlerForURL` → `getMetadataFor` | Harmless. |
| MusicArtistInfo 1.30.2 | `MusicArtistInfo/ArtistInfo.pm:780`, `TrackInfo.pm:141`, `AlbumInfo.pm:563`, `Common.pm:173` | `handlerForURL` → `getMetadataFor` | Harmless. |
| MusicInfoSCR 4.5.2 | `MusicInfoSCR/Info.pm:161, 323` | `handlerForURL` → `getMetadataFor` | Harmless. |
| SqueezeDSP 0.1.72 | `SqueezeDSP/Utils.pm:255` | `handlerForURL` → `getMetadataFor`, `trackGain` | Harmless (`trackGain` not in core HTTP: `can` is false either way). |
| SongInfo (Erland, GitHub) | `src/Plugin.pm:632, 677, 709` | `handlerForURL` → `getMetadataFor` | Harmless. |
| InformationScreen (Erland, GitHub) | `src/Plugin.pm:779, 823` | `handlerForURL` → `getMetadataFor` | Harmless. |
| xAP 2.4.3 | `lib/Plugins/xAP/Plugin.pm:680` (in `Plugins-xAP-Plugin.par`) | `handlerForURL` → `getMetadataFor` | Harmless. |

No other plugin in the list, in core's plugins or in the third-party set has any of the calls. Core's `getMetadataFor` in `Slim::Player::Protocols::HTTP` does not depend on the class, so the metadata callers get the same answer as without AutoRadioSync.

## Not covered

- SqueezeScrobbler 1.2.8 (source gone; a SqueezeCenter 7 scrobbler).
- Erland's plugins were read from GitHub's default branch, not from the released zips.
- Plugins that are neither in the list, nor on bpa's repository, nor on GitHub with 3 or more stars.
