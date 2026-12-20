"""Pause and resume Tresorit (contracts §2, §3).

    start            tresorit-cli start          (no error when already running)
    stop             tresorit-cli stop           (no error when already stopped)

Neither asks for confirmation. A mutation that runs out of time is
`indeterminate` (exit 4): it may have happened, so the UI re-reads the
status instead of reporting a failure.
"""

from __future__ import annotations

import argparse
from typing import TYPE_CHECKING

from . import cli, protocol
from .errors import PluginError, from_cli_error

if TYPE_CHECKING:
    from .main import Context

__all__ = ["run_mutation"]


def _failure(result: cli.CliResult, what: str) -> PluginError:
    if result.error is not None:
        return from_cli_error(result.error)
    return PluginError("plugin.unknown", f"{what} exited with {result.exit_code}")


def run_mutation(ctx: Context, args: list[str], data: dict[str, str] | None = None) -> protocol.Envelope:
    """Run one mutating CLI command and turn its result into an envelope."""
    assert ctx.cli_path is not None  # registered with requires_cli=True
    result = cli.run(ctx.cli_path, args, mutating=True, env=ctx.env)
    if result.indeterminate:
        return protocol.indeterminate(_failure(result, args[0]))
    if not result.ok:
        return protocol.failed(_failure(result, args[0]))
    return protocol.done(data)


# --- start / stop ----------------------------------------------------------------


def _start(args: argparse.Namespace, ctx: Context) -> protocol.Envelope:
    del args
    return run_mutation(ctx, ["start"])


def _stop(args: argparse.Namespace, ctx: Context) -> protocol.Envelope:
    del args
    return run_mutation(ctx, ["stop"])


def _register() -> None:
    from .main import register

    register("start", None, _start, help="start (resume) the Tresorit daemon")
    register("stop", None, _stop, help="stop (pause) the Tresorit daemon")


_register()
