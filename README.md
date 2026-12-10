# Donitor

Donitor tracks foreground app time on Windows. It listens for foreground changes
and pauses tracking after five minutes without keyboard or mouse input.
Reports cover the last seven days, with chart totals split at local midnight.

The Native SDK CLI builds the Zig application and its `src/app.native` view.
Donitor uses the SQLite library included with Windows. The database is stored
at `%LOCALAPPDATA%\donitor\donitor.db`.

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
