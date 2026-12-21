"""The plugin's private state file (contracts §8).

``${XDG_STATE_HOME:-~/.local/state}/omarchy/io.github.mspori.tresorit/state.json``::

    {"version": 3,
     "accounts": {"<accountKey>": {
         "syncPaths": {"<tresorId>": "/abs/path"},
         "tresorCache": {"rows": [{"id", "name", "rawName", "syncPath"}],
                         "savedAt": "2026-12-19T10:00:00Z"},
         "syncedFiles": [{"tresorId", "path", "direction", "syncedTs"}],
         "watchedFiles": {"seenTs": 1766150000,
                          "files": [{"tresorId", "fileName", "direction"}]}}}}

``syncedFiles`` and ``watchedFiles`` hold file names (T58, see
``tresorit_helper/synced.py``): both are capped, and only the signed-in
account's are ever kept (:meth:`StateStore.keep_recent_only_for`).

Every access goes through :class:`StateStore`, which holds an ``fcntl`` lock on
``state.lock`` for its whole lifetime::

    with StateStore() as store:
        store.set_sync_path(account, tresor_id, "/home/u/Tresorit/Documents")
        store.save()

The plugin's id was ``mspori.tresorit`` before 2.0.0, and
``michaelspori.tresorit`` before that. When this id's folder has no
``state.json``, the state is taken over once from their folders
(:func:`old_sources`): the old id's v3 ``state.json``, then the v1/v2
``sync-paths.json`` files. The first source wins; a later one only adds what is
missing, and another path for the same tresor is reported in
``StateStore.warnings``. A source that is corrupt, of an unknown version, a
symlink or unreadable is skipped and reported there too. An exclusive open then
writes ``state.json``, even an empty one, which is what makes this happen once.
The old folders are only ever read: v1 may still be installed, and they are the
user's backup (also their ``sync-paths.json.migrated-*`` files, which are not
imported because their entries are in the files above).

A corrupt, future-version or wrong-shape ``state.json`` under this id counts as
empty and is kept as ``state.json.corrupt-<stamp>`` when v3 is written. It does
not bring the old state back: that one may be long out of date.

Only one store may be open per thread at a time (nesting raises
``RuntimeError``); close a shared store before opening an exclusive one.
"""

from __future__ import annotations

import errno
import fcntl
import hashlib
import json
import os
import stat
import tempfile
import threading
import time
from datetime import datetime, timezone
from pathlib import Path
from types import TracebackType
from typing import Any, Callable

PLUGIN_ID = "io.github.mspori.tresorit"
# Earlier ids of this plugin, newest first (see old_sources).
OLD_PLUGIN_ID = "mspori.tresorit"
LEGACY_PLUGIN_ID = "michaelspori.tresorit"
STATE_VERSION = 3
STATE_NAME = "state.json"
LOCK_NAME = "state.lock"
OLD_STATE_NAME = "sync-paths.json"
LOCK_TIMEOUT_SECONDS = 5.0
LOCK_RETRY_SECONDS = 0.05
STALE_TEMP_SECONDS = 60
CACHE_ROW_KEYS = ("id", "name", "rawName", "syncPath")
# Files seen finishing a transfer (newest first) and files seen transferring
# (contracts §8, T58). Small caps: these are file names in a plain file.
SYNCED_FILES_CAP = 50
WATCHED_FILES_CAP = 200
DIRECTIONS = ("upload", "download", "")
# Seconds since the epoch: 0 < ts < year 10000.
_MAX_TS = 253_402_300_799

# Codes in StateStore.warnings.
PATH_CONFLICT = "state.syncPathConflict"
OLD_UNREADABLE = "state.oldStateUnreadable"

UNAVAILABLE = "plugin.stateUnavailable"
WRITE_FAILED = "plugin.stateWriteFailed"

# The store open in this thread, if any (see StateStore).
_held = threading.local()


class StateUnavailable(Exception):
    """The state dir or file can't be created, read safely or written.

    ``code`` is the message key callers report (``plugin.stateUnavailable``
    or ``plugin.stateWriteFailed``); ``error`` is the OS error, if any.
    """

    def __init__(self, code: str, message: str, error: OSError | None = None) -> None:
        detail = f"{message}: {error}" if error is not None else message
        super().__init__(detail)
        self.code = code
        self.error = error


