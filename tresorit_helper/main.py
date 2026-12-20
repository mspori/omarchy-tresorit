"""Command line of the helper: global options, command registry, envelope.

    python3 -I helper.py [--sync-root PATH] [--recent-limit N] <command> [options] [-- <tresor id>]
    python3 -I helper.py --list-message-keys

A command that acts on a tresor takes its id as the last argument, after a
literal `--` (contracts §2): ids are tresor names and may start with `-`, so
the command line is split at the first `--` before argparse sees it. The one
argument after it is the id, verbatim, even `--confirmed` or `--`. Callers
should pass option values in `--option=value` form when a value may start
with `-`.

Every run prints exactly one JSON object on stdout (contracts §2, §3), except
`--list-message-keys`, which prints one message key per line, and commands
registered with `interactive=True` (`login`), which talk to a person in a
terminal in plain text. Diagnostics and tracebacks go to stderr.

Commands live in their own modules. A module registers itself on import:

    from .main import register, register_message_keys

    def configure(parser): parser.add_argument("tresor_id")
    def handle(args, ctx): return protocol.done({...})

    register("sync-disable", configure, handle, tresor_id=True)  # args.tresor_id
    register_message_keys(["error.plugin.somethingNew"])   # only if not in errors.py

and adds its module name to `COMMAND_MODULES` below. A handler gets the
parsed `argparse.Namespace` and a `Context`, and returns
`(payload, exit_code)`. For action commands that is a `protocol.Envelope`
from `done()`, `failed()` etc. (contracts §3). `status`, `activity` and
`recent` print their own objects instead of an envelope (contracts §4, §5):
they return `(snapshot_dict, exit_code)`, and main prints the dict as is. A
`PluginError` a handler raises becomes a `failed` envelope; any other
exception a `plugin.unknown` one.

An interactive handler keeps the real stdout, writes its own plain text and
returns just the exit code (an `int`). A command line it can't parse still
gets the JSON usage envelope; a crash prints a plain line instead.

Handlers run with file descriptor 1 pointed at stderr, so nothing they do,
`print()`, `os.write(1, …)` or a child process, can reach stdout; only the
final object is written there.
"""

from __future__ import annotations

import argparse
import contextlib
import importlib
import os
import re
import sys
import traceback
from collections.abc import Callable, Iterable, Iterator, Mapping, Sequence
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, NoReturn

from . import cli, errors, protocol
from .errors import PluginError

__all__ = [
    "COMMAND_MODULES",
    "DEFAULT_RECENT_LIMIT",
    "DEFAULT_SYNC_FOLDER",
    "Command",
    "Context",
    "Settings",
    "commands",
    "main",
    "message_keys",
    "register",
    "register_message_keys",
    "resolve_sync_root",
]

# Modules (relative to this package) that register commands when imported.
# Later tasks append theirs, e.g. ".snapshot", ".actions_sync".
COMMAND_MODULES: tuple[str, ...] = (".snapshot", ".actions_daemon", ".actions_account", ".actions_sync", ".activity")

DEFAULT_SYNC_FOLDER = "Tresorit"
DEFAULT_RECENT_LIMIT = 25  # contracts §7 `recentFilesLimit`
RECENT_LIMIT_MAX = 1000
ID_SEPARATOR = "--"

Handler = Callable[[argparse.Namespace, "Context"], protocol.Envelope]
Configure = Callable[[argparse.ArgumentParser], None]


@dataclass(frozen=True)
class Command:
    name: str
    configure: Configure | None
    handler: Handler
    requires_cli: bool = True
    hidden: bool = False
    help: str = ""
    tresor_id: bool = False
    interactive: bool = False
    tresor_id_optional: bool = False


@dataclass(frozen=True)
class Settings:
    """Global options, resolved. `sync_root` is `~`-expanded, not yet policy-checked."""

    sync_root: Path
    recent_limit: int = DEFAULT_RECENT_LIMIT


