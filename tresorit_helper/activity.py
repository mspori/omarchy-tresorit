"""The `activity` and `recent` commands (contracts §5): cheap reads for the Activity tab.

`activity` is polled every 2 s while the Activity tab is visible, so it does
far less than `status`:

    status + transfers + transfers --files      concurrently, one round trip
    tresor cache from the state file            shared lock, never written
    tresors                                     only when the cache is missing
                                                or a transfers name isn't in it;
                                                the cache is then refreshed

At most ACTIVE_FILES_CAP file rows are printed (totals count everything). A
name a refresh still didn't find is noted in `activity-misses.json` next to
the state file, so it isn't looked up again for MISS_TTL_S while the cache
stays the same.

`status` is part of the round trip because `activity` takes no arguments
(contracts §2) and the cache is kept per account: the account comes from it.

`activity` also remembers which files it saw transferring, and records the
ones a later poll no longer lists as synced (`synced.observe`, T58). The
state file is only written (exclusive lock) when that changes.

`recent` lists those synced files first, newest sync first, then fills up
with the files changed most recently (later of mtime and ctime) in the
synced tresor folders (`recent.scan_recent`), using the same cache for the
folder list.

Both print a top-level object, not the action envelope. A stopped daemon,
nobody signed in or an unreachable daemon is `ok:true` with empty lists:
the status snapshot reports those states, so the Activity tab has nothing to
add. A failed or unreadable CLI read is `ok:false` with `error`.
"""

from __future__ import annotations

import argparse
import json
import os
import sys
import time
from collections.abc import Mapping, Sequence
from dataclasses import dataclass
from typing import TYPE_CHECKING, Any

from . import cli, daemon_process, paths, protocol, recent, state, synced
from .errors import PluginError, from_cli_error
from .parse import ParseError, ParseWarning, StatusInfo, TresorRow, parse_status, parse_tresors
from .snapshot import match_transfers
from .transfers import FileTransfer, TransferInfo, parse_file_transfers, parse_transfers

if TYPE_CHECKING:
    from .main import Context

__all__ = [
    "ACTIVE_FILES_CAP",
    "MISS_TTL_S",
    "RECENT_LIMIT_MAX",
    "RECENT_LIMIT_MIN",
    "build_activity",
    "build_recent",
    "clamp_recent_limit",
    "resolve_labels",
]

# Rows `activity` prints; the Service keeps the same number (T33 `activeFilesCap`).
# Totals still count every transfer.
ACTIVE_FILES_CAP = 200

# A `tresors` refresh that didn't find a transfers name is remembered this long
# (and only while the tresor cache is unchanged), so an unknown name doesn't
# cost a ~700 ms `tresors` call on every 2 s poll.
MISS_TTL_S = 60.0
MISSES_NAME = "activity-misses.json"
MISSES_MAX = 200
_wall = time.time  # patched by tests

RECENT_LIMIT_MIN = 10  # contracts §7 `recentFilesLimit`
RECENT_LIMIT_MAX = 100

CODE_PARSE_FAILED = "plugin.parseFailed"
# The daemon stopped or the user signed out between the `status` read and the
# others: the same as having seen it in `status`.
_QUIET_CLI_CODES = frozenset({"CLIDaemonNotRunning", "CLINotLoggedIn"})


def _log(command: str, message: str) -> None:
    print(f"{command}: {message}", file=sys.stderr)


def _cli_failure(result: cli.CliResult, what: str) -> PluginError:
    if result.error is not None:
        return from_cli_error(result.error)
    return PluginError("plugin.unknown", f"{what} exited with {result.exit_code}")


def _quiet_failure(result: cli.CliResult) -> bool:
    return result.error is not None and result.error.code in _QUIET_CLI_CODES


def _finish(payload: dict[str, Any]) -> protocol.Envelope:
    return payload, protocol.EXIT_DONE if payload["ok"] else protocol.EXIT_FAILED


def _fail(payload: dict[str, Any], error: PluginError) -> None:
    payload["ok"] = False
    if payload["error"] is None:  # the first problem is the one to show
        payload["error"] = error.to_json()


# --- account and tresor list ------------------------------------------------------


