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

## How they were tested

Lyrion without AutoRadioSync installed (`spike/docker-compose.core.yml`), `spike/core-preroll.py`, local test server `spike/radio/radio.py`. Details in `spike/README.md`, "Lyrion alone".
