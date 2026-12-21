"""Recent files: the files that changed most recently inside synced tresor folders.

This replaces v1's guessed "recently synced" history with something the
filesystem can vouch for. Nothing here is persisted (contracts.md §5); the
files the plugin saw finish a transfer come from `synced.py` and go on top.

A file counts by the later of its modification time and its ctime (T58): a
download keeps the remote file's modification time, but its ctime is when it
landed on disk, so it shows up as recent even if nobody had the Activity tab
open. The row's ``modifiedTs`` is that later time. Two guards:

- a ctime more than ``FUTURE_SLACK_S`` ahead is ignored (the mtime counts);
- a mass ctime change, such as ``chmod -R`` or copying a whole folder, would
  put arbitrary files on top. When more files than the limit have a ctime
  within ``MASS_WINDOW_S`` of each other that is newer than their mtime by
  more than ``MASS_GAP_S``, those files count by their mtime only.

The scan is bounded by ``max_entries`` directory entries and ``time_budget_s``
seconds, and says so with ``truncated`` when it stops early. Each tresor gets
its own share of both budgets, so a single huge (or huge and flat) tresor
can't starve the others: tresors are scanned in rounds, and in each round every
unfinished tresor in turn gets an equal split of what is left. A small tresor
thus hands its unused share on, and a tresor cut off by its share resumes
where it stopped in the next round.

Directories are descended without following symlinks, even if one is swapped
in after its parent was listed: each subdirectory is opened with
``O_NOFOLLOW`` and must still be the same inode that the listing saw.
"""

from __future__ import annotations

import errno
import hashlib
import heapq
import itertools
import os
import time
from typing import Iterable, Iterator, NamedTuple

# Tresorit keeps its own bookkeeping (e.g. a temp folder for downloads in
# progress) in a hidden entry at the root of each synced tresor whose name
# starts with this prefix. It is not user content. Matched case-insensitively
# at the tresor root only; other dotfiles are the user's and are kept.
INTERNAL_PREFIX = ".tresorit"

# Files dated further than this into the future have a bogus mtime; left
# alone they would sit on top of the list forever, so they are left out.
FUTURE_SLACK_S = 86_400

# Mass ctime change guard (see the module docstring): ctimes are grouped in
# buckets of MASS_WINDOW_S; a bucket and its neighbours holding more than
# `limit` files whose ctime is MASS_GAP_S past their mtime counts as one.
MASS_WINDOW_S = 120
MASS_GAP_S = 3600

# Directories that can't be opened for these reasons are a limit of the scan,
# not of the user's permissions, so the result is marked truncated.
_TRUNCATING_ERRNOS = frozenset({errno.ENAMETOOLONG, errno.EMFILE, errno.ENFILE, errno.ENOMEM})

_DIR_FLAGS = os.O_RDONLY | os.O_DIRECTORY | os.O_CLOEXEC

# Indirections so tests can patch the clocks and ctimes.
_now = time.monotonic
_wall = time.time


def _ctime_ns(path: str, st: os.stat_result) -> int:
    return st.st_ctime_ns


class RecentScan(NamedTuple):
    files: list[dict]
    truncated: bool


Folder = tuple[str, str, str]  # (tresor_id, tresor_name, root_path)
# What a row is built from, once a file made the final list:
# (tresor_id, tresor_name, rel_dir, name, path, size).
_Info = tuple[str, str, str, str, str, int]
# (rank_ns, path, seq, info): seq keeps tuples comparable if two roots ever
# yield the same path.
_HeapItem = tuple[int, str, int, _Info]


def _push(heap: list[_HeapItem], item: _HeapItem, limit: int) -> None:
    if len(heap) < limit:
        heapq.heappush(heap, item)
    elif item[:2] > heap[0][:2]:
        heapq.heapreplace(heap, item)