@dataclass
class Context:
    """What every handler gets besides its arguments.

    `cli_path` is None only for commands registered with `requires_cli=False`
    when tresorit-cli isn't installed. `state` is a plain attribute for now;
    the state store (T14) fills it in.
    """

    cli_path: str | None
    settings: Settings
    env: Mapping[str, str] = field(default_factory=lambda: os.environ)
    state: Any = None


_COMMANDS: dict[str, Command] = {}
_MESSAGE_KEYS: set[str] = set()
_loaded = False


def register(
    name: str,
    configure_parser: Configure | None,
    handler: Handler,
    *,
    requires_cli: bool = True,
    hidden: bool = False,
    help: str = "",
    tresor_id: bool = False,
    interactive: bool = False,
    tresor_id_optional: bool = False,
) -> Command:
    """Add a command. Registering a name twice is a programming error.

    With `tresor_id=True` the command requires `-- <id>` at the end of its
    command line and gets the id as `args.tresor_id`; without it, `--` is a
    usage error. With `interactive=True` the handler writes plain text to the
    real stdout and returns an `int` exit code (see the module docstring).
    With `tresor_id_optional=True` (implies `tresor_id`) the `-- <id>` may
    be left out, and `args.tresor_id` is then None.
    """
    if name in _COMMANDS:
        raise ValueError(f"command {name!r} is already registered")
    command = Command(
        name, configure_parser, handler, requires_cli, hidden, help,
        tresor_id or tresor_id_optional, interactive, tresor_id_optional,
    )
    _COMMANDS[name] = command
    return command


def register_message_keys(keys: Iterable[str]) -> None:
    """Message keys a command emits that aren't in `errors.all_message_keys()`."""
    for key in keys:
        if not isinstance(key, str) or not key.strip():
            raise ValueError(f"invalid message key {key!r}")
        _MESSAGE_KEYS.add(key.strip())


def commands() -> dict[str, Command]:
    _load_commands()
    return dict(_COMMANDS)


def message_keys() -> list[str]:
    """Every key the helper can emit, sorted and unique."""
    _load_commands()
    return sorted(set(errors.all_message_keys()) | _MESSAGE_KEYS)


def _load_commands() -> None:
    global _loaded
    if _loaded:
        return
    _loaded = True
    for module in COMMAND_MODULES:
        importlib.import_module(module, __package__)


# --- Built-in hidden command -----------------------------------------------


def _configure_selftest(parser: argparse.ArgumentParser) -> None:
    parser.add_argument("--crash", action="store_true", help=argparse.SUPPRESS)


def _selftest(args: argparse.Namespace, ctx: Context) -> protocol.Envelope:
    """For tests: `done({"ok": true})`, or an uncaught exception with `--crash`."""
    if args.crash:
        print("selftest: printed to stdout by a handler", flush=True)
        raise RuntimeError("selftest crash")
    return protocol.done({"ok": True})


register("selftest", _configure_selftest, _selftest, requires_cli=False, hidden=True)


def _configure_selftest_tresor(parser: argparse.ArgumentParser) -> None:
    parser.add_argument("--account-key", default="")
    parser.add_argument("--path", default="")
    parser.add_argument("--confirmed", action="store_true")


def _selftest_tresor(args: argparse.Namespace, ctx: Context) -> protocol.Envelope:
    """For tests: echoes how a `… -- <id>` command line was parsed."""
    return protocol.done({
        "tresorId": args.tresor_id,
        "accountKey": args.account_key,
        "path": args.path,
        "confirmed": args.confirmed,
    })


register(
    "selftest-tresor", _configure_selftest_tresor, _selftest_tresor,
    requires_cli=False, hidden=True, tresor_id=True,
)


# --- Settings ----------------------------------------------------------------


def resolve_sync_root(value: str | None, env: Mapping[str, str] | None = None) -> Path:
    """Empty -> `~/Tresorit`; a leading `~` expands to HOME (contracts §9)."""
    environ = os.environ if env is None else env
    home = Path(environ.get("HOME") or str(Path.home()))
    text = (value or "").strip()
    if not text:
        return home / DEFAULT_SYNC_FOLDER
    if text == "~":
        return home
    if text.startswith("~/"):
        return home / text[2:]
    return Path(os.path.expanduser(text))


