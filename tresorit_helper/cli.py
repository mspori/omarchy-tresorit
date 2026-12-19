"""Find and run `tresorit-cli`.

Every call goes through `run()` (or `run_many()` for concurrent reads):
argument lists only, never a shell, `-p` (porcelain) always first, stdin
closed, and separate timeouts for reads and mutations. A mutation that runs
out of time is terminated, then killed after `KILL_GRACE_SECONDS`, and is
marked `indeterminate`: it may have taken effect anyway, so callers must
re-read the state instead of reporting a plain failure.

CLI errors arrive as a block on stdout (stderr is checked too):

    Error code:<TAB>CLIInvalidTresorId
    Description:<TAB>The specified Tresor doesn't exist
    Trace:<TAB>-

and are parsed into `CliResult.error`. Mapping codes to messages is
`errors.py`'s job.
"""

from __future__ import annotations

import os
import selectors
import shutil
import signal
import subprocess
import time
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass
from pathlib import Path
from typing import Mapping, Sequence

READ_TIMEOUT_SECONDS = 10.0
MUTATION_TIMEOUT_SECONDS = 60.0
KILL_GRACE_SECONDS = 2.0
# How long to keep reading output after the CLI exited (a child may hold the pipes).
PIPE_GRACE_SECONDS = 1.0
_POLL_SECONDS = 0.05
MAX_CONCURRENT_READS = 4

CLI_NAME = "tresorit-cli"
APP_NAME = "tresorit"
PORCELAIN = "-p"

EXIT_TIMEOUT = 124
EXIT_NOT_RUNNABLE = 127

# Plugin-side error codes this module produces (see contracts §6).
CODE_NOT_RUNNABLE = "plugin.cliNotRunnable"
CODE_TIMEOUT = "plugin.timeout"
CODE_INDETERMINATE = "plugin.indeterminate"

_FORBIDDEN_CHARS = ("\0", "\n", "\r")


@dataclass(frozen=True)
class CliError:
    code: str
    description: str


@dataclass(frozen=True)
class CliResult:
    exit_code: int
    stdout: str
    stderr: str
    timed_out: bool = False
    error: CliError | None = None
    # A mutation that timed out: it may or may not have happened.
    indeterminate: bool = False

    @property
    def ok(self) -> bool:
        return self.exit_code == 0 and not self.timed_out and self.error is None


def _is_executable_file(path: Path) -> bool:
    return path.is_file() and os.access(path, os.X_OK)


def default_cli_path(env: Mapping[str, str] | None = None) -> Path:
    home = (env if env is not None else os.environ).get("HOME") or str(Path.home())
    return Path(home) / ".local" / "share" / "tresorit" / CLI_NAME


def find_cli(env: Mapping[str, str] | None = None) -> str | None:
    """`TRESORIT_CLI` (must be an executable file), then PATH, then the default install."""
    environ = os.environ if env is None else env
    override = environ.get("TRESORIT_CLI", "").strip()
    if override:
        path = Path(override).expanduser()
        return str(path) if _is_executable_file(path) else None

    on_path = shutil.which(CLI_NAME, path=environ.get("PATH", os.defpath))
    if on_path:
        return os.path.abspath(on_path)
    default = default_cli_path(environ)
    return str(default) if _is_executable_file(default) else None


def find_app(cli_path: str | None) -> str:
    """The GUI binary `tresorit` beside the CLI (also beside a symlinked CLI's target), else ""."""
    if not cli_path:
        return ""
    cli = Path(cli_path)
    folders = [cli.parent]
    try:
        resolved = cli.resolve().parent
    except OSError:
        resolved = cli.parent
    if resolved != cli.parent:
        folders.append(resolved)
    for folder in folders:
        app = folder / APP_NAME
        if _is_executable_file(app):
            return str(app)
    return ""


def _check_arg(value: object) -> str:
    if not isinstance(value, str):
        raise ValueError(f"CLI argument must be a string, got {type(value).__name__}")
    if any(char in value for char in _FORBIDDEN_CHARS):
        raise ValueError(f"CLI argument contains NUL or a line break: {value!r}")
    return value


