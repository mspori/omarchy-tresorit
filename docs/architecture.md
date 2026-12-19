# Architecture — Tresorit plugin v2

This document describes how v2 of `mspori.tresorit` fits together: the files,
the helper's command line and JSON, the persisted state, the QML service
surface, the panel, translations and the external commands the plugin runs.

The JSON examples and tables in this document are **contracts**. Code on both
sides of an interface is built against them. Change the contract here first,
then the code.

## Overview

The plugin has three layers that talk only through JSON:

```
tresorit-cli  ←→  helper.py + tresorit_helper/  ──JSON──▶  Service.qml  ──▶  ui/*.qml
 (Tresorit)        (Python, stdlib only)                    (state, polling,   (components,
                                                             actions)           PlainText)
```

1. **Python helper** (`helper.py`, `tresorit_helper/`). The only code that runs
   `tresorit-cli`. It parses the CLI's porcelain output, applies the safety
   rules (path policy, confirmations, account scoping, rollback), keeps the
   state file, and prints exactly one JSON object per call.
2. **`Service.qml`**. Runs the helper, holds the latest snapshot, polls,
   applies optimistic overrides while an action runs, asks for confirmations,
   sends notifications and launches external programs. The one exception is
   `ui/FolderPicker.qml`, which runs Zenity itself to pick a custom folder; it
   is the only UI file that runs a process.
3. **UI components** (`Panel.qml`, `ui/`). Render the service's state and call
   its methods. `Model.js` holds the pure display logic (formatting, labels) so
   it can be tested in node. All untrusted text (tresor names, file names,
   account, CLI messages) is rendered as plain text.

`tools/preview/FakeService.qml` implements the same surface as `Service.qml`
from fixture JSON, so the panel can be rendered and checked without Tresorit.

## 1. Repository layout

```
manifest.json
Panel.qml                 entry point: bar button + KeyboardPanel + IPC
Service.qml               state, polling, actions, notifications
Model.js                  pure display logic, node-tested
helper.py                 helper entry point
tresorit_helper/          Python package, stdlib only
  __init__.py
  cli.py                  find + run tresorit-cli, timeouts, error parsing
  errors.py               error catalog: codes -> message keys + English
  protocol.py             JSON envelope + exit codes
  parse.py                porcelain parsers: status, tresors
  transfers.py            porcelain parsers: transfers, transfers --files
  state.py                state file v3, lock, migration
  paths.py                sync-path safety policy
  locations.py            default sync location resolver
  recent.py               recent-files scanner
  snapshot.py             status + activity snapshots
  actions_sync.py         enable/disable/move/forget
  actions_daemon.py       start/stop, drive mount/unmount
  actions_account.py      logout, unlink, interactive login
ui/
  PlainText.qml           Text with textFormat: Text.PlainText
  PixelIcon.qml           crisp bitmap renderer
  icons.js                pixel bitmaps
  TresoritIcon.qml        pixel logo + status overlays
  Cursor.js               keyboard focus model
  PanelContent.qml        whole panel body, renderable without a bar
  StatusHero.qml, SyncProgress.qml
  SetupCard.qml
  TresorList.qml, TresorRow.qml
  TresorActions.qml
  FolderPicker.qml        Zenity folder chooser; the only UI file that runs a process
  ActivityList.qml, ActivityRow.qml
  AccountSection.qml, DriveRow.qml
  BarButton.qml
i18n/en.json              English catalog, the only shipped language
docs/architecture.md      this document
tests/
  helper/test_*.py        Python unittest (package with __init__.py)
  fake_cli/tresorit-cli   scriptable fake CLI
  fixtures/cli/...        redacted real porcelain output
  js/test_*.js            node tests, plain `assert`
  qml/tst_*.qml           QML tests run by tools/run-qml-test.sh
tools/
  check.sh                runs every check
  capture-fixtures.sh     captures CLI fixtures
  run-qml-test.sh         runs QML tests
  lint-text.py            PlainText lint
  lint-i18n.js            catalog/key lint
  preview-panel.sh        offscreen panel screenshots
  preview/FakeService.qml, preview/fixtures/*.json
```