def state_root() -> Path:
    """``$XDG_STATE_HOME/omarchy``, resolved at call time."""
    base = os.environ.get("XDG_STATE_HOME", "").strip()
    # The XDG spec says relative values are invalid and must be ignored.
    if not base or not os.path.isabs(base):
        return Path.home() / ".local" / "state" / "omarchy"
    return Path(base) / "omarchy"


def state_dir() -> Path:
    return state_root() / PLUGIN_ID


def state_file() -> Path:
    return state_dir() / STATE_NAME


def lock_file() -> Path:
    return state_dir() / LOCK_NAME


def account_key(account: str) -> str:
    """Hash of the account name; identical to v1 so migrated keys match."""
    return hashlib.sha256(account.strip().casefold().encode("utf-8")).hexdigest()


def utc_now() -> str:
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def empty_state() -> dict[str, Any]:
    return {"version": STATE_VERSION, "accounts": {}}


# --- normalising -------------------------------------------------------------


def clean_sync_paths(raw: object) -> dict[str, str]:
    """Only string ids mapped to absolute string paths survive."""
    if not isinstance(raw, dict):
        return {}
    return {
        identifier: path
        for identifier, path in raw.items()
        if isinstance(identifier, str)
        and identifier
        and isinstance(path, str)
        and "\0" not in path
        and os.path.isabs(path)
    }


def clean_cache_rows(raw: object) -> list[dict[str, str]]:
    if not isinstance(raw, list):
        return []
    rows: list[dict[str, str]] = []
    for item in raw:
        if not isinstance(item, dict):
            continue
        identifier = item.get("id")
        if not isinstance(identifier, str) or not identifier:
            continue
        row = {}
        for key in CACHE_ROW_KEYS:
            value = item.get(key)
            row[key] = value if isinstance(value, str) else ""
        rows.append(row)
    return rows


def clean_cache(raw: object) -> dict[str, Any] | None:
    if not isinstance(raw, dict):
        return None
    saved_at = raw.get("savedAt")
    return {
        "rows": clean_cache_rows(raw.get("rows")),
        "savedAt": saved_at if isinstance(saved_at, str) else "",
    }


def _clean_ts(value: object) -> int | None:
    if isinstance(value, bool) or not isinstance(value, int) or not 0 < value <= _MAX_TS:
        return None
    return value


def _clean_direction(value: object) -> str:
    return value if isinstance(value, str) and value in DIRECTIONS else ""


def clean_synced_files(raw: object) -> list[dict[str, Any]]:
    """Valid entries, newest first, one per path, at most SYNCED_FILES_CAP."""
    if not isinstance(raw, list):
        return []
    entries: list[dict[str, Any]] = []
    for item in raw:
        if not isinstance(item, dict):
            continue
        tresor_id, path, ts = item.get("tresorId"), item.get("path"), _clean_ts(item.get("syncedTs"))
        if not isinstance(tresor_id, str) or not tresor_id or ts is None:
            continue
        if not isinstance(path, str) or "\0" in path or not os.path.isabs(path):
            continue
        entries.append({
            "tresorId": tresor_id,
            "path": path,
            "direction": _clean_direction(item.get("direction")),
            "syncedTs": ts,
        })
    entries.sort(key=lambda entry: entry["syncedTs"], reverse=True)  # stable: ties keep order
    seen: set[str] = set()
    unique = []
    for entry in entries:
        if entry["path"] not in seen:
            seen.add(entry["path"])
            unique.append(entry)
    return unique[:SYNCED_FILES_CAP]


def clean_watched_files(raw: object) -> dict[str, Any] | None:
    """``{"seenTs", "files"}`` with valid, unique files (at most WATCHED_FILES_CAP), or None."""
    if not isinstance(raw, dict):
        return None
    seen_ts = _clean_ts(raw.get("seenTs"))
    files_raw = raw.get("files")
    if seen_ts is None or not isinstance(files_raw, list):
        return None
    files: list[dict[str, str]] = []
    seen: set[tuple[str, str]] = set()
    for item in files_raw:
        if not isinstance(item, dict):
            continue
        tresor_id, name = item.get("tresorId"), item.get("fileName")
        if not isinstance(tresor_id, str) or not tresor_id:
            continue
        if not isinstance(name, str) or not name or "\0" in name or (tresor_id, name) in seen:
            continue
        seen.add((tresor_id, name))
        files.append({"tresorId": tresor_id, "fileName": name, "direction": _clean_direction(item.get("direction"))})
        if len(files) >= WATCHED_FILES_CAP:
            break
    return {"seenTs": seen_ts, "files": files} if files else None


