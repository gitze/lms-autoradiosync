# AutoRadioSync

Lyrion Music Server plugin: players that tune into the same live radio station are synced automatically, so they no longer play slightly out of sync.

- **Join:** when a player starts a live stream that another player is already playing, it joins that player's sync group.
- **Leave:** pause, stop, power off or changing the playlist/station takes only that player out of the group; the others keep playing.
- Manually created sync groups are never touched.

Status: early, untested on a real server.

## Install

Copy the `AutoRadioSync` folder into your server's `Plugins` directory (Docker: usually `/config/cache/InstalledPlugins/Plugins/`) and restart Lyrion.

## Test

```bash
perl AutoRadioSync/t/plugin.t
```