def _signed_in_account(result: cli.CliResult, payload: dict[str, Any], command: str) -> str | None:
    """The signed-in account, or None when there is nothing to list.

    Sets `ok:false` on `payload` when `status` failed or couldn't be read;
    stopped, signed out and unreachable leave it `ok:true`.
    """
    if not result.ok:
        _fail(payload, _cli_failure(result, "status"))
        return None
    try:
        info: StatusInfo = parse_status(result.stdout)
    except ParseError as error:
        _fail(payload, PluginError(CODE_PARSE_FAILED, f"status: {error.code}"))
        return None
    if info.daemon_state == "unreachable":
        _log(command, "daemon unreachable; nothing to list")
        return None
    if not info.running or not info.authenticated or not info.account:
        return None
    return info.account


def _rows_from_cache(cache: Mapping[str, Any]) -> list[TresorRow]:
    rows = []
    for item in cache.get("rows", []):
        sync_path = item.get("syncPath", "")
        rows.append(TresorRow(
            id=item["id"],
            name=item.get("name") or item["id"],
            raw_name=item.get("rawName") or item.get("name") or item["id"],
            sync_path=sync_path,
            owner="",
            synced=bool(sync_path),
        ))
    return rows


def _misses_path() -> Any:
    return state.state_dir() / MISSES_NAME


def _read_misses() -> dict[str, Any]:
    """The last refresh's unknown names (call with the state lock held); {} when none."""
    try:
        text = state.read_regular_file(_misses_path())
    except (state.Unsafe, OSError):
        return {}
    if text is None:
        return {}
    try:
        data = json.loads(text)
    except ValueError:
        return {}
    return data if isinstance(data, dict) else {}


def _misses_fresh(record: Mapping[str, Any], account: str, saved_at: str, unknown: set[str]) -> bool:
    """A refresh for this account and this cache found none of `unknown`, under MISS_TTL_S ago."""
    labels = record.get("labels")
    checked = record.get("checkedAt")
    if record.get("accountKey") != state.account_key(account) or record.get("cacheSavedAt") != saved_at:
        return False
    if not isinstance(labels, list) or not isinstance(checked, (int, float)) or isinstance(checked, bool):
        return False
    age = _wall() - checked
    return 0 <= age < MISS_TTL_S and unknown <= {label for label in labels if isinstance(label, str)}


@dataclass
class _Cache:
    rows: list[TresorRow]
    saved_at: str
    misses: dict[str, Any]


@dataclass
class _Read:
    cache: _Cache | None
    watched: dict[str, Any] | None
    ok: bool  # False: the state file couldn't be read


def _read_state(account: str, command: str) -> _Read:
    """The cached tresor rows, recent misses and watched files (shared lock, never written)."""
    try:
        with state.StateStore(shared=True) as store:
            cache = store.tresor_cache(account)
            misses = _read_misses() if cache is not None else {}
            watched = store.watched_files(account)
    except state.StateUnavailable as error:
        _log(command, f"tresor cache unreadable: {error}")
        return _Read(None, None, False)
    if cache is None:
        return _Read(None, watched, True)
    return _Read(_Cache(_rows_from_cache(cache), cache["savedAt"], misses), watched, True)


def _read_cache(account: str, command: str) -> _Cache | None:
    """The cached tresor rows and recent misses (shared lock, never written), or None."""
    return _read_state(account, command).cache


def _write_cache(
    account: str, rows: Sequence[TresorRow], command: str, labels: Sequence[str] = (), young: bool = False
) -> None:
    """Refresh the tresor cache, and note which `labels` it still lacks.

    Failure only costs a `tresors` call next time. `young` (the daemon
    started moments ago): a list that lacks cached tresors or tresors with a
    remembered folder may still be loading and never replaces the cache, as
    in `status` (snapshot.py), so the next snapshot still sees it's short.
    """
    if not rows:
        return  # an empty list (daemon still loading) never replaces the cache
    known = _known_labels(rows)
    unknown = [label for label in labels if label not in known][:MISSES_MAX]
    try:
        with state.StateStore() as store:
            if young:
                cache = store.tresor_cache(account)
                cached = [str(item.get("id", "")) for item in (cache or {}).get("rows", [])]
                if daemon_process.list_may_be_partial(
                    (row.id for row in rows), cached, store.sync_paths(account).keys()
                ):
                    _log(command, "tresor list may still be loading; cache kept")
                    return
            store.set_tresor_cache(account, [
                {"id": row.id, "name": row.name, "rawName": row.raw_name, "syncPath": row.sync_path}
                for row in rows
            ])
            store.save()
            cache = store.tresor_cache(account)
            path = _misses_path()
            if unknown and cache is not None:
                record = {
                    "accountKey": state.account_key(account),
                    "cacheSavedAt": cache["savedAt"],
                    "checkedAt": _wall(),
                    "labels": unknown,
                }
                state.atomic_write(path, json.dumps(record, ensure_ascii=False))
            elif os.path.lexists(path):
                os.unlink(path)
    except (state.StateUnavailable, ValueError, OSError) as error:
        _log(command, f"tresor cache not saved: {error}")


