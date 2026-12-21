"""Files seen finishing a transfer, for the top of RECENT (T58, contracts §5, §8).

RECENT lists by modification time, but a download keeps the remote file's
date, so a file that just synced would never show up as recent. The helper
has no daemon, so it remembers what it saw instead:

- every `activity` poll stores the files it saw transferring
  (`watchedFiles`: tresor id, file name, upload or download);
- a watched file missing from a later poll may be recorded as synced
  (`syncedFiles`: tresor id, resolved path, direction, time), by the rules
  below;
- `recent` lists those first, newest sync first, then fills up with the
  newest changed files (`recent.py`: later of mtime and ctime); files that
  are gone or outside a synced tresor are dropped from the answer and from
  the state file.

A file that exists locally proves little on its own: an upload's file was
there all along, and so may be an older copy of a download. So, for a
watched file that left the list, with "fresh" meaning the poll that saw it
was at most `FRESH_S` ago:

- its tresor must still be synced, without errors, and the file must be a
  regular file inside the tresor's folder now;
- a download is recorded at the poll's time when fresh; otherwise only if
  its ctime (set when it lands) is at or after that last sighting, at its
  ctime. A download whose tresor is in an unknown state stays watched;
- an upload (or a file whose direction was never seen) is recorded only
  when fresh and its tresor is idle now; otherwise it is dropped.

Interrupted transfers are not recorded: `activity` clears every watched
file whenever it sees the daemon stopped, unreachable or nobody signed in
(`state.StateStore.clear_watched`).

Both lists hold file names, so they are capped (`state.SYNCED_FILES_CAP`,
`state.WATCHED_FILES_CAP`) and kept for the signed-in account only.
"""

from __future__ import annotations

import os
import stat
from collections.abc import Iterable, Mapping
from dataclasses import dataclass, field
from typing import Any

from . import paths, recent, state

__all__ = [
    "FRESH_S",
    "SEEN_REFRESH_S",
    "Observation",
    "direction_of",
    "observe",
    "synced_rows",
]

# A previous poll at most this old makes "now" the sync time of what it saw.
FRESH_S = 60
# An unchanged watch list is rewritten (to move seenTs) at most this often,
# so a 2 s poll doesn't write the state file each time.
SEEN_REFRESH_S = 30

# A tresor in one of these states (the ones seen from the real CLI) with no
# errors has really finished the files that left its list. Any other state,
# or no transfers row, keeps them watched until it is one of these.
SETTLED_STATUSES = frozenset({"idle", "indexing", "syncing"})

_DIRECTIONS = {"uploading": "upload", "downloading": "download"}


def direction_of(status: str) -> str:
    """``upload``/``download`` from a transfers --files status, else ""."""
    return _DIRECTIONS.get(status.strip().lower(), "")


@dataclass(frozen=True)
class Transfer:
    """One `transfers --files` row matched to a synced tresor."""

    tresor_id: str
    file_name: str
    status: str


@dataclass(frozen=True)
class TresorState:
    """What `transfers` says about a synced tresor (status lowercased)."""

    root: str
    status: str = ""
    errors: int = 0


@dataclass
class Observation:
    watched: dict[str, Any] | None
    recorded: list[dict[str, Any]] = field(default_factory=list)
    changed: bool = False  # watched or recorded differ from the stored state


def _ctime(path: str) -> int | None:
    try:
        return int(os.stat(path).st_ctime)
    except OSError:
        return None


