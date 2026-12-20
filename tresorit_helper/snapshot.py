"""The `status` command: one JSON snapshot of everything the UI shows (contracts §4).

At most three CLI calls: `status`, then `tresors` and `transfers` together.

    CLI missing                  -> installed:false, phase notInstalled (valid)
    `status` fails / unparseable -> phase unavailable, snapshotValid:false
    daemon `unreachable`, no
      tresorit-daemon process    -> phase stopped   (paused; no tresor list)
    daemon `unreachable`, with
      a daemon process (or the
      process list unreadable)   -> phase unavailable, ok:false (valid; no tresor list)
    daemon stopped/not running   -> phase stopped   (no tresor list)
    running, nobody signed in    -> phase signedOut (no tresor list)
    `tresors` fails              -> phase unavailable, snapshotValid:false
    `transfers` fails            -> valid snapshot, ok:false, transfers unknown

The state file is read and updated under one exclusive `StateStore` lock:
remembered folders of tresors that no longer exist are dropped, the current
folder of every synced tresor is remembered (as v1 did), the tresor cache
`activity` uses is refreshed, and the sync history `recent` lists (T58) is
cut to the synced tresors of the signed-in account. A state failure keeps
the snapshot valid but sets `ok:false`, and a synced tresor whose folder
isn't safely on disk can't be stopped or moved: the plugin never stops a
sync whose folder it can't remember.

Right after the daemon starts it lists its tresors a few at a time (T50:
6 of 15 at first). While the daemon process is younger than
`LOADING_SECONDS` and `tresors` lists fewer tresors than the cache holds,
the snapshot says `tresorsLoading: true`, remembered folders aren't pruned
and the shorter list doesn't replace the cache; the panel polls again soon.
`daemonProcess` is whether this user's tresorit-daemon runs (null: unknown).

Tresors Tresorit refused to sync on this device (`CLICantSyncTresor` from
`sync-enable`, T63) are marked in the state file and left out of `tresors`
and `totals`, so no consumer offers them; `hiddenCount` says how many were
left out (for debugging, not shown) and `hiddenTresorIds` which, so IPC can
refuse them honestly. A mark goes when the tresor shows as
synced, when a complete, non-empty, finished list lacks it, when another
account signs in, and after 30 days (state.UNSYNCABLE_MAX_AGE_SECONDS).

`activity` and `recent` (T19) live in `activity.py` and reuse `match_transfers`.
"""

from __future__ import annotations

import argparse
import os
import sys
from collections import Counter
from collections.abc import Mapping, Sequence
from dataclasses import dataclass, field
from pathlib import Path
from typing import TYPE_CHECKING, Any

from . import cli, daemon_process, locations, protocol, state
from .errors import PluginError, from_cli_error
from .paths import PathPolicyError, validate_sync_folder
from .parse import ParseError, ParseWarning, StatusInfo, TresorRow, parse_status, parse_tresors
from .transfers import TransferInfo, parse_transfers

if TYPE_CHECKING:
    from .main import Context

__all__ = [
    "PHASES",
    "build_status",
    "match_transfers",
    "phase_for",
]

PHASES = (
    "notInstalled",
    "unavailable",
    "stopped",
    "signedOut",
    "restricted",
    "error",
    "syncing",
    "idle",
)

STATUS_IDLE = "idle"
STATUS_UNKNOWN = "unknown"
# Transfer statuses that never mean "work is going on" (contracts §4).
_QUIET_STATUSES = frozenset({STATUS_IDLE, STATUS_UNKNOWN, ""})
_NORMAL_RESTRICTIONS = frozenset({"", "normal"})

CODE_PARSE_FAILED = "plugin.parseFailed"
CODE_UNREACHABLE = "plugin.daemonUnreachable"
DAEMON_UNREACHABLE = "unreachable"

LOADING_SECONDS = daemon_process.LOADING_SECONDS


# --- pure helpers ------------------------------------------------------------


def _log(message: str) -> None:
    print(f"status: {message}", file=sys.stderr)


def _cli_failure(result: cli.CliResult, what: str) -> PluginError:
    """The error to report for a failed read: the CLI's own code when it gave one."""
    if result.error is not None:
        return from_cli_error(result.error)
    detail = f"{what} exited with {result.exit_code}"
    return PluginError("plugin.unknown", detail)


