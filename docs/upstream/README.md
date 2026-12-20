# Bug reports for Lyrion core (drafts)

Drafts for [LMS-Community/slimserver](https://github.com/LMS-Community/slimserver/issues). Nothing here has been posted yet; each one needs the maintainer's OK first.

| Draft | Our issue | Upstream |
|---|---|---|
| [remote-playlist-redirect-race.md](remote-playlist-redirect-race.md) | #47 | same symptom as #1015 (closed 2024, cause not found) |
| [remote-playlist-two-players.md](remote-playlist-two-players.md) | #47 (comment) | none found |
| [pause-at-end-of-short-track.md](pause-at-end-of-short-track.md) | #49 | none found |

## How Lyrion wants it

- Issues only through the bug report template (blank issues are off). Its sections: Describe the bug, To Reproduce, Expected behavior, Screenshots, System Information, Additional context. The drafts keep those and add short sections for cause, code and fix.
- The template asks people not to paste an AI agent's description. Read each draft and change it until it says what you would say.
- The maintainer usually asks: newest release and 9.2 tested? Reproducible without custom scripts? If a fix is proposed, a pull request with tests (fixes go to `public/9.2`).
- Each draft starts with `Title:`; the rest is the issue body.
- Number for the cross-link in the two-player draft: fill in once the redirect issue is posted.

## Pull requests

- No CONTRIBUTING, no PR template. README: fork, branch, PR. Fixes go to `public/9.2`.
- PRs without an issue are common and get merged (#1764, #1765, #1773, #1749).
- The PRs that got in: what's broken, why, what changes, what stays the same, how it was tested. Short. Tests as standalone `t/*.t` with stubs (`t/playlist_remote_tracks.t`).
- The maintainer pushes back on PRs built on other PRs and on long AI-written replies (#1756, #1750). One PR for both remote-playlist fixes, #49 later on its own.

## Tested fix

- #49: [pr-pause-during-track-start.md](pr-pause-during-track-start.md), branch `fix-pause-during-track-start` (pushed to gitze/slimserver, 6f0a3f6). 0 of 24 bad on 9.1.2 and 9.2.0 with the fix.
- Remote playlist (#47, two players): [pr-remote-playlist.md](pr-remote-playlist.md), opened as LMS-Community/slimserver#1780.

[fix-remote-playlist.diff](fix-remote-playlist.diff): both remote-playlist fixes, as tested on 9.2.0 (has one debug line, `fix47:`, to drop before a PR). Results in the two drafts.

## How they were tested

Lyrion without AutoRadioSync installed (`spike/docker-compose.core.yml`), `spike/core-preroll.py`, local test server `spike/radio/radio.py`. Details in `spike/README.md`, "Lyrion alone".