def build_argv(cli: str, args: Sequence[str]) -> list[str]:
    """[cli, "-p", *args]. Raises ValueError on a string `args` or a bad argument."""
    if isinstance(args, (str, bytes)):
        raise ValueError("CLI arguments must be a list, not a string")
    checked = [_check_arg(arg) for arg in args]
    if checked and checked[0] in (PORCELAIN, "--porcelain"):
        checked = checked[1:]
    _refuse_wipe(checked)
    return [_check_arg(cli), PORCELAIN, *checked]


def _refuse_wipe(args: Sequence[str]) -> None:
    """The plugin never sends `logout --wipe` (it deletes synced files).

    `logout` takes no option values, so any `--wipe` in its argv, before or
    after the command word, is the option. `--wipe` as a value of another
    command (a tresor named so) is fine.
    """
    command = next((arg for arg in args if not arg.startswith("-")), None)
    if command != "logout":
        return
    if any(arg == "--wipe" or arg.startswith("--wipe=") for arg in args):
        raise ValueError("refusing to send logout --wipe")


def _block_cells(line: str) -> list[str] | None:
    cells = line.split("\t")
    return cells if len(cells) == 2 else None


def parse_error_block(text: str) -> CliError | None:
    """The `Error code:` / `Description:` block at the start of `text`, if any.

    Only a block that starts the output counts, and both rows must have
    exactly two tab-separated cells, so a table row whose first cell happens
    to read `Error code:` (a tresor name, say) is not mistaken for one.
    `Description:` is optional (lenient); `Trace:` is ignored.
    """
    lines = [line.rstrip("\r") for line in text.split("\n")]
    while lines and not lines[0].strip():
        lines.pop(0)
    if not lines:
        return None
    head = _block_cells(lines[0])
    if head is None or head[0].strip() != "Error code:":
        return None
    code = head[1].strip()
    if not code:
        return None
    description = ""
    if len(lines) > 1:
        row = _block_cells(lines[1])
        if row is not None and row[0].strip() == "Description:":
            description = row[1].strip()
    return CliError(code, description)


def _signal_group(proc: subprocess.Popen[bytes], sig: int) -> None:
    """Signal the CLI's process group (it runs in its own session), else just the CLI."""
    try:
        os.killpg(proc.pid, sig)
    except (ProcessLookupError, PermissionError):
        try:
            proc.send_signal(sig)
        except ProcessLookupError:
            pass


class _Pipes:
    """Reads the CLI's stdout and stderr as raw bytes without waiting for EOF.

    `communicate()` waits for both pipes to close, which never happens while
    a background child (a daemon started by `start`) still holds them. This
    reads whatever arrives and lets the caller decide when to stop waiting.
    """

    def __init__(self, proc: subprocess.Popen[bytes]) -> None:
        self.proc = proc
        self.chunks: dict[str, list[bytes]] = {"stdout": [], "stderr": []}
        self.selector = selectors.DefaultSelector()
        for name, pipe in (("stdout", proc.stdout), ("stderr", proc.stderr)):
            if pipe is not None:
                self.selector.register(pipe, selectors.EVENT_READ, name)

    def pump(self, until: float) -> bool:
        """Read until the CLI has exited and its pipes are closed, or until
        PIPE_GRACE_SECONDS after it exited, or until `until` (monotonic) while
        it is still running. Returns True once the CLI has exited."""
        exited_at: float | None = None
        while True:
            now = time.monotonic()
            if exited_at is None and self.proc.poll() is not None:
                exited_at = now
            if exited_at is not None:
                if not self.selector.get_map() or now >= exited_at + PIPE_GRACE_SECONDS:
                    return True
            elif now >= until:
                return False
            if not self.selector.get_map():
                try:
                    self.proc.wait(timeout=max(0.0, min(_POLL_SECONDS, until - now)))
                except subprocess.TimeoutExpired:
                    pass
                continue
            for key, _ in self.selector.select(timeout=_POLL_SECONDS):
                data = os.read(key.fd, 65536)
                if data:
                    self.chunks[key.data].append(data)
                else:
                    self.selector.unregister(key.fileobj)
                    key.fileobj.close()  # type: ignore[union-attr]

    def close(self) -> None:
        for key in list(self.selector.get_map().values()):
            self.selector.unregister(key.fileobj)
            key.fileobj.close()  # type: ignore[union-attr]
        self.selector.close()

    def text(self, name: str) -> str:
        # Decoded by hand: text mode would turn a lone \r inside a name into \n.
        return b"".join(self.chunks[name]).decode("utf-8", "replace")