The module → file map above is the one the rebuild tasks were split along.

**Legacy v1 files during the rebuild.** `status.py`, `tests/test_status.py`,
`tests/test_model.js`, the root `TresoritIcon.qml` and the old `Panel.qml` stay
untouched until the new `Panel.qml` replaces them or they are deleted. `Service.qml` and
`Model.js` are rewritten in place; `tests/test_model.js` is deleted together
with the `Model.js` rewrite. The old `Panel.qml` does not work against the new
`Model.js`/`Service.qml` until the new `Panel.qml` lands; that is expected on
the integration branch. `tools/check.sh` lints `ui/`, `Service.qml` and
`Model.js`, and `Panel.qml` only once the new one has landed. It runs the
legacy `tests/test_status.py` until that file is deleted.

## 2. Helper invocation

```
python3 -I <plugin>/helper.py [--sync-root PATH] [--recent-limit N] <command> [args]
```

`-I` keeps the script's directory off `sys.path`, so `helper.py` inserts its own
directory before importing `tresorit_helper`. stdout is always exactly one JSON
object (except `login`, which is interactive). Diagnostics go to stderr.

*Why `-I`:* isolated mode ignores `PYTHON*` environment variables and the
user's site-packages, so nothing outside the plugin can shadow the helper's
modules.

| Command | Args | Purpose |
|---|---|---|
| `status` | | Full snapshot (§4) |
| `activity` | | Fast: active files + totals, target ≤ 500 ms (§5) |
| `recent` | `[--limit N]` | Recently modified files in synced folders (§5) |
| `start` / `stop` | | Start / stop the daemon |
| `sync-enable` | `<id> --account-key K [--path P] [--confirmed]` | Start syncing. Without `--path`: remembered usable folder, else default location |
| `sync-disable` | `<id>` | Stop syncing; local files stay |
| `sync-move` | `<id> --account-key K (--path P \| --default) [--confirmed]` | Move sync to another folder (stop, then start; rollback on failure) |
| `forget` | `<id> --account-key K [--confirmed]` | Forget remembered folder of a stopped tresor |
| `drive-mount` | `[--path P]` | Mount Tresorit Drive (default `~/TresoritDrive`) |
| `drive-unmount` | | |
| `logout` | `[--confirmed]` | Sign out (`tresorit-cli logout`) |
| `unlink` | `--account-key K [--confirmed]` | `tresorit-cli logout --unlink`; synced files stay |
| `login` | `[--method email\|sso]` | Interactive, run inside a terminal |

`--wipe` is never exposed. `--sync-root` defaults to `~/Tresorit`.

*Why `--account-key`:* commands that touch remembered folders or the device
link carry the key of the account the UI was showing. If the signed-in account
has changed since the snapshot, the helper refuses (`plugin.accountChanged`)
instead of acting on another account's tresors.

*Why no `--wipe`:* it deletes local files. The plugin never offers an action
that destroys user data; unlinking keeps synced files on disk.

*Why timeouts:* every CLI call has a timeout from one of two classes: reads
(10 s) and mutating commands (60 s), so a hung daemon can't freeze the panel
and slow operations like starting a sync aren't killed halfway. A timed-out read becomes `unavailable`; a
timed-out mutating command is reported as `indeterminate` (§3), because it may
still have happened, and the next snapshot shows the real outcome.

## 3. Action result envelope

Every command except `status`, `activity`, `recent` and `login` prints:

```json
{
  "schema": 3,
  "ok": true,
  "result": "done",
  "error": null,
  "confirmation": null,
  "data": {}
}
```

- `result`: `done` | `needs-confirmation` | `indeterminate` | `failed`.
- `ok` is `true` only when `result` is `done`; it is `false` for
  `needs-confirmation`, `indeterminate` and `failed`. Consumers branch on
  `result`; `ok` is a convenience.
- `error` (when `failed` or `indeterminate`):
  `{"code": "CLIInvalidTresorId" | "plugin.<name>", "messageKey": "error.…", "message": "English fallback", "detail": "trimmed raw description or empty"}`.
