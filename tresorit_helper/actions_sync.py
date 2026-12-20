"""Per-tresor sync commands (contracts §2, §3, §9).

    sync-enable --account-key K [--path P] [--confirmed --confirmed-path P] -- <id>
    sync-disable -- <id>
    sync-move --account-key K (--path P | --default) [--confirmed --confirmed-path P] -- <id>
    forget --account-key K [--confirmed --confirmed-path P] -- <id>

`sync-move` and `forget` are documented at their functions below.

One click syncs a tresor: without `--path`, `sync-enable` uses the tresor's
remembered folder when it is still usable, else its default folder
`<sync root>/<name>`, created on the spot. v1's mandatory folder picker is
gone.

Both commands first re-read `status` and `tresors` from the CLI (never a
cache) through `sync_context`, so they act on what Tresorit reports now.
Order of work in `sync-enable`, so a refusal changes nothing:

0. an id starting with `-` is refused (`plugin.tresorNameDash`): the CLI
   has no `--`, so it would read the id as an option;
1. context: daemon running, signed in, same account, exactly one tresor
   with this id (casefolded), not synced yet;
2. pick and validate the folder (T15 policy against other tresors' synced
   and remembered folders, Drive and, for custom and default folders, the
   sync root);
3. a non-empty folder that isn't this tresor's remembered one needs
   `--confirmed --confirmed-path <folder>` (`merge-folder`, exit 3); a
   rerun whose folder is no longer the confirmed one fails with
   `plugin.folderChanged`;
4. create the default folder if it is missing (0700), then count again;
5. remember the folder in the state file (a failure starts nothing);
6. `tresorit-cli sync --start <id> --path <folder>`. A timeout is
   `indeterminate` and keeps the remembered folder; a CLI error restores the
   previous remembered value and removes a default folder this run created,
   if it is still empty.

`CLICantSyncTresor` is about the folder or about the tresor; the CLI's own
text names the path. Only one case says it is the tresor (T63: Tresorit
refused a fresh default folder and a fresh empty folder alike): the
attempt went to the tresor's default folder (no `--path`, no remembered
folder used) and that folder was empty (or created by this call). Then the
remembered folder is dropped, the tresor is marked unsyncable in the state
file, so the snapshot hides it, and the result is `plugin.tresorHidden`.
Any other `CLICantSyncTresor` (a picked or remembered folder, a non-empty
default folder) is the plain error with the previous remembered folder
restored, like any CLI error. A tresor with a usable remembered folder is
therefore never hidden. A success clears the mark; `unhide` (below) clears
marks by hand.

`sync-disable` keeps v1's rule: it only stops a sync whose current folder is
the one the plugin remembers, so the folder can't be lost.
"""

from __future__ import annotations

import argparse
import os
import sys
from collections.abc import Mapping
from dataclasses import dataclass
from pathlib import Path
from typing import TYPE_CHECKING, Any

from . import cli, locations, protocol, state
from .errors import PluginError, from_cli_error
from .daemon_process import read_status
from .parse import ParseError, ParseWarning, StatusInfo, TresorRow, parse_tresors
from .paths import (
    PathPolicyError,
    folder_entry_count,
    paths_overlap,
    validate_sync_folder,
    validate_sync_root,
)

if TYPE_CHECKING:
    from .main import Context

__all__ = [
    "SyncContext",
    "find_tresor",
    "forget",
    "refuse_dash",
    "signed_in_status",
    "sync_context",
    "sync_disable",
    "sync_enable",
    "sync_move",
    "unhide",
]

DAEMON_UNREACHABLE = "unreachable"
CANT_SYNC = "CLICantSyncTresor"
MERGE_FOLDER = "merge-folder"
MOVE_FOLDER = "move-folder"
FORGET_FOLDER = "forget-folder"
# Separates a duplicate id from its row index in the path maps handed to the
# path policy. NUL can't be part of an id (cli.build_argv refuses it).
_DUPLICATE_SEPARATOR = "\0"


def _log(message: str) -> None:
    print(f"sync: {message}", file=sys.stderr)


# --- context -------------------------------------------------------------------


