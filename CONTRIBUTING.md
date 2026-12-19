# Contributing

Thanks for helping. These rules keep the plugin small and reliable. Setup and code layout are in [DEVELOPER.md](DEVELOPER.md).

## Before you start

- **Open an issue first** for anything larger than a typo or an obvious bug fix, and wait for a maintainer to agree on the approach. Changes that contradict [DESIGN.md](DESIGN.md) need that discussion first.
- **One topic per issue and per pull request.**
- Write issues, code, comments and commit messages in **English**.

## Reporting a bug

Include:

- Lyrion version and platform (Docker, Debian package, piCorePlayer, …)
- player types involved (e.g. Squeezebox Touch, squeezelite 2.0)
- the station URL
- what you expected and what happened
- the relevant part of `server.log` with the log category `plugin.autoradiosync` set to INFO (*Settings → Advanced → Logging*; the default is WARN)

## Pull requests

- Branch from `main`; keep the change as small as the problem allows.
- **Tests:** `prove AutoRadioSync/t` must pass. New logic comes with a test.
- **Tested on a real server:** say in the pull request which Lyrion version and players you tried it with. Sync behaviour cannot be fully checked by unit tests.
- **Style:** follow the surrounding code and Lyrion's own conventions: tabs for indentation, `use strict`, log through `Slim::Utils::Log` instead of `print`.
- **No new dependencies** beyond what Lyrion ships, so the plugin installs everywhere without extra steps.
- **UI strings** go into `strings.txt`, at least in English.
- Update README.md (user-facing behaviour), DEVELOPER.md or DESIGN.md when your change affects them.

## Code from elsewhere

- Contributions are licensed under [GPL-2.0](LICENSE), like the rest of the project.
- Only copy code whose license allows it (GPL-2.0 compatible), and name its source. Code from repositories without a license, such as LMS-Groups, may inspire ideas but must not be copied.

## Conduct

Be kind and assume good intent. Maintainers may close issues or pull requests that ignore these rules.
