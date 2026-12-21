# Changelog

## 2.0.0 (2026-12-21)

A full rewrite of the plugin. It was tested on a real account before release.

### New

- A new panel with two tabs. Tresors lists every tresor with a switch.
  Activity shows what is syncing now and what synced last.
- A new tresor asks where it should sync. The default is a folder named after
  the tresor in `~/Tresorit`, or you choose a folder yourself.
- Icons on the rows: change the folder of a synced tresor, or forget the
  remembered folder of one that stopped syncing. A click on a synced tresor's
  name opens its folder.
- A paused state. The switch in the header pauses and resumes Tresorit.
- Account actions in the footer: open the Tresorit app, sign out and unlink
  this device.
- Desktop notifications when files can't sync, the account is restricted or
  you get signed out.
- One key per action, with a hint line that shows the keys for the focused
  row.
- A pixel version of the Tresorit logo in the bar, with marks for syncing,
  paused, signed out and problems.
- More commands for scripts through `omarchy-shell mspori.tresorit`.

### Changed

- Recent files are listed by when they synced, not by their file date.
- The settings are now the refresh interval, the sync folder, notifications
  and the number of recent files. `fileHistoryLimit` is gone.
- Remembered folders are kept in `state.json`. The v1 file `sync-paths.json`
  is read once and kept as a backup next to it.
- The keys changed. `S`, `L` and Delete no longer do anything. See the README.
- The tresor that Tresorit names "Root Tresor" is left out of the list while
  it is not synced, because Tresorit refuses to sync it.

### Removed

- Tresorit Drive is not part of the plugin.

## 1.0.0

The first release.