@dataclass(frozen=True)
class SyncContext:
    """What Tresorit and the state file report right now, for one tresor."""

    account: str
    drive: str
    home: str
    rows: tuple[TresorRow, ...]
    tresor: TresorRow
    synced: Mapping[str, str]
    """Synced folder of every synced tresor, by id (the target's under its own id)."""
    remembered: Mapping[str, str]
    """Remembered folders of this account, by tresor id."""


def _read_failure(result: cli.CliResult, what: str) -> PluginError:
    if result.error is not None:
        return from_cli_error(result.error)
    return PluginError("plugin.unknown", f"{what} exited with {result.exit_code}")


def find_tresor(rows: tuple[TresorRow, ...] | list[TresorRow], tresor_id: str) -> TresorRow:
    """The one row whose id is `tresor_id`.

    Ids are compared casefolded to find every candidate: when more than one
    row matches (the CLI would have to guess), or the only match differs from
    `tresor_id` in case, this raises `plugin.tresorNotFound` rather than pick
    a tresor.
    """
    wanted = tresor_id.casefold()
    matches = [row for row in rows if row.id.casefold() == wanted]
    if len(matches) > 1:
        raise PluginError("plugin.tresorNotFound", f"{len(matches)} tresors have this id")
    if not matches or matches[0].id != tresor_id:
        raise PluginError("plugin.tresorNotFound")
    return matches[0]


def _synced_paths(rows: tuple[TresorRow, ...], target: TresorRow) -> dict[str, str]:
    """Synced folders keyed so no row is lost: duplicate ids get `\\0<index>`."""
    paths: dict[str, str] = {}
    for index, row in enumerate(rows):
        if not row.synced:
            continue
        key = row.id
        if row is not target and (key in paths or key == target.id):
            key = f"{row.id}{_DUPLICATE_SEPARATOR}{index}"
        paths[key] = row.sync_path
    return paths


def _read_remembered(account: str) -> dict[str, str]:
    try:
        with state.StateStore(shared=True) as store:
            return store.sync_paths(account)
    except state.StateUnavailable as error:
        raise PluginError(error.code, str(error)) from error


def signed_in_status(ctx: Context, account_key: str | None) -> StatusInfo:
    """Fresh `status`: a running daemon, signed in to the account `account_key` names.

    Raises `plugin.daemonStopped`, `plugin.signedOut`,
    `plugin.daemonUnreachable` or `plugin.accountChanged`.
    """
    assert ctx.cli_path is not None  # the commands are registered with requires_cli
    result = cli.run(ctx.cli_path, ["status"], mutating=False, env=ctx.env)
    if not result.ok:
        raise _read_failure(result, "status")
    try:
        info: StatusInfo = read_status(result.stdout, ctx.env)
    except ParseError as error:
        raise PluginError("plugin.parseFailed", f"status: {error.code}") from error
    if info.daemon_state == DAEMON_UNREACHABLE:
        raise PluginError("plugin.daemonUnreachable", "daemon state: unreachable")
    if not info.running:
        raise PluginError("plugin.daemonStopped")
    if not info.authenticated:
        raise PluginError("plugin.signedOut")
    if account_key is not None and state.account_key(info.account) != account_key:
        raise PluginError("plugin.accountChanged")
    return info


def sync_context(ctx: Context, tresor_id: str, account_key: str | None) -> SyncContext:
    """Fresh `status` + `tresors`, checked; raises `PluginError` on any refusal.

    Requires a running, signed-in daemon (`plugin.daemonStopped`,
    `plugin.signedOut`, `plugin.daemonUnreachable`), the account `account_key`
    names when given (`plugin.accountChanged`) and exactly one tresor with
    `tresor_id` (`plugin.tresorNotFound`).
    """
    info = signed_in_status(ctx, account_key)
    assert ctx.cli_path is not None  # the commands are registered with requires_cli
    result = cli.run(ctx.cli_path, ["tresors"], mutating=False, env=ctx.env)
    if not result.ok:
        raise _read_failure(result, "tresors")
    warnings: list[ParseWarning] = []
    rows = tuple(parse_tresors(result.stdout, warnings))
    if warnings:
        _log(f"tresors: skipped {len(warnings)} line(s)")
        if not rows:
            raise PluginError("plugin.parseFailed", "tresors: no usable line")
    tresor = find_tresor(rows, tresor_id)

    return SyncContext(
        account=info.account,
        drive=info.drive_mount_path,
        home=ctx.env.get("HOME") or str(Path.home()),
        rows=rows,
        tresor=tresor,
        synced=_synced_paths(rows, tresor),
        remembered=_read_remembered(info.account),
    )


