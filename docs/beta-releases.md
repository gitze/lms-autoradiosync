# Beta releases (#54)

The user chose option A (2026-12-20). Built in `release.yml`; the steps are in DEVELOPER.md, Releasing.

## Problem

Once the plugin is in Lyrion's plugin list (#20), a release reaches every server with the plugin within about a day. Servers with automatic updates install it on their next restart. Servers never step back to a lower version. So a broken release hits everyone, and fixing it means releasing a newer version.

## How Lyrion handles it (from the source)

Checked against `LMS-Community/slimserver` `public/9.2` and `LMS-Community/lms-plugin-repository` `master`, 2026-12-20.

**Several repo URLs.** Settings → Manage Plugins has a field for extra repository URLs (`plugin.extensions` pref `repos`). Lyrion reads the official list and every extra URL, merges them, and keeps the entry with the highest version for each plugin name (`ExtensionsManager::getAllPluginRepos`, `Web/Settings/Server/Plugins.pm`). Testers can therefore add a second repo.xml by hand. The higher version wins, whichever list it comes from.

**Updates.** Once a day (`checkVersionInterval`, 24 h), the server asks all repos about the installed plugins (`PluginDownloader::checkForUpdates`). It offers or installs a plugin only if the listed version is **higher** than the installed one (`findUpdates`). With "update automatically" on, it downloads the zip and installs it on restart. Repo files are cached for 5 minutes.

**Version comparison.** `Slim::Utils::Versions` uses the Mozilla toolkit format. Tested with Lyrion's own code:

| Compare | Result | Meaning |
|---|---|---|
| `1.1.0b1` vs `1.1.0` | lower | beta sorts before the final release ✔ |
| `1.1.0b2` vs `1.1.0b1` | higher | betas count up ✔ |
| `1.1.0b1` vs `1.0.0` | higher | testers get the beta ✔ |
| `1.1.0-beta1` / `1.1.0-b3` vs `1.1.0` | **equal** | testers never get the final 1.1.0 ✘ |
| `1.1.0-b3` vs `1.1.0-b2` | **equal** | second beta not offered ✘ |
| `1.0.90` vs `1.1.0` | lower | works, but 1.0.90 looks like a normal release |

Letters must follow the number directly (`b1`, `rc1`). A hyphen makes Lyrion ignore the suffix. One plugin in the official list, SiriusXM, uses `1.1.0-b3`, so its testers are not offered the final `1.1.0` automatically.

**Built-in beta channel.** None. The only second list in Lyrion is `unsupported.xml` ("show unsupported plugins"). It is for plugins the community no longer supports, not for betas.

**Plugin list build** (`buildrepo.pl`, every 6 h). It fetches each repo.xml in `include.json` and copies the entries. The downgrade guard only applies when a fetch fails and the cached copy is used. A successful fetch takes a lower version as it is. That corrects #20: the list can go down. But servers that already installed the higher version keep it, so for them the fix still has to go forward.

## Options

| | A: beta repo.xml by hand | B: GitHub pre-release, manual zip | C: delay the public repo.xml | D: plugin setting "test versions" |
|---|---|---|---|---|
| How | Tag `v1.1.0b1`; the workflow writes `repo-beta.xml`, not `repo.xml`. Testers add its URL once. | Tester downloads the zip and unpacks it into the server's Plugins folder. | Tag as now, but update `repo.xml` days later. | A checkbox in our settings adds/removes the `repo-beta.xml` URL (`ExtensionsManager->addRepo`). |
| Maintainer per release | Tag the beta, later tag the final. ~2 min more. | Tag, post the zip link. | Remember to update repo.xml later by hand. | Same as A. Once: code and tests for the checkbox. |
| Tester, once | Paste one URL in Manage Plugins. | File access to the server (hard on pCP, Docker, NAS). | Nothing possible: nobody gets it early. | Tick a box. |
| Tester, per beta | None. Lyrion offers it, or installs it with auto-update. | Unpack again, restart. | — | None. |
| Back to stable | Remove the URL. The beta stays until the final release, which comes automatically. To go back at once: uninstall, restart, install from the list, restart. | Delete the folder, reinstall from the list. | — | Untick; otherwise as A. |
| Risk for normal users | None, as long as `repo-beta.xml` never goes into `include.json`. | None. | None, but it gives no testing at all. | A bug in the checkbox code reaches everyone; it uses Lyrion internals. |
| Lyrion version order | Works with `1.1.0b1` style. | A manual install is not managed: Lyrion never updates it. | — | As A. |

Version-number choice (applies to A, B, D): `1.1.0b1` (works), `1.1.0-beta1` (broken, see table), `1.0.90` (works, but every user sees it as a normal release if it ever reaches `repo.xml`).

## Recommendation: A, with `1.1.0b1` versions

Smallest change to what exists, nothing new for normal users. Lyrion's version order brings testers back onto the stable line by itself. Even a slip (a beta in `repo.xml`) heals itself: the final `1.1.0` sorts above `1.1.0b1`. D can come later on top of A if few testers manage the URL step.

### What was built

- `release.yml`: a tag `vX.Y.ZbN` is a beta; other forms, a hyphen above all, are rejected. Beta: the GitHub release is a pre-release, and only `repo-beta.xml` on `main` is updated. Final: `repo.xml` as before, and `repo-beta.xml` too unless it offers a newer beta. The release notes for a beta come from the `## Unreleased` section of `CHANGELOG.md`.
- `repo-beta.xml`: a copy of `repo.xml` with `<title>AutoRadioSync (test versions)</title>` in `<details>`, plugin name `AutoRadioSync` unchanged (the merge works by name).
- `DEVELOPER.md`, Releasing: the steps below. README: a section "Try a beta" with the URL.
- Never add `repo-beta.xml` to `include.json`.

### Release steps

1. Home test on the maintainer's own servers (#18), which also use the beta URL.
2. Set `1.1.0b1` in `install.xml`, commit, tag `v1.1.0b1`, push the tag. The workflow publishes a pre-release and updates `repo-beta.xml`.
3. Post in the plugin's forum thread (after the user OKs the text): what changed, what to watch, how to report.
4. Fix found → `1.1.0b2`, same steps.
5. Beta done → set `1.1.0`, CHANGELOG section `## 1.1.0`, tag `v1.1.0`. Everyone gets it, testers included.

### Testers

- Ask in the announcement thread for 3–5 volunteers, ideally on different setups: squeezelite, AirPlay bridge, real Squeezebox hardware, piCorePlayer, Docker.
- Tester URL: `https://raw.githubusercontent.com/gitze/lms-autoradiosync/main/repo-beta.xml`.
- Keep a list of who tests on what in the issue for the release.

### How long

- At least 7 days after the last beta (servers check once a day, and radio problems often show only after hours of play).
- At least 2 testers report "fine" besides the home setup, and no open bug that blocks the release.
- A small fix in `b2` restarts the clock at 3 days.
- An urgent fix for a broken release (hotfix `1.1.1`) may skip the beta. Then it gets a home test only.

## Not checked

- The forum: Chrome showed an error page for forums.lyrion.org, so how other authors (philippe44, Material Skin, Spotty) find testers was not read there. On GitHub, only SiriusXM (`paul-1/plugin-SiriusXM`) runs a beta feed: `repo-beta.xml` as a release asset, versions `x.y.z-bN`.
- Whether uninstalling the plugin keeps its settings (`prefs/plugin/autoradiosync.prefs`). This matters for "back at once".
