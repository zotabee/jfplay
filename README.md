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

- Windows 11 x64 (or a Windows 10 edition still supported by .NET 11), with the Jellyfin server installed on the same PC, on Windows itself (not in Docker or WSL): jfplay opens the exact file path the server reports.
- A browser with [Violentmonkey](https://violentmonkey.github.io/) (tested with LibreWolf).
- A player: MPC-HC, mpv.net, mpc-qt, or any player with a command line.

## Install

1. Download one zip from the [latest release](https://github.com/zotabee/jfplay/releases/latest):
   - `jfplay-<version>-win-x64-self-contained.zip` needs nothing extra (built with Native AOT).
   - `jfplay-<version>-win-x64.zip` is not self-contained: it is smaller, but needs the [.NET 11 runtime](https://dotnet.microsoft.com/download/dotnet/11.0/runtime) or newer (`winget install Microsoft.DotNet.Runtime.11`).

   Extract it: right-click > **Extract All**.
2. Open PowerShell 7 in the extracted folder (for example in Windows Terminal) and run:
   ```powershell
   pwsh -ExecutionPolicy Bypass -File .\install.ps1
   ```
   Windows blocks scripts that come from the internet; `-ExecutionPolicy Bypass` lifts that for this one run only. The built-in Windows PowerShell works too: write `powershell` instead of `pwsh`. The script copies jfplay.exe and `jfplay.ini` to `%LOCALAPPDATA%\Programs\jfplay` and registers `jfplay:` links for your Windows user (no admin rights needed).
3. Open [jfplay.user.js](https://raw.githubusercontent.com/zotabee/jfplay/main/jfplay.user.js) with Violentmonkey installed and click **Install**. Violentmonkey then keeps the script up to date. If Jellyfin is not at `http://localhost:8096`, add your address in the script's settings in Violentmonkey as a match rule ending in `/web/*`, for example `http://192.168.1.10:8096/web/*`.
4. Reload Jellyfin and press Play. The first time, the browser asks whether Jellyfin may open jfplay links: tick **Always allow** and click **Open link**.

To build jfplay.exe yourself instead, run the same command in a clone of this repository (`git clone https://github.com/zotabee/jfplay`). It needs the [.NET 11 SDK](https://dotnet.microsoft.com/download/dotnet/11.0) (`winget install Microsoft.DotNet.SDK.11`) and builds the jfplay.exe that is not self-contained.

To check that a zip (or the jfplay.exe in it) was built by this repository's GitHub workflow, run `gh attestation verify <zip> -R zotabee/jfplay` (needs the [GitHub CLI](https://cli.github.com/)); add `--source-ref refs/tags/v<version>` to also check the version. To check only that the download is complete, compare `(Get-FileHash <zip>).Hash` with the release's `SHA256SUMS.txt`.

## Update

Violentmonkey updates the userscript by itself. For jfplay.exe, download the new zip (or `git pull`) and run the install command again; your settings in `jfplay.ini` are kept.

**Upgrading from 1.0:** `install.ps1` keeps your `jfplay.ini`, so it still has `/new` (a new MPC-HC window for each video). For one window, where a new video replaces the one playing, remove `/new` from the `args` line in the `[MPC-HC]` section.

## Settings

Edit `%LOCALAPPDATA%\Programs\jfplay\jfplay.ini`. Changes apply at the next Play. Comments go on their own line, starting with `;`.

```ini
; the name of one of the [sections] below
player = MPC-HC
; close the player when the video ends
close_at_end = yes

[MPC-HC]
path  = %ProgramFiles%\MPC-HC\mpc-hc64.exe
args  = "{file}" /play /fullscreen /start {startms} {close}
close = /close
```

- `{file}` is the video, `{start}` / `{startms}` the start position in seconds / milliseconds, `{close}` the section's `close` line when `close_at_end = yes`.
- To add another player, add a section with its `path` and `args` (write `"{file}"` with the double quotes, since file names contain spaces), then put its name in `player =`.
- `allow_network_paths = yes` allows videos on `\\server\share` paths. Mapped drive letters (`Z:\`) always work.
- A misspelled or misplaced setting name stops Play with a message that names the line; a wrong value (yes/no, player name, player path) stops it with a message that names the setting. Everything after `=` is the value, so a `;` comment at the end of a line would be passed to the player.

The switches in the default file were checked against MPC-HC 2.8.6, mpv.net 7.1.2 and mpc-qt 26.07:

| Player | Notes |
|---|---|
| MPC-HC | With MPC-HC's default "Use the same player for each media file" (Options > Player > General), a new video goes to the MPC-HC window that is already open and replaces the one playing. With "Open a new player for each media file played", or with `/new` added to `args`, each video gets its own window. `/fullscreen` only works when no MPC-HC window is open yet: a window in fullscreen stays fullscreen, but if you left fullscreen, the next video plays in a window. "Launch files in fullscreen" (Options > Playback > Fullscreen) forces fullscreen for every file MPC-HC opens. `/close` only works together with `/play`. Once an MPC-HC window has received `/close`, it also closes at the end of every later video until you close that window, even with `close_at_end = no`. If "Remember file position" is on in MPC-HC, it wins over `/start 0`. |
| mpv.net | `--process-instance=multi` is needed. Without it, mpv.net drops every option when one of its windows is already open. `--autocreate-playlist=no` stops it from playing the rest of the folder. `--resume-playback=no` makes Jellyfin's start position win over mpv.net's own "watch later" position. |
| mpc-qt | Has no command-line switches for fullscreen, start position or closing. Use its own options: "Launch files in fullscreen", "Remember file position", "After playback: Exit". Jellyfin's resume point does not reach mpc-qt; "Remember file position" uses mpc-qt's own history, also when you choose Play from the beginning. |

## Play from your phone

You can cast from the Jellyfin phone app to the browser on your PC, and the video opens in your player there. Tested with the Jellyfin Android app and LibreWolf.

- In the Jellyfin app on your phone, tap the cast icon, pick the browser session (for example "Firefox - Jellyfin Web"), then press Play.
- The Jellyfin page must stay open in the browser. A background tab or a minimized browser window is fine; the player may open about a second later.
- Display mirroring: the browser tab follows the phone, so each movie or episode page you open on the phone also opens in the tab. You can switch this off in the phone's cast menu.
- Play, Resume and Play from the beginning open the player. "Play next" and "Add to queue" do not queue anything: they start that item right away, from the beginning.
- The phone's pause, stop, seek and volume buttons do nothing, and the phone shows nothing playing. Control playback in the player itself, or with an MPC-HC remote app: turn on Options > Player > Web Interface in MPC-HC, and use it only on a trusted home network.
- With `close_at_end = yes`, the player closes at the end of the video. The next episode does not start by itself.
- With two Jellyfin tabs open, only one of them opens the player.

## Limitations

- **Stacked movies** (`part1` / `part2` files): Play opens part 1. Open the next part from the "Additional Parts" row on the movie's page.
- **Audio and subtitle choices** made on the item's page are not passed on; the player uses its own language settings.
- **Cinema mode intros**: if you install an intro plugin, turn Cinema mode off (Settings > Playback), or only the intro opens.
- **SyncPlay** groups do not work with jfplay; turn the script off for SyncPlay.

## Turn it off

Disable the script in Violentmonkey and reload Jellyfin: Play uses the browser again.

## Uninstall

In the extracted folder (or your clone), run `pwsh -ExecutionPolicy Bypass -File .\uninstall.ps1` (add `-KeepSettings` to keep `jfplay.ini`; `powershell` works too), then remove the script from Violentmonkey. To also clear the browser's "Always allow", open Jellyfin, click the icon left of the address and remove the "Open applications" permission.

## Security

- The `jfplay:` link carries no password or access token, only the file path and the start position.
- jfplay.exe only opens existing video files on drive-letter paths (local or mapped), and on `\\server\share` paths only if you allow them. The player and its arguments come only from your `jfplay.ini`, never from the link.
- The browser asks before any website opens a `jfplay:` link. Only allow your Jellyfin address.
- `install.ps1` removes Windows' "downloaded from the internet" mark from the installed jfplay.exe only, as installers do, so Windows does not show a security prompt when a `jfplay:` link starts it.
- jfplay.exe is not code-signed. If Smart App Control is on, Windows may block it.

## Tests

The tests never start a player and never touch your installed jfplay. In a clone of this repository, with the .NET 11 SDK installed:

```powershell
dotnet publish src -c Release -o publish
pwsh -File tests\test-jfplay.ps1    # jfplay.exe, needs PowerShell 7
node tests\test-userscript.mjs      # the userscript, needs Node.js
```

## License

[MIT](LICENSE)
