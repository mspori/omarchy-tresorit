"""Pause and resume Tresorit, mount and unmount Tresorit Drive (contracts §2, §3).

    start            tresorit-cli start          (no error when already running)
    stop             tresorit-cli stop           (no error when already stopped)
    drive-mount      tresorit-cli drive --mount <path>   [--path P], default ~/TresoritDrive
    drive-unmount    tresorit-cli drive --unmount

None of them asks for confirmation. A mutation that runs out of time is
`indeterminate` (exit 4): it may have happened, so the UI re-reads the
status instead of reporting a failure.

`drive-mount` first reads `status` and `tresors` (together): Tresorit must be
running and signed in, and the folder must pass `paths.validate_drive_folder`
against every synced and remembered tresor folder and the sync root. A
request for the folder Drive is already mounted at is `done` without calling
the CLI; one inside the current mount is refused without touching it, since
stat()ing a hung FUSE mount would hang the helper.

A drive command whose CLI error trace names a missing library (the real CLI
without FUSE 2 answers `UnexpectedError` with an `AsyncAPILibraryNotFound`
trace, exit 2) fails with `plugin.driveNeedsFuse`. A failed mount removes the
mount folder again when this call created it and it is still empty (the CLI
creates it before it finds out it can't mount): `rmdir`, never recursive.
"""

from __future__ import annotations

import argparse
import os
import sys
from typing import TYPE_CHECKING

from . import cli, protocol, state
from .errors import PluginError, from_cli_error
from .daemon_process import read_status
from .parse import ParseError, ParseWarning, parse_tresors
from .paths import validate_drive_folder

if TYPE_CHECKING:
    from .main import Context

__all__ = ["DEFAULT_DRIVE_FOLDER", "run_mutation"]

DEFAULT_DRIVE_FOLDER = "TresoritDrive"

CODE_INVALID_DRIVE_PATH = "CLIInvalidDriveMountPath"
CODE_PARSE_FAILED = "plugin.parseFailed"
CODE_DRIVE_NEEDS_FUSE = "plugin.driveNeedsFuse"
LIBRARY_NOT_FOUND = "LibraryNotFound"


def _log(message: str) -> None:
    print(f"actions_daemon: {message}", file=sys.stderr)


def _failure(result: cli.CliResult, what: str) -> PluginError:
    if result.error is not None:
        return from_cli_error(result.error)
    return PluginError("plugin.unknown", f"{what} exited with {result.exit_code}")


def _drive_failure(result: cli.CliResult, what: str) -> PluginError:
    error = result.error
    if error is not None and LIBRARY_NOT_FOUND in error.trace:
        return from_cli_error(error, CODE_DRIVE_NEEDS_FUSE)
    return _failure(result, what)


def run_mutation(ctx: Context, args: list[str], data: dict[str, str] | None = None) -> protocol.Envelope:
    """Run one mutating CLI command and turn its result into an envelope."""
    assert ctx.cli_path is not None  # registered with requires_cli=True
    result = cli.run(ctx.cli_path, args, mutating=True, env=ctx.env)
    return _envelope(result, args, data)


def _envelope(
    result: cli.CliResult, args: list[str], data: dict[str, str] | None = None
) -> protocol.Envelope:
    failure = _drive_failure if args[0] == "drive" else _failure
    if result.indeterminate:
        return protocol.indeterminate(failure(result, args[0]))
    if not result.ok:
        return protocol.failed(failure(result, args[0]))
    return protocol.done(data)


# --- start / stop ----------------------------------------------------------------


def _start(args: argparse.Namespace, ctx: Context) -> protocol.Envelope:
    del args
    return run_mutation(ctx, ["start"])


def _stop(args: argparse.Namespace, ctx: Context) -> protocol.Envelope:
    del args
    return run_mutation(ctx, ["stop"])


# --- drive -------------------------------------------------------------------------


def _home(ctx: Context) -> str:
    return ctx.env.get("HOME") or os.path.expanduser("~")


