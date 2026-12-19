"""`sync-enable` and `sync-disable`: start and stop syncing one tresor (contracts §2, §3, §9).

    sync-enable --account-key K [--path P] [--confirmed --confirmed-path P] -- <id>
    sync-disable -- <id>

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
from .parse import ParseError, ParseWarning, StatusInfo, TresorRow, parse_status, parse_tresors
from .paths import PathPolicyError, folder_entry_count, validate_sync_folder, validate_sync_root

if TYPE_CHECKING:
    from .main import Context

__all__ = ["SyncContext", "find_tresor", "refuse_dash", "sync_context", "sync_disable", "sync_enable"]

DAEMON_UNREACHABLE = "unreachable"
MERGE_FOLDER = "merge-folder"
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


def sync_context(ctx: Context, tresor_id: str, account_key: str | None) -> SyncContext:
    """Fresh `status` + `tresors`, checked; raises `PluginError` on any refusal.

    Requires a running, signed-in daemon (`plugin.daemonStopped`,
    `plugin.signedOut`, `plugin.daemonUnreachable`), the account `account_key`
    names when given (`plugin.accountChanged`) and exactly one tresor with
    `tresor_id` (`plugin.tresorNotFound`).
    """
    assert ctx.cli_path is not None  # the commands are registered with requires_cli
    result = cli.run(ctx.cli_path, ["status"], mutating=False, env=ctx.env)
    if not result.ok:
        raise _read_failure(result, "status")
    try:
        info: StatusInfo = parse_status(result.stdout)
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
        try:
            _remember(sync.account, tresor.id, previous)
        except PluginError as error:
            _log(f"could not restore the remembered folder: {error.detail}")
        locations.remove_created(created)
        return protocol.failed(_read_failure(result, "sync --start"))
    return protocol.done({"tresorId": tresor.id, "path": folder, "usedDefault": target.used_default})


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


# --- commands ------------------------------------------------------------------


def _configure_enable(parser: argparse.ArgumentParser) -> None:
    parser.add_argument("--account-key", required=True)
    parser.add_argument("--path", default="")
    parser.add_argument("--confirmed", action="store_true")
    parser.add_argument("--confirmed-path", default="")


def _configure_disable(parser: argparse.ArgumentParser) -> None:
    del parser  # only the tresor id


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


_register()