def clean_account(raw: object) -> dict[str, Any] | None:
    """A normalised account bucket, or None when it holds nothing."""
    if not isinstance(raw, dict):
        return None
    bucket: dict[str, Any] = {}
    paths = clean_sync_paths(raw.get("syncPaths"))
    if paths:
        bucket["syncPaths"] = paths
    cache = clean_cache(raw.get("tresorCache"))
    if cache is not None:
        bucket["tresorCache"] = cache
    synced = clean_synced_files(raw.get("syncedFiles"))
    if synced:
        bucket["syncedFiles"] = synced
    watched = clean_watched_files(raw.get("watchedFiles"))
    if watched is not None:
        bucket["watchedFiles"] = watched
    return bucket or None


def normalize_v3(data: dict[str, Any]) -> dict[str, Any]:
    accounts: dict[str, Any] = {}
    raw_accounts = data.get("accounts")
    if isinstance(raw_accounts, dict):
        for key, raw in raw_accounts.items():
            bucket = clean_account(raw) if isinstance(key, str) else None
            if bucket is not None:
                accounts[key] = bucket
    return {"version": STATE_VERSION, "accounts": accounts}


def is_v3(data: object) -> bool:
    return (
        isinstance(data, dict)
        and data.get("version") == STATE_VERSION
        and isinstance(data.get("accounts"), dict)
    )


def migrate_old(data: object) -> dict[str, Any] | None:
    """v1/v2 ``sync-paths.json`` → v3, keeping only ``syncPaths``.

    v1: ``{"version": 1, "accounts": {key: {tresorId: path}}}``
    v2: ``{"version": 2, "accounts": {key: {"syncPaths": {...},
    "activeFiles": {...}, "completedFiles": [...]}}}``
    Anything else → None.
    """
    if not isinstance(data, dict) or not isinstance(data.get("accounts"), dict):
        return None
    version = data.get("version")
    if version not in (1, 2):
        return None
    accounts: dict[str, Any] = {}
    for key, raw in data["accounts"].items():
        if not isinstance(key, str) or not isinstance(raw, dict):
            continue
        paths = clean_sync_paths(raw if version == 1 else raw.get("syncPaths"))
        if paths:
            accounts[key] = {"syncPaths": paths}
    return {"version": STATE_VERSION, "accounts": accounts}


def serialize(state: dict[str, Any]) -> str:
    return json.dumps(state, ensure_ascii=False, indent=2, sort_keys=True) + "\n"


# --- file access -------------------------------------------------------------


class Unsafe(Exception):
    """The path is a symlink or not a regular file, or its content is unusable."""


def read_regular_file(path: Path, dir_fd: int | None = None) -> str | None:
    """The file's text, None when it doesn't exist; refuses symlinks.

    With ``dir_fd``, ``path`` is relative to that open folder.

    Raises :class:`Unsafe` for a symlink or non-regular file and ``OSError``
    for other read errors. Undecodable bytes become U+FFFD so they surface as
    corrupt JSON rather than an exception.
    """
    try:
        descriptor = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC, dir_fd=dir_fd)
    except FileNotFoundError:
        return None
    except OSError as error:
        if error.errno == errno.ELOOP:
            raise Unsafe(f"{path} is a symlink") from error
        raise
    with os.fdopen(descriptor, "rb") as handle:
        if not stat.S_ISREG(os.fstat(handle.fileno()).st_mode):
            raise Unsafe(f"{path} is not a regular file")
        return handle.read().decode("utf-8", errors="replace")


