# Fake `tresorit-cli`

`tresorit-cli` here is a stdlib-only Python stand-in for the real client.
Tests use it to run every command, mutating ones and failures included,
without touching a real account. Never point it at real data.

```python
from tests.fake_cli.fake import FakeCli

fake = FakeCli(tmpdir, "syncing")          # copies scenarios/syncing.json
subprocess.run([... helper ...], env=fake.env)
fake.calls()    # [["-p", "status"], ["sync", "--stop", "Photos"], ...]
fake.state()    # state after the run
fake.fail("sync --start Documents", "CLICantSyncTresor", times=1)
fake.delay("sync --start *", 7.5)          # sleeps before running
fake.delay("stop", 7.5, after=True)        # runs, prints, then sleeps
fake.delay("stop", 30, ignore_term=True)   # only SIGKILL stops it
fake.fail(["sync", "--start", "Foo [1]"], "CLIForbiddenByPolicy")  # literal argv key
fake.respond("status", "Tresorit daemon:\tstarting\n...")  # raw output, exit 0
fake.drive_needs_fuse()                    # drive --mount fails like the real CLI without FUSE 2
fake.materialize_sync_paths()              # scenario folders -> real folders in tmpdir
fake.run("-p", "status")                   # run the fake directly
with fake.edit() as state: ...             # locked read-modify-write
```

## Sandbox

`tmpdir` is the sandbox. `FakeCli` lays it out as `tmpdir/home` (HOME) and
`tmpdir/fake-cli` (state file, its lock, call log). `fake.env` is a copy of
`os.environ` (or `base_env`) with:

