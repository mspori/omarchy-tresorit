# Live QA checklist: v2 on the real bar

This checklist tests v2 with your real Tresorit account before release. Work
through it top to bottom. Each row says what to do and what should happen.
Write **pass**, **fail** (with a few words) or **skipped** in the last column.

The steps that change your account or Tresorit's memory of folders are at the
end and are optional. An agent helping you asks before every step that changes
something.

Every **fail** becomes a small fix task in the report, not a fix made during
the run.

Shorthand used below:

- **panel**: the Tresorit panel. Open it by clicking the Tresorit icon in the bar.
- **test tresor**: a tresor you create in the Tresorit app just for this test,
  e.g. `QA test`. It should be empty or hold only throwaway files.
- **`<name>`**: the test tresor's name.

## Before you begin

Nothing in B1–B5 changes anything. **B6 is the first step that changes
something.** It swaps the plugin's files, and then you run
`omarchy restart shell` to load them. The shell notices the new files and
reloads the plugin by itself, but it keeps running the code it had already
loaded, so the bar stays on the old version until the restart (and
`omarchy-shell shell reloadPlugins` doesn't help). Going back (F3) needs the
same restart.

Install from the integration worktree
`/home/michaelspori/Work/tresorit-worktrees/_branch-v2-integration`
(branch `v2/integration`), once this task's changes are committed there.
Check the commit the dry run prints before installing.

| # | Do | Should happen | Result |
|---|---|---|---|
| B1 | Read what gets backed up. `tools/dev-install.sh` copies your whole installed plugin folder, `.git` included, to `~/.local/share/mspori.tresorit-dev-backups/mspori.tresorit-<time>-before-dev-install/`. | The script never deletes a backup. It doesn't touch the state folder `~/.local/state/omarchy/mspori.tresorit/` or `shell.json`. | |
| B2 | Optional: back up the state folder yourself: `mkdir -p ~/.local/share/mspori.tresorit-qa-state-backup && cp -a ~/.local/state/omarchy/mspori.tresorit ~/.local/share/mspori.tresorit-qa-state-backup/state-$(date -u +%Y%m%dT%H%M%SZ)` | A copy of `state.json` and the `.migrated-…` backups, kept apart from the plugin backups. v2 writes to `state.json` during the test. | |
| B3 | Dry run: `cd /home/michaelspori/Work/tresorit-worktrees/_branch-v2-integration && tools/dev-install.sh --dry-run "$PWD"` | It prints the worktree, the commit (`v2/integration`), the files it would install and "Dry run: nothing was changed". No "uncommitted changes" warning. | |
| B4 | Know how to get v1's remembered folders back after going back. v1 only reads `sync-paths.json`. Your full v1 file is the **oldest** backup by the stamp in its name, `sync-paths.json.migrated-20261220T062245Z` from the accidental migration on 2026-12-20; it is also the largest. The newer `.migrated-…` files are thin ones v1 re-created afterwards. Find it with `ls -1 ~/.local/state/omarchy/mspori.tresorit/ \| grep '^sync-paths.json.migrated-' \| sort \| head -1`, and compare sizes with `ls -l ~/.local/state/omarchy/mspori.tresorit/sync-paths.json.migrated-*`. | After going back (F3), v1 writes a fresh, thin `sync-paths.json` on its next poll. Copy the oldest backup over it: `cp ~/.local/state/omarchy/mspori.tresorit/sync-paths.json.migrated-20261220T062245Z ~/.local/state/omarchy/mspori.tresorit/sync-paths.json`. You don't need to stop anything first. Then check: in the v1 panel, tresors that aren't syncing offer their old folders again. | |
| B5 | Don't run `omarchy plugin update` while v2 is installed this way. | The plugin's git checkout no longer matches its files, so an update would be confusing. Go back to v1 first. | |
| B6 | **Changes something.** Install: `cd /home/michaelspori/Work/tresorit-worktrees/_branch-v2-integration && tools/dev-install.sh "$PWD"` | First it prints "Backup:" and "Go back:" lines. Copy the "Go back" command somewhere now; it puts v1 back exactly (it backs up v2 first). It ends with "Installed N files from `<commit>` (v2/integration)." and "Next: Run `omarchy restart shell` to load it". Run `omarchy restart shell`. After the restart the bar shows the new pixel Tresorit icon. Before it, the bar still runs v1, and v1's panel may show an error such as "CLI NOT INSTALLED" because its files are gone; that is expected. | |
| B7 | `omarchy plugin validate ~/.config/omarchy/plugins/mspori.tresorit` | No errors. | |

## 1. Upgrade from v1

The v1 state was migrated by accident on 2026-12-20. Since then v1 has kept
running and re-created `sync-paths.json` (v1 writes it again whenever it is
missing). So at install time v2 imports that re-created file and retires it.

| # | Do | Should happen | Result |
|---|---|---|---|
| 1.1 | Open the panel. | Under SYNCED: every tresor that was syncing in v1, each with its folder and "Up to date" (or its progress). | |
| 1.2 | Look at tresors under AVAILABLE that v1 had synced before. | Their line says "Not syncing · `<old folder>`", with a "Forget folder" icon. The switch's tooltip says "Sync to `<old folder>` (Space)": turning it on goes back there with no dialog. | |
| 1.3 | `ls -la ~/.local/state/omarchy/mspori.tresorit/` | `state.json` is there, and there is a NEW `sync-paths.json.migrated-<stamp>` from install time. That is normal: v2 imported the file v1 re-created and kept it as a backup. What matters is 1.1 and 1.2: tresors that were syncing still sync, and remembered folders are still offered. | |

## 2. Bar icon and pause/resume

| # | Do | Should happen | Result |
|---|---|---|---|
| 2.1 | Look at the bar while nothing syncs. Hover the icon. | The plain pixel logo. Tooltip "Tresorit: up to date". | |
| 2.2 | Open the panel. | The header says "Tresorit" with "Up to date" below it, and the switch is on. At the bottom: "Account: `<your email>`" and three buttons: "Open Tresorit", "Sign out", "Unlink device…". In a panel at least about 345 px wide they are equal and in one row; a narrower panel wraps them (first "Open Tresorit" full width with the other two as halves below, then one per line), and no label is cut off. | |
| 2.3 | Turn the header switch off. This pauses syncing for **all** tresors, not just one. | "Pausing sync…", then "Paused". The bar icon shows two bars and is dimmed. Tooltip "Tresorit: paused". | |
| 2.4 | With sync paused, look at the panel body and press ↓ once. | "Tresorit is paused" card ("Your files won't sync. Turn on the switch above to resume.") with no button. The keyboard focus appears on the header switch. The footer is the same as in 2.2: "Open Tresorit" works, "Sign out" and "Unlink device…" are dimmed, the keyboard skips them, and hovering them says "Resume syncing to sign out" / "Resume syncing to unlink this device". | |
| 2.5 | Turn the switch back on. | "Starting sync…", then "Up to date". The icon goes back to plain. "Sign out" and "Unlink device…" work again. | |
| 2.6 | Keep the panel open while you do 2.3–2.5 a second time, quickly. | The switch doesn't flicker or jump back. A second click while it's busy is ignored or shows "Wait for the current change to finish". | |

## 3. One-click sync of a test tresor

Create the test tresor in the Tresorit app first and put 3–5 small files in it
(a few MB in total, so the transfer can be seen).

| # | Do | Should happen | Result |
|---|---|---|---|
| 3.1 | Make sure `~/Tresorit/<name>` doesn't exist yet. Open the panel and press **R**. | The test tresor shows under AVAILABLE, "Not on this device". | |
| 3.2 | Turn on the test tresor's switch. | A dialog "Where should `<name>` sync?" shows the default folder in full (`/home/…/Tresorit/<name>`) and three buttons stacked one per line: "Use default" (on top, selected), "Choose a folder…", "Cancel". A double click on the switch doesn't close it again. | |
| 3.2a | Press "Cancel" (or Esc). Turn the switch on again and choose "Use default". | Cancel changes nothing and the focus is back on the row. "Use default": "~/Tresorit/`<name>` · Starting sync…", then it moves to SYNCED with "~/Tresorit/`<name>`". | |
| 3.2b | Look at the rows. | A synced row has a "Change folder" icon between its name and switch (tooltip "Change folder (C)"). A tresor that isn't on this device has only its switch. | |
| 3.3 | Watch the header and the bar while it downloads. | "Syncing N files" with a progress bar, which disappears when done. The bar icon shows the animated arrows. Tooltip "Tresorit: syncing". | |
| 3.4 | Open the Activity tab while it downloads. | Under SYNCING NOW: the files, each with "downloading" and a percent or size. | |
| 3.5 | When done, look at the Activity tab again. | "Nothing is syncing". Under RECENT: the test files, newest first, with the tresor name and a time. | |
| 3.6 | `ls -ld ~/Tresorit ~/Tresorit/<name>` | Both exist, owned by you, mode `drwx------`. The files are inside. | |
| 3.7 | Copy 3–5 more files into `~/Tresorit/<name>`. | The bar shows syncing, the header says "Syncing N files", Activity shows "uploading", then everything is back to "Up to date". | |

## 4. Open, show in Files, open app

| # | Do | Should happen | Result |
|---|---|---|---|
| 4.1 | Click the synced test tresor's row. | Its folder opens in the default file manager. | |
| 4.2 | Click the name of a tresor that isn't on this device. | Nothing happens (no folder opens, nothing starts syncing). | |
| 4.3 | Activity tab → click a recent file. | The file opens in its default app. | |
| 4.4 | Activity tab → "Show in folder" on a recent file. | Folio opens on the file's folder. | |
| 4.5 | Footer → "Open Tresorit". | The Tresorit app opens. | |

## 5. Merge confirmation

This needs a tresor whose default folder already holds a file. Use a second test
tresor (`<name2>`), or skip and do 8.4 instead.

| # | Do | Should happen | Result |
|---|---|---|---|
| 5.1 | `mkdir -p ~/Tresorit/<name2> && echo hi > ~/Tresorit/<name2>/note.txt`, then turn on `<name2>`'s switch. | Dialog "Sync into a folder that isn't empty?" naming the full folder path, saying files go directly into it and that the 1 item already in it is uploaded too. | |
| 5.2 | Press "Cancel". | Nothing changes. `<name2>` stays under AVAILABLE. `note.txt` is still there. | |
| 5.3 | Turn it on again and press "Sync here". | It syncs into `~/Tresorit/<name2>`. `note.txt` is uploaded and shows in the Tresorit app. | |

## 6. Change folder

| # | Do | Should happen | Result |
|---|---|---|---|
| 6.1 | `mkdir ~/qa-custom-folder`. Click the test tresor's "Change folder" icon. | The panel closes and a Zenity folder chooser titled "Choose the folder for `<name>`'s files" opens. | |
| 6.2 | Pick `~/qa-custom-folder`. | The panel reopens with the dialog "Move the sync folder?". | |
| 6.3 | Press "Move". | "~/qa-custom-folder · Moving…", then the row shows `~/qa-custom-folder`. The files appear there. The old `~/Tresorit/<name>` is still on disk with its files. | |
| 6.4 | Move it back: "Change folder" again and pick `~/Tresorit/<name>`. Press "Move". | The row shows `~/Tresorit/<name>` again. (There is no separate "Use default location" any more.) | |
| 6.5 | Open "Change folder" and close Zenity without picking. | Nothing changes and no error appears. The focus is back on the icon. | |
| 6.6 | Pause Tresorit (header switch) and hover the "Change folder" icon. | It is dimmed, does nothing when clicked, and its tooltip says "Change folder: Tresorit is paused". Resume afterwards. | |

## 7. Keyboard, Tab, Esc, IPC

| # | Do | Should happen | Result |
|---|---|---|---|
| 7.1 | Open the panel and use only the keyboard: ↓/↑ (or j/k), ←/→ (or h/l). | A visible focus moves through the header switch, tabs, every row, each row's icon and switch, and the footer. Nothing is skipped and nothing is a dead end. | |
| 7.2 | After the first key press, look at the bottom of the list. | A quiet line lists the keys for the focused item, e.g. "Space stop syncing · Enter open · C change folder · R refresh". Nothing else moves when it appears. Moving the mouse over the panel hides it. | |
| 7.3 | Press **Enter** on a synced row. Then press it on a tresor that isn't on this device. | The synced row opens its folder. The other does nothing. | |
| 7.4 | Press **Space** on the test tresor's row, then Space again. | Sync stops ("Syncing stopped. Your files stay on this device"), then starts again with no dialog (its folder is remembered). | |
| 7.4a | Press **Space** on a tresor that isn't on this device, then **Esc**. | The "Where should … sync?" dialog opens; Space doesn't answer it, Esc closes it and the focus is back on the row. | |
| 7.4b | On the synced test tresor press **C**; close Zenity. On a "Not syncing · …" row press **F**, then Esc. | C opens the folder chooser; F opens the forget confirmation. **M** and **.** do nothing. | |
| 7.5 | Press **R**. | The panel refreshes without flicker. | |
| 7.6 | Move the focus to the Activity tab and press Enter. Then go back to Tresors. | The tabs switch. The focus stays somewhere sensible. | |
| 7.7 | Press **Tab**. | The shell switches to the next panel, as in other Omarchy panels. | |
| 7.8 | Press **Esc**. | The panel closes. | |
| 7.9 | Open a confirmation dialog (e.g. Change folder → pick a folder) and press Esc. | Only the dialog closes. Nothing changes. | |
| 7.9a | Scroll a long tresor list with the keyboard. | A fade about one row tall shows at an edge whenever there is more past it; the focused row is never under the fade. | |
| 7.10 | `omarchy-shell mspori.tresorit status` | One line matching the header, e.g. "Up to date". | |
| 7.11 | `omarchy-shell mspori.tresorit statusJson` | JSON with `phase`, `status`, `totals` and `tresors`. No email address, no owners. | |
| 7.12 | `omarchy-shell mspori.tresorit toggle`, twice. | The panel opens, then closes. | |

## 8. Optional risky steps

Do these only if you want to. Forget, sign out and unlink show a confirmation
first; stopping sync (8.1) doesn't. None of them deletes files.

| # | Do | Should happen | Result |
|---|---|---|---|
| 8.1 | Test tresor: turn its switch off ("Stop syncing"). | No dialog. It moves to AVAILABLE with "Not syncing · ~/Tresorit/`<name>`". The files stay on disk. | |
| 8.2 | The row's "Forget folder" icon (tooltip "Forget folder (F)"). | Dialog "Forget this tresor's folder?" saying no files are deleted. "Cancel" changes nothing. | |
| 8.3 | Do it again and press "Forget". | The row says "Not on this device". `~/Tresorit/<name>` and its files are still on disk. | |
| 8.4 | (Merge test if 5 was skipped.) Turn the test tresor on again and choose "Use default". | Dialog "Sync into a folder that isn't empty?" because `~/Tresorit/<name>` still has files. "Sync here" syncs into it. | |
| 8.5 | Notification: only if you know a safe way to make one file fail to sync. | A desktop notification "Tresorit can't sync 1 file". Clicking it opens the panel. The bar icon shows `!`. Otherwise mark **not tested**. | |
| 8.6 | Sign out: footer → "Sign out" → confirm. | "Signing out…", then the "Sign in to start syncing" card. The icon shows a lock. Tooltip "Tresorit: signed out". Files stay on disk. | |
| 8.7 | Sign back in: "Sign in with email" (or SSO). | A terminal titled "Tresorit Login" opens. After signing in, the panel shows your tresors again and the synced ones are still synced. | |
| 8.8 | Unlink device: **only if you really want to**. Footer → "Unlink device…" → confirm. | The device is removed from the account. Files stay on disk. You have to sign in and pick tresors again afterwards. | |

## 9. Live-run only: real CLI checks

An agent runs these with you, and you approve each command first. Only
`tools/capture-fixtures.sh` runs read-only commands. Everything else changes the
test tresor only.

| # | Do | Should happen | Result |
|---|---|---|---|
| 9.1 | During 3.3 or 3.7, while files transfer: `tools/capture-fixtures.sh` into a new folder. | Redacted `transfers --files` output with the progress column filled. Compare it with `tests/fixtures/cli/` and adjust `tresorit_helper/transfers.py` if it differs. | |
| 9.2 | During 2.3 (paused): `tools/capture-fixtures.sh` into a new folder. | Redacted output of every read-only command while the daemon is stopped. Compare it with the parsers. | |
| 9.3 | During 8.6 (signed out, only if done): `tools/capture-fixtures.sh` into a new folder. | Redacted signed-out output. Compare it with the parsers. | |
| 9.4 | Test tresor stopped: `tresorit-cli sync --start <name> --path <folder>` | Check that it's accepted even though `sync --help` doesn't list `--path`. Note what it prints (the fake CLI prints nothing). | |
| 9.5 | Test tresor stopped: `tresorit-cli sync --start <name>` with no `--path` | Note what happens: an error, or a folder Tresorit picks itself. | |
| 9.6 | Repeat a stop/start with `-p` and without. | Note whether plain output matches `-p` output for these commands. | |
| 9.7 | For each difference found in 9.4–9.6, write a follow-up task for the fake CLI (`tests/fake_cli/`) and the helper. | | |

## Finish

| # | Do | Should happen | Result |
|---|---|---|---|
| F1 | **The one step that deletes files. Optional.** For each test tresor (`<name>`, and `<name2>` if you used one): first turn its switch off, then press **R** and check that its row is under AVAILABLE. If you also forgot its folder (8.3), the row says "Not on this device". Only then delete `~/Tresorit/<name>` (and `~/Tresorit/<name2>`) by hand. | While a tresor is syncing, deleting its local folder deletes those files in the tresor too. With syncing stopped first, the files stay in Tresorit. | |
| F2 | Remove `~/qa-custom-folder` (from 6.1) once no tresor syncs to it. Delete the test tresor(s) in the Tresorit app if you like. | | |
| F3 | Keep v2 for daily use, or go back with the "Go back" command you copied in B6, then run `omarchy restart shell`. After that, do B4 to get v1's remembered folders back. | The command ends with "Next: Run `omarchy restart shell` to load it". After the restart v1's icon and panel are back. Until then the bar still runs v2, whose panel may show errors because its files are gone. | |