def _lexical(text: str, home: str) -> str:
    """`~`-expanded and normalised without touching the filesystem; "" if relative."""
    if text == "~" or text.startswith("~/"):
        text = home + text[1:]
    if not os.path.isabs(text):
        return ""
    return os.path.normpath(text)


def _inside_lexically(inner: str, outer: str) -> bool:
    return inner == outer or inner.startswith(outer.rstrip("/") + "/")


def _remembered(account: str) -> dict[str, str]:
    """Remembered folders of this account; {} (logged) when the state can't be read."""
    try:
        with state.StateStore(shared=True) as store:
            return store.sync_paths(account)
    except state.StateUnavailable as error:
        _log(f"remembered folders unavailable: {error}")
        return {}


def _configure_drive_mount(parser: argparse.ArgumentParser) -> None:
    parser.add_argument("--path", default="", metavar="P")


def _drive_mount(args: argparse.Namespace, ctx: Context) -> protocol.Envelope:
    assert ctx.cli_path is not None
    status_result, tresors_result = cli.run_many(ctx.cli_path, [["status"], ["tresors"]], env=ctx.env)
    if not status_result.ok:
        raise _failure(status_result, "status")
    try:
        info = read_status(status_result.stdout, ctx.env)
    except ParseError as error:
        raise PluginError(CODE_PARSE_FAILED, f"status: {error.code}") from error
    if info.daemon_state == "unreachable":
        raise PluginError("plugin.daemonUnreachable", "daemon state: unreachable")
    if not info.running:
        raise PluginError("plugin.daemonStopped")
    if not info.authenticated:
        raise PluginError("plugin.signedOut")

    if not tresors_result.ok:
        raise _failure(tresors_result, "tresors")
    warnings: list[ParseWarning] = []
    rows = parse_tresors(tresors_result.stdout, warnings)
    if warnings:
        # A skipped line may be a synced tresor whose folder Drive must not overlap.
        raise PluginError(CODE_PARSE_FAILED, f"tresors: {len(warnings)} unreadable line(s)")

    home = _home(ctx)
    raw = args.path or os.path.join(home, DEFAULT_DRIVE_FOLDER)
    requested = _lexical(raw, home)
    current = _lexical(info.drive_mount_path, home) if info.drive_mount_path else ""
    if requested and current:
        if requested == current:
            return protocol.done({"path": current})
        if _inside_lexically(requested, current):
            raise PluginError(CODE_INVALID_DRIVE_PATH, f"inside the current Drive mount: {raw}")

    resolved = validate_drive_folder(
        raw,
        home=home,
        synced_paths={row.id: row.sync_path for row in rows if row.synced and row.sync_path},
        remembered_paths=_remembered(info.account),
        sync_root=ctx.settings.sync_root,
    )
    existed = os.path.lexists(resolved)
    mount_args = ["drive", "--mount", str(resolved)]
    result = cli.run(ctx.cli_path, mount_args, mutating=True, env=ctx.env)
    if not existed and not result.ok and not result.indeterminate:
        _remove_created_folder(str(resolved))
    return _envelope(result, mount_args, {"path": str(resolved)})


def _remove_created_folder(path: str) -> None:
    """Remove the mount folder a failed mount left behind, only if it is an empty folder.

    Called only when the folder didn't exist before this call. `rmdir` refuses
    a non-empty folder, and a symlink is left alone, so nothing else is lost.
    """
    try:
        if os.path.islink(path) or not os.path.isdir(path):
            return
        os.rmdir(path)
    except OSError as error:
        _log(f"left the mount folder after a failed mount: {error.strerror}")


def _drive_unmount(args: argparse.Namespace, ctx: Context) -> protocol.Envelope:
    del args
    return run_mutation(ctx, ["drive", "--unmount"])


def _register() -> None:
    from .main import register

    register("start", None, _start, help="start (resume) the Tresorit daemon")
    register("stop", None, _stop, help="stop (pause) the Tresorit daemon")
    register(
        "drive-mount", _configure_drive_mount, _drive_mount,
        help="mount Tresorit Drive (default ~/TresoritDrive)",
    )
    register("drive-unmount", None, _drive_unmount, help="unmount Tresorit Drive")


_register()