class _Collector:
    """The newest files by mtime, and by ctime where that is later.

    By mtime: one heap of `limit`. By ctime: files whose ctime is at most
    MASS_GAP_S past their mtime in one heap of `limit` (never a mass change);
    the others in one heap of `limit` per MASS_WINDOW_S ctime bucket, with a
    count per bucket. A bucket that, with its neighbours, passes `limit` is
    a mass change: its files count by mtime, so its heap is dropped. As
    counts only grow, that never reverses. The other buckets are cut back to
    what can still make the list whenever they hold over 8 x `limit` files.
    The mass-change threshold is `mass_limit` (the list's own limit) even
    when the caller asks for extra rows.
    """

    def __init__(self, limit: int, mass_limit: int | None = None) -> None:
        self.limit = limit
        self.mass_limit = limit if mass_limit is None else mass_limit
        self.by_mtime: list[_HeapItem] = []
        self.near: list[_HeapItem] = []
        self.buckets: dict[int, list[_HeapItem]] = {}
        self.counts: dict[int, int] = {}
        self.kept = 0  # items in self.buckets

    def worth(self, mtime_ns: int, rank_ns: int, path: str) -> bool:
        """Cheap pre-check: could this file enter any list? (Saves the key work.)"""
        if len(self.by_mtime) < self.limit or (mtime_ns, path) > self.by_mtime[0][:2]:
            return True
        return rank_ns > mtime_ns

    def mass(self, bucket: int) -> bool:
        counts = self.counts
        return counts.get(bucket - 1, 0) + counts.get(bucket, 0) + counts.get(bucket + 1, 0) > self.mass_limit

    def add(self, mtime_ns: int, ctime_ns: int, path: str, seq: int, info: _Info) -> None:
        _push(self.by_mtime, (mtime_ns, path, seq, info), self.limit)
        if ctime_ns <= mtime_ns:
            return
        if ctime_ns - mtime_ns <= MASS_GAP_S * 1_000_000_000:
            _push(self.near, (ctime_ns, path, seq, info), self.limit)
            return
        bucket = ctime_ns // (MASS_WINDOW_S * 1_000_000_000)
        self.counts[bucket] = self.counts.get(bucket, 0) + 1
        for b in (bucket - 1, bucket, bucket + 1):
            if b in self.buckets and self.mass(b):
                self.kept -= len(self.buckets.pop(b))
        if self.mass(bucket):
            return
        heap = self.buckets.setdefault(bucket, [])
        before = len(heap)
        _push(heap, (ctime_ns, path, seq, info), self.limit)
        self.kept += len(heap) - before
        if self.kept > 8 * self.limit:
            self._compact()

    def _compact(self) -> None:
        ranked = sorted(
            (item[:2] for heap in [self.near, *self.buckets.values()] for item in heap), reverse=True
        )
        if len(ranked) < self.limit:
            return
        floor = ranked[self.limit - 1]
        for bucket in list(self.buckets):
            heap = [item for item in self.buckets[bucket] if item[:2] >= floor]
            if heap:
                heapq.heapify(heap)
                self.buckets[bucket] = heap
            else:
                del self.buckets[bucket]
        self.kept = sum(len(heap) for heap in self.buckets.values())

    def result(self) -> list[_HeapItem]:
        """The `limit` newest files, one per path, by the time each counts by."""
        best: dict[str, _HeapItem] = {}
        candidates = [*self.by_mtime, *self.near]
        for bucket, heap in self.buckets.items():
            if not self.mass(bucket):
                candidates.extend(heap)
        for item in candidates:
            kept = best.get(item[1])
            if kept is None or item[0] > kept[0]:
                best[item[1]] = item
        return sorted(best.values(), key=lambda item: item[:2], reverse=True)[: self.limit]


def file_key(tresor_id: str, relative_path: str) -> str:
    """Stable row key: sha256 of ``tresorId\\0relative path``."""
    data = tresor_id.encode("utf-8") + b"\0" + relative_path.encode("utf-8")
    return hashlib.sha256(data).hexdigest()


def _is_internal(name: str) -> bool:
    return name.lower().startswith(INTERNAL_PREFIX)


def _is_utf8(name: str) -> bool:
    # Names that aren't valid UTF-8 arrive with surrogate escapes; they can't
    # be shown or sent as JSON faithfully, so they are left out.
    try:
        name.encode("utf-8")
    except UnicodeEncodeError:
        return False
    return True


class _Tresor:
    """Scan state of one tresor, kept across budget rounds."""

    def __init__(self, tresor_id: str, tresor_name: str, root: str) -> None:
        self.tresor_id = tresor_id
        self.tresor_name = tresor_name
        self.root = root
        # Pending directories: (relative path, (st_dev, st_ino) seen when
        # listed, names already handled if a round stopped mid-listing). The
        # root has no identity to check: it is opened following symlinks.
        self.stack: list[tuple[str, tuple[int, int] | None, set[str] | None]] = [("", None, None)]
        self.truncated = False  # a directory was skipped for a resource limit


