"""Account commands: `logout`, `unlink` and the interactive `login` (contracts §2).

    logout [--confirmed]                    sign out (`tresorit-cli logout`)
    unlink --account-key K [--confirmed]    `tresorit-cli logout --unlink`; synced files stay
    login [--method email|sso]              plain text, run inside a terminal

`logout` and `unlink` need a running daemon and a signed-in account, and
always ask for confirmation first (`sign-out`, `unlink-device`). `unlink`
also needs `--account-key` to match the account signed in now, so a dialog
opened for one account can't unlink another. The plugin never sends
`logout --wipe` (it deletes synced files); `cli.build_argv` refuses it too.

Remembered sync folders in the state file are kept on sign-out and unlink,
so signing back in can resume syncing to the same folders. The account's
sync history (the file names behind RECENT, T58) is cleared once either
succeeds.

`login` starts the daemon if it isn't running, says who is signed in if
someone already is, and otherwise runs `tresorit-cli login` attached to the
terminal: the CLI asks for the password and the 2FA code itself.
"""

from __future__ import annotations

import argparse
import os
import sys
import time
from typing import TYPE_CHECKING

from . import cli, protocol, state
from .errors import PluginError, from_cli_error, lookup, trim_detail
from .daemon_process import read_status
from .parse import ParseError, StatusInfo

if TYPE_CHECKING:
    from .main import Context

__all__ = [
    "LOGOUT_ARGS",
    "UNLINK_ARGS",
    "login",
    "logout",
    "unlink",
]

LOGOUT_ARGS = ("logout",)
UNLINK_ARGS = ("logout", "--unlink")

KIND_SIGN_OUT = "sign-out"
KIND_UNLINK = "unlink-device"

METHOD_EMAIL = "email"
METHOD_SSO = "sso"

# How long `login` waits for the daemon to report `running` after `start`.
START_WAIT_SECONDS = 20.0
START_POLL_SECONDS = 0.5

EXIT_CANCELLED_EOF = 2
EXIT_CANCELLED_INTERRUPT = 130

DAEMON_UNREACHABLE = "unreachable"


# --- shared --------------------------------------------------------------------


def _read_status(ctx: Context) -> StatusInfo:
    """`status`, parsed. Raises PluginError when it can't be read."""
    assert ctx.cli_path is not None
    result = cli.run(ctx.cli_path, ["status"], mutating=False, env=ctx.env)
    if not result.ok:
        if result.error is not None:
            raise from_cli_error(result.error)
        raise PluginError("plugin.unknown", f"status exited with {result.exit_code}")
    try:
        return read_status(result.stdout, ctx.env)
    except ParseError as error:
        raise PluginError("plugin.parseFailed", f"status: {error.code}") from None


def _signed_in(ctx: Context) -> StatusInfo:
    """The status, if the daemon runs and someone is signed in; else PluginError."""
    info = _read_status(ctx)
    if info.daemon_state == DAEMON_UNREACHABLE:
        raise PluginError("plugin.daemonUnreachable", "daemon state: unreachable")
    if not info.running:
        raise PluginError("plugin.daemonStopped")
    if not info.authenticated:
        raise PluginError("plugin.signedOut")
    return info


def _mutate(ctx: Context, args: tuple[str, ...]) -> protocol.Envelope:
    assert ctx.cli_path is not None
    result = cli.run(ctx.cli_path, list(args), mutating=True, env=ctx.env)
    if result.indeterminate:
        assert result.error is not None
        return protocol.indeterminate(PluginError(result.error.code, result.error.description))
    if result.error is not None:
        return protocol.failed(from_cli_error(result.error))
    if result.exit_code != 0:
        return protocol.failed(
            PluginError("plugin.unknown", f"{' '.join(args)} exited with {result.exit_code}")
        )
    return protocol.done()


# --- logout / unlink -------------------------------------------------------------


def _forget_history(account: str, envelope: protocol.Envelope) -> protocol.Envelope:
    """After a successful sign-out or unlink, drop the account's sync history.

    The action already happened, so a state failure is only logged.
    """
    if envelope[1] != protocol.EXIT_DONE:
        return envelope
    try:
        with state.StateStore() as store:
            store.forget_recent(account)
            store.save()
    except (state.StateUnavailable, ValueError, OSError) as error:
        print(f"sync history not cleared: {error}", file=sys.stderr)
    return envelope


def logout(args: argparse.Namespace, ctx: Context) -> protocol.Envelope:
    info = _signed_in(ctx)
    if not args.confirmed:
        return protocol.needs_confirmation(KIND_SIGN_OUT)
    return _forget_history(info.account, _mutate(ctx, LOGOUT_ARGS))


def unlink(args: argparse.Namespace, ctx: Context) -> protocol.Envelope:
    info = _signed_in(ctx)
    if not args.account_key or state.account_key(info.account) != args.account_key:
        raise PluginError("plugin.accountChanged")
    if not args.confirmed:
        return protocol.needs_confirmation(KIND_UNLINK)
    return _forget_history(info.account, _mutate(ctx, UNLINK_ARGS))


def _configure_logout(parser: argparse.ArgumentParser) -> None:
    parser.add_argument("--confirmed", action="store_true")


