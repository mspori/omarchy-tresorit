"""The plugin's private state file (contracts §8).

``${XDG_STATE_HOME:-~/.local/state}/omarchy/mspori.tresorit/state.json``::

    {"version": 3,
     "accounts": {"<accountKey>": {
         "syncPaths": {"<tresorId>": "/abs/path"},
         "tresorCache": {"rows": [{"id", "name", "rawName", "syncPath"}],
                         "savedAt": "2026-12-19T10:00:00Z"},
         "syncedFiles": [{"tresorId", "path", "direction", "syncedTs"}],
         "watchedFiles": {"seenTs": 1766150000,
                          "files": [{"tresorId", "fileName", "direction"}]},
         "unsyncable": {"<tresorId>": 1766150000}}}}

``syncedFiles`` and ``watchedFiles`` hold file names (T58, see
``tresorit_helper/synced.py``): both are capped, and only the signed-in
account's are ever kept (:meth:`StateStore.keep_recent_only_for`).

``unsyncable`` (T63) maps the ids of tresors Tresorit refused to sync on this
device (``CLICantSyncTresor``) to when that happened (unix time). The
snapshot hides them. A mark expires after ``UNSYNCABLE_MAX_AGE_SECONDS``, so
a Tresorit update that lifts the limit gets a new try; at most
``UNSYNCABLE_CAP`` are kept (the newest win); a mark dated in the future
(beyond a small slack) is dropped. Only the signed-in account
keeps its marks (:meth:`StateStore.keep_unsyncable_only_for`).

Every access goes through :class:`StateStore`, which holds an ``fcntl`` lock on
``state.lock`` for its whole lifetime::

    with StateStore() as store:
        store.set_sync_path(account, tresor_id, "/home/u/Tresorit/Documents")
        store.save()

Old v1/v2 ``sync-paths.json`` files (this plugin's dir and the legacy
``michaelspori.tresorit`` dir) are imported on every open that finds one: each
tresor-to-path entry missing from v3 is merged in; an entry v3 already has with
another path keeps the v3 value and is reported in ``StateStore.warnings``. An
exclusive open then saves v3 and, only after that save succeeded, retires each
imported file by renaming it to a unique ``sync-paths.json.migrated-<stamp>``
(never deleting it) and deleting its ``sync-paths.lock``. A corrupt,
future-version or wrong-shape ``state.json`` counts as missing for this (it is
kept as ``state.json.corrupt-<stamp>`` when v3 is written).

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

PLUGIN_ID = "mspori.tresorit"
LEGACY_PLUGIN_ID = "michaelspori.tresorit"
STATE_VERSION = 3
STATE_NAME = "state.json"
LOCK_NAME = "state.lock"
OLD_STATE_NAME = "sync-paths.json"
OLD_LOCK_NAME = "sync-paths.lock"
MIGRATED_SUFFIX = ".migrated"
LOCK_TIMEOUT_SECONDS = 5.0
LOCK_RETRY_SECONDS = 0.05
STALE_TEMP_SECONDS = 60
CACHE_ROW_KEYS = ("id", "name", "rawName", "syncPath")
# Files seen finishing a transfer (newest first) and files seen transferring
# (contracts §8, T58). Small caps: these are file names in a plain file.
SYNCED_FILES_CAP = 50
WATCHED_FILES_CAP = 200
DIRECTIONS = ("upload", "download", "")
# Tresors Tresorit refused to sync on this device (T63).
UNSYNCABLE_CAP = 50
UNSYNCABLE_MAX_AGE_SECONDS = 30 * 24 * 3600
# A mark dated further ahead than this (a clock that was wrong, a hand-edited
# file) would never expire, so it is dropped.
UNSYNCABLE_FUTURE_SLACK_SECONDS = 3600
# Seconds since the epoch: 0 < ts < year 10000.
_MAX_TS = 253_402_300_799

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


def clean_unsyncable(raw: object) -> dict[str, int]:
    """Valid ``{tresorId: markedTs}`` entries, the newest UNSYNCABLE_CAP of them."""
    if not isinstance(raw, dict):
        return {}
    entries = [
        (identifier, ts)
        for identifier, ts in ((key, _clean_ts(value)) for key, value in raw.items())
        if isinstance(identifier, str) and identifier and "\0" not in identifier and ts is not None
    ]
    entries.sort(key=lambda entry: entry[1], reverse=True)  # stable: ties keep order
    return dict(entries[:UNSYNCABLE_CAP])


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
    unsyncable = clean_unsyncable(raw.get("unsyncable"))
    if unsyncable:
        bucket["unsyncable"] = unsyncable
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
    """The path is a symlink or not a regular file."""


def read_regular_file(path: Path) -> str | None:
    """The file's text, None when it doesn't exist; refuses symlinks.

    Raises :class:`Unsafe` for a symlink or non-regular file and ``OSError``
    for other read errors. Undecodable bytes become U+FFFD so they surface as
    corrupt JSON rather than an exception.
    """
    try:
        descriptor = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC)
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
    """Merge v3-shaped ``old`` syncPaths into ``target``; v3 wins conflicts.

    Returns one warning per entry whose path differs from the kept one.
    """
    warnings: list[dict[str, str]] = []
    accounts = target["accounts"]
    for key, bucket in old["accounts"].items():
        for tresor_id, path in bucket.get("syncPaths", {}).items():
            paths = accounts.setdefault(key, {}).setdefault("syncPaths", {})
            kept = paths.get(tresor_id)
            if kept is None:
                paths[tresor_id] = path
            elif kept != path:
                warnings.append(
                    {
                        "code": "state.syncPathConflict",
                        "accountKey": key,
                        "tresorId": tresor_id,
                        "keptPath": kept,
                        "ignoredPath": path,
                        "source": str(source),
                    }
                )
    return warnings


def retire_old_file(source: Path) -> Path | None:
    """Rename ``source`` to a unique ``<name>.migrated-<stamp>[-n]``; delete its lock.

    ``os.link`` refuses an existing name, so no earlier backup is ever
    overwritten. Returns the new path, or None when it couldn't be renamed
    (the file then stays and is imported again next time, which is harmless).
    """
    stamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    base = f"{source.name}{MIGRATED_SUFFIX}-{stamp}"
    counter = 0
    while True:
        target = source.with_name(base if counter == 0 else f"{base}-{counter}")
        try:
            os.link(source, target, follow_symlinks=False)
            break
        except FileExistsError:
            counter += 1
        except OSError:
            return None
    try:
        os.unlink(source)
    except OSError:
        pass  # both names point at the same data; nothing is lost
    try:
        (source.parent / OLD_LOCK_NAME).unlink(missing_ok=True)
    except OSError:
        pass
    return target


def corrupt_name(path: Path) -> Path:
    stamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    candidate = path.with_name(f"{path.name}.corrupt-{stamp}")
    counter = 1
    while os.path.lexists(candidate):
        candidate = path.with_name(f"{path.name}.corrupt-{stamp}-{counter}")
        counter += 1
    return candidate


def legacy_dir() -> Path:
    return state_root() / LEGACY_PLUGIN_ID


def parse_json(text: str) -> object:
    """Parsed JSON, or None for anything that isn't (including absurdly
    large numbers and deep nesting, which raise ValueError/RecursionError)."""
    try:
        return json.loads(text)
    except (ValueError, RecursionError):
        return None


def read_old_state(path: Path) -> dict[str, Any] | None:
    """A v1/v2 file migrated to v3, or None (missing, symlink, unknown, broken)."""
    try:
        text = read_regular_file(path)
    except (Unsafe, OSError):
        return None
    if text is None:
        return None
    return migrate_old(parse_json(text))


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
    ``activity``): several can read at once, and :meth:`save` refuses. A
    pending migration is then applied in memory only; the next exclusive
    user writes it.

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
        # Old-file entries that lost to a different v3 path (see merge_old_state);
        # after retirement each also names the backup it now lives in.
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

        on_disk = False
        if text is not None:
            data = parse_json(text)
            if is_v3(data):
                self._state = normalize_v3(data)
                # A file that only differed by junk we dropped still counts as
                # unchanged until something real changes.
                self._saved_text = serialize(self._state)
                on_disk = True
            else:
                # Corrupt JSON, a future version or a wrong shape: start
                # empty, as if missing, and keep the file aside before
                # anything overwrites it.
                self._corrupt = True
        self._import_old_files(write=not on_disk)

    def _import_old_files(self, write: bool) -> None:
        """Merge every v1/v2 file into v3; when exclusive, save then retire.

        A valid v3 is never taken as proof that an old file's paths are in
        it: an old file is only retired after a successful save of a v3 that
        holds each of its entries (or the v3 value that beat it, reported in
        ``warnings``). Broken, unknown or symlinked old files are left alone.
        """
        imported: list[Path] = []
        for source in self._old_files():
            old = read_old_state(source)
            if old is None:
                continue
            self.warnings.extend(merge_old_state(self._state, old, source))
            imported.append(source)
        if not imported or self.shared:
            return  # shared readers see the merge in memory only
        # Write even if nothing changed when there's no valid v3 on disk yet:
        # the old file must not go before its entries exist in state.json.
        self._save(force=write)  # raises before anything old is touched
        for source in imported:
            retired = retire_old_file(source)
            if retired is not None:
                for warning in self.warnings:
                    if warning["source"] == str(source):
                        warning["source"] = str(retired)

    @staticmethod
    def _old_files() -> list[Path]:
        """Existing ``sync-paths.json`` files, this plugin's dir first.

        A symlinked legacy dir is skipped (never read from or renamed in).
        """
        found = []
        for directory in (state_dir(), legacy_dir()):
            if directory != state_dir() and os.path.islink(directory):
                continue
            candidate = directory / OLD_STATE_NAME
            if os.path.lexists(candidate):
                found.append(candidate)
        return found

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

    # tresors Tresorit can't sync on this device (T63)

    def unsyncable(self, account: str, now: float | None = None) -> dict[str, int]:
        """Marked tresor ids and when they were marked (a copy).

        Left out: expired marks and marks dated more than
        UNSYNCABLE_FUTURE_SLACK_SECONDS ahead of `now`, which would never expire.
        """
        marks = clean_unsyncable(self._bucket(account).get("unsyncable"))
        current = time.time() if now is None else now
        oldest = current - UNSYNCABLE_MAX_AGE_SECONDS
        newest = current + UNSYNCABLE_FUTURE_SLACK_SECONDS
        return {key: ts for key, ts in marks.items() if oldest < ts <= newest}

    def _set_unsyncable(self, account: str, marks: dict[str, int]) -> None:
        clean = clean_unsyncable(marks)
        bucket = self._bucket(account, create=bool(clean))
        if clean:
            bucket["unsyncable"] = clean
        else:
            bucket.pop("unsyncable", None)
        self._prune(account)

    def mark_unsyncable(self, account: str, tresor_id: str, now: float | None = None) -> None:
        """Remember that Tresorit refused to sync `tresor_id` (newest marks win the cap)."""
        if not isinstance(tresor_id, str) or not tresor_id or "\0" in tresor_id:
            raise ValueError("tresor id must be a non-empty string")
        ts = int(time.time() if now is None else now)
        marks = self.unsyncable(account, now=ts)
        marks.pop(tresor_id, None)
        self._set_unsyncable(account, {tresor_id: ts, **marks})

    def keep_unsyncable(self, account: str, keep: Callable[[str], bool], now: float | None = None) -> None:
        """Drop expired marks and every mark whose id `keep` refuses."""
        marks = self.unsyncable(account, now=now)
        kept = {key: ts for key, ts in marks.items() if keep(key)}
        if kept != clean_unsyncable(self._bucket(account).get("unsyncable")):
            self._set_unsyncable(account, kept)

    def clear_unsyncable(self, account: str, tresor_id: str) -> None:
        """Forget the mark of `tresor_id` (a later sync-enable worked)."""
        self.keep_unsyncable(account, lambda key: key != tresor_id)

    def keep_unsyncable_only_for(self, account: str) -> None:
        """Forget every other account's marks (an account change)."""
        self._check_open()
        current = account_key(account)
        accounts = self._state["accounts"]
        for key in list(accounts):
            if key == current:
                continue
            bucket = accounts[key]
            bucket.pop("unsyncable", None)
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