# --- sync-enable ---------------------------------------------------------------


@dataclass
class _Target:
    path: Path
    used_default: bool
    sync_root: Path | None = None
    """Set for the default folder, which `prepare_default_folder` creates."""


def _policy(sync: SyncContext) -> dict[str, Any]:
    return {
        "home": sync.home,
        "drive_mount_path": sync.drive or None,
        "synced_paths": sync.synced,
        "remembered_paths": sync.remembered,
    }


def _usable_remembered(sync: SyncContext) -> Path | None:
    """The tresor's remembered folder if it exists and passes the policy (like the snapshot)."""
    remembered = sync.remembered.get(sync.tresor.id, "")
    if not remembered:
        return None
    try:
        return validate_sync_folder(
            remembered, target_id=sync.tresor.id, must_exist=True, **_policy(sync)
        )
    except (PathPolicyError, ValueError, OSError) as error:
        _log(f"remembered folder not usable: {getattr(error, 'code', type(error).__name__)}")
        return None


def _default_target(sync: SyncContext, sync_root: Path) -> _Target:
    """Validate the default folder and its root without creating anything."""
    try:
        defaults = locations.default_paths(sync.rows, sync_root, sync.synced, sync.remembered)
    except ValueError as error:  # relative --sync-root
        raise PluginError("plugin.syncRootInvalid", str(error)) from error
    default = defaults.get(sync.tresor.id)
    if not default:
        raise PluginError("plugin.pathInvalid", "no free default folder name")
    try:
        root = validate_sync_root(sync_root, must_exist=False, **_policy(sync))
    except PathPolicyError as error:
        raise locations.SyncRootError(error) from error
    folder = validate_sync_folder(
        default, target_id=sync.tresor.id, must_exist=False, sync_root=root, **_policy(sync)
    )
    return _Target(folder, used_default=True, sync_root=sync_root)


def _choose_target(sync: SyncContext, custom: str, sync_root: Path) -> _Target:
    try:
        return _pick_target(sync, custom, sync_root)
    except PathPolicyError:
        raise
    except ValueError as error:  # an unusable HOME, which the policy can't judge folders by
        raise PluginError("plugin.pathInvalid", str(error)) from error


def _pick_target(sync: SyncContext, custom: str, sync_root: Path) -> _Target:
    if custom:
        folder = validate_sync_folder(
            custom, target_id=sync.tresor.id, must_exist=True, sync_root=sync_root, **_policy(sync)
        )
        return _Target(folder, used_default=False)
    remembered = _usable_remembered(sync)
    if remembered is not None:
        return _Target(remembered, used_default=False)
    return _default_target(sync, sync_root)


def _entry_count(path: Path) -> int:
    try:
        return folder_entry_count(path)
    except OSError as error:
        raise PathPolicyError("plugin.pathNotWritable", str(path)) from error


def _create_default(sync: SyncContext, target: _Target, created: list[Path]) -> None:
    """Create the default folder (and root) when missing; `created` gets what was made."""
    assert target.sync_root is not None
    folder = locations.prepare_default_folder(
        target.path,
        target.sync_root,
        target_id=sync.tresor.id,
        created=created,
        **_policy(sync),
    )
    if folder != target.path:  # the filesystem changed under us
        locations.remove_created(created)
        raise PathPolicyError("plugin.pathInvalid", str(target.path))


def _same_folder(first: str | Path, second: str | Path) -> bool:
    """Both paths name one folder (fully resolved, or the same device and inode)."""
    try:
        one = os.path.realpath(first)
        two = os.path.realpath(second)
    except (OSError, ValueError, TypeError):
        return False
    if not (os.path.isabs(one) and os.path.isabs(two)):
        return False
    return one == two or locations.uses_default(one, two)