def match_transfers(
    rows: Sequence[TresorRow], transfers: Mapping[str, TransferInfo]
) -> list[TransferInfo | None]:
    """The transfers row of each tresor, in `rows` order (v1 `tresor_for_transfer`).

    The transfers table names tresors as the `tresors` table printed them, so
    a row is matched by raw name first, and only when exactly one tresor has
    that raw name. Otherwise it falls back to the display name, again only
    when exactly one tresor has it and no other tresor claimed that transfers
    row by raw name. Ambiguous rows match nothing.
    """
    raw_counts = Counter(row.raw_name for row in rows)
    name_counts = Counter(row.name for row in rows)
    result: list[TransferInfo | None] = [None] * len(rows)
    claimed: set[str] = set()
    for index, row in enumerate(rows):
        if raw_counts[row.raw_name] == 1 and row.raw_name in transfers:
            result[index] = transfers[row.raw_name]
            claimed.add(row.raw_name)
    for index, row in enumerate(rows):
        if result[index] is not None:
            continue
        if name_counts[row.name] == 1 and row.name in transfers and row.name not in claimed:
            result[index] = transfers[row.name]
            claimed.add(row.name)
    return result


def phase_for(snapshot: Mapping[str, Any], *, reachable: bool = True) -> str:
    """contracts §4 precedence; first match wins.

    `reachable=False` is a daemon state of `unreachable`: Tresorit can't be
    reached, which is `unavailable`, never `stopped` (that would offer Resume).
    """
    if not snapshot["installed"]:
        return "notInstalled"
    if not snapshot["snapshotValid"] or not reachable:
        return "unavailable"
    if not snapshot["running"]:
        return "stopped"
    if not snapshot["authenticated"]:
        return "signedOut"
    if snapshot["restrictionState"].strip().casefold() not in _NORMAL_RESTRICTIONS:
        return "restricted"
    totals = snapshot["totals"]
    if totals["errors"] > 0:
        return "error"
    if totals["filesLeft"] > 0:
        return "syncing"
    for row in snapshot["tresors"]:
        if row["synced"] and row["transfer"]["status"] not in _QUIET_STATUSES:
            return "syncing"
    return "idle"


def _existing_folder(path: str) -> bool:
    """An absolute path to an existing directory (a synced tresor's folder)."""
    if not path or "\0" in path or not os.path.isabs(path):
        return False
    try:
        return os.path.isdir(path)
    except (OSError, ValueError):
        return False


@dataclass(frozen=True)
class _Folders:
    """What the T15 path policy needs to judge an unsynced tresor's remembered folder."""

    home: str
    drive: str
    synced: Mapping[str, str]
    remembered: Mapping[str, str]

    def usable(self, tresor_id: str, path: str) -> bool:
        """`path` exists and passes the sync-folder policy (contracts §9, T15).

        Not `/`, home or above it, a system folder, Drive, or a folder that
        overlaps another tresor's synced or remembered folder; readable,
        writable and searchable. The tresor's own entries never count against it.
        """
        if not path or not os.path.isabs(path):
            return False
        try:
            validate_sync_folder(
                path,
                home=self.home,
                drive_mount_path=self.drive or None,
                synced_paths=self.synced,
                remembered_paths=self.remembered,
                target_id=tresor_id,
                must_exist=True,
            )
        except (PathPolicyError, ValueError, OSError):
            return False
        return True


def _base_snapshot(ctx: Context | None) -> dict[str, Any]:
    sync_root = str(ctx.settings.sync_root) if ctx is not None else ""
    return {
        "schema": protocol.SCHEMA,
        "ok": True,
        "snapshotValid": True,
        "installed": True,
        "running": False,
        "authenticated": False,
        "phase": "",
        "account": "",
        "accountKey": "",
        "restrictionState": "",
        "appPath": cli.find_app(ctx.cli_path) if ctx is not None else "",
        "syncRoot": sync_root,
        "tresors": [],
        "totals": {"filesLeft": 0, "errors": 0, "syncedCount": 0, "tresorCount": 0},
        "activeFiles": [],
        "daemonProcess": None,
        "tresorsLoading": False,
        "hiddenCount": 0,
        "hiddenTresorIds": [],
        "error": None,
    }