def atomic_write(path: Path, text: str) -> None:
    """Temp file in the same dir, fsync, mode 0600, ``os.replace``."""
    descriptor, temporary_name = tempfile.mkstemp(
        prefix=f".{path.name}.", suffix=".tmp", dir=path.parent
    )
    temporary = Path(temporary_name)
    try:
        with os.fdopen(descriptor, "w", encoding="utf-8") as handle:
            os.fchmod(handle.fileno(), 0o600)
            handle.write(text)
            handle.flush()
            os.fsync(handle.fileno())
        os.replace(temporary, path)
    except BaseException:
        try:
            temporary.unlink()
        except OSError:
            pass
        raise
    fsync_dir(path.parent)


def fsync_dir(directory: Path) -> None:
    try:
        descriptor = os.open(directory, os.O_RDONLY | os.O_DIRECTORY | os.O_CLOEXEC)
    except OSError:
        return
    try:
        os.fsync(descriptor)
    except OSError:
        pass
    finally:
        os.close(descriptor)


def merge_old_state(
    target: dict[str, Any], old: dict[str, Any], source: Path
) -> list[dict[str, str]]:
    """Merge v3-shaped ``old`` into ``target``, which wins conflicts.

    An account ``target`` doesn't have is taken whole; for one it has, only
    missing ``syncPaths`` are added. Returns one warning per entry whose path
    differs from the kept one.
    """
    warnings: list[dict[str, str]] = []
    accounts = target["accounts"]
    for key, bucket in old["accounts"].items():
        if key not in accounts:
            accounts[key] = bucket
            continue
        for tresor_id, path in bucket.get("syncPaths", {}).items():
            paths = accounts[key].setdefault("syncPaths", {})
            kept = paths.get(tresor_id)
            if kept is None:
                paths[tresor_id] = path
            elif kept != path:
                warnings.append(
                    {
                        "code": PATH_CONFLICT,
                        "accountKey": key,
                        "tresorId": tresor_id,
                        "keptPath": kept,
                        "ignoredPath": path,
                        "source": str(source),
                    }
                )
    return warnings


def corrupt_name(path: Path) -> Path:
    stamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    candidate = path.with_name(f"{path.name}.corrupt-{stamp}")
    counter = 1
    while os.path.lexists(candidate):
        candidate = path.with_name(f"{path.name}.corrupt-{stamp}-{counter}")
        counter += 1
    return candidate


def old_sources() -> list[Path]:
    """Where earlier ids kept their state, the one that wins first."""
    root = state_root()
    return [
        root / OLD_PLUGIN_ID / STATE_NAME,
        root / OLD_PLUGIN_ID / OLD_STATE_NAME,
        root / LEGACY_PLUGIN_ID / OLD_STATE_NAME,
    ]


def parse_json(text: str) -> object:
    """Parsed JSON, or None for anything that isn't (including absurdly
    large numbers and deep nesting, which raise ValueError/RecursionError)."""
    try:
        return json.loads(text)
    except (ValueError, RecursionError):
        return None


def read_old_state(source: Path) -> dict[str, Any] | None:
    """An old id's file as a v3 state, or None when it doesn't exist.

    Only reads. Neither the file nor its folder may be a symlink. Raises
    ``OSError``, or :class:`Unsafe` for anything else that can't be used.
    """
    try:
        folder = os.open(source.parent, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC)
    except FileNotFoundError:
        return None
    try:
        text = read_regular_file(Path(source.name), dir_fd=folder)
    finally:
        os.close(folder)
    if text is None:
        return None
    data = parse_json(text)
    if source.name == STATE_NAME:
        old = normalize_v3(data) if is_v3(data) else None
    else:
        old = migrate_old(data)
    if old is None:
        raise Unsafe(f"{source} is corrupt or of an unknown version")
    return old


def refuse_symlinked_dir(directory: Path) -> None:
    if os.path.islink(directory):
        raise StateUnavailable(UNAVAILABLE, f"{directory} is a symlink")


def wait_for_lock(descriptor: int, operation: int) -> None:
    """``flock`` with a deadline, so a stuck process can't block us forever."""
    deadline = time.monotonic() + LOCK_TIMEOUT_SECONDS
    while True:
        try:
            fcntl.flock(descriptor, operation | fcntl.LOCK_NB)
            return
        except BlockingIOError:
            if time.monotonic() >= deadline:
                raise StateUnavailable(
                    UNAVAILABLE,
                    f"the state file stayed locked for {LOCK_TIMEOUT_SECONDS:g} s",
                ) from None
            time.sleep(LOCK_RETRY_SECONDS)
        except OSError as error:
            raise StateUnavailable(UNAVAILABLE, "cannot lock the state file", error) from error