def refuse_dash(tresor_id: str) -> None:
    """Tresorit's CLI has no `--`: an id starting with `-` would be read as an option (§2)."""
    if tresor_id.startswith("-"):
        raise PluginError("plugin.tresorNameDash")


def _remember(account: str, tresor_id: str, path: str | None) -> str | None:
    """Set (or with None, drop) the remembered folder; return the previous value."""
    try:
        with state.StateStore() as store:
            previous = store.sync_paths(account).get(tresor_id)
            if path is None:
                store.remove_sync_path(account, tresor_id)
            else:
                store.set_sync_path(account, tresor_id, path)
            store.save()
            return previous
    except (state.StateUnavailable, ValueError) as error:  # ValueError: a value the store refused
        raise PluginError(state.WRITE_FAILED, str(error)) from error


def sync_enable(args: argparse.Namespace, ctx: Context) -> protocol.Envelope:
    refuse_dash(args.tresor_id)
    sync = sync_context(ctx, args.tresor_id, args.account_key)
    tresor = sync.tresor
    if tresor.synced:
        return protocol.failed(PluginError("plugin.alreadySynced"))

    sync_root = ctx.settings.sync_root
    target = _choose_target(sync, args.path, sync_root)

    own = sync.remembered.get(tresor.id, "")
    is_own_folder = bool(own) and locations.uses_default(target.path, own)
    # A confirmation names one folder (§3): a rerun that would now use another fails.
    if args.confirmed and args.confirmed_path and not _same_folder(args.confirmed_path, target.path):
        return protocol.failed(PluginError("plugin.folderChanged", "the folder to use is not the confirmed one"))

    def merge_check() -> protocol.Envelope | None:
        """None when the folder may be used as it is now; else the refusal to return."""
        if is_own_folder:
            return None
        count = _entry_count(target.path)
        if count == 0:
            return None
        if args.confirmed:
            if args.confirmed_path:
                return None  # checked above: the very folder the user confirmed
            return protocol.failed(PluginError("plugin.folderChanged", "--confirmed without --confirmed-path"))
        return protocol.needs_confirmation(
            MERGE_FOLDER,
            tresor_id=tresor.id,
            tresor_name=tresor.name,
            path=str(target.path),
            entry_count=count,
        )

    refusal = merge_check()
    if refusal is not None:
        return refusal

    created: list[Path] = []
    if target.used_default:
        _create_default(sync, target, created)
        # Something may have filled the folder since it was counted.
        refusal = merge_check()
        if refusal is not None:
            locations.remove_created(created)
            return refusal

    folder = str(target.path)
    # Whether a refusal would be about the tresor rather than the folder (T63).
    try:
        fresh_default = target.used_default and folder_entry_count(target.path) == 0
    except OSError:
        fresh_default = False
    try:
        previous = _remember(sync.account, tresor.id, folder)
    except PluginError as error:
        locations.remove_created(created)
        return protocol.failed(error)

    result = cli.run(
        ctx.cli_path or "", ["sync", "--start", tresor.id, "--path", folder], mutating=True, env=ctx.env
    )
    if result.indeterminate:
        detail = result.error.description if result.error is not None else ""
        return protocol.indeterminate(PluginError("plugin.indeterminate", detail))
    if not result.ok:
        failure = _read_failure(result, "sync --start")
        hidden = failure.code == CANT_SYNC and fresh_default and _mark_unsyncable(sync.account, tresor.id)
        if hidden:
            detail = f"{failure.code}: {failure.detail}" if failure.detail else failure.code
            failure = PluginError("plugin.tresorHidden", detail)
        else:
            try:
                _remember(sync.account, tresor.id, previous)
            except PluginError as error:
                _log(f"could not restore the remembered folder: {error.detail}")
        locations.remove_created(created)
        return protocol.failed(failure)
    _clear_unsyncable(sync.account, tresor.id)
    return protocol.done({"tresorId": tresor.id, "path": folder, "usedDefault": target.used_default})


def _mark_unsyncable(account: str, tresor_id: str) -> bool:
    """Tresorit refused this tresor on this device: forget its folder, hide it (T63).

    One write. False when the state file couldn't be written: then nothing
    changed, and the caller restores the previous folder as for any error.
    """
    try:
        with state.StateStore() as store:
            store.remove_sync_path(account, tresor_id)
            store.mark_unsyncable(account, tresor_id)
            store.save()
    except (state.StateUnavailable, ValueError) as error:
        _log(f"could not mark the tresor as unsyncable: {error}")
        return False
    return True