def run(
    cli: str,
    args: Sequence[str],
    *,
    mutating: bool,
    env: Mapping[str, str] | None = None,
) -> CliResult:
    """Run `cli -p <args>` and capture its output, byte for byte (UTF-8, errors replaced).

    Reads time out after READ_TIMEOUT_SECONDS and are killed. Mutations time
    out after MUTATION_TIMEOUT_SECONDS; they get SIGTERM, then SIGKILL after
    KILL_GRACE_SECONDS, and the result is `indeterminate`. Once the CLI has
    exited, output is awaited for at most PIPE_GRACE_SECONDS more, so a
    background child that keeps the pipes open doesn't turn a finished
    command into a timeout. A CLI that can't be started gives exit 127 with
    a `plugin.cliNotRunnable` error.
    """
    argv = build_argv(cli, args)
    timeout = MUTATION_TIMEOUT_SECONDS if mutating else READ_TIMEOUT_SECONDS
    try:
        proc = subprocess.Popen(
            argv,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            bufsize=0,
            env=None if env is None else dict(env),
            start_new_session=True,
            close_fds=True,
        )
    except OSError as err:
        return CliResult(
            EXIT_NOT_RUNNABLE, "", str(err), error=CliError(CODE_NOT_RUNNABLE, str(err))
        )

    pipes = _Pipes(proc)
    try:
        exited = pipes.pump(time.monotonic() + timeout)
        if not exited:
            _stop(proc, pipes, mutating)
    finally:
        pipes.close()
        if proc.poll() is None:
            try:
                proc.wait(timeout=KILL_GRACE_SECONDS)
            except subprocess.TimeoutExpired:
                pass
    stdout, stderr = pipes.text("stdout"), pipes.text("stderr")

    if not exited:
        return _timed_out(stdout, stderr, mutating, timeout)
    error = None
    if proc.returncode != 0:
        error = parse_error_block(stdout) or parse_error_block(stderr)
    return CliResult(proc.returncode, stdout, stderr, error=error)


def _stop(proc: subprocess.Popen[bytes], pipes: _Pipes, mutating: bool) -> None:
    """Stop a CLI that ran out of time, keeping whatever output it still writes."""
    if mutating:
        _signal_group(proc, signal.SIGTERM)
        pipes.pump(time.monotonic() + KILL_GRACE_SECONDS)
    # Always, even when the CLI itself died on SIGTERM: a child in its group
    # may ignore SIGTERM and still hold the pipes. ESRCH is a no-op.
    _signal_group(proc, signal.SIGKILL)
    pipes.pump(time.monotonic() + KILL_GRACE_SECONDS)


def _timed_out(stdout: str, stderr: str, mutating: bool, timeout: float) -> CliResult:
    seconds = f"{timeout:g}"
    if mutating:
        error = CliError(
            CODE_INDETERMINATE,
            f"tresorit-cli did not finish within {seconds} s and was stopped; "
            "the change may or may not have been made",
        )
    else:
        error = CliError(CODE_TIMEOUT, f"tresorit-cli did not answer within {seconds} s")
    return CliResult(
        EXIT_TIMEOUT, stdout, stderr, timed_out=True, error=error, indeterminate=mutating,
    )


def run_many(
    cli: str,
    commands: Sequence[Sequence[str]],
    *,
    env: Mapping[str, str] | None = None,
) -> list[CliResult]:
    """Run read commands concurrently (at most MAX_CONCURRENT_READS); results in input order.

    Every argument list is checked before any command starts.
    """
    for args in commands:
        build_argv(cli, args)
    if not commands:
        return []
    workers = min(MAX_CONCURRENT_READS, len(commands))
    with ThreadPoolExecutor(max_workers=workers) as pool:
        return list(pool.map(lambda args: run(cli, args, mutating=False, env=env), commands))
