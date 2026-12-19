# 1. Which stations the relay serves beyond plain ICY streams

Status: accepted (2026-12-19), for issue #4

## Context

The first version relays only live MP3/AAC streams over plain http(s) that core's http/https handlers open, and only without transcoding. Issue #4 asks whether HLS/DASH stations, stations from plugins with their own protocol, and transcoded players can share the relay too. What follows comes from reading Lyrion 9.1.1 (`lmscommunity/lyrionmusicserver`, `/lms/Slim`) and the plugins' current releases, and from the Docker spike.

### How core opens a station

- `Song::open` opens a song with the handler of the **track URL** (`currentTrackHandler`, set from `$track->url` and from the handler's `currentTrackHandler` after a scan), not the handler of the resolved `streamUrl`. A plugin scheme that resolves to `http://…` is still opened by the plugin's own handler.
- `Song::open` calls `$handler->new` only in stream mode `I` (bytes from the handler), or when the handler transcodes itself (`canHandleTranscode`, which ours lacks). If the transcoder command is not `-`, core pipes what `new` returns into a per-player transcoder (`Slim::Player::Pipeline`, `usepipe` because there is a socket). Pipeline treats EINTR from the source as "no data yet". The streaming loop also retries on a timer (`tryStreamingLater`), so a source with no file descriptor does not stall it.
- All of core's AAC and MP3 conversion rules (`aac mp3`, `aac flc`, `aac pcm`, `mp3 mp3 transcode` for bitrate limits) read stdin (`I`), so they always come through `new`.

### HLS and DASH

- Core has **no HLS or DASH handler**. TuneIn offers `hls` streams only if a `hls-*` conversion rule exists. PlayHLS installs fake ones for this (`custom-convert.conf`: "never used"). Without PlayHLS, TuneIn returns AAC/MP3, which the relay already covers.
- **PlayHLS** (bpa, v2.12+) registers `hlsplay`/`hlsplays`, a handler of its own (`IO::Handle` glob). It fetches the playlist and segments itself and demuxes MPEG-TS into ADTS or MP3 (`_hls_content`). The player gets ADTS/MP3, but **every player has its own segment fetcher**, starting at its own point near the live edge.
- **BBC Sounds** (expectingtofly, v2.54) registers `sounds`. It fetches DASH segments (fMP4) itself and rewrites them to ADTS (`M4a::getAudio`, `mp4esdsToADTSHeader`). It is a live stream that can also be rewound (`canSeek` 1, `getSeekData`), with one fetcher per player.
- **PlanetRadio** hands HLS playlists to PlayHLS inside its own `new`.

### Plugin protocols

There are three kinds:

1. **Catalog plugins without a handler** list plain stream URLs as `audio` items, which core's http/https handler (so ours) plays: RadioNet (bpa), the AAC/MP3 channels of Radio Paradise (`http://stream.radioparadise.com/aac-320`, `…/mp3-192`), the AudioAddict family in core (DI.fm and others, through a playlist URL), TuneIn and Radio Browser.
2. **Own scheme on top of core's HTTPS handler:** Times Radio (`times://`), Virgin Radio (`newsuk://`), PlanetRadio. `getNextTrack` resolves to a plain ICY URL (`streamUrl`, often redirected per player), and `new` calls core's `new` on it. They keep state on their own socket object and override instance methods: Times Radio's `readMetaData` fetches the programme from its API whenever core's `sysread` sees ICY metadata, and Virgin keeps the live station and track cycle in `${*$self}{vars}`.
3. **Own byte source:** BBC Sounds and PlayHLS (above). Radio Paradise's "interactive" lossless mode (`radioparadise://`) delivers blocks of songs with durations, chosen per listener, so it is not a live station and there is nothing to share.

Radio Paradise's plain lossless channel (`http://stream.radioparadise.com/flac`) is kind 1, but it is FLAC in Ogg (`Content-Type: application/ogg`, `OggS`), which the relay cannot index (it counts MP3/ADTS frames).

### Transcoding, measured in the spike

spike2 had a bitrate limit (core runs `lame --mp3input`) and read the relay, while spike1 played natively. SRF 3, MP3 128k:

| spike2 | real audio offset (good readings) | note |
|---|---|---|
| limit 64 kbps (lame outputs 24 kHz) | +25 ms | the spike's PulseAudio output crawls at 24 kHz, **with core alone too** (plugin excluded): environment, not relay |
| limit 112 kbps (44.1 kHz) | +37.5 ms, steady for 6 min | both players play in real time, relayed or not |
| limit 112 kbps, *Player Audio Delay* 37 ms | −0.2 … +1.5 ms at first, later +28 … +35 ms | the loop paused spike2 by 15 and 21 ms on readings the audio did not confirm |

The offset is the transcoder's codec delay (encoder plus decoder), which the player's play points cannot see. It is constant per transcoder and rate, so the player's `playDelay` (*Player Audio Delay*) can make up for it. In the spike that held only until the next small corrections. The loop's readings for a transcoded player may be less exact than for a native one; a longer run on real players has to show it. Without the relay the same player is 100 ms to seconds off (spike baseline).

The large corrections in these runs (pauses of 0.5 to 7.4 s, one restart at 30 s) followed stalls of spike1, the native player, and spike2 correctly followed it. A control run with both players native had stalls of the same size (−7.9 s, +10 s in 5 minutes): the spike's network or Docker, not the transcoding.

## Decision

- **Transcoded players read the relay** (stream mode `I`). This is done: `relayed()` no longer requires the transcoder command `-`.
- **Live stations of plugins with their own scheme on core's HTTP(S) handler are relayed** if the plugin leaves the connection to core (see "Plugin stations" below). This is done.
- **Everything else stays direct for now.** The options below are proposals and need the maintainer's go-ahead.

| Station type | Example | Now | How it could work | Effort |
|---|---|---|---|---|
| Plain MP3/AAC from catalog plugins | RadioNet, Radio Paradise AAC/MP3, DI.fm, TuneIn, Radio Browser | relayed (already was) | – | none |
| Player Lyrion transcodes for | bitrate limit, AAC on a player without AAC | **relayed**, plays 25–40 ms late unless `playDelay` is set | optional: add the delay of known transcoders automatically (per rule and sample rate) | done; auto-compensation small |
| Plugin scheme resolving to ICY, connection left to core | SverigesRadio, PlanetRadio (non-HLS, MP3/ADTS) | **relayed** | done (below) | done |
| Plugin scheme resolving to ICY, state on the connection | Times Radio (`readMetaData`), Virgin Radio (`close`, timers on the connection), KEXP (`sysread`) | direct | stand in for their connection object: a subclass of their handler for the relay stream, with their hooks fed from the relay (`readMetaData` reads its bytes from the socket, so it needs a fake socket) | medium to large, per plugin |
| Ogg FLAC stream | Radio Paradise lossless | direct | index Ogg pages (granule position gives exact time), replay the header pages (FLAC STREAMINFO) to every new listener, start each at a page boundary | medium |
| HLS through PlayHLS | TuneIn HLS, DR, BBC via TuneIn | direct | **pull source**: one instance of the plugin's handler per station, polled by a timer into the ring buffer, with listeners served as today. Or a fetcher of our own (m3u8, MPEG-TS demux, AES, discontinuities) | large |
| DASH through BBC Sounds | BBC Sounds live | direct | the same pull source; rewinding (seek) must leave the relay for that player | large |
| Radio Paradise interactive | `radioparadise://` | direct | none: songs per listener, with durations, not live | – |

### Plugin stations (done)

- At `postinitPlugin` (after every plugin's `initPlugin`), the plugin goes through every registered scheme whose handler is a plugin class. It loads the class (core loads handlers lazily; SverigesRadio registers its own unloaded) and generates a subclass if the handler is a core HTTP(S) subclass that overrides none of the methods core calls on the open connection: `sysread`, `_sysread`, `readMetaData`, `parseMetadata`, `parseHeaders`, `requestString`, `close`. The subclass has our `new` and `canDirectStreamSong` and inherits everything else (scan, metadata, icons) from the plugin. It is registered for the scheme (`%INC` set, so core's `use` finds it), and `shutdownPlugin` restores the plugin's handler.
- `relays()` decides as for plain stations, with two additions from `Song::open`: the format comes from the handler's `formatOverride` if it has one (PlanetRadio says `mp4` for its M4A streams), and a resolved URL that is a playlist (HLS with PlayHLS installed) stays with the plugin.
- A station is keyed by the plugin's track URL (`sverigesradio://live/132`) and fetched from the `streamUrl` it resolved to for the first listener, so per-player tokens or load-balancer nodes do not split it.
- Not live, other formats and everything the relay declines go to the plugin's own `new`, unchanged.

Spike (2026-12-19): SverigesRadio is geoblocked outside Sweden (403 in its scan, before our code), so a stand-in plugin built like it (`spikeradio://srf3` resolving to SRF 3, handler registered but not loaded) was used. Both players went through the generated class, shared one station `spikeradio://srf3`, showed the ICY titles, and settled at −3.0 ms (quality 1.00) for 2 minutes after the usual spike stalls.

The spike also showed that core's RadioArtwork plugin dies on a plugin URL when a title arrives (`URI::_foreign` has no `host`, `RadioArtwork/Plugin.pm` line 302): core's `parseMetadata` takes the playlist URL, not the stream's. That is core's bug and happens without the relay too. In the relay it ran inside the station's read callback, so it cost every listener that chunk of audio. The relay now appends the audio first and gives each listener its title in an `eval`, so a failing parser costs at most that player's title.

### Proposal for the pull source (HLS/DASH)

`Station` gets a second kind of source next to `Slim::Networking::Async::HTTP`: an object with `sysread` (the plugin handler's stream), created once with the first listener's `new` arguments and read on a timer (100 ms) into the ring buffer. Frame indexing works unchanged, because both plugins emit ADTS/MP3. Open questions before building it:

- The instance is bound to the first listener's client and song: its metadata timers and `pluginData` belong to that player. If that player leaves while others stay, the source must move to another listener or reopen (a gap for everyone).
- Titles: PlayHLS and BBC Sounds set metadata on their own song. The others would need it copied.
- Wrapping a third-party class can break with every plugin release. Our own HLS fetcher avoids that but does not cover DASH, and it duplicates PlayHLS.

## Consequences

- Plugin stations are relayed without a list of plugins: a new plugin of the same kind takes part on its own, and one that adds state to its connection later drops out on its own. A plugin that registers its handler in its own `postinitPlugin` after ours (by name) is missed and plays directly.
- Transcoded players take part in sync. A mixed group (native plus transcoded) is about 25–40 ms apart. *Player Audio Delay* on the transcoded player reduces that, though in the spike not for good. That is more than the success criterion (as close as a sync group) but far less than without the plugin. The AAC conversions (`faad`) go through the same path but were not measured.
- A transcoded player depends on the relay like a native one. If the station fails in the relay, it falls back to direct play as before.
- The spike cannot test transcoding to 24 kHz or less (PulseAudio crawls with core alone too). Measure on real players.
