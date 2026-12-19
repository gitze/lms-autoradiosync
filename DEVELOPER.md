# Developer guide

For people who want to work on AutoRadioSync themselves. What the plugin does for users is in [README.md](README.md); how it works and why is in [DESIGN.md](DESIGN.md). Rules for issues and pull requests are in [CONTRIBUTING.md](CONTRIBUTING.md).

## Current state

There is no plugin code yet, only the plugin metadata. The first idea (v1, Lyrion sync groups) was dropped and removed; it is still in the git history (commit `2001c5d`). Next is a spike for the station relay described in DESIGN.md: can the start time of an ungrouped player be controlled, and how accurate do two players stay over hours.

## Repository layout

```
AutoRadioSync/          the plugin, copied as-is into Lyrion's Plugins folder
  install.xml           plugin metadata (id, version, min. Lyrion version)
  strings.txt           UI strings (EN, DE), tab-indented
  Plugin.pm             entry point: Plugins::AutoRadioSync::Plugin (to come)
  t/                    tests with fake Lyrion classes (to come)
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

Players: squeezelite instances pointed at the dev server (`squeezelite -s <host> -n <name>`). For measuring sync, [spike/](spike/README.md) has a complete setup: Lyrion, two squeezelite players and an audio capture that measures their real offset.

## Logging

The plugin logs to the category `plugin.autoradiosync` (default level WARN). Raise it under *Settings → Advanced → Logging*; the log is at `.lms-config/logs/server.log` in the setup above.

## Tests

```bash
prove AutoRadioSync/t
```

Tests fake the few Lyrion classes the plugin touches, so they run without a server; the removed v1 tests (commit `2001c5d`, `AutoRadioSync/t/plugin.t`) show the approach. New logic needs a test; behaviour on real players is checked against the Docker setup.

## Lyrion source

The design was checked against the `public/9.0` branch of [LMS-Community/slimserver](https://github.com/LMS-Community/slimserver). The most relevant files:

- `Slim/Player/StreamingController.pm`: playback state machine, sync start, `checkSync` drift correction
- `Slim/Player/Squeezebox2.pm`: per-player primitives (`startAt`, `resume`, `playPoint`, `skipAhead`, `pauseForInterval`)
- `Slim/Player/Song.pm`, `Slim/Player/Source.pm`: how a protocol handler's stream is opened and read
- `Slim/Player/Protocols/HTTP.pm`: the HTTP handler the relay builds on
- `Slim/Control/Request.pm`: command dispatch and notifications

## Releasing

1. Set the new version in `AutoRadioSync/install.xml` and add a section `## <version>` to `CHANGELOG.md`; commit both to `main`.
2. Tag that commit `v<version>` (e.g. `v0.9.0`) and push the tag.

The workflow `.github/workflows/release.yml` then stops if `install.xml` has another version, zips `AutoRadioSync/` without `t/`, attaches the zip to a GitHub release (marked as a prerelease for 0.x versions) with the CHANGELOG section as notes, and sets version, url and sha in `repo.xml` on `main`. Lyrion installations that added the raw `repo.xml` as a repository offer the update.

## Issues and labels

Issues live in GitHub Issues. Labels: `needs-triage`, `needs-info`, `ready-for-agent`, `ready-for-human`, `wontfix` (see `docs/agents/triage-labels.md`).