def remove_stale_temp_files(directory: Path) -> None:
    """Delete ``.state.json.*.tmp`` left by a crashed writer (older than a minute)."""
    cutoff = time.time() - STALE_TEMP_SECONDS
    try:
        entries = list(os.scandir(directory))
    except OSError:
        return
    prefix = f".{STATE_NAME}."
    for entry in entries:
        if not (entry.name.startswith(prefix) and entry.name.endswith(".tmp")):
            continue
        try:
            info = entry.stat(follow_symlinks=False)
            if (stat.S_ISREG(info.st_mode) or stat.S_ISLNK(info.st_mode)) and info.st_mtime < cutoff:
                os.unlink(entry.path)
        except OSError:
            pass


# --- the store ---------------------------------------------------------------


class StateStore:
    """Locked access to the state file. Use as a context manager.

    ``shared=True`` takes a shared lock for readers that never write (e.g.
    ``activity``): several can read at once, and :meth:`save` refuses. State
    of an earlier plugin id is then taken over in memory only; the next
    exclusive user writes it.

    One store at a time per thread: opening a second store while one is open
    raises ``RuntimeError`` (each store has its own lock descriptor, so
    nesting would deadlock). Close the shared store before opening an
    exclusive one. Waiting for another process gives up after
    ``LOCK_TIMEOUT_SECONDS`` with :class:`StateUnavailable`.
    """

    def __init__(self, *, shared: bool = False) -> None:
        self.shared = shared
        self._lock_fd: int | None = None
        self._state: dict[str, Any] = empty_state()
        # What the file on disk amounts to; missing or corrupt counts as empty.
        self._saved_text = serialize(self._state)
        self._corrupt = False  # state.json exists but isn't valid v3: keep a copy
        # What the takeover from an earlier id left out: PATH_CONFLICT (see
        # merge_old_state) or OLD_UNREADABLE, each with its "source" file.
        self.warnings: list[dict[str, str]] = []

    # context management

    def __enter__(self) -> StateStore:
        if getattr(_held, "store", None) is not None:
            raise RuntimeError(
                "a StateStore is already open in this thread; close it before opening another"
            )
        _held.store = self
        try:
            self._acquire()
            try:
                self._load()
            except BaseException:
                self._release()
                raise
        except BaseException:
            _held.store = None
            raise
        return self

    def __exit__(
        self,
        exc_type: type[BaseException] | None,
        exc: BaseException | None,
        traceback: TracebackType | None,
    ) -> None:
        try:
            self._release()
        finally:
            if getattr(_held, "store", None) is self:
                _held.store = None

    def _acquire(self) -> None:
        directory = state_dir()
        refuse_symlinked_dir(directory)
        try:
            directory.parent.mkdir(parents=True, exist_ok=True)
            try:
                os.mkdir(directory, 0o700)
            except FileExistsError:
                pass  # leave an existing folder's mode alone
            else:
                os.chmod(directory, 0o700)  # mkdir's mode is masked by umask
        except OSError as error:
            raise StateUnavailable(UNAVAILABLE, "cannot create the state folder", error) from error
        refuse_symlinked_dir(directory)  # lost a race with someone making a link
        try:
            descriptor = os.open(
                lock_file(), os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW | os.O_CLOEXEC, 0o600
            )
        except OSError as error:
            raise StateUnavailable(UNAVAILABLE, "cannot open the state lock", error) from error
        try:
            os.fchmod(descriptor, 0o600)
            wait_for_lock(descriptor, fcntl.LOCK_SH if self.shared else fcntl.LOCK_EX)
        except BaseException:
            os.close(descriptor)
            raise
        self._lock_fd = descriptor

    def _release(self) -> None:
        if self._lock_fd is None:
            return
        try:
            fcntl.flock(self._lock_fd, fcntl.LOCK_UN)
        finally:
            os.close(self._lock_fd)
            self._lock_fd = None

    def _load(self) -> None:
        if not self.shared:
            remove_stale_temp_files(state_dir())
        path = state_file()
        try:
            text = read_regular_file(path)
        except Unsafe as error:
            raise StateUnavailable(UNAVAILABLE, str(error)) from None
        except OSError as error:
            raise StateUnavailable(UNAVAILABLE, "cannot read the state file", error) from error

        if text is None:
            self._take_over_old_state()
            return
        data = parse_json(text)
        if is_v3(data):
            self._state = normalize_v3(data)
            # A file that only differed by junk we dropped still counts as
            # unchanged until something real changes.
            self._saved_text = serialize(self._state)
        else:
            # Corrupt JSON, a future version or a wrong shape: start empty and
            # keep the file aside before anything overwrites it.
            self._corrupt = True

    def _take_over_old_state(self) -> None:
        """Start from what earlier plugin ids stored (see the module's docstring).

        Runs under the lock and only while there is no ``state.json``, so of
        two helpers starting at once the second finds the first one's file.
        """
        found = False
        for source in old_sources():
            try:
                old = read_old_state(source)
            except (Unsafe, OSError) as error:
                found = True
                self.warnings.append({"code": OLD_UNREADABLE, "source": str(source), "detail": str(error)})
                continue
            if old is not None:
                found = True
                self.warnings.extend(merge_old_state(self._state, old, source))
        if found and not self.shared:
            self._save(force=True)  # even when empty: this happens only once

    # accounts

    def _check_open(self) -> None:
        if self._lock_fd is None:
            raise RuntimeError("StateStore used outside its with block")

    def _bucket(self, account: str, create: bool = False) -> dict[str, Any]:
        self._check_open()
        accounts = self._state["accounts"]
        key = account_key(account)
        bucket = accounts.get(key)
        if bucket is None:
            bucket = {}
            if create:
                accounts[key] = bucket
        return bucket

    def _prune(self, account: str) -> None:
        key = account_key(account)
        if not self._state["accounts"].get(key):
            self._state["accounts"].pop(key, None)

    def sync_paths(self, account: str) -> dict[str, str]:
        """Remembered folders by tresor id (absolute paths only; a copy)."""
        return dict(clean_sync_paths(self._bucket(account).get("syncPaths")))

    def set_sync_path(self, account: str, tresor_id: str, path: str) -> None:
        if not isinstance(tresor_id, str) or not tresor_id:
            raise ValueError("tresor id must be a non-empty string")
        if not isinstance(path, str) or "\0" in path or not os.path.isabs(path):
            raise ValueError("sync path must be absolute")
        bucket = self._bucket(account, create=True)
        bucket.setdefault("syncPaths", {})[tresor_id] = path

    def remove_sync_path(self, account: str, tresor_id: str) -> None:
        bucket = self._bucket(account)
        paths = bucket.get("syncPaths")
        if isinstance(paths, dict):
            paths.pop(tresor_id, None)
            if not paths:
                bucket.pop("syncPaths", None)
        self._prune(account)

    def replace_sync_paths(self, account: str, mapping: dict[str, str]) -> None:
        """Replace every remembered folder; non-absolute entries are dropped."""
        paths = clean_sync_paths(mapping)
        bucket = self._bucket(account, create=True)
        if paths:
            bucket["syncPaths"] = dict(paths)
        else:
            bucket.pop("syncPaths", None)
        self._prune(account)

    def tresor_cache(self, account: str) -> dict[str, Any] | None:
        """``{"rows": [...], "savedAt": "…Z"}`` (a copy), or None if never saved."""
        cache = self._bucket(account).get("tresorCache")
        if cache is None:
            return None
        return {"rows": [dict(row) for row in cache["rows"]], "savedAt": cache["savedAt"]}

    def set_tresor_cache(self, account: str, rows: list[dict[str, Any]]) -> None:
        """Store rows reduced to ``id``, ``name``, ``rawName``, ``syncPath``.

        ``savedAt`` moves only when the rows change, so refreshing an
        unchanged cache doesn't rewrite the file.
        """
        clean = clean_cache_rows(rows)
        bucket = self._bucket(account, create=True)
        current = bucket.get("tresorCache")
        if current is not None and current["rows"] == clean:
            return
        bucket["tresorCache"] = {"rows": clean, "savedAt": utc_now()}

    # recent sync history (T58)

    def synced_files(self, account: str) -> list[dict[str, Any]]:
        """Files seen finishing a transfer, newest first (copies)."""
        return [dict(entry) for entry in clean_synced_files(self._bucket(account).get("syncedFiles"))]

    def set_synced_files(self, account: str, entries: list[dict[str, Any]]) -> None:
        """Replace the list (cleaned: newest first, one per path, capped)."""
        clean = clean_synced_files(entries)
        bucket = self._bucket(account, create=bool(clean))
        if clean:
            bucket["syncedFiles"] = clean
        else:
            bucket.pop("syncedFiles", None)
        self._prune(account)

    def add_synced_files(self, account: str, entries: list[dict[str, Any]]) -> None:
        """Put ``entries`` in front; an older entry for the same path goes, the oldest past the cap too."""
        self.set_synced_files(account, list(entries) + self.synced_files(account))

    def watched_files(self, account: str) -> dict[str, Any] | None:
        """``{"seenTs", "files": [{"tresorId", "fileName", "direction"}]}`` (a copy), or None."""
        watched = clean_watched_files(self._bucket(account).get("watchedFiles"))
        return None if watched is None else {"seenTs": watched["seenTs"], "files": [dict(f) for f in watched["files"]]}

    def set_watched_files(self, account: str, watched: dict[str, Any] | None) -> None:
        clean = clean_watched_files(watched)
        bucket = self._bucket(account, create=clean is not None)
        if clean is not None:
            bucket["watchedFiles"] = clean
        else:
            bucket.pop("watchedFiles", None)
        self._prune(account)

    def forget_recent_tresors(self, account: str, keep: Callable[[str], bool]) -> None:
        """Drop synced and watched files of every tresor id ``keep`` refuses."""
        synced = self.synced_files(account)
        kept = [entry for entry in synced if keep(entry["tresorId"])]
        if kept != synced:
            self.set_synced_files(account, kept)
        watched = self.watched_files(account)
        if watched is not None:
            files = [item for item in watched["files"] if keep(item["tresorId"])]
            if files != watched["files"]:
                self.set_watched_files(account, {"seenTs": watched["seenTs"], "files": files})

    def forget_recent(self, account: str) -> None:
        """Drop the account's synced and watched files (sign-out, unlink)."""
        self.set_synced_files(account, [])
        self.set_watched_files(account, None)

    def any_watched(self) -> bool:
        """Whether any account has watched files."""
        self._check_open()
        return any("watchedFiles" in bucket for bucket in self._state["accounts"].values())

    def clear_watched(self) -> None:
        """Drop every account's watched files: the daemon stopped, became
        unreachable or nobody is signed in, so transfers seen before may
        have been cut off rather than finished."""
        self._check_open()
        accounts = self._state["accounts"]
        for key in list(accounts):
            accounts[key].pop("watchedFiles", None)
            if not accounts[key]:
                accounts.pop(key)

    def keep_recent_only_for(self, account: str) -> None:
        """Forget every other account's synced and watched files (an account change)."""
        self._check_open()
        current = account_key(account)
        accounts = self._state["accounts"]
        for key in list(accounts):
            if key == current:
                continue
            bucket = accounts[key]
            bucket.pop("syncedFiles", None)
            bucket.pop("watchedFiles", None)
            if not bucket:
                accounts.pop(key)

    # writing

    @property
    def changed(self) -> bool:
        return serialize(self._state) != self._saved_text

    def save(self) -> bool:
        """Write the state if it changed. Returns whether it wrote.

        Raises :class:`StateUnavailable` (``plugin.stateWriteFailed``).
        """
        return self._save(force=False)

    def _save(self, force: bool) -> bool:
        self._check_open()
        if self.shared:
            raise RuntimeError("StateStore(shared=True) can't save")
        text = serialize(self._state)
        if text == self._saved_text and not force:
            return False
        path = state_file()
        try:
            if self._corrupt and os.path.lexists(path):
                os.rename(path, corrupt_name(path))
            self._corrupt = False
            atomic_write(path, text)
        except OSError as error:
            raise StateUnavailable(WRITE_FAILED, "cannot write the state file", error) from error
        self._saved_text = text
        return True