def _clear_unsyncable(account: str, tresor_id: str) -> None:
    """A sync that started proves the tresor syncs here after all. Best effort:
    the snapshot clears the mark of a synced tresor anyway."""
    try:
        with state.StateStore() as store:
            store.clear_unsyncable(account, tresor_id)
            store.save()
    except (state.StateUnavailable, ValueError) as error:
        _log(f"could not clear the unsyncable mark: {error}")


# --- sync-disable --------------------------------------------------------------


def sync_disable(args: argparse.Namespace, ctx: Context) -> protocol.Envelope:
    refuse_dash(args.tresor_id)
    sync = sync_context(ctx, args.tresor_id, None)
    tresor = sync.tresor
    if not tresor.synced:
        return protocol.failed(PluginError("plugin.notSynced"))
    remembered = sync.remembered.get(tresor.id, "")
    if not remembered or remembered != tresor.sync_path:
        # v1's rule: never stop a sync whose folder the plugin hasn't safely remembered.
        return protocol.failed(PluginError(state.UNAVAILABLE, "remembered folder differs from the synced one"))

    result = cli.run(ctx.cli_path or "", ["sync", "--stop", tresor.id], mutating=True, env=ctx.env)
    if result.indeterminate:
        detail = result.error.description if result.error is not None else ""
        return protocol.indeterminate(PluginError("plugin.indeterminate", detail))
    if not result.ok:
        return protocol.failed(_read_failure(result, "sync --stop"))
    return protocol.done({"tresorId": tresor.id, "path": tresor.sync_path})


# --- sync-move -----------------------------------------------------------------


def _start(ctx: Context, tresor_id: str, folder: str) -> cli.CliResult:
    return cli.run(
        ctx.cli_path or "", ["sync", "--start", tresor_id, "--path", folder], mutating=True, env=ctx.env
    )


def _indeterminate(result: cli.CliResult, what: str) -> protocol.Envelope:
    detail = result.error.description if result.error is not None else ""
    return protocol.indeterminate(PluginError("plugin.indeterminate", f"{what}: {detail}" if detail else what))


def _cli_code(result: cli.CliResult) -> str:
    return result.error.code if result.error is not None else f"exit {result.exit_code}"


def _move_target(sync: SyncContext, args: argparse.Namespace, sync_root: Path) -> _Target:
    """The validated new folder; the default one is not created here."""
    try:
        if args.default:
            return _default_target(sync, sync_root)
        folder = validate_sync_folder(
            args.path, target_id=sync.tresor.id, must_exist=True, sync_root=sync_root, **_policy(sync)
        )
        return _Target(folder, used_default=False)
    except PathPolicyError:
        raise
    except ValueError as error:  # an unusable HOME
        raise PluginError("plugin.pathInvalid", str(error)) from error


def _check_not_current(target: Path, current: str) -> None:
    """Refuse the current folder, and folders inside it or containing it.

    Inside the current folder would nest the new sync in the old copy; a
    folder containing it would upload the old copy into the tresor.
    """
    if _same_folder(target, current):
        raise PluginError("plugin.pathSameAsCurrent")
    try:
        old = Path(os.path.realpath(current))
    except (OSError, ValueError) as error:
        raise PluginError("plugin.pathInvalid", str(error)) from error
    if paths_overlap(target, old):
        raise PluginError("plugin.pathOverlapsCurrent")


def _rollback(ctx: Context, sync: SyncContext, old: str, cause: str) -> protocol.Envelope | None:
    """Restart the sync at `old`; None when that worked, else the envelope to return."""
    result = _start(ctx, sync.tresor.id, old)
    if result.ok:
        _log(f"move failed ({cause}); the previous folder syncs again")
        return None
    if result.indeterminate:
        return _indeterminate(result, f"restarting the previous folder after {cause}")
    return protocol.failed(
        PluginError("plugin.rollbackFailed", f"{cause}; restarting the previous folder: {_cli_code(result)}")
    )


