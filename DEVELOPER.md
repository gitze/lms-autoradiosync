# Developer guide

For people who want to work on AutoRadioSync themselves. What the plugin does for users is in [README.md](README.md); how it works and why is in [DESIGN.md](DESIGN.md). Rules for issues and pull requests are in [CONTRIBUTING.md](CONTRIBUTING.md).

## Current state

Version 1.0: the station relay from DESIGN.md runs on a real server with Squeezebox-protocol players and AirPlay bridge players and keeps them within a few milliseconds. It is checked against Lyrion 9.0, 9.1 and 9.2 (see Checks against Lyrion versions). What is planned next is in the [milestones](https://github.com/gitze/lms-autoradiosync/milestones). Design decisions that were open for discussion are in `docs/adr/`. The first idea (v1, Lyrion sync groups) was dropped; it is still in the git history (commit `2001c5d`).

## Repository layout

```
AutoRadioSync/          the plugin, copied as-is into Lyrion's Plugins folder
  install.xml           plugin metadata (id, version, min. Lyrion version)
  strings.txt           UI strings (EN, DE), tab-indented
  Plugin.pm             entry point: registers the handlers, joins players, alignment loop (_tick)
  HTTP.pm, HTTPS.pm     protocol handlers: decide per player and song whether the relay plays it
  Station.pm            one connection per station, ring buffer, frame index (station time)
  ProtocolHandler.pm    the stream a relayed player reads from the ring buffer
  Align.pm              offset → correction (pause, skip, restart)
  Icy.pm                ICY title metadata
  Settings.pm, PlayerSettings.pm, HTML/   admin page and player settings page
  t/                    tests; t/lib/FakeLyrion.pm fakes the Lyrion classes the plugin uses
docs/adr/               architecture decision records
spike/                  Docker setup that measures the real offset of two players
DESIGN.md               architecture and decisions
CHANGELOG.md            changes per version
repo.xml                plugin repository file (written by the release workflow)
repo-beta.xml           the same for testers, with betas (see Releasing)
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

The plugin logs to the category `plugin.autoradiosync` (default level WARN). Raise it under *Settings → Logging*, or until the next restart with the CLI command `debug plugin.autoradiosync INFO`. At INFO every join (`joins … at … s`) and every correction (`… is ±N ms vs <reference>: pause|skip|restart`) is logged. The log is at `.lms-config/logs/server.log` in the setup above.

## Tests

```bash
prove AutoRadioSync/t
```

Tests fake the few Lyrion classes the plugin touches (`t/lib/FakeLyrion.pm`), so they run without a server; besides Perl they need `HTTP::Message` (Debian: `libhttp-message-perl`), which Lyrion ships. GitHub Actions runs them on every push. New logic needs a test; behaviour on real players is checked in the [spike](spike/README.md).

### Checks against Lyrion versions

`spike/check.sh <tag>` starts the spike on the Lyrion image `lmscommunity/lyrionmusicserver:<tag>` with a fresh config and runs the real-server checks (plugin loads cleanly, settings page, one shared radio connection, offset under 20 ms after a late join and after pause/play, station closed after its grace period) against the local test radio. It takes about 4 minutes, exits non-zero on a failure and leaves its results in `spike/check-out/<tag>/`:

```bash
spike/check.sh 9.2.0
```

Long or parallel spike runs go to the home server instead of the laptop: `spike/remote.sh <command>` runs any spike command on `ars-spike` (see [spike/README.md](spike/README.md#on-ars-spike-home-server)).

The workflow `.github/workflows/lyrion-versions.yml` runs it every Monday and on demand (Actions → Lyrion versions → Run workflow, optionally for one tag) for `latest`, the newest patch of each minor from `install.xml`'s `minVersion` on, and `dev`. Each tag's results are an artifact of the run. A failing released tag opens an issue "Checks fail on Lyrion <tag>" labelled `needs-triage`, or comments on the open one; a failing `dev` only fails the run.

The plugin is offered up to Lyrion 9.x (`maxTarget="9.*"` in `repo.xml` and `repo-beta.xml`, `maxVersion` in `install.xml`). When a Lyrion 10 appears and its checks pass, raise all three and release.

## Lyrion source

The design was checked against the `public/9.0` branch of [LMS-Community/slimserver](https://github.com/LMS-Community/slimserver). The most relevant files:

- `Slim/Player/StreamingController.pm`: playback state machine, sync start, `checkSync` drift correction
- `Slim/Player/Squeezebox2.pm`: per-player primitives (`startAt`, `resume`, `playPoint`, `skipAhead`, `pauseForInterval`)
- `Slim/Player/Song.pm`, `Slim/Player/Source.pm`: how a protocol handler's stream is opened and read
- `Slim/Player/Protocols/HTTP.pm`: the HTTP handler the relay builds on
- `Slim/Control/Request.pm`: command dispatch and notifications

## Releasing

A release goes to testers first as a beta, then to everyone (why and how long: [docs/beta-releases.md](docs/beta-releases.md)). Testers add `repo-beta.xml` as a repository; everyone else reads `repo.xml`.

**Beta**

1. Set the version in `AutoRadioSync/install.xml` to `<next version>b1`, e.g. `1.1.0b1`. The `b` and number follow the version directly: Lyrion reads `1.1.0-b1` as `1.1.0` and would never offer the final release to testers. The changes stay under `## Unreleased` in `CHANGELOG.md`. Commit to `main`.
2. Tag that commit `v1.1.0b1` and push the tag.
3. Post the call for testers in the forum thread (draft: `docs/upstream/forum-beta-call.md`), after the user's OK.

A fix during the beta: the same steps with `b2`, `b3`, …

**Final**

1. Set the version in `install.xml` to `1.1.0` and rename `## Unreleased` in `CHANGELOG.md` to `## 1.1.0`. Commit to `main`.
2. Tag that commit `v1.1.0` and push the tag.

A hotfix for a broken release can skip the beta.

**What the workflow does**

`.github/workflows/release.yml` stops if the tag is neither `vX.Y.Z` nor `vX.Y.ZbN` (a hyphen gets its own error), if `install.xml` has another version, or if `CHANGELOG.md` has no such section (`## Unreleased` for a beta, `## X.Y.Z` for a final). It zips `AutoRadioSync/` without `t/` and attaches the zip to a GitHub release with that section as notes. A beta's release is marked as a pre-release and its notes start with a line pointing to the README's "Try a beta".

Then it sets version, url and sha on `main`:

- Beta: in `repo-beta.xml` only.
- Final: in `repo.xml`, and in `repo-beta.xml` unless that already offers a newer beta (a hotfix during a beta). So testers who added only the beta URL get the final release too.

Lyrion offers the update within a day to installations that read the changed file.

If a run fails, fix the cause and re-run it (the failed run in the Actions tab, "Re-run jobs"). A re-run picks up an existing release: it keeps the attached zip if that holds the same files and replaces it otherwise, then commits `repo.xml` (or `repo-beta.xml`) only if it changes, with the sha of the zip that is attached. A re-run after a complete run changes nothing. A re-run uses the workflow file of the tagged commit.

The last step pushes `repo.xml` or `repo-beta.xml` to `main` with the workflow's `GITHUB_TOKEN`. If a branch protection rule or ruleset on `main` blocks that push (for example by requiring pull requests or status checks), the run fails with "Could not push repo.xml to main" (or repo-beta.xml). The release is then published, but the file still offers the previous version. Allow the push for the run (for example by turning the rule off), re-run, and turn the rule back on. Or set version, url and sha in the file by hand: the sha is `sha1sum` of the zip attached to the release. The same error also appears when someone pushed to `main` during the run; a plain re-run fixes that.

## Issues and labels

Issues live in GitHub Issues. Labels: `needs-triage`, `needs-info`, `ready-for-coding`, `ready-for-human`, `wontfix` (see `docs/agents/triage-labels.md`).