- `confirmation` (when `needs-confirmation`):
  `{"kind": "merge-folder" | "move-folder" | "forget-folder" | "sign-out" | "unlink-device", "tresorId": "", "tresorName": "", "path": "", "entryCount": 0}`.
  The UI shows the dialog and re-runs the same command with `--confirmed`.
- Exit codes: 0 done, 3 needs-confirmation, 4 indeterminate (e.g. timeout of a
  mutating command), 1 failed, 2 usage error. QML trusts the JSON; exit codes
  are for logs and tests.
- Which actions need confirmation: `sync-enable` only when the target folder is
  non-empty and isn't already this tresor's remembered folder; `sync-move`
  always; `forget`, `logout`, `unlink` always. `sync-disable`, `start`, `stop`,
  drive commands never.

*Why confirmations live in the helper:* the helper is the layer that can see
the folder contents and the remembered paths, so it decides when an action is
risky (merging into a non-empty folder, moving data, signing out, unlinking the
device). The UI can't skip the check by accident: without `--confirmed` the
helper stops and returns `needs-confirmation`. Actions that are easy to undo
and lose nothing (pausing, stopping a sync, drive) never ask, to keep the
common path to one click.

## 4. Status snapshot (schema 3)

```json
{
  "schema": 3,
  "ok": true,
  "snapshotValid": true,
  "installed": true,
  "running": true,
  "authenticated": true,
  "phase": "idle",
  "account": "user@example.com",
  "accountKey": "<sha256 of casefolded account>",
  "restrictionState": "",
  "appPath": "/home/u/.local/share/tresorit/tresorit",
  "syncRoot": "/home/u/Tresorit",
  "drive": {"mounted": false, "path": ""},
  "tresors": [
    {
      "id": "Documents",
      "name": "Documents",
      "rawName": "Documents",
      "owner": "user@example.com",
      "synced": true,
      "syncPath": "/home/u/Tresorit/Documents",
      "linkedPath": "/home/u/Tresorit/Documents",
      "linkedPathUsable": true,
      "defaultPath": "/home/u/Tresorit/Documents",
      "usesDefaultPath": true,
      "transfer": {"status": "idle", "filesLeft": 0, "errors": 0},
      "canEnable": false,
      "canDisable": true,
      "canMove": true,
      "canForget": false
    }
  ],
  "totals": {"filesLeft": 0, "errors": 0, "syncedCount": 1, "tresorCount": 1},
  "activeFiles": [],
  "error": null
}
```