def sync_move(args: argparse.Namespace, ctx: Context) -> protocol.Envelope:
    """Move a synced tresor to another folder: stop, remember new, start there.

    Order of work, so a refusal changes nothing:
    0. a `-` id is refused; fresh context (as `sync-enable`);
    1. the tresor syncs and its folder is the remembered one (v1's rule,
       `plugin.notSynced` / `plugin.stateUnavailable`);
    2. the new folder (`--path`, existing; or `--default`, not yet created)
       passes the policy and isn't, isn't inside and doesn't contain the
       current one;
    3. always `move-folder` confirmation; a rerun needs `--confirmed
       --confirmed-path` naming the same folder (`plugin.folderChanged`);
    4. create the default folder if missing;
    5. `sync --stop`, remember the new folder, `sync --start` there.

    Rollback (v1): a failed state write restarts the old folder; a failed
    start restores the old remembered folder, then restarts the old folder
    (`plugin.rollbackFailed` if either fails, and the restart is skipped
    when the remembered folder couldn't be restored, so disable's rule
    still holds). A timed-out start is `indeterminate` with the new folder
    remembered and no competing restart. Files are never moved or deleted;
    an empty default folder this run created is removed after a rollback.
    """
    refuse_dash(args.tresor_id)
    sync = sync_context(ctx, args.tresor_id, args.account_key)
    tresor = sync.tresor
    if not tresor.synced:
        return protocol.failed(PluginError("plugin.notSynced"))
    old = sync.remembered.get(tresor.id, "")
    if not old or old != tresor.sync_path:
        return protocol.failed(PluginError(state.UNAVAILABLE, "remembered folder differs from the synced one"))

    target = _move_target(sync, args, ctx.settings.sync_root)
    _check_not_current(target.path, old)

    if not args.confirmed:
        count = _entry_count(target.path) if target.path.exists() else 0
        return protocol.needs_confirmation(
            MOVE_FOLDER,
            tresor_id=tresor.id,
            tresor_name=tresor.name,
            path=str(target.path),
            entry_count=count,
        )
    if not args.confirmed_path:
        return protocol.failed(PluginError("plugin.folderChanged", "--confirmed without --confirmed-path"))
    if not _same_folder(args.confirmed_path, target.path):
        return protocol.failed(PluginError("plugin.folderChanged", "the folder to use is not the confirmed one"))

    created: list[Path] = []
    if target.used_default:
        _create_default(sync, target, created)
    new = str(target.path)

    result = cli.run(ctx.cli_path or "", ["sync", "--stop", tresor.id], mutating=True, env=ctx.env)
    if result.indeterminate:
        locations.remove_created(created)
        return _indeterminate(result, "sync --stop")
    if not result.ok:
        locations.remove_created(created)
        return protocol.failed(_read_failure(result, "sync --stop"))

    try:
        _remember(sync.account, tresor.id, new)
    except PluginError as error:
        refusal = _rollback(ctx, sync, old, "saving the new folder failed")
        locations.remove_created(created)
        return refusal or protocol.failed(error)

    result = _start(ctx, tresor.id, new)
    if result.indeterminate:
        return _indeterminate(result, "sync --start")
    if result.ok:
        return protocol.done({"tresorId": tresor.id, "path": new, "previousPath": old, "usedDefault": target.used_default})

    cause = f"sync --start: {_cli_code(result)}"
    try:
        _remember(sync.account, tresor.id, old)
    except PluginError as error:
        return protocol.failed(PluginError("plugin.rollbackFailed", f"{cause}; restoring the saved folder: {error.detail}"))
    refusal = _rollback(ctx, sync, old, cause)
    locations.remove_created(created)
    return refusal or protocol.failed(_read_failure(result, "sync --start"))


# --- forget --------------------------------------------------------------------


def _forget(account: str, tresor_id: str, confirmed_path: str) -> None:
    """Drop the remembered folder if it is still the confirmed one."""
    try:
        with state.StateStore() as store:
            current = store.sync_paths(account).get(tresor_id, "")
            if not current:
                raise PluginError("plugin.notRemembered")
            if current != confirmed_path and not _same_folder(current, confirmed_path):
                raise PluginError("plugin.folderChanged", "the remembered folder changed")
            store.remove_sync_path(account, tresor_id)
            store.save()
    except PluginError:
        raise
    except (state.StateUnavailable, ValueError) as error:
        raise PluginError(state.WRITE_FAILED, str(error)) from error