def _fetch_rows(
    ctx: Context, account: str, command: str, labels: Sequence[str] = ()
) -> tuple[list[TresorRow] | None, PluginError | None]:
    """Run `tresors` and refresh the cache: (rows, None), or (None, why it failed)."""
    assert ctx.cli_path is not None
    result = cli.run(ctx.cli_path, ["tresors"], mutating=False, env=ctx.env)
    if not result.ok:
        error = _cli_failure(result, "tresors")
        _log(command, f"tresors failed: {error.code}")
        return None, error
    warnings: list[ParseWarning] = []
    rows = parse_tresors(result.stdout, warnings)
    if warnings:
        _log(command, f"tresors: skipped {len(warnings)} line(s)")
        if not rows:
            return None, PluginError(CODE_PARSE_FAILED, "tresors: no usable line")
    young = daemon_process.is_young(daemon_process.find_daemon(ctx.env))
    _write_cache(account, rows, command, labels, young=young)
    return rows, None


def resolve_labels(rows: Sequence[TresorRow], labels: Sequence[str]) -> dict[str, TresorRow]:
    """Which tresor each transfers label (the CLI's name column) belongs to.

    Same rules as the status snapshot (`snapshot.match_transfers`): a unique
    raw name first, then a unique display name nobody claimed by raw name.
    Ambiguous or unknown labels are left out.
    """
    matched = match_transfers(rows, {label: label for label in labels})  # type: ignore[arg-type]
    return {label: row for row, label in zip(rows, matched) if label is not None}  # type: ignore[misc]


def _known_labels(rows: Sequence[TresorRow]) -> set[str]:
    return {row.raw_name for row in rows} | {row.name for row in rows}


# --- activity ----------------------------------------------------------------------


def _base_activity() -> dict[str, Any]:
    return {
        "schema": protocol.SCHEMA,
        "ok": True,
        "totals": {"filesLeft": 0, "errors": 0},
        "activeFiles": [],
        "error": None,
    }


def _file_row(item: FileTransfer, tresor: TresorRow | None) -> dict[str, Any]:
    local_path = ""
    if tresor is not None and tresor.synced and os.path.isabs(tresor.sync_path):
        local_path = paths.safe_local_file(tresor.sync_path, item.file_name)
    tresor_id = tresor.id if tresor is not None else ""
    return {
        # Unmatched rows key on the CLI's label so two tresors' files can't collide.
        "key": recent.file_key(tresor_id or item.tresor_name, item.file_name),
        "tresorId": tresor_id,
        "tresorName": tresor.name if tresor is not None else item.tresor_name,
        "fileName": item.file_name,
        "status": item.status,
        "progress": item.progress,
        "localPath": local_path,
        "canOpen": bool(local_path),
    }