def scan_recent(
    folders: Iterable[Folder],
    limit: int,
    *,
    extra: int = 0,
    max_entries: int = 50_000,
    time_budget_s: float = 1.5,
) -> RecentScan:
    """Return the ``limit`` (+ ``extra``) most recently changed files across ``folders``.

    ``extra`` rows make up for rows the caller leaves out (duplicates of
    its own rows); the mass-change guard still uses ``limit``.

    A file counts by the later of its mtime and ctime, with the guards in
    the module docstring; ``modifiedTs`` is that time. Rows are shaped as
    contracts.md §5 ``recentFiles``, newest first. The
    tresor root itself may be a symlink and is followed (paths keep the root
    as given); below it, symlinks (files and directories) and non-regular
    files are skipped, as are unreadable or vanished directories and files
    dated more than a day in the future. Tresor roots that don't exist are
    ignored.
    """
    mass_limit = limit
    limit += max(0, extra)
    if limit <= 0:
        return RecentScan([], False)

    tresors = [_Tresor(*f) for f in folders if f[2] and os.path.isdir(f[2])]
    max_mtime_ns = int((_wall() + FUTURE_SLACK_S) * 1_000_000_000)
    deadline = _now() + time_budget_s

    heap = _Collector(limit, mass_limit)
    seq = itertools.count()
    entries_left = max_entries

    # Rounds: each unfinished tresor gets an equal share of what is left, in
    # turn (so a tresor that uses less hands the rest to the next one). A
    # tresor cut off by its share resumes in the next round.
    active = tresors
    while active:
        progress = 0
        for index, tresor in enumerate(active):
            remaining = len(active) - index
            entry_share = max(0, entries_left) // remaining
            now = _now()
            tresor_deadline = now + max(0.0, deadline - now) / remaining
            used = _scan_tresor(tresor, heap, limit, entry_share, tresor_deadline, max_mtime_ns, seq)
            entries_left -= used
            progress += used
        active = [t for t in active if t.stack]
        if progress == 0 or entries_left <= 0 or _now() >= deadline:
            break

    truncated = bool(active) or any(t.truncated for t in tresors)
    return RecentScan([_row(item[0], item[3]) for item in heap.result()], truncated)


def _row(rank_ns: int, info: _Info) -> dict:
    tresor_id, tresor_name, rel_dir, name, path, size = info
    rel = f"{rel_dir}/{name}" if rel_dir else name
    return {
        "key": file_key(tresor_id, rel),
        "tresorId": tresor_id,
        "tresorName": tresor_name,
        "name": name,
        "folder": rel_dir,
        "path": path,
        # Floor division: correct for pre-1970 times too.
        "modifiedTs": rank_ns // 1_000_000_000,
        "sizeBytes": size,
    }


def _scan_tresor(
    tresor: _Tresor,
    heap: _Collector,
    limit: int,
    max_entries: int,
    deadline: float,
    max_mtime_ns: int,
    seq: Iterator[int],
) -> int:
    """Scan ``tresor`` into ``heap`` until done or out of budget.

    Returns the number of entries examined. If the budget runs out, the
    current directory goes back on the stack with the names already handled.
    """
    entries = 0
    stack = tresor.stack
    tresor_id, root = tresor.tresor_id, tresor.root

    while stack:
        rel_dir, ident, done = stack.pop()
        abs_dir = os.path.join(root, rel_dir) if rel_dir else root
        try:
            fd = os.open(abs_dir, _DIR_FLAGS if ident is None else _DIR_FLAGS | os.O_NOFOLLOW)
        except OSError as exc:
            # ELOOP means it was swapped for a symlink; EACCES/ENOENT are
            # unreadable or gone. Only resource limits count as truncation.
            if exc.errno in _TRUNCATING_ERRNOS:
                tresor.truncated = True
            continue
        try:
            if ident is not None:
                st = os.fstat(fd)
                if (st.st_dev, st.st_ino) != ident:
                    continue  # replaced since its parent was listed
            handled: set[str] = done if done is not None else set()
            with os.scandir(fd) as it:
                for entry in it:
                    name = entry.name
                    if name in handled:
                        continue
                    if entries >= max_entries or _now() >= deadline:
                        stack.append((rel_dir, ident, handled))
                        return entries
                    entries += 1
                    handled.add(name)
                    if (not rel_dir and _is_internal(name)) or not _is_utf8(name):
                        continue
                    try:
                        if entry.is_symlink():
                            continue
                        if entry.is_dir(follow_symlinks=False):
                            st = entry.stat(follow_symlinks=False)
                            rel = f"{rel_dir}/{name}" if rel_dir else name
                            stack.append((rel, (st.st_dev, st.st_ino), None))
                            continue
                        if not entry.is_file(follow_symlinks=False):
                            continue
                        st = entry.stat(follow_symlinks=False)
                    except OSError:
                        continue
                    mtime_ns = st.st_mtime_ns
                    if mtime_ns > max_mtime_ns:
                        continue
                    path = os.path.join(abs_dir, name)
                    ctime_ns = _ctime_ns(path, st)
                    if ctime_ns > max_mtime_ns:
                        ctime_ns = mtime_ns  # a bogus future ctime: the mtime counts
                    if not heap.worth(mtime_ns, ctime_ns, path):
                        continue
                    info = (tresor_id, tresor.tresor_name, rel_dir, name, path, st.st_size)
                    heap.add(mtime_ns, ctime_ns, path, next(seq), info)
        except OSError as exc:
            # Error while listing: keep what was collected and move on.
            if exc.errno in _TRUNCATING_ERRNOS:
                tresor.truncated = True
        finally:
            os.close(fd)

    return entries
