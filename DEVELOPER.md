# Developer guide

For people who want to work on AutoRadioSync themselves. What the plugin does for users is in [README.md](README.md); how it works and why is in [DESIGN.md](DESIGN.md). Rules for issues and pull requests are in [CONTRIBUTING.md](CONTRIBUTING.md).

## Current state

The code in `AutoRadioSync/` is the first, untested idea (v1, Lyrion sync groups). It will be replaced by the station relay described in DESIGN.md. The first step is a spike that checks whether the start time of an ungrouped player can be controlled and how accurate two players stay over hours.

## Repository layout

```
AutoRadioSync/          the plugin, copied as-is into Lyrion's Plugins folder
  install.xml           plugin metadata (id, version, min. Lyrion version)
  Plugin.pm             entry point: Plugins::AutoRadioSync::Plugin
  strings.txt           UI strings (EN, DE), tab-indented
  t/plugin.t            tests with fake Lyrion classes
docs/                   logo, agent configuration
DESIGN.md               architecture and decisions
```

## How Lyrion loads the plugin

Lyrion reads `install.xml`, loads the module named in `<module>` and calls `initPlugin` on startup and `shutdownPlugin` on shutdown. A plugin is a folder `Plugins/<Name>/` with Perl modules in the namespace `Plugins::<Name>::`. There is no build step.

## Local environment

A local Lyrion server in Docker, with the plugin folder mounted, does not touch your real server:

```bash
docker run -d --name lms-dev \
  -v "$PWD/.lms-config":/config:rw \
  -v "$PWD/AutoRadioSync":/config/cache/Plugins/AutoRadioSync:ro \
  -p 9000:9000/tcp -p 9090:9090/tcp -p 3483:3483/tcp -p 3483:3483/udp \
  lmscommunity/lyrionmusicserver
```

Then open http://localhost:9000. After changing Perl code, restart the container:

```bash
docker restart lms-dev
```

Players: squeezelite instances pointed at the dev server (`squeezelite -s <host> -n <name>`). The exact setup for measuring sync without audio output is part of the spike and will be documented here.

## Logging

The plugin logs to the category `plugin.autoradiosync` (default level WARN). Raise it under *Settings → Advanced → Logging*; the log is at `.lms-config/logs/server.log` in the setup above.

## Tests

```bash
perl AutoRadioSync/t/plugin.t
```

The tests fake the few Lyrion classes the plugin touches, so they run without a server. New logic needs a test there; behaviour on real players is checked against the Docker setup.

## Lyrion source

The design was checked against the `public/9.0` branch of [LMS-Community/slimserver](https://github.com/LMS-Community/slimserver). The most relevant files:

- `Slim/Player/StreamingController.pm`: playback state machine, sync start, `checkSync` drift correction
- `Slim/Player/Squeezebox2.pm`: per-player primitives (`startAt`, `resume`, `playPoint`, `skipAhead`, `pauseForInterval`)
- `Slim/Player/Song.pm`, `Slim/Player/Source.pm`: how a protocol handler's stream is opened and read
- `Slim/Player/Protocols/HTTP.pm`: the HTTP handler the relay builds on
- `Slim/Control/Request.pm`: command dispatch and notifications

## Issues and labels

Issues live in GitHub Issues. Labels: `needs-triage`, `needs-info`, `ready-for-agent`, `ready-for-human`, `wontfix` (see `docs/agents/triage-labels.md`).