def build_activity(ctx: Context) -> protocol.Envelope:
    payload = _base_activity()
    if ctx.cli_path is None:
        _fail(payload, PluginError("plugin.notInstalled"))
        return _finish(payload)

    status_result, transfers_result, files_result = cli.run_many(
        ctx.cli_path, [["status"], ["transfers"], ["transfers", "--files"]], env=ctx.env
    )
    account = _signed_in_account(status_result, payload, "activity")
    if account is None:
        if payload["ok"]:
            _stop_watching("activity")  # stopped, unreachable or signed out
        return _finish(payload)

    for result, what in ((transfers_result, "transfers"), (files_result, "transfers --files")):
        if _quiet_failure(result):
            _stop_watching("activity")
            return _finish(payload)
        if not result.ok:
            _fail(payload, _cli_failure(result, what))
            return _finish(payload)
    warnings: list[ParseWarning] = []
    try:
        transfers: dict[str, TransferInfo] = parse_transfers(transfers_result.stdout, warnings)
        files = parse_file_transfers(files_result.stdout, warnings)
    except ParseError as error:
        _fail(payload, PluginError(CODE_PARSE_FAILED, f"transfers: {error.code}"))
        return _finish(payload)
    if warnings:
        _log("activity", f"transfers: skipped or repaired {len(warnings)} line(s)")

    labels = list(dict.fromkeys([*transfers, *(item.tresor_name for item in files)]))
    read = _read_state(account, "activity")
    cache = read.cache
    rows = cache.rows if cache is not None else None
    unknown = set(labels) - _known_labels(rows) if rows is not None else set(labels)
    stale = cache is None or (
        bool(unknown) and not _misses_fresh(cache.misses, account, cache.saved_at, unknown)
    )
    if stale:
        fetched, _error = _fetch_rows(ctx, account, "activity", labels)
        if fetched is not None:
            rows = fetched
    rows = rows or []
    owners = resolve_labels(rows, labels)

    if rows:
        # Like `status`: only synced tresors' rows count, so both agree on the phase.
        counted = [info for label, info in transfers.items() if label in owners and owners[label].synced]
    else:
        counted = list(transfers.values())  # no tresor list at all: count everything
    payload["totals"] = {
        "filesLeft": sum(info.files_left for info in counted),
        "errors": sum(info.errors for info in counted),
    }

    # Only the rows kept get a key and a localPath (a filesystem lookup each).
    active: list[dict[str, Any]] = []
    seen: set[tuple[str, str]] = set()
    for item in files:
        if len(active) >= ACTIVE_FILES_CAP:
            _log("activity", f"listing {ACTIVE_FILES_CAP} of {len(files)} active files")
            break
        owner = owners.get(item.tresor_name)
        identity = (owner.id if owner is not None else item.tresor_name, item.file_name)
        if identity in seen:  # same key: the UI keys its list on it
            continue
        seen.add(identity)
        active.append(_file_row(item, owner))
    payload["activeFiles"] = active
    if read.ok:
        _watch(account, rows, owners, transfers, files, read.watched)
    return _finish(payload)


def _stop_watching(command: str) -> None:
    """Forget every watched file (T58): with the daemon stopped, unreachable
    or nobody signed in, a transfer that leaves the list may have been cut
    off, so it must never be recorded as synced later. Writes only when
    something is watched."""
    try:
        with state.StateStore(shared=True) as store:
            if not store.any_watched():
                return
        with state.StateStore() as store:
            store.clear_watched()
            store.save()
    except (state.StateUnavailable, ValueError, OSError) as error:
        _log(command, f"watched files not cleared: {error}")


def _watch(
    account: str,
    rows: Sequence[TresorRow],
    owners: Mapping[str, TresorRow],
    transfers: Mapping[str, TransferInfo],
    files: Sequence[FileTransfer],
    previous: dict[str, Any] | None,
) -> None:
    """Remember the files transferring now; record the ones that finished (T58).

    Needs the tresor list: without it nothing tells which files are whose.
    Failure only costs this poll's history.
    """
    if not rows:
        return
    tresors: dict[str, synced.TresorState] = {}
    for row in rows:
        if row.synced and os.path.isabs(row.sync_path):
            tresors[row.id] = synced.TresorState(row.sync_path)
    for label, info in transfers.items():
        owner = owners.get(label)
        if owner is not None and owner.id in tresors:
            tresors[owner.id] = synced.TresorState(owner.sync_path, info.status, info.errors)
    current = [
        synced.Transfer(owners[item.tresor_name].id, item.file_name, item.status)
        for item in files
        if item.tresor_name in owners
    ]
    observation = synced.observe(previous, current, tresors, int(_wall()))
    if not observation.changed:
        return
    try:
        with state.StateStore() as store:
            store.keep_recent_only_for(account)
            store.set_watched_files(account, observation.watched)
            if observation.recorded:
                store.add_synced_files(account, observation.recorded)
            store.save()
    except (state.StateUnavailable, ValueError, OSError) as error:
        _log("activity", f"sync history not saved: {error}")


# --- recent ------------------------------------------------------------------------


def clamp_recent_limit(value: int) -> int:
    return max(RECENT_LIMIT_MIN, min(RECENT_LIMIT_MAX, value))


def _base_recent() -> dict[str, Any]:
    return {"schema": protocol.SCHEMA, "ok": True, "recentFiles": [], "truncated": False, "error": None}