_DIGITS = re.compile(r"[0-9]+")


def _recent_limit(text: str) -> int:
    # int() would also take " 5", "+5", "1_0" and non-ASCII digits like "٣".
    if not _DIGITS.fullmatch(text):
        raise argparse.ArgumentTypeError(f"not a whole number: {text!r}")
    value = int(text, 10)
    if not 1 <= value <= RECENT_LIMIT_MAX:
        raise argparse.ArgumentTypeError(f"must be between 1 and {RECENT_LIMIT_MAX}: {value}")
    return value


# --- Parsing -------------------------------------------------------------------


class _UsageError(Exception):
    pass


class _Parser(argparse.ArgumentParser):
    """Never prints to stdout or exits: errors and --help become `_UsageError`."""

    def error(self, message: str) -> NoReturn:
        raise _UsageError(f"{self.prog}: {message}")

    def exit(self, status: int = 0, message: str | None = None) -> NoReturn:
        if message:
            sys.stderr.write(message)
        raise _UsageError(message.strip() if message else f"{self.prog}: help requested")

    def print_help(self, file: Any = None) -> None:
        super().print_help(sys.stderr)

    def print_usage(self, file: Any = None) -> None:
        super().print_usage(sys.stderr)


def _build_parser() -> _Parser:
    # allow_abbrev=False: `--conf` must not mean `--confirmed`, nor `--sync` `--sync-root`.
    parser = _Parser(prog="helper.py", description="Tresorit plugin helper.", allow_abbrev=False)
    parser.add_argument("--sync-root", default="", metavar="PATH")
    parser.add_argument("--recent-limit", type=_recent_limit, default=DEFAULT_RECENT_LIMIT, metavar="N")
    parser.add_argument("--list-message-keys", action="store_true")
    sub = parser.add_subparsers(dest="command", metavar="<command>")
    for name, command in _COMMANDS.items():
        kwargs: dict[str, Any] = {}
        if not command.hidden and command.help:
            kwargs["help"] = command.help
        child = sub.add_parser(name, allow_abbrev=False, **kwargs)
        if command.configure is not None:
            command.configure(child)
    return parser


# --- Running -------------------------------------------------------------------


@contextlib.contextmanager
def _stdout_to_stderr() -> Iterator[None]:
    """Point fd 1 (and `sys.stdout`) at stderr, then restore it.

    Covers `print()`, `os.write(1, …)` and child processes, which inherit
    fd 1. If fd 1 can't be duplicated (closed), only `sys.stdout` moves.
    """
    for stream in (sys.stdout, sys.__stdout__):
        with contextlib.suppress(Exception):
            if stream is not None:
                stream.flush()
    saved: int | None = None
    with contextlib.suppress(OSError):
        saved = os.dup(1)
        try:
            os.dup2(2, 1)
        except OSError:
            os.close(saved)
            saved = None
    try:
        with contextlib.redirect_stdout(sys.stderr):
            yield
    finally:
        if saved is not None:
            # Text the handler buffered on the real sys.stdout belongs to stderr.
            with contextlib.suppress(Exception):
                if sys.__stdout__ is not None:
                    sys.__stdout__.flush()
            os.dup2(saved, 1)
            os.close(saved)


def _crash(exc: BaseException) -> protocol.Envelope:
    traceback.print_exception(exc, file=sys.stderr)
    return protocol.failed(PluginError("plugin.unknown", type(exc).__name__))


def _split_tresor_id(argv: Sequence[str]) -> tuple[list[str], list[str] | None]:
    """Split at the first literal `--`: (options, the arguments after it or None)."""
    arguments = list(argv)
    if ID_SEPARATOR not in arguments:
        return arguments, None
    index = arguments.index(ID_SEPARATOR)
    return arguments[:index], arguments[index + 1:]


