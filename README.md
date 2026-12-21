# Tresorit for Omarchy

An unofficial Omarchy plugin for the Tresorit Linux client. It puts Tresorit in
the bar: you see at a glance whether your files are in sync, choose which
tresors sync to this computer, and check what synced last.

This project is not affiliated with or endorsed by Tresorit.

![The Tresors tab and the Activity tab of the panel](preview.png)

## Features

- A bar icon that shows whether Tresorit is up to date, syncing, paused,
  signed out or has a problem.
- A list of all your tresors, each with a switch to sync it to this computer.
- A default sync folder per tresor in `~/Tresorit`, or a folder you choose.
- An Activity tab with the files that are syncing now and the ones that
  synced last.
- Pause and resume all syncing with one switch.
- Sign in from a terminal with email and password or with single sign-on.
- Sign out, unlink this device, or open the Tresorit app from the panel.
- Desktop notifications when files can't sync, your account is restricted or
  you get signed out.
- Mouse, keyboard and script control.

## Requirements

- Omarchy (tested with Omarchy 4.6).
- [Tresorit for Linux](https://tresorit.com/download/linux) with its
  `tresorit-cli`. The plugin looks for it in `PATH` and in Tresorit's default
  install folder, `~/.local/share/tresorit/tresorit-cli`.
- These programs, all included in Omarchy:
  - Python 3 runs the plugin's helper.
  - Zenity shows the folder chooser.
  - `xdg-open` opens folders, files and the download page.
  - `folio`, the file manager, shows a file in its folder.
  - `xdg-terminal-exec` opens the terminal for signing in.
  - `uwsm-app` starts these programs.
  - `omarchy-notification-send` shows the desktop notifications.

Tresorit describes its command line in the
[Linux CLI guide](https://support.tresorit.com/hc/en-us/articles/360009330614-Using-Tresorit-CLI-for-Linux).

## Installation

Install and enable the plugin from GitHub:

```bash
omarchy plugin add https://github.com/mspori/omarchy-tresorit.git --enable
```

Omarchy asks for confirmation because shell plugins run as unsandboxed user
code. Review the code before you enable it.

Update or remove it later with:

```bash
omarchy plugin update io.github.mspori.tresorit
omarchy plugin remove io.github.mspori.tresorit
```

After an update, run `omarchy restart shell` so the shell loads the new code.

Removing the plugin keeps its state folder, so your remembered folders are
still there if you add it again. To delete it too:

```bash
rm -r "${XDG_STATE_HOME:-$HOME/.local/state}/omarchy/io.github.mspori.tresorit"
```

If you used version 1, also delete the folder `mspori.tresorit` next to it.
Otherwise the plugin reads your old folders from there again.

### Moving from version 1

Version 2 has a new plugin id, `io.github.mspori.tresorit`. Version 1 was
`mspori.tresorit`. Don't update version 1. Remove it and add the new one:

```bash
omarchy plugin remove mspori.tresorit
omarchy plugin add https://github.com/mspori/omarchy-tresorit.git --enable
```

- The folders version 1 remembered for your tresors are taken over
  automatically. Tresorit keeps syncing in the meantime.
- Settings are not taken over. Set them again in **Setup › Plugins**.
- If you ran `omarchy plugin update` on version 1 first, the plugin's folder
  keeps its old name and later updates fail. Run the two commands above to
  remove it and add it again.
- The bar stores its widgets by plugin id. If the icon is missing or an entry
  for the old plugin is left, run:

  ```bash
  omarchy bar put io.github.mspori.tresorit --section right
  omarchy plugin disable mspori.tresorit
  ```

## Usage

Left-click the bar icon to open or close the panel. Right-click it to refresh.

### The panel

| Control | Action |
|---|---|
| Header switch | Pause or resume all syncing |
| Tresor switch | Start or stop syncing that tresor |
| Name of a synced tresor | Open its folder |
| Change folder icon | Move a synced tresor to another folder |
| Forget folder icon | Forget the remembered folder of a tresor that stopped syncing |
| File in the Activity tab | Open the file |
| Folder icon next to a file | Show the file in the file manager |
| Open Tresorit | Open the Tresorit app |
| Sign out | Sign out of Tresorit on this computer |
| Unlink device | Remove this computer from your Tresorit account |

The **Tresors** tab lists synced tresors first and the others under Available.
The **Activity** tab lists the files that are syncing now and, under Recent,
the files that synced last.

### Turning on a tresor

When you turn on a tresor that was never synced on this computer, the plugin
asks where it should sync. **Use default** syncs it to a folder named after
the tresor in `~/Tresorit`. **Choose a folder** opens a folder chooser. Pick
the folder the files should go into, not the folder that contains it.

A tresor that synced before remembers its folder. Its switch syncs it to that
folder again in one click.

### Keyboard

| Key | Action |
|---|---|
| Arrow keys | Move through the panel |
| Space | Turn sync on or off for the selected tresor |
| Enter | Open the selected folder or file, or press the selected button |
| `C` | Change the folder of the selected synced tresor |
| `F` | Forget the remembered folder of the selected tresor |
| `R` | Refresh |
| Escape | Close the panel |

Once you use the keyboard, a line above the footer lists the keys for the
selected row.

### Scripts

The plugin answers these calls:

```bash
omarchy-shell io.github.mspori.tresorit toggle        # also: open, close
omarchy-shell io.github.mspori.tresorit refresh
omarchy-shell io.github.mspori.tresorit status        # one line of text
omarchy-shell io.github.mspori.tresorit statusJson    # the full state as JSON
omarchy-shell io.github.mspori.tresorit pause         # also: resume
omarchy-shell io.github.mspori.tresorit startSync <tresor id>
omarchy-shell io.github.mspori.tresorit stopSync <tresor id>
```

`statusJson` lists the tresors with their ids.

## Settings

Change the settings in **Setup › Plugins** or in the plugin's entry in
`~/.config/omarchy/shell.json`.

| Setting | Default | Range | Purpose |
|---|---:|---:|---|
| `refreshIntervalSec` | 30 | 10–3600 | How often Tresorit's status is checked, in seconds |
| `syncRoot` | empty | | Folder that new tresors sync into. Empty means `~/Tresorit` |
| `notifications` | on | | Show desktop notifications |
| `recentFilesLimit` | 25 | 10–100 | How many files the Activity tab lists under Recent |

While the Activity tab is open, the files that are syncing are checked every
two seconds.

## Good to know

### Sync-folder safety

Before the plugin hands a folder to Tresorit, it checks that the folder is
writable and that it is not:

- the filesystem root or your home folder itself;
- inside a mounted Tresorit Drive;
- inside or around the folder of another synced tresor; or
- the folder remembered for another tresor.

If the folder you sync into already has files, the plugin asks first. Tresorit
then merges them and uploads the files that are already there.

Changing the folder of a synced tresor stops the sync and starts it in the new
folder. The plugin does not move or delete the old folder. If the new start
fails, the plugin goes back to the old folder.

Forgetting a folder only removes the plugin's memory of it. It never deletes
files, on this computer or in Tresorit.

### Recent files

Tresorit's command line shows files only while it is transferring them. It
has no history. The plugin builds the Recent list in two ways:

- While the Activity tab is open, it remembers the files it saw transferring
  and lists them as synced once they are done.
- It fills the rest of the list from the synced folders, newest first, by the
  time a file changed or arrived on disk.

### Tresors that are left out

The tresor that Tresorit names "Root Tresor" is not listed while it is not
synced, because Tresorit refuses to sync it to a computer.

Tresorit Drive is not part of the plugin.

## Local data and privacy

The plugin talks only to the `tresorit-cli` installed on your computer. It
makes no network requests of its own. Your password and codes go straight to
Tresorit's command line in a terminal window. The plugin does not see or store
them.

The plugin keeps its own data in one file:

```text
${XDG_STATE_HOME:-~/.local/state}/omarchy/io.github.mspori.tresorit/state.json
```

The folder is private to your user (mode `0700`), and so is the file
(`0600`). It holds, per account:

- the folder remembered for each tresor;
- the names of your tresors;
- the paths of up to 50 files that synced last, with the time they synced;
- the names of up to 200 files that were transferring when last checked.

The account is stored as a SHA-256 hash, not as your email address. The sync
history of a tresor is removed when the tresor stops syncing. All of an
account's history is removed when you sign out, unlink the device or sign in
with another account.

If you used the plugin under its old id, its data is read once, from the folder
`mspori.tresorit` next to the new one. That folder is not changed. You can
delete it once the new plugin shows your folders.

Output from `tresorit-cli` can contain email addresses, tresor names and local
paths. Remove them before you paste it into a bug report.

## Troubleshooting

- **"Tresorit isn't installed":** check that
  `~/.local/share/tresorit/tresorit-cli status` works. If Tresorit is
  installed somewhere else, add its folder to `PATH` or set `TRESORIT_CLI` to
  the full path of `tresorit-cli` before the shell starts.
- **The plugin is missing from the bar:** run `omarchy plugin list`, enable
  it with `omarchy plugin enable io.github.mspori.tresorit --section right`,
  then run `omarchy restart shell`.
- **The panel looks the same after an update:** run `omarchy restart shell`.
- **"Tresorit is paused":** turn on the switch in the header.
- **"Can't reach Tresorit":** choose Start Tresorit or Try again in the panel.
- **A folder is refused:** use a writable folder of its own that is not
  inside another synced tresor's folder and does not contain one.

## Development

`tools/check.sh` runs all tests and checks. `tools/preview-all.sh` renders the
panel in every state without a Tresorit account. `docs/architecture.md`
describes how the plugin is built.

## License

[MIT](LICENSE)

The pixel logo is an unofficial homage to the Tresorit mark.

Tresorit is a trademark of Tresorit. All other trademarks belong to their
respective owners.

## Development disclosure

This plugin was built largely with AI coding agents under human direction,
review and testing: version 2 with Claude Code, version 1 with OpenAI Codex.