def forget(args: argparse.Namespace, ctx: Context) -> protocol.Envelope:
    """Forget the remembered folder of a tresor that doesn't sync. Never touches files."""
    refuse_dash(args.tresor_id)
    sync = sync_context(ctx, args.tresor_id, args.account_key)
    tresor = sync.tresor
    if tresor.synced:
        return protocol.failed(PluginError("plugin.alreadySynced", "stop syncing before forgetting the folder"))
    remembered = sync.remembered.get(tresor.id, "")
    if not remembered:
        return protocol.failed(PluginError("plugin.notRemembered"))
    if not args.confirmed:
        return protocol.needs_confirmation(
            FORGET_FOLDER, tresor_id=tresor.id, tresor_name=tresor.name, path=remembered
        )
    if not args.confirmed_path:
        return protocol.failed(PluginError("plugin.folderChanged", "--confirmed without --confirmed-path"))
    _forget(sync.account, tresor.id, args.confirmed_path)
    return protocol.done({"tresorId": tresor.id, "path": remembered})


# --- unhide --------------------------------------------------------------------


def unhide(args: argparse.Namespace, ctx: Context) -> protocol.Envelope:
    """Forget unsyncable marks (T63) of the signed-in account: all, or one id.

    The way back for a tresor hidden by mistake. Changes nothing in
    Tresorit; the next snapshot lists the tresors again.
    """
    info = signed_in_status(ctx, args.account_key or None)
    wanted = args.tresor_id
    try:
        with state.StateStore() as store:
            marked = sorted(store.unsyncable(info.account))
            # Casefolded, like the snapshot's hiding and pruning.
            gone = [key for key in marked if wanted is None or key.casefold() == wanted.casefold()]
            store.keep_unsyncable(info.account, lambda key: key not in gone)
            store.save()
    except (state.StateUnavailable, ValueError) as error:
        raise PluginError(state.WRITE_FAILED, str(error)) from error
    return protocol.done({"count": len(gone), "tresorIds": gone})


# --- commands ------------------------------------------------------------------


def _configure_enable(parser: argparse.ArgumentParser) -> None:
    parser.add_argument("--account-key", required=True)
    parser.add_argument("--path", default="")
    parser.add_argument("--confirmed", action="store_true")
    parser.add_argument("--confirmed-path", default="")


def _configure_disable(parser: argparse.ArgumentParser) -> None:
    del parser  # only the tresor id


def _configure_move(parser: argparse.ArgumentParser) -> None:
    parser.add_argument("--account-key", required=True)
    where = parser.add_mutually_exclusive_group(required=True)
    where.add_argument("--path")
    where.add_argument("--default", action="store_true")
    parser.add_argument("--confirmed", action="store_true")
    parser.add_argument("--confirmed-path", default="")


def _configure_forget(parser: argparse.ArgumentParser) -> None:
    parser.add_argument("--account-key", required=True)
    parser.add_argument("--confirmed", action="store_true")
    parser.add_argument("--confirmed-path", default="")


def _configure_unhide(parser: argparse.ArgumentParser) -> None:
    parser.add_argument("--account-key", default="")


def _register() -> None:
    from .main import register

    register(
        "sync-enable", _configure_enable, sync_enable, tresor_id=True,
        help="start syncing a tresor (remembered or default folder unless --path)",
    )
    register(
        "sync-disable", _configure_disable, sync_disable, tresor_id=True,
        help="stop syncing a tresor; local files stay",
    )
    register(
        "sync-move", _configure_move, sync_move, tresor_id=True,
        help="move a synced tresor to another folder (--path or --default); files stay",
    )
    register(
        "forget", _configure_forget, forget, tresor_id=True,
        help="forget the remembered folder of a tresor that doesn't sync; files stay",
    )
    register(
        "unhide", _configure_unhide, unhide, tresor_id_optional=True,
        help="list tresors again that Tresorit refused to sync here (all, or `-- <id>`)",
    )


_register()