def _finish(snapshot: dict[str, Any], *, reachable: bool = True) -> protocol.Envelope:
    snapshot["phase"] = phase_for(snapshot, reachable=reachable)
    code = protocol.EXIT_DONE if snapshot["ok"] else protocol.EXIT_FAILED
    return snapshot, code


def _fail(snapshot: dict[str, Any], error: PluginError, *, valid: bool) -> None:
    snapshot["ok"] = False
    if not valid:
        snapshot["snapshotValid"] = False
    if snapshot["error"] is None:  # the first problem is the one to show
        snapshot["error"] = error.to_json()


# --- state ---------------------------------------------------------------------


@dataclass
class _StateView:
    """What the snapshot learned from the state file."""

    loading: bool = False
    """The list is shorter than the cache while the daemon is still loading."""
    remembered: dict[str, str] = field(default_factory=dict)
    """Remembered folders after this run's updates (what `linkedPath` shows)."""
    persisted: dict[str, str] = field(default_factory=dict)
    """Remembered folders known to be on disk (what canDisable/canMove trust)."""
    unsyncable: set[str] = field(default_factory=set)
    """Casefolded ids of tresors Tresorit refused to sync on this device (hidden, T63)."""
    error: PluginError | None = None


def _sync_state(
    account: str, rows: Sequence[TresorRow], ambiguous: set[str], prune: bool, young: bool = False
) -> _StateView:
    """Update remembered folders and the tresor cache; never raises for state trouble.

    `ambiguous` ids (shared by several rows, casefolded) are neither
    remembered nor pruned: nothing tells which row a stored entry belongs to.
    An empty list never replaces the tresor cache either, so `activity` keeps
    its names while the daemon is still loading. `young` (the daemon started
    moments ago): a list that lacks cached tresors or tresors with a
    remembered folder may still be loading, so it neither prunes nor
    replaces the cache, and `loading` is set. The remembered folders count
    too because `activity` may already have cached a short list.
    """
    view = _StateView()
    try:
        with state.StateStore() as store:
            before = store.sync_paths(account)
            paths = dict(before)
            if young:
                cache = store.tresor_cache(account)
                cached = [str(item.get("id", "")) for item in (cache or {}).get("rows", [])]
                view.loading = daemon_process.list_may_be_partial(
                    (row.id for row in rows), cached, before.keys()
                )
            if view.loading:
                prune = False
            if prune:
                known = {row.id.casefold() for row in rows}
                paths = {key: value for key, value in paths.items() if key.casefold() in known}
                # Sync history (T58): a tresor that isn't synced (or no longer
                # exists) loses its files. Same guard and id rule as above.
                synced_ids = {row.id.casefold() for row in rows if row.synced}
                store.forget_recent_tresors(account, lambda tresor_id: tresor_id.casefold() in synced_ids)
            # Unsyncable marks (T63): a synced tresor proves the mark wrong; a
            # complete list without the tresor makes it useless (same guard
            # as above); expired marks go in keep_unsyncable itself.
            synced_now = {row.id.casefold() for row in rows if row.synced}
            listed = {row.id.casefold() for row in rows}
            store.keep_unsyncable(
                account,
                lambda tresor_id: tresor_id.casefold() not in synced_now
                and (not prune or tresor_id.casefold() in listed),
            )
            store.keep_unsyncable_only_for(account)
            for row in rows:
                if row.synced and row.id.casefold() not in ambiguous and os.path.isabs(row.sync_path):
                    paths[row.id] = row.sync_path
            if paths != before:
                store.replace_sync_paths(account, paths)
            if rows and not view.loading:
                store.set_tresor_cache(
                    account,
                    [
                        {"id": row.id, "name": row.name, "rawName": row.raw_name, "syncPath": row.sync_path}
                        for row in rows
                    ],
                )
            # Only the signed-in account keeps its sync history.
            store.keep_recent_only_for(account)
            view.remembered = store.sync_paths(account)
            view.persisted = dict(view.remembered)
            view.unsyncable = {key.casefold() for key in store.unsyncable(account)}
            try:
                store.save()
            except state.StateUnavailable as error:
                view.error = PluginError(error.code, str(error))
                view.persisted = before
    except state.StateUnavailable as error:
        view.error = PluginError(error.code, str(error))
    except ValueError as error:  # a value the store refused; treat like a failed write
        view.error = PluginError(state.WRITE_FAILED, str(error))
    return view