- `phase` precedence (first match wins): `notInstalled` → `unavailable` (CLI
  failed or output unparseable) → `stopped` → `signedOut` → `restricted`
  (restriction state not empty/Normal) → `error` (totals.errors > 0) →
  `syncing` (filesLeft > 0 or any synced tresor's transfer status is not idle)
  → `idle`.
- `snapshotValid: false` means "keep the previous snapshot, show `error`".
- `status` doesn't include file rows unless cheap. Active files come from
  `activity`.
- Unknown/empty CLI values (`-`) become `""`.

## 5. Activity and recent

`activity`:
```json
{"schema": 3, "ok": true,
 "totals": {"filesLeft": 3, "errors": 0},
 "activeFiles": [{"key": "<sha256(tresorId\\0fileName)>", "tresorId": "", "tresorName": "",
   "fileName": "", "status": "uploading", "progress": 0.42, "localPath": "", "canOpen": false}],
 "error": null}
```
`progress` is 0..1, or `null` when the CLI gives none.

`recent`:
```json
{"schema": 3, "ok": true,
 "recentFiles": [{"key": "", "tresorId": "", "tresorName": "", "name": "report.pdf",
   "folder": "Reports/2026", "path": "/abs/path/report.pdf", "modifiedTs": 1766150000, "sizeBytes": 1234}],
 "error": null}
```
"Recent" is based on file modification time inside synced tresor folders,
replacing v1's guessed history. Nothing about it is persisted.

`activity` is the cheap call the service polls while the Activity tab is
visible; it avoids the slow `tresors` call by mapping transfers to tresors
through the state file's `tresorCache` (§8).

## 6. Error codes

CLI errors arrive on stdout with exit code 1:
```
Error code:	CLIInvalidTresorId
Description:	The specified Tresor doesn't exist
Trace:	-
```
Known CLI codes, from the binary: CLIAdminModeNotAllowed, CLIAlreadyLoggedIn,
CLIAlreadySynced, CLIAmbiguousTresorId, CLIBadPasswordOrEmail,
CLICantSyncTresor, CLIDaemonNotRunning, CLIFileAlreadyExists,
CLIForbiddenByPolicy, CLIInvalidDriveMountPath, CLIInvalidSyncPath,
CLIInvalidTresorId, CLIInvalidTwoFactor, CLIModalNotification,
CLINotInAdminMode, CLINotLoggedIn (confirmed),
CLIRegistrationRequired, CLISsoEmailChanged, CLISsoUnavailable,
CLITargetUserIsAlreadyTresorMember,
CLITargetUserIsAlreadyTresorMemberInWrongState, CLITooManyDevices, CLITresorNotSynced,
CLIUserRestricted, CLIVersionMismatch.

Unverified formats (from the fixture capture): the `stopped`/`signed-out` status output, the
`transfers --files` progress column, and the duplicate-id format are assumed
in the fixtures; parsers must be lenient there. `tresorit-cli --help` exits 1.

Message keys: `error.cli.<lowerCamel without CLI prefix>`, e.g.
`error.cli.invalidTresorId`. Plugin-side codes: `plugin.<name>` with key
`error.plugin.<name>` (e.g. `plugin.timeout`, `plugin.notInstalled`,
`plugin.accountChanged`, `plugin.pathNotWritable`). Unknown CLI codes map to
`error.cli.unknown` with the code in `detail`. Every key the helper can emit
must exist in `i18n/en.json`; `tools/lint-i18n.js` enforces it via the list
exported by `python3 -I helper.py --list-message-keys`.

*Why message keys:* the UI shows a translated message from the key and falls
back to the English `message`. The raw CLI text only appears in `detail`,
trimmed and rendered as plain text.

## 7. Settings (manifest `barWidget.schema`)

| Key | Type | Default | Notes |
|---|---|---|---|
| `refreshIntervalSec` | integer 10–3600 step 5 | 30 | General polling |
| `syncRoot` | path | `""` (= `~/Tresorit`) | Default parent folder for new syncs |
| `notifications` | boolean | true | Desktop notifications |
| `recentFilesLimit` | integer 10–100 step 5 | 25 | Recent files shown |

v1's `fileHistoryLimit` is dropped and ignored if present.

## 8. State file v3

`${XDG_STATE_HOME:-~/.local/state}/omarchy/mspori.tresorit/state.json`, dir
0700, file 0600, atomic write + `fcntl` lock (`state.lock`).

```json
{"version": 3, "accounts": {"<accountKey>": {"syncPaths": {"<tresorId>": "/abs/path"}, "tresorCache": {"rows": [], "savedAt": "…Z"}}}}
```
Migration: read v1/v2 `sync-paths.json` (also from the legacy plugin id dir
`michaelspori.tresorit`), keep `syncPaths`, drop `activeFiles`/`completedFiles`,
write v3, then delete the old `sync-paths.json` and its `.lock`.
`tresorCache.rows` items are `{"id", "name", "rawName", "syncPath"}` (a subset of
the §4 tresor rows). `tresorCache` lets `activity` map transfers to tresors
without the slow `tresors` call.

*Why the permissions, lock and atomic write:* the file holds local paths and is
keyed by account, so it is private to the user. Several helper processes can
run at once (for example a terminal login next to the panel, or a second
shell instance), so writes are serialised by the lock and
replace the file atomically; a crash never leaves a half-written file.

*Why per-account:* remembered folders belong to one account. Signing in with
another account must never reuse or overwrite them.

## 9. Default sync location

- Root: `syncRoot` setting (expanded, absolute) or `~/Tresorit`. Created with
  0700 when missing. The root itself must pass the path policy: not `/`, not
  `$HOME`, not inside Drive, not inside any synced tresor folder. It may
  contain tresor folders that live in it (the default layout), but not a
  tresor synced to a custom location that happens to lie inside it.
- Folder name from the tresor display name: trim whitespace; replace `/` and
  control characters with `-`; strip leading dots; empty → `Tresor`; truncate
  to 200 UTF-8 bytes on a character boundary; `.`/`..` → `Tresor`.
- Display name shared by several tresors → append ` (<id>)`.
- Name already used by another tresor's synced or remembered folder → append
  ` 2`, ` 3`, …
- The folder is created (0700) at enable time if missing. If it exists and is
  non-empty and isn't this tresor's remembered folder → `needs-confirmation`
  `merge-folder` with `entryCount`.
- Previously linked folder that's still usable wins over the default.

*Why the path policy:* tresor names are chosen by other people and synced
folders are written by the daemon. Syncing into `/`, `$HOME`, the Drive mount,
or a folder that overlaps another synced tresor could mix or overwrite
unrelated files. The policy (`tresorit_helper/paths.py`) applies to every
path, default or custom, and name sanitising keeps a hostile name from escaping
the root (`/`, `..`, hidden files, control characters).

## 10. Service interface (QML)

`Service.qml` is instantiated once in `Panel.qml` (id `tresorit`). UI
components receive it as `property var service`. `tools/preview/FakeService.qml`
implements the same surface from fixture JSON.

Do not name a property `state`, as it collides with QML Item's own `state`.

```
// inputs
property var settings
property bool panelOpen
property bool activityVisible

// state (read-only for the UI)
phase: string               // §4 phases, with optimistic overrides applied
installed, running, authenticated: bool
account: string
restrictionState: string
syncRoot: string
tresors: var                // snapshot rows + row.pending: "" | "enabling" | "disabling" | "moving" | "forgetting"
totals: var                 // {filesLeft, errors, syncedCount, tresorCount}
progress: real              // 0..1 while syncing, -1 unknown
activeFiles: var
recentFiles: var
drive: var                  // {mounted, path, pending: bool}
busy: bool
refreshing: bool
lastError: var              // null | {messageKey, message, detail}
notice: var                 // null | {messageKey, message}; auto-clears after ~2.5 s
pendingConfirmation: var    // null | envelope.confirmation + {action}

// methods
refresh()
toggleDaemon(), startDaemon(), stopDaemon()
enableSync(tresorId, path?)  // path optional: custom folder; omitted = remembered/default
disableSync(tresorId)
moveSync(tresorId, path)
useDefaultLocation(tresorId)
forgetFolder(tresorId)
confirmPending(), cancelPending()
mountDrive(), unmountDrive(), openDrive()
signIn(method)              // "email" | "sso"; starts the daemon first if needed
signOut(), unlinkDevice()
openTresor(tresorId)        // xdg-open the folder
showTresorInFiles(tresorId) // uwsm-app -- folio <folder>
openFile(row), showFileInFiles(row)
openApp()                   // launch Tresorit GUI (snapshot appPath)
clearError()
```

## 11. Phases → UI

| phase | Bar icon status | Colour | Hero meta (en) |
|---|---|---|---|
| notInstalled | `missing` | dim | Not installed |
| unavailable | `attention` | urgent | Can't reach Tresorit |
| stopped | `paused` | dim | Paused |
| signedOut | `signedOut` | dim | Signed out |
| restricted | `attention` | urgent | (restriction text) |
| error | `attention` | urgent | N files can't sync |
| syncing | `syncing` | foreground | Syncing N files |
| idle | `idle` | foreground | Up to date |

`TresoritIcon` takes `status` (not `state`) with these six values. Overlays sit
in the bottom-right corner of the pixel logo: syncing = two-frame arrows
(animated; static when `Style.duration(…) === 0`), paused = two bars,
signedOut = small lock, attention = `!`, missing = `?`.

The logo is pixel art in a single theme colour; `idle` has no overlay.

## 12. Panel layout and keys

```
┌──────────────────────────────────────┐
│ [logo] Tresorit                 (⏻)  │ hero: title, meta, pause/resume switch
│        Syncing 12 files · 2 errors   │
│ ▓▓▓▓▓▓▓▓▓░░░░░░░                     │ progress (only while syncing)
│ [ Tresors ]  [ Activity ]            │ tabs (only when signed in)
├──────────────────────────────────────┤
│ SYNCED                               │
│ ▣ Documents                [⋯] (on)  │ meta: "~/Tresorit/Documents · Up to date"
│   ↳ Open · Show in Files · Change location… · Use default · Forget
│ AVAILABLE                            │
│ ▢ Archive                       (off)│ meta: "Not on this device"
├──────────────────────────────────────┤
│ user@example.com   Drive (off)  Open app  Sign out │
└──────────────────────────────────────┘
```

- Turning a row switch on = `enableSync` (default location, one click).
- Row click/Enter: synced or usable linked → open folder; otherwise enable sync.
- Space: toggle the row switch. `.` or `M`: expand/collapse the row's actions.
  `R`: refresh. Tab: shell panel switching. Esc: collapse actions, else close.
- Confirmations use `ConfirmDialog` inside the panel (pattern:
  `$OMARCHY_PATH/shell/plugins/agents/Panel.qml` around `deleteConfirm`).
  Zenity is only used to pick a custom folder.

*Why PlainText everywhere:* tresor names, owners, file names and CLI messages
come from other people or from the CLI. Rendered as rich text they could inject
markup or links into the panel. Every plugin text goes through
`ui/PlainText.qml` (or `textFormat: Text.PlainText`), and `tools/lint-text.py`
fails the check when a `Text` doesn't.

## 13. i18n keys

Flat keys, namespaces: `phase.*`, `hero.*`, `tabs.*`, `tresor.*`, `activity.*`,
`setup.*`, `account.*`, `drive.*`, `confirm.*`, `notify.*`, `tooltip.*`,
`action.*`, `error.cli.*`, `error.plugin.*`, `time.*`. Plurals are objects with
`one`/`other`. Use `%1` placeholders filled with `.arg()`. Never concatenate
translated fragments. Numbers go through `Commons.I18n.formatNumber`, dates
through `Qt.locale(Commons.I18n.formatLocale)`.

Strings are looked up with `strings.t(...)` / `strings.tn(...)` from
`Commons.Translations { directory: Qt.resolvedUrl(...) + "i18n" }`. Only
`i18n/en.json` ships, but every user-visible string is a key so other
languages can be added without code changes. `tools/lint-i18n.js` checks that
used keys and catalog keys match.

## 14. External commands the plugin runs

| Purpose | Command |
|---|---|
| Open folder/file | `uwsm-app -- xdg-open <path>` |
| Show in file manager | `uwsm-app -- folio <path>` |
| Terminal login | `uwsm-app -- xdg-terminal-exec --app-id=org.omarchy.terminal "--title=Tresorit Login" --hold -- python3 -I <plugin>/helper.py login --method <m>` |
| Custom folder picker | `zenity --file-selection --directory --title=… --filename=<start>/` |
| Notification | `omarchy-notification-send -g <glyph> [-u critical] <headline> [description] [--exec omarchy-shell mspori.tresorit open]` |
| Tresorit app | `uwsm-app -- <appPath>` |

All commands are started as argument lists, never through a shell; quotes in
this table only mark one argument (`--title=Tresorit Login` is a single item).

*Why argument lists:* paths, tresor names and file names come from other
people, and must never be interpreted as shell syntax.

Runtime dependencies: `tresorit-cli` (from the Tresorit Linux client, run only
by the helper), `python3`, `zenity`, `xdg-open`, `folio`, `uwsm-app`,
`xdg-terminal-exec`, `omarchy-notification-send`, and `omarchy-shell` (run by
the notification's open action). Nothing else.
