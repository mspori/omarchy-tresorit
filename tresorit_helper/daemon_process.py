"""Is this user's `tresorit-daemon` process running? Read from /proc, no shell.

The real CLI says `Tresorit daemon: unreachable` both while Tresorit is
paused (no tresorit process at all; verified in the T50 live run) and while
the daemon is starting up or hung. Only the process list tells them apart:

    unreachable + no daemon process   -> stopped (paused; Resume works)
    unreachable + a daemon process    -> unreachable (starting or hung)

A process counts when it belongs to this user and its `comm` (or the base
name of its first `cmdline` argument) is `tresorit-daemon`. The Tresorit app
(`tresorit`) and the CLI don't count.

`TRESORIT_PROC_ROOT` in the helper's environment points the scan at another
folder laid out like /proc. Tests use it (with tests/fake_cli) so the real
daemon on the machine never decides a test's outcome.
"""

from __future__ import annotations

import dataclasses
import os
from collections.abc import Iterable, Mapping
from dataclasses import dataclass

from .parse import StatusInfo, parse_status

__all__ = [
    "DAEMON_NAME",
    "ENV_PROC_ROOT",
    "LOADING_SECONDS",
    "DaemonProcess",
    "find_daemon",
    "is_young",
    "list_may_be_partial",
    "read_status",
    "refine_status",
]

DAEMON_NAME = "tresorit-daemon"
ENV_PROC_ROOT = "TRESORIT_PROC_ROOT"
DEFAULT_PROC_ROOT = "/proc"

STATE_UNREACHABLE = "unreachable"
STATE_STOPPED = "stopped"

# How long after the daemon started a short `tresors` list may still grow
# (T50: 6 of 15 tresors at first, all of them minutes later).
LOADING_SECONDS = 180.0

# Field 22 of /proc/<pid>/stat (starttime), counted after the `(comm)` field.
_STARTTIME_AFTER_COMM = 19


@dataclass(frozen=True)
class DaemonProcess:
    found: bool | None
    """True/False; None when the process list couldn't be read."""
    age: float | None = None
    """Seconds since the youngest matching process started; None if unknown."""


def _read(path: str, limit: int = 4096) -> bytes:
    with open(path, "rb") as handle:
        return handle.read(limit)


def _real_uid(folder: str) -> int | None:
    """The real uid from the `Uid:` line of /proc/<pid>/status, or None."""
    try:
        text = _read(os.path.join(folder, "status"), 8192).decode("utf-8", "replace")
    except OSError:
        return None
    for line in text.split("\n"):
        label, _, value = line.partition(":")
        if label == "Uid":
            fields = value.split()
            if fields and fields[0].isdigit():
                return int(fields[0])
            return None
    return None


def _is_daemon(folder: str) -> bool:
    try:
        comm = _read(os.path.join(folder, "comm"), 64).rstrip(b"\n").decode("utf-8", "replace")
    except OSError:
        comm = ""
    if comm == DAEMON_NAME:
        return True
    try:
        argv0 = _read(os.path.join(folder, "cmdline")).split(b"\0", 1)[0].decode("utf-8", "replace")
    except OSError:
        return False
    return bool(argv0) and os.path.basename(argv0) == DAEMON_NAME


def _age(root: str, folder: str) -> float | None:
    """Seconds since the process in `folder` started, from stat and uptime."""
    try:
        stat = _read(os.path.join(folder, "stat")).decode("ascii", "replace")
        uptime = float(_read(os.path.join(root, "uptime"), 128).split()[0])
        fields = stat[stat.rindex(")") + 1:].split()
        ticks = int(fields[_STARTTIME_AFTER_COMM])
        hertz = os.sysconf("SC_CLK_TCK")
    except (OSError, ValueError, IndexError):
        return None
    if hertz <= 0:
        return None
    return max(0.0, uptime - ticks / hertz)


def find_daemon(env: Mapping[str, str] | None = None, uid: int | None = None) -> DaemonProcess:
    """Look for this user's tresorit-daemon. Never raises."""
    environ = os.environ if env is None else env
    root = environ.get(ENV_PROC_ROOT, "").strip() or DEFAULT_PROC_ROOT
    owner = os.getuid() if uid is None else uid
    try:
        entries = os.listdir(root)
    except OSError:
        return DaemonProcess(found=None)
    found = False
    youngest: float | None = None
    for name in entries:
        if not name.isdigit():
            continue
        folder = os.path.join(root, name)
        if _real_uid(folder) != owner:
            continue  # another user's process, or it ended meanwhile
        if not _is_daemon(folder):
            continue
        found = True
        age = _age(root, folder)
        if age is not None and (youngest is None or age < youngest):
            youngest = age
    return DaemonProcess(found=found, age=youngest if found else None)


def is_young(process: DaemonProcess) -> bool:
    """The daemon started less than LOADING_SECONDS ago (unknown age: no)."""
    return process.age is not None and process.age < LOADING_SECONDS


def list_may_be_partial(listed: Iterable[str], *known: Iterable[str]) -> bool:
    """A `tresors` list lacks ids known from the cache or remembered folders.

    Ids compare casefolded. From a young daemon this means "still loading":
    the list must not prune remembered folders or replace a longer cache.
    """
    have = {item.casefold() for item in listed}
    return any(item and item.casefold() not in have for ids in known for item in ids)


def refine_status(info: StatusInfo, process: DaemonProcess) -> StatusInfo:
    """`unreachable` with no daemon process is a paused (stopped) Tresorit.

    An unknown process list (None) leaves `unreachable` as it is: saying
    "Paused" when the daemon might be hung would hide the real problem.
    """
    if info.daemon_state == STATE_UNREACHABLE and process.found is False:
        return dataclasses.replace(info, daemon_state=STATE_STOPPED, running=False)
    return info


def read_status(text: str, env: Mapping[str, str] | None = None) -> StatusInfo:
    """`parse_status`, then `refine_status` (the process list is read only for `unreachable`).

    Raises ParseError like `parse_status`.
    """
    info = parse_status(text)
    if info.daemon_state != STATE_UNREACHABLE:
        return info
    return refine_status(info, find_daemon(env))