# --- assembling ------------------------------------------------------------------


def _hidden(row: TresorRow, view: _StateView, ambiguous: set[str]) -> bool:
    """A tresor Tresorit refused to sync here (T63); never a synced or ambiguous one.

    Ids compare casefolded, like the prune of the marks in `_sync_state`.
    """
    key = row.id.casefold()
    return not row.synced and key not in ambiguous and key in view.unsyncable


def _defaults(rows: Sequence[TresorRow], sync_root: Path, remembered: Mapping[str, str]) -> dict[str, str]:
    synced = {row.id: row.sync_path for row in rows if row.synced}
    try:
        return locations.default_paths(rows, sync_root, synced, remembered)
    except ValueError as error:  # relative or unusable --sync-root
        _log(f"no default folders: {error}")
        return {}


def _tresor_json(
    row: TresorRow,
    transfer: TransferInfo | None,
    *,
    transfers_known: bool,
    ambiguous: bool,
    view: _StateView,
    default_path: str,
    folders: _Folders,
) -> dict[str, Any]:
    remembered = "" if ambiguous else view.remembered.get(row.id, "")
    persisted = "" if ambiguous else view.persisted.get(row.id, "")
    linked = row.sync_path or remembered
    if row.synced:
        # Tresorit already syncs here: Open must work whatever the policy says.
        usable = _existing_folder(row.sync_path)
    else:
        usable = folders.usable(row.id, linked)

    if row.synced:
        info = transfer if (transfer is not None and transfers_known) else TransferInfo(STATUS_UNKNOWN, 0, 0)
        target = row.sync_path
    else:
        info = TransferInfo("", 0, 0)
        target = linked if usable else ""
    uses_default = (not target) or locations.uses_default(target, default_path)

    # Ambiguous ids can't be targeted safely (the CLI or T20/T21 refuse them).
    can_act = not ambiguous
    stoppable = can_act and row.synced and bool(persisted) and persisted == row.sync_path
    return {
        "id": row.id,
        "name": row.name,
        "rawName": row.raw_name,
        "owner": row.owner,
        "synced": row.synced,
        "syncPath": row.sync_path,
        "linkedPath": linked,
        "linkedPathUsable": usable,
        "defaultPath": default_path,
        "usesDefaultPath": uses_default,
        "transfer": info.to_json(),
        "canEnable": can_act and not row.synced,
        "canDisable": stoppable,
        "canMove": stoppable,
        "canForget": can_act and not row.synced and bool(persisted),
    }