def build_recent(ctx: Context, limit: int) -> protocol.Envelope:
    payload = _base_recent()
    if ctx.cli_path is None:
        _fail(payload, PluginError("plugin.notInstalled"))
        return _finish(payload)

    status_result = cli.run(ctx.cli_path, ["status"], mutating=False, env=ctx.env)
    account = _signed_in_account(status_result, payload, "recent")
    if account is None:
        if payload["ok"]:
            _stop_watching("recent")  # stopped, unreachable or signed out
        return _finish(payload)

    cache = _read_cache(account, "recent")
    rows = cache.rows if cache is not None else None
    if rows is None:
        rows, error = _fetch_rows(ctx, account, "recent")
        if rows is None:
            if error is not None and error.code in _QUIET_CLI_CODES:
                return _finish(payload)  # stopped or signed out since `status`
            _fail(payload, error or PluginError(CODE_PARSE_FAILED, "tresors"))
            return _finish(payload)

    folders = [
        (row.id, row.name, row.sync_path)
        for row in rows
        if row.synced and os.path.isabs(row.sync_path)
    ]
    limit = clamp_recent_limit(limit)
    first, active = _synced_first(account, folders, limit)
    # A file still in SYNCING NOW (the last activity poll's, if recent) is
    # never in RECENT too. Extra rows make up for the ones left out; the
    # scan's mass-change guard still uses the plain limit.
    first = [row for row in first if row["key"] not in active]
    scan = recent.scan_recent(folders, limit, extra=len(first) + len(active))
    keys = {row["key"] for row in first} | active
    files = list(first)
    for row in scan.files:
        if len(files) >= limit:
            break
        if row["key"] not in keys:
            keys.add(row["key"])
            files.append(row)
    payload["recentFiles"] = files
    payload["truncated"] = scan.truncated
    return _finish(payload)


def _synced_first(
    account: str, folders: Sequence[tuple[str, str, str]], limit: int
) -> tuple[list[dict[str, Any]], set[str]]:
    """Rows for the files seen finishing a transfer, newest first (T58), and
    the keys of the files the last `activity` poll saw transferring, if it
    was at most `synced.FRESH_S` ago (else an empty set).

    Entries whose file is gone, or whose tresor is no longer synced (in the
    tresor list just read), are pruned from the state file.
    """
    tresors = {tresor_id: (name, root) for tresor_id, name, root in folders}
    try:
        with state.StateStore() as store:
            watched = store.watched_files(account)
            entries = store.synced_files(account)
            rows: list[dict[str, Any]] = []
            if entries:
                rows, kept = synced.synced_rows(entries, tresors)
                if kept != entries:
                    store.set_synced_files(account, kept)
                    store.save()
    except (state.StateUnavailable, ValueError, OSError) as error:
        _log("recent", f"sync history unavailable: {error}")
        return [], set()
    active: set[str] = set()
    if watched is not None and 0 <= int(_wall()) - watched["seenTs"] <= synced.FRESH_S:
        active = {recent.file_key(f["tresorId"], f["fileName"]) for f in watched["files"]}
    return rows[: limit + len(active)], active


# --- commands ----------------------------------------------------------------------


def _configure_activity(parser: argparse.ArgumentParser) -> None:
    del parser  # no options


def _activity(args: argparse.Namespace, ctx: Context) -> protocol.Envelope:
    del args
    return build_activity(ctx)


def _limit(text: str) -> int:
    if not text.isascii() or not text.isdigit():
        raise argparse.ArgumentTypeError(f"not a whole number: {text!r}")
    return int(text, 10)


def _configure_recent(parser: argparse.ArgumentParser) -> None:
    parser.add_argument(
        "--limit", type=_limit, default=None, metavar="N",
        help=f"files to list, clamped to {RECENT_LIMIT_MIN}-{RECENT_LIMIT_MAX} (default: --recent-limit)",
    )


def _recent(args: argparse.Namespace, ctx: Context) -> protocol.Envelope:
    limit = args.limit if args.limit is not None else ctx.settings.recent_limit
    return build_recent(ctx, limit)


def _register() -> None:
    from .main import register

    register(
        "activity", _configure_activity, _activity,
        requires_cli=False, help="active transfers and totals (contracts §5)",
    )
    register(
        "recent", _configure_recent, _recent,
        requires_cli=False, help="recently synced and changed files in synced folders (contracts §5)",
    )


_register()