def observe(
    previous: Mapping[str, Any] | None,
    current: Iterable[Transfer],
    tresors: Mapping[str, TresorState],
    now: int,
) -> Observation:
    """Compare this poll's transfers with the watched list of the last one.

    ``tresors`` holds the synced tresors by id (with their `transfers` row,
    if any); files of other tresors are neither watched nor recorded.
    """
    prev_files: list[dict[str, str]] = list(previous["files"]) if previous else []
    prev_seen = int(previous["seenTs"]) if previous else now
    prev_direction = {(f["tresorId"], f["fileName"]): f["direction"] for f in prev_files}

    files: list[dict[str, str]] = []
    keys: set[tuple[str, str]] = set()
    for item in current:
        key = (item.tresor_id, item.file_name)
        if item.tresor_id not in tresors or not item.file_name or key in keys:
            continue
        keys.add(key)
        direction = direction_of(item.status) or prev_direction.get(key, "")
        files.append({"tresorId": item.tresor_id, "fileName": item.file_name, "direction": direction})

    recorded: list[dict[str, Any]] = []
    fresh = 0 <= now - prev_seen <= FRESH_S
    for entry in prev_files:
        key = (entry["tresorId"], entry["fileName"])
        if key in keys:
            continue
        tresor = tresors.get(entry["tresorId"])
        if tresor is None or tresor.errors > 0:
            continue  # no longer synced, or it may have failed: forget it
        download = entry["direction"] == "download"
        if download and tresor.status not in SETTLED_STATUSES:
            files.append(dict(entry))  # unknown state: not finished yet
            keys.add(key)
            continue
        if not download and not (fresh and tresor.status == "idle"):
            continue  # an upload we can't vouch for: the file was there all along
        path = paths.safe_local_file(tresor.root, entry["fileName"]) if os.path.isabs(tresor.root) else ""
        if not path:
            continue  # never landed (or was removed, or isn't a plain file)
        if fresh:
            synced_ts = now
        else:
            ctime = _ctime(path)
            if ctime is None or ctime < prev_seen:
                continue  # an older local copy, not this download
            synced_ts = min(now, ctime)
        recorded.append({
            "tresorId": entry["tresorId"],
            "path": path,
            "direction": entry["direction"],
            "syncedTs": synced_ts,
        })

    files = files[: state.WATCHED_FILES_CAP]
    same = files == prev_files
    if not files:
        watched = None
    elif same and 0 <= now - prev_seen < SEEN_REFRESH_S:
        watched = {"seenTs": prev_seen, "files": files}
    else:
        watched = {"seenTs": now, "files": files}
    changed = bool(recorded) or watched != (dict(previous) if previous else None)
    return Observation(watched, recorded, changed)


def _inside(root: str, path: str) -> str | None:
    """``path`` relative to the resolved ``root`` (with "/"), or None when outside."""
    try:
        base = os.path.realpath(root, strict=True)
    except (OSError, ValueError):
        return None
    if os.path.dirname(path) != os.path.realpath(os.path.dirname(path)):
        return None  # a folder on the way is now a symlink
    try:
        if os.path.commonpath([base, path]) != base or path == base:
            return None
    except ValueError:
        return None
    return os.path.relpath(path, base).replace(os.sep, "/")


def synced_rows(
    entries: Iterable[Mapping[str, Any]],
    tresors: Mapping[str, tuple[str, str]],
) -> tuple[list[dict[str, Any]], list[dict[str, Any]]]:
    """RECENT rows for the stored entries, and the entries still valid.

    ``tresors`` maps each synced tresor's id to (name, root). An entry is
    kept while its tresor is synced and its path is still a regular file
    (not a symlink) inside the tresor's folder. Rows are shaped like the
    scan's (contracts §5) plus ``syncedTs`` and, when known, ``direction``.
    """
    rows: list[dict[str, Any]] = []
    kept: list[dict[str, Any]] = []
    keys: set[str] = set()
    for entry in entries:
        tresor = tresors.get(entry["tresorId"])
        if tresor is None:
            continue
        name, root = tresor
        path = entry["path"]
        rel = _inside(root, path)
        if rel is None:
            continue
        try:
            st = os.lstat(path)
        except OSError:
            continue
        if not stat.S_ISREG(st.st_mode):
            continue
        kept.append(dict(entry))
        key = recent.file_key(entry["tresorId"], rel)
        if key in keys:
            continue
        keys.add(key)
        folder, _, base = rel.rpartition("/")
        row: dict[str, Any] = {
            "key": key,
            "tresorId": entry["tresorId"],
            "tresorName": name,
            "name": base,
            "folder": folder,
            "path": path,
            "modifiedTs": st.st_mtime_ns // 1_000_000_000,
            "sizeBytes": st.st_size,
            "syncedTs": entry["syncedTs"],
        }
        if entry.get("direction"):
            row["direction"] = entry["direction"]
        rows.append(row)
    return rows, kept