def build_status(ctx: Context) -> protocol.Envelope:
    snapshot = _base_snapshot(ctx)
    if ctx.cli_path is None:
        snapshot["installed"] = False
        return _finish(snapshot)

    result = cli.run(ctx.cli_path, ["status"], mutating=False, env=ctx.env)
    # Read after `status`, so it describes the same moment. Also sent with an
    # invalid snapshot: the panel offers "Start Tresorit" when there's none.
    process = daemon_process.find_daemon(ctx.env)
    snapshot["daemonProcess"] = process.found
    if not result.ok:
        _fail(snapshot, _cli_failure(result, "status"), valid=False)
        return _finish(snapshot)
    try:
        info: StatusInfo = daemon_process.refine_status(parse_status(result.stdout), process)
    except ParseError as error:
        _fail(snapshot, PluginError(CODE_PARSE_FAILED, f"status: {error.code}"), valid=False)
        return _finish(snapshot)

    snapshot.update(
        running=info.running,
        authenticated=info.running and info.authenticated,
        account=info.account if info.running else "",
        accountKey=state.account_key(info.account) if info.running and info.account else "",
        restrictionState=info.restriction,
    )
    if info.daemon_state == DAEMON_UNREACHABLE:
        # A real answer, not a failed read: the snapshot stays valid so the
        # panel shows "Can't reach Tresorit" instead of keeping an old phase.
        # (With no daemon process refine_status already made this `stopped`.)
        _fail(snapshot, PluginError(CODE_UNREACHABLE, "daemon state: unreachable"), valid=True)
        return _finish(snapshot, reachable=False)
    if not snapshot["running"] or not snapshot["authenticated"]:
        return _finish(snapshot)

    tresors_result, transfers_result = cli.run_many(
        ctx.cli_path, [["tresors"], ["transfers"]], env=ctx.env
    )
    if not tresors_result.ok:
        _fail(snapshot, _cli_failure(tresors_result, "tresors"), valid=False)
        return _finish(snapshot)
    warnings: list[ParseWarning] = []
    rows = parse_tresors(tresors_result.stdout, warnings)
    if warnings:
        _log(f"tresors: skipped {len(warnings)} line(s): " + ", ".join(f"{w.line}:{w.reason}" for w in warnings))
        if not rows:
            _fail(snapshot, PluginError(CODE_PARSE_FAILED, "tresors: no usable line"), valid=False)
            return _finish(snapshot)

    transfers: dict[str, TransferInfo] = {}
    transfers_known = transfers_result.ok
    if transfers_known:
        transfer_warnings: list[ParseWarning] = []
        try:
            transfers = parse_transfers(transfers_result.stdout, transfer_warnings)
        except ParseError as error:
            transfers_known = False
            _fail(snapshot, PluginError(CODE_PARSE_FAILED, f"transfers: {error.code}"), valid=True)
        if transfer_warnings:
            _log(f"transfers: skipped {len(transfer_warnings)} line(s)")
    else:
        _fail(snapshot, _cli_failure(transfers_result, "transfers"), valid=True)

    id_counts = Counter(row.id.casefold() for row in rows)
    ambiguous = {key for key, count in id_counts.items() if count > 1}
    # A partly unreadable list may miss tresors that still exist: keep their folders.
    # Pruning needs a complete, non-empty list. A partly unreadable list may
    # miss tresors that still exist, and an empty one is what a daemon prints
    # before it has loaded its tresors (just after start or sign-in).
    young = daemon_process.is_young(process)
    view = _sync_state(info.account, rows, ambiguous, prune=bool(rows) and not warnings, young=young)
    snapshot["tresorsLoading"] = view.loading
    if view.error is not None:
        _fail(snapshot, view.error, valid=True)

    defaults = _defaults(rows, ctx.settings.sync_root, view.remembered)
    matched = match_transfers(rows, transfers)
    folders = _Folders(
        home=ctx.env.get("HOME") or str(Path.home()),
        drive=info.drive_mount_path,
        synced={row.id: row.sync_path for row in rows if row.synced and row.id.casefold() not in ambiguous},
        remembered=view.remembered,
    )
    tresors = [
        _tresor_json(
            row,
            transfer,
            transfers_known=transfers_known,
            ambiguous=row.id.casefold() in ambiguous,
            view=view,
            default_path=defaults.get(row.id, ""),
            folders=folders,
        )
        for row, transfer in zip(rows, matched)
        if not _hidden(row, view, ambiguous)
    ]
    hidden = [row.id for row in rows if _hidden(row, view, ambiguous)]
    snapshot["hiddenCount"] = len(hidden)
    snapshot["hiddenTresorIds"] = hidden
    synced = [row for row in tresors if row["synced"]]
    snapshot["tresors"] = tresors
    snapshot["totals"] = {
        "filesLeft": sum(row["transfer"]["filesLeft"] for row in synced),
        "errors": sum(row["transfer"]["errors"] for row in synced),
        "syncedCount": len(synced),
        "tresorCount": len(tresors),
    }
    return _finish(snapshot)


# --- command -------------------------------------------------------------------


def _configure_status(parser: argparse.ArgumentParser) -> None:
    del parser  # no options


def _status(args: argparse.Namespace, ctx: Context) -> protocol.Envelope:
    del args
    return build_status(ctx)


def _register() -> None:
    from .main import register

    register(
        "status", _configure_status, _status,
        requires_cli=False, help="full snapshot (contracts §4)",
    )


_register()
