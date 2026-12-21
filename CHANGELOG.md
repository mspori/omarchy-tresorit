# Changelog

## 2.0.1 (2026-12-21)

### Fixed

- The question before syncing into a folder that isn't empty, and before
  moving a tresor, now holds for the exact folder it described. If that
  folder is replaced or its contents change while the question is open, the
  plugin asks again and never syncs the other folder. Found in the
  marketplace review.

## 2.0.0 (2026-12-21)

A full rewrite of the plugin. It was tested on a real account before release.

### Moving from version 1

The plugin has a new id, `io.github.mspori.tresorit`. The old one was
`mspori.tresorit`. Remove version 1 and add the plugin again:

```bash
omarchy plugin remove mspori.tresorit
omarchy plugin add https://github.com/mspori/omarchy-tresorit.git --enable
```

Your remembered folders are taken over automatically. Settings are not. If the
icon is missing from the bar or the old entry is still there, run:

```bash
omarchy bar put io.github.mspori.tresorit --section right
omarchy plugin disable mspori.tresorit
```

Scripts that call `omarchy-shell mspori.tresorit` need the new id.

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
- More commands for scripts through `omarchy-shell io.github.mspori.tresorit`.

### Changed

- Recent files are listed by when they synced, not by their file date.
- The settings are now the refresh interval, the sync folder, notifications
  and the number of recent files. `fileHistoryLimit` is gone.
- Remembered folders are kept in `state.json` in a folder named after the new
  id. The old id's folder is read once and left as it is.
- The keys changed. `S`, `L` and Delete no longer do anything. See the README.
- The tresor that Tresorit names "Root Tresor" is left out of the list while
  it is not synced, because Tresorit refuses to sync it.

### Removed

- Tresorit Drive is not part of the plugin.

## 1.0.0

The first release.
