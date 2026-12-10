# Donitor

Donitor tracks foreground app time on Windows. It listens for foreground changes
and pauses tracking after five minutes without keyboard or mouse input.
Reports cover the last seven days, with chart totals split at local midnight.

The Native SDK CLI builds the Zig application and its `src/app.native` view.
Donitor uses the SQLite library included with Windows. The database is stored
at `%LOCALAPPDATA%\donitor\donitor.db`.

## Browser activity

1. In Chrome, Edge, or Brave, open the browser's Extensions page, enable
   Developer mode, and load `extensions/chrome` as an unpacked extension.
   In Firefox, open `about:debugging#/runtime/this-firefox`, choose
   **Load Temporary Add-on**, and select `extensions/firefox/manifest.json`.
   Firefox removes temporary installations when it restarts.
2. Open the **Donitor** extension popup and copy in the receiver port and
   pairing token shown in Donitor. The receiver defaults to port 43127 and
   uses a free Windows-assigned port if that port is taken. Update the popup
   if Donitor shows a different port.
3. Focus an ordinary browser window and switch or navigate its active tab.
   Donitor stores HTTP and HTTPS URLs in the local `browser_events` table,
   linked to foreground app sessions by `session_id`. Repeated reports of
   the same URL within a session are deduplicated. Private windows are excluded.

The receiver uses IPv4 loopback only. It stops listening when there is no
active foreground browser session and checks the pairing token, Windows TCP
connection owner, and current foreground executable before it saves each URL.

## Commands

```sh
native dev     # build and run the app with hot reload
native test    # run the app's test suite
native build   # produce a ReleaseFast binary in zig-out/bin/
native check   # validate src/*.native markup and app.zon
```

## Hot reload

`src/app.native` is watched while `native dev` runs: edit it and the
window updates within ~2s without losing model state. Parse failures
keep the last good view.

The release build uses the Windows GUI subsystem. Debug builds retain a console
for diagnostics.