def _configure_unlink(parser: argparse.ArgumentParser) -> None:
    parser.add_argument("--account-key", required=True, metavar="K")
    parser.add_argument("--confirmed", action="store_true")


# --- login (interactive) -----------------------------------------------------------


class _Cancelled(Exception):
    def __init__(self, exit_code: int) -> None:
        super().__init__("cancelled")
        self.exit_code = exit_code


def _say(text: str = "") -> None:
    sys.stdout.write(text + "\n")
    sys.stdout.flush()


def _ask(prompt: str) -> str:
    """One line from stdin, read byte by byte.

    `input()` would read ahead on a pipe and swallow the lines meant for the
    CLI (the password, the 2FA code). On a terminal it's the same: the line
    discipline hands over one edited line. EOF before a newline cancels.
    """
    sys.stdout.write(prompt)
    sys.stdout.flush()
    data = bytearray()
    while True:
        try:
            byte = os.read(0, 1)
        except InterruptedError:
            continue
        except OSError:
            byte = b""
        if not byte:
            raise _Cancelled(EXIT_CANCELLED_EOF)
        if byte == b"\n":
            return data.decode("utf-8", "replace").rstrip("\r")
        data += byte


def _clean(text: str) -> str:
    """Text from Tresorit, safe to print on a terminal (no escape sequences)."""
    return trim_detail(text, limit=200)


def _choose_method() -> str:
    _say("Sign in to Tresorit")
    _say("  1) Email and password")
    _say("  2) Company sign-in (SSO)")
    while True:
        answer = _ask("Choose 1 or 2 [1]: ").strip()
        if answer in ("", "1"):
            return METHOD_EMAIL
        if answer == "2":
            return METHOD_SSO
        _say("Type 1 or 2, then press Enter.")


def _ask_email() -> str:
    while True:
        email = _ask("Email: ").strip()
        if not email:
            _say("Enter the email address you use for Tresorit.")
            continue
        if email.startswith("-") or any(c.isspace() or not c.isprintable() for c in email):
            _say("That doesn't look like an email address. Try again.")
            continue
        return email


def _ensure_running(ctx: Context) -> StatusInfo:
    """The status, after starting the daemon if it was stopped."""
    assert ctx.cli_path is not None
    info = _read_status(ctx)
    if info.daemon_state == DAEMON_UNREACHABLE:
        raise PluginError("plugin.daemonUnreachable", "daemon state: unreachable")
    if info.running:
        return info
    _say("Starting Tresorit…")
    result = cli.run(ctx.cli_path, ["start"], mutating=True, env=ctx.env)
    if result.error is not None and not result.indeterminate:
        raise from_cli_error(result.error)
    deadline = time.monotonic() + START_WAIT_SECONDS
    while True:
        info = _read_status(ctx)
        if info.running:
            return info
        if time.monotonic() >= deadline:
            raise PluginError("plugin.daemonStopped", "still not running after start")
        time.sleep(START_POLL_SECONDS)


def _login_failed(result: cli.CliResult) -> int:
    if result.error is not None:
        _key, message = lookup(result.error.code)
    else:
        _key, message = lookup("plugin.unknown")
    _say()
    _say(f"Sign-in failed. {message}")
    return result.exit_code if result.exit_code not in (0, EXIT_CANCELLED_INTERRUPT) else 1


def login(args: argparse.Namespace, ctx: Context) -> int:
    assert ctx.cli_path is not None
    try:
        info = _ensure_running(ctx)
        if info.authenticated:
            _say(f"Already signed in as {_clean(info.account)}.")
            return protocol.EXIT_DONE
        method = args.method or _choose_method()
        if method == METHOD_EMAIL:
            command = ["login", "--email", _ask_email(), "--password-on-stdin"]
        else:
            _say("Continue in your browser to sign in with your company account.")
            command = ["login", "--sso"]
        result = cli.run_interactive(ctx.cli_path, command, env=ctx.env)
    except _Cancelled as cancelled:
        return _cancelled(cancelled.exit_code)
    except KeyboardInterrupt:
        return _cancelled(EXIT_CANCELLED_INTERRUPT)
    except PluginError as error:
        _say(error.message)
        return protocol.EXIT_FAILED

    if result.exit_code == EXIT_CANCELLED_INTERRUPT and result.error is None:
        return _cancelled(EXIT_CANCELLED_INTERRUPT)  # the CLI got Ctrl-C
    if not result.ok:
        return _login_failed(result)
    _say()
    _say("Signed in. You can close this window.")
    return protocol.EXIT_DONE


def _cancelled(exit_code: int) -> int:
    _say()
    _say("Sign-in cancelled.")
    return exit_code


def _configure_login(parser: argparse.ArgumentParser) -> None:
    parser.add_argument("--method", choices=(METHOD_EMAIL, METHOD_SSO), default="")


def _register() -> None:
    from .main import register

    register("logout", _configure_logout, logout, help="sign out of Tresorit")
    register("unlink", _configure_unlink, unlink, help="unlink this device; synced files stay")
    register(
        "login", _configure_login, login, interactive=True,
        help="sign in, interactively (run inside a terminal)",
    )


_register()
