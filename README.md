# jfplay

Press Play in the Jellyfin web UI and the movie or episode opens in your desktop player (MPC-HC, mpv.net, mpc-qt or any other) instead of the browser.

jfplay is a small helper for a Jellyfin server running on the same Windows PC. It is not affiliated with the Jellyfin project.

## How it works

- **The userscript** (`jfplay.user.js`, for Violentmonkey) adds a player to the Jellyfin web client, using the same plugin mechanism as the official desktop and Android apps. Every Play goes to it: Play, Resume, Next Up, Play all, episode lists. Jellyfin still chooses the episode, the version and the resume point.
- The script then opens a `jfplay:` link that carries only the file path and the start position.
- **jfplay.exe** receives the link, checks that the file is a video on this PC, and starts the player chosen in `jfplay.ini`. Nothing keeps running.
- The web client's "now playing" / "stopped" reports for these launches are dropped. Jellyfin's play counts, resume points and played status stay exactly as they were, and scrobbling plugins see nothing.

Trailers, theme videos, music and live TV channels still play in the browser.

## Requirements

- Windows 11 x64 (or a Windows 10 edition still supported by .NET 11), with the Jellyfin server on the same PC: jfplay opens the file path the server sees.
- The [.NET 11 SDK](https://dotnet.microsoft.com/download/dotnet/11.0) to build jfplay.exe: `winget install Microsoft.DotNet.SDK.11`
- A browser with [Violentmonkey](https://violentmonkey.github.io/) (tested with LibreWolf).
- A player: MPC-HC, mpv.net, mpc-qt, or any player with a command line.

## Install

1. Run `install.ps1` in PowerShell. It builds jfplay.exe, copies it and `jfplay.ini` to `%LOCALAPPDATA%\Programs\jfplay`, and registers `jfplay:` links for your Windows user (no admin rights needed). If you downloaded the project as a zip, Windows blocks its scripts: run `Get-ChildItem -Recurse | Unblock-File` in the folder first.
2. Install `jfplay.user.js` in Violentmonkey. If Jellyfin is not at `http://localhost:8096`, add your address in the script's settings in Violentmonkey as a match rule ending in `/web/*`, for example `http://192.168.1.10:8096/web/*`.
3. Reload Jellyfin and press Play. The first time, the browser asks whether Jellyfin may open jfplay links: tick **Always allow** and click **Open link**.

## Settings

Edit `%LOCALAPPDATA%\Programs\jfplay\jfplay.ini`. Changes apply at the next Play. Comments go on their own line, starting with `;`.

```ini
; the name of one of the [sections] below
player = MPC-HC
; close the player when the video ends
close_at_end = yes

[MPC-HC]
path  = %ProgramFiles%\MPC-HC\mpc-hc64.exe
args  = "{file}" /new /play /fullscreen /start {startms} {close}
close = /close
```

- `{file}` is the video, `{start}` / `{startms}` the start position in seconds / milliseconds, `{close}` the section's `close` line when `close_at_end = yes`.
- To add another player, add a section with its `path` and `args`, then put its name in `player =`.
- `allow_network_paths = yes` allows videos on `\\server\share` paths. Mapped drive letters (`Z:\`) always work.
- A mistyped or misplaced setting stops Play with a message that names the line.

The switches in the default file were checked against MPC-HC 2.8.6, mpv.net 7.1.2 and mpc-qt 26.07:

| Player | Notes |
|---|---|
| MPC-HC | `/new` opens its own window. Without it, MPC-HC hands the file to a window that is already open and ignores `/fullscreen`. `/close` only works together with `/play`. If "Remember file position" is on in MPC-HC, it wins over `/start 0`. |
| mpv.net | `--process-instance=multi` is needed. Without it, mpv.net drops every option when one of its windows is already open. `--autocreate-playlist=no` stops it from playing the rest of the folder. `--resume-playback=no` makes Jellyfin's start position win over mpv.net's own "watch later" position. |
| mpc-qt | Has no command-line switches for fullscreen, start position or closing. Use its own options: "Launch files in fullscreen", "Remember file position", "After playback: Exit". |

## Limitations

- **Stacked movies** (`part1` / `part2` files): Play opens part 1. Open the next part from the "Additional Parts" row on the movie's page.
- **Audio and subtitle choices** made on the item's page are not passed on; the player uses its own language settings.
- **Cinema mode intros**: if you install an intro plugin, turn Cinema mode off (Settings > Playback), or only the intro opens.
- **SyncPlay** groups do not work with jfplay; turn the script off for SyncPlay.

## Turn it off

Disable the script in Violentmonkey and reload Jellyfin: Play uses the browser again.

## Uninstall

Run `uninstall.ps1` (add `-KeepSettings` to keep `jfplay.ini`), then remove the script from Violentmonkey. To also clear the browser's "Always allow", open Jellyfin, click the icon left of the address and remove the "Open applications" permission.

## Security

- The `jfplay:` link carries no password or access token, only the file path and the start position.
- jfplay.exe only opens existing video files on drive-letter paths (local or mapped), and on `\\server\share` paths only if you allow them. The player and its arguments come only from your `jfplay.ini`, never from the link.
- The browser asks before any website opens a `jfplay:` link. Only allow your Jellyfin address.

## Tests

The tests never start a player and never touch your installed jfplay. From the project folder:

```powershell
dotnet publish src -c Release -o publish
pwsh -File tests\test-jfplay.ps1    # jfplay.exe, needs PowerShell 7
node tests\test-userscript.mjs      # the userscript, needs Node.js
```

## License

[MIT](LICENSE)