def _check_tresor_id(command: Command, tail: list[str] | None, args: argparse.Namespace) -> None:
    prefix = f"helper.py {command.name}: "
    if not command.tresor_id:
        if tail is not None:
            raise _UsageError(prefix + "takes no tresor id (unexpected '--')")
        return
    if tail is None:
        if command.tresor_id_optional:
            args.tresor_id = None
            return
        raise _UsageError(prefix + "the tresor id must come last, after '--'")
    if len(tail) != 1:
        raise _UsageError(prefix + f"expected exactly one tresor id after '--', got {len(tail)}")
    if not tail[0]:
        raise _UsageError(prefix + "the tresor id is empty")
    args.tresor_id = tail[0]


def _run(argv: Sequence[str], env: Mapping[str, str]) -> protocol.Envelope | int | None:
    """The envelope to print, None when the output was already written, or
    the exit code of an interactive command."""
    with _stdout_to_stderr():  # command modules print nothing at import either
        _load_commands()
    parser = _build_parser()
    head, tail = _split_tresor_id(argv)
    try:
        args = parser.parse_args(head)
        if args.command:
            _check_tresor_id(_COMMANDS[args.command], tail, args)
        elif tail is not None:
            raise _UsageError("helper.py: unexpected '--' without a command")
    except _UsageError as exc:
        print(str(exc), file=sys.stderr)
        return protocol.usage_error(str(exc))

    if args.list_message_keys:
        if args.command:
            return protocol.usage_error("--list-message-keys takes no command")
        protocol.write("".join(key + "\n" for key in message_keys()))  # survives a closed pipe
        return None
    if not args.command:
        parser.print_usage()
        return protocol.usage_error("helper.py: a command is required")

    command = _COMMANDS[args.command]
    cli_path = cli.find_cli(env)
    if cli_path is None and command.requires_cli:
        if command.interactive:
            return _interactive_failure(PluginError("plugin.notInstalled").message)
        return protocol.failed(PluginError("plugin.notInstalled"))

    ctx = Context(
        cli_path=cli_path,
        settings=Settings(resolve_sync_root(args.sync_root, env), args.recent_limit),
        env=env,
    )
    if command.interactive:
        return _run_interactive(command, args, ctx)
    try:
        # Nothing a handler prints may corrupt the one JSON object.
        with _stdout_to_stderr():
            result = command.handler(args, ctx)
    except PluginError as exc:
        return protocol.failed(exc)
    except BaseException as exc:  # noqa: BLE001 - every crash becomes an envelope
        return _crash(exc)
    if not (
        isinstance(result, tuple)
        and len(result) == 2
        and isinstance(result[0], dict)
        and isinstance(result[1], int)
    ):
        return _crash(TypeError(f"command {command.name!r} returned {type(result).__name__}, not an envelope"))
    return result


def _interactive_failure(message: str) -> int:
    print(message, flush=True)
    return protocol.EXIT_FAILED


def _run_interactive(command: Command, args: argparse.Namespace, ctx: Context) -> int:
    try:
        result = command.handler(args, ctx)
    except PluginError as exc:
        return _interactive_failure(exc.message)
    except Exception as exc:  # noqa: BLE001 - a plain line, not a traceback, for the person
        traceback.print_exception(exc, file=sys.stderr)
        return _interactive_failure(PluginError("plugin.unknown").message)
    if not isinstance(result, int) or isinstance(result, bool):
        return _interactive_failure(PluginError("plugin.unknown").message)
    return result


def main(argv: Sequence[str] | None = None, env: Mapping[str, str] | None = None) -> int:
    """Run the helper and return its exit code (contracts §3)."""
    arguments = sys.argv[1:] if argv is None else argv
    environ = os.environ if env is None else env
    try:
        outcome = _run(arguments, environ)
    except BaseException as exc:  # noqa: BLE001 - e.g. a command module failing to import
        outcome = _crash(exc)
    if outcome is None:
        return protocol.EXIT_DONE
    if isinstance(outcome, int):
        return outcome
    return protocol.emit(*outcome)