| variable | value |
|---|---|
| `HOME` | `tmpdir/home` |
| `XDG_CONFIG_HOME`, `XDG_DATA_HOME`, `XDG_STATE_HOME`, `XDG_CACHE_HOME` | `.config`, `.local/share`, `.local/state`, `.cache` under that HOME (created) |
| `PATH` | without folders that contain a `tresorit-cli` or have a path component containing `tresorit` |
| `TRESORIT_CLI` | path of the fake (the helper's `find_cli` honours it) |
| `FAKE_TRESORIT_ROOT` | `tmpdir` (required by the fake) |
| `FAKE_TRESORIT_STATE` | the state file (required) |
| `FAKE_TRESORIT_LOG` | optional; one JSON line per call: `{"argv", "ts", "pid"}` |
| `TRESORIT_PROC_ROOT` | `tmpdir/proc`: the fake's process list, read by the helper instead of `/proc` |

HOME and the XDG folders are always re-pointed, whatever `base_env` holds.
`XDG_RUNTIME_DIR`, `WAYLAND_DISPLAY`, `HYPRLAND_INSTANCE_SIGNATURE` and
`DISPLAY` are removed, and `DBUS_SESSION_BUS_ADDRESS` is `disabled:`, so a
child can't reach the real desktop session. `overrides={...}` is applied
last, to re-point a variable on purpose. `FakeCli(tmpdir)` raises
`ValueError` when `tmpdir` is `/`, the real home folder or a parent of it.

**Service and helper tests must stub the desktop commands** (`xdg-open`,
`uwsm-app`, `omarchy-notification-send`, also `folio`, `zenity`,
`xdg-terminal-exec` where they apply). Otherwise a test opens real windows
or sends real notifications:

```python
stubs = fake.stub_commands(["xdg-open", "uwsm-app", "omarchy-notification-send"])
subprocess.run([...], env=fake.env)        # take fake.env after stub_commands
stubs.calls()   # [{"command": "uwsm-app", "argv": ["--", "xdg-open", "/..."]}, ...]
```

Each stub records its argv in `tmpdir/stubs/calls.jsonl` and exits 0. The
stub folder goes first on `fake.env["PATH"]`.

The fake itself refuses, with exit 2 and `fake tresorit-cli: REFUSED: …` on
stderr, before touching anything:
- a missing or relative `FAKE_TRESORIT_ROOT`, `/`, or a root that contains
  the real home folder;
- a state file or call log outside the root;
- a `sync --path` or `drive --mount` path (after resolving symlinks) outside
  the root, or the root itself;
- a state file, state lock or call log that is a symlink. They are opened
  with `O_NOFOLLOW`, and the state path is checked again after any delay,
  right before it is opened.

Scenario paths like `/home/u/Tresorit/Documents` are only strings until
`fake.materialize_sync_paths()` moves them to `tmpdir/home/Tresorit/...`
(other roots go to `tmpdir/sync/<n>-<name>`, numbered so equal names stay
apart) and creates the folders. It moves the Drive path the same way.
Recent-files tests need this. Every target is normalised and symlink-resolved
and must lie strictly inside `tmpdir`. A path like `/home/u/../../x` raises
`ValueError`, and then nothing is created or changed.

A missing or malformed state file also exits 2 with a clear message (no
traceback, no stray `.lock`), so it can't be mistaken for a CLI error.

## Scenarios

`scenarios/<name>.json` are starting states, one per folder in
`tests/fixtures/cli/` (`error-codes` and `drive-errors` excepted; use `fail()`
or `drive_needs_fuse()` for those). For each
one, `-p status`, `-p tresors`, `-p transfers` and `-p transfers --files`
print the fixture's stdout byte for byte with the same exit code.
`test_fake_cli.py` checks this. `live` also covers the `--tresor` variants,
`logging --status` and `proxy --status`.

### Process list (`tmpdir/proc`)

The real CLI prints `Tresorit daemon: unreachable` both while paused and
while the daemon is starting or hung; the helper tells them apart by looking
for a `tresorit-daemon` process. After every call, and on every state change
through `FakeCli`, the fake lays out `tmpdir/proc` like `/proc`: `uptime`, a
`tresorit` app process (pid 4241, which must never count; each process has
`comm`, `cmdline`, `stat` and a `status` with this user's `Uid:`) and, while
`running` is true, a `tresorit-daemon` process (pid 4242) whose start time
is `daemonStartedAt` (unix time; `start` sets it, default an hour ago).

`stopped` and `signed-out` hold the small default tresor set (Documents,
Photos, Shared Projects). The CLI hides it in those states, but `start` or
`login` brings it back.

## State format

```jsonc
{
  "running": true,
  "account": "user@example.com",          // null = signed out
  "restriction": "Normal",
  "drive": "",                            // Drive mount path, "" = not mounted
  "reachable": false,                     // optional: process runs, status says unreachable
  "daemonStartedAt": 1766150000.0,        // optional: daemon start (unix time) for tmpdir/proc
  "tresorsLoaded": 2,                     // optional: `tresors` lists only the first N
  "tresors": [
    {"name": "Projects", "id": "id1",     // id optional, defaults to name
     "syncPath": "/home/u/Tresorit/Projects (id1)",   // null = not synced
     "owner": "user@example.com",
     "transfer": {"status": "idle", "filesLeft": 0, "errors": 0}}
  ],
  "activeFiles": [{"tresor": "<id>", "file": "a/b.pdf", "status": "uploading", "progress": "42%"}],
  "logging": {"sendLogs": true, "collectMetrics": true},
  "proxy": {"useSystemProxy": true, "type": "", "host": "", "port": "", "username": "", "passwordSet": null},
  "login": {"email": "...", "password": "...", "totp": "123456", "ssoAccount": "..."},
  "failures": {"sync --start Documents": {"code": "CLICantSyncTresor", "description": "...", "exit": 1}},
  "delays": {"sync --start *": 7.5},
  "driveNeedsFuse": false                 // true: drive --mount fails as without FUSE 2
}
```

- A name shared by several tresors is printed as `name (id)`.
- Tresor arguments resolve strictly: by id (defaults to the name), or by a
  name only one tresor has. The printed label `name (id)` is **not**
  accepted (*assumed*), so a helper must pass the extracted id. A name that
  matches several tresors gives `CLIAmbiguousTresorId`; no match gives
  `CLIInvalidTresorId`.
- `login` keys are optional. Without them any non-empty password works.
  With `totp` set and no `--totp`, the fake writes
  `Two-factor authentication code: ` to stderr and reads the next stdin line
  as the code (*assumed*, prompt text included). A wrong code gives
  `CLIInvalidTwoFactor`.

### Failures and delays

Keys are split like a shell line (quote names with spaces:
`"sync --start 'Shared Projects'"`). `-p` is ignored. A key matches when its
tokens are a prefix of the call's arguments. Each token matches its argument
exactly, or else as an `fnmatch` pattern, so `*` stands for one whole
argument. The most specific key wins: more tokens first, then fewer tokens
that needed the pattern. `fail()`, `respond()` and `delay()` also take an
argument list (`["sync", "--start", "Foo [1]"]`), which is quoted and
glob-escaped for you and so matches literally. A key that doesn't split
(unbalanced quote) or is empty raises `ValueError` in `FakeCli`, and makes
the fake exit 2 if written into the state by hand.

- A failure rule replaces the command, and state stays unchanged. It prints
  the standard error block (`description` defaults to the catalog text used
  in `tests/fixtures/cli/error-codes/`) and exits with `exit` (default 1).
  Optional fields:
  - `stdout` / `stderr`: raw output instead of the error block;
  - `times`: the rule is removed after that many hits.

  Without `code`, a raw `stdout` rule exits 0 (`fake.respond()`).
- A delay is a number of seconds slept before the command runs. As
  `{"seconds": s, "after": true}`, the command runs first: state is saved and
  output printed, then it sleeps. A helper timeout then sees a mutation that
  happened anyway (indeterminate). `"ignoreTerm": true` makes the call ignore
  SIGTERM from the start, so only SIGKILL ends it (for "terminate, then kill").

### Raw output for cases the state can't express

Besides `running`, the state knows `"reachable": false` (the daemon
process runs but `status` says `unreachable`: starting or hung) and
`"tresorsLoaded": N` (`tresors` lists only the first N tresors, like a
daemon that is still loading them). Every synced tresor gets a transfers
row. For anything else, replace the output with `respond()`:

```python
# A daemon state other than running / unreachable:
fake.respond("status", "Tresorit daemon:\tstarting\nDrive mount path:\t-\n"
                       "Logged in as:\t-\nRestriction state:\t-\n")
# A synced tresor (Photos) with no transfers row:
fake.respond("transfers", "Documents\tsyncing\t5\t0\n")
# Only the next call, then back to normal:
fake.respond("-p status", "garbage\n", times=1)
```

Note that a `"transfers"` key also matches `transfers --files`; use
`["transfers"]` plus a separate `["transfers", "--files"]` rule (more
specific) when both are called.

## Behaviour

| command | rules |
|---|---|
| `status` | always works; `Tresorit daemon: unreachable` with `-` everywhere else while stopped (the real CLI's output, T50) or while `"reachable": false`; hides Drive and restriction while signed out |
| `tresors`, `transfers [--files] [--tresor X]` | need the daemon (`CLIDaemonNotRunning`), then an account (`CLINotLoggedIn`); `--tresor` of an unsynced tresor → `CLITresorNotSynced` (*assumed*) |
| `start`, `stop` | always succeed, also when already in that state; both clear `reachable`, `start` from stopped sets `daemonStartedAt` |
| `sync --start X --path P` | `CLIAlreadySynced`; P missing, relative, not a directory, not writable or overlapping Drive → `CLIInvalidSyncPath`; P overlapping another synced tresor → `CLICantSyncTresor`; no `--path` → `CLIInvalidSyncPath` (*assumed*) |
| `sync --stop X` | not synced → `CLITresorNotSynced`; drops its active files |
| `drive --mount P` | creates P if its parent exists; relative, parent missing or inside a synced tresor → `CLIInvalidDriveMountPath`; remounts if mounted. With `"driveNeedsFuse": true` in the state (`fake.drive_needs_fuse()`; `drive_needs_fuse(False)` switches it off) it creates P, then prints the real no-FUSE-2 error (`UnexpectedError`, `AsyncAPILibraryNotFound` trace, `tests/fixtures/cli/drive-errors/`) and exits 2 without mounting |
| `drive --unmount` | always succeeds when signed in |
| `logout [--unlink]` | `--unlink` also clears every `syncPath` and sets `unlinked`; `--wipe` is refused with exit 2 |
| `login --email E --password-on-stdin [--totp T]`, `login --sso` | need the daemon; `CLIAlreadyLoggedIn`; reads the password line, then the 2FA line if needed; sets the account |
| `logging --status`, `proxy --status` | need the daemon |

Successful mutations print nothing and exit 0. The real CLI's success output
was never captured, so this is *assumed*. Output is the same with and without
`-p`. Unknown commands or arguments print `fake tresorit-cli: …` on stderr
and exit 2. `--help` exits 1, like the real one. The state file is
read, changed and written under an `fcntl` lock (`state.json.lock`), so
parallel calls don't lose updates. `FakeCli`'s own state edits and
`clear_calls()` take the same locks.
