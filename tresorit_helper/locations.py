"""The one-click default sync folder: `<sync root>/<tresor name>`.

v2 syncs a tresor without a folder picker by default (contracts §9). This
module turns tresor display names into safe folder names, picks a unique
default folder for every tresor, and creates the chosen folder safely.

`folder_name`, `default_paths` and `uses_default` are pure (they only resolve
paths). `prepare_default_folder` is the one function that creates anything,
and it validates the root and the folder with the T15 policy (`paths.py`)
before and after creating them.
"""

from __future__ import annotations

import errno
import hashlib
import os
import unicodedata
from collections.abc import Iterable, Mapping
from pathlib import Path
from typing import Any

from .paths import PathInput, PathPolicyError, paths_overlap, validate_sync_folder, validate_sync_root

__all__ = [
    "DEFAULT_NAME",
    "MAX_NAME_BYTES",
    "SyncRootError",
    "default_paths",
    "folder_name",
    "prepare_default_folder",
    "remove_created",
    "uses_default",
]

DEFAULT_NAME = "Tresor"
MAX_NAME_BYTES = 200
# Highest ` N` suffix tried before giving up on a tresor. Only reachable with
# thousands of tresors sharing one name; such a tresor gets no default.
MAX_COUNTER = 10_000

# Most bytes the id in a ` (<id>)` suffix may take, so the display name keeps
# at least ~85 of the 200 bytes.
MAX_ID_BYTES = 100

# Characters that become `-`: the path separator, control characters,
# invisible format characters (bidi controls, zero-width characters, BOM) and
# the Unicode line and paragraph separators.
_SEPARATOR_CATEGORIES = ("Cc", "Cf", "Zl", "Zp")
_DIR_FLAGS = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC


class SyncRootError(PathPolicyError):
    """The sync root failed the path policy.

    `code` is `plugin.syncRootInvalid`, so the UI can say the default location
    is the problem; `reason` (and `reason_key`) keep the specific path code,
    e.g. `plugin.pathInDrive`, for the detail line.
    """

    MESSAGE = "Your Tresorit folder location can't be used. Choose another one in the settings."

    def __init__(self, reason: PathPolicyError) -> None:
        super().__init__("plugin.syncRootInvalid", reason.detail)
        self.message = self.MESSAGE
        self.args = (self.MESSAGE,)
        self.reason = reason.code
        self.reason_key = reason.message_key


# --- names -----------------------------------------------------------------


def _truncate(text: str, limit: int) -> tuple[str, bool]:
    """Cut `text` to at most `limit` UTF-8 bytes on a character boundary.

    Never leaves a base character without the combining marks that follow
    it. Returns the text and whether anything was cut.
    """
    if len(text.encode("utf-8")) <= limit:
        return text, False
    size = 0
    end = 0
    for index, char in enumerate(text):
        size += len(char.encode("utf-8"))
        if size > limit:
            break
        end = index + 1
    while 0 < end < len(text) and unicodedata.combining(text[end]):
        end -= 1
    return text[:end], True


def _trim(text: str) -> str:
    """Strip whitespace and leading and trailing dots until nothing changes.

    Leading dots would make a hidden folder; trailing dots and spaces are
    dropped by vfat/exFAT drives, so `foo.` and `foo` would be one folder.
    """
    while True:
        trimmed = text.strip().strip(".")
        if trimmed == text:
            return text
        text = trimmed


def _is_separator(char: str) -> bool:
    return char == "/" or unicodedata.category(char) in _SEPARATOR_CATEGORIES


def _clean(display_name: object) -> str:
    """NFC-normalise, replace separators and control characters with `-`, trim.

    A name made only of separators, whitespace and dots cleans to "", so it
    gets the default name rather than a folder that looks empty (`-`).
    """
    if not isinstance(display_name, str):
        return ""
    # Encoding errors (lone surrogates) can't be written as a file name.
    text = display_name.encode("utf-8", "replace").decode("utf-8")
    text = unicodedata.normalize("NFC", text).strip()
    if all(_is_separator(char) or char.isspace() or char == "." for char in text):
        return ""
    return _trim("".join("-" if _is_separator(char) else char for char in text))


def _name_key(name: str) -> str:
    """What makes two names look alike: NFC, case and surrounding junk ignored."""
    return _clean(name).casefold()


def _id_tag(identifier: str) -> str:
    """The ` (<id>)` suffix, with the id cleaned and cut to MAX_ID_BYTES."""
    text, cut = _truncate(_clean(identifier), MAX_ID_BYTES)
    if cut:
        text = _trim(text)
    if not text:
        text = hashlib.sha256(identifier.encode("utf-8", "replace")).hexdigest()[:8]
    return f" ({text})"


def _finish(base: str, suffix: str = "") -> str:
    """Fit `base + suffix` into MAX_NAME_BYTES, cutting the base only.

    The base never ends up empty (it falls back to `Tresor`), so the name
    never starts with the suffix's space. Suffixes are short by construction
    (`_id_tag` caps the id).
    """
    room = MAX_NAME_BYTES - len(suffix.encode("utf-8"))
    base, cut = _truncate(base, room)
    if cut:
        base = _trim(base)
    if not base:
        base = DEFAULT_NAME
    return base + suffix


def folder_name(display_name: object) -> str:
    """The folder name for a tresor display name (contracts §9).

    Normalises to NFC; replaces `/`, control and invisible format characters
    (Unicode Cc, Cf, Zl, Zp) with `-`; strips whitespace and leading and
    trailing dots until nothing changes; cuts the result to 200 UTF-8 bytes on
    a character boundary and trims again. A name with nothing left but
    separators, whitespace and dots becomes `Tresor`.
    """
    return _finish(_clean(display_name))


# --- default paths ---------------------------------------------------------


def _field(row: Any, *keys: str) -> str:
    for key in keys:
        value = row.get(key) if isinstance(row, Mapping) else getattr(row, key, None)
        if isinstance(value, str) and value:
            return value
    return ""


def _loose(value: PathInput | None) -> Path | None:
    """Resolve a stored absolute path that may not exist. None if unusable."""
    if not value:
        return None
    try:
        text = os.fspath(value)
    except TypeError:
        return None
    if not isinstance(text, str) or "\0" in text or not os.path.isabs(text):
        return None
    try:
        return Path(text).resolve(strict=False)
    except (OSError, RuntimeError):
        return Path(text)


def _taken_by_others(
    root: Path,
    target_id: str,
    synced_paths: Mapping[str, PathInput] | None,
    remembered_paths: Mapping[str, PathInput] | None,
) -> list[Path]:
    """Folders other tresors sync to or used before.

    Folders equal to or above the root are left out: they make the root itself
    invalid, which `prepare_default_folder` reports, and every name would
    collide with them.
    """
    taken = []
    for paths in (synced_paths, remembered_paths):
        for identifier, value in (paths or {}).items():
            if identifier == target_id:
                continue
            path = _loose(value)
            if path is not None and not root.is_relative_to(path):
                taken.append(path)
    return taken


def default_paths(
    tresors: Iterable[Any],
    sync_root: PathInput,
    synced_paths: Mapping[str, PathInput] | None = None,
    remembered_paths: Mapping[str, PathInput] | None = None,
) -> dict[str, str]:
    """The default folder of every tresor, as `{id: "<root>/<name>"}`.

    `tresors` are rows with `id` and `name` (`TresorRow`s or §4 dicts; `name`
    falls back to `rawName`/`raw_name`, then to the id). `synced_paths` and
    `remembered_paths` map tresor ids to folders. The result is deterministic:
    tresors are handled in id order and the first wins a contested name.

    - Display names that look alike (equal after cleaning, NFC and
      casefolding, e.g. `Café` in NFC and NFD, or `Foo` and `foo`) get
      ` (<id>)`, the id cut to 100 bytes.
    - A name whose folder overlaps another tresor's synced or remembered
      folder, or another tresor's default, or matches one of those folders'
      names in the root up to case and normalisation, gets ` 2`, ` 3`, ….
    - A tresor's own synced or remembered folder never counts against it.

    Raises `ValueError` when `sync_root` isn't an absolute path. Callers
    validate the root separately (`prepare_default_folder` does).
    """
    root = _loose(sync_root)
    if root is None:
        raise ValueError("sync_root must be an absolute path")

    rows: dict[str, str] = {}
    for row in tresors:
        identifier = _field(row, "id")
        if identifier and identifier not in rows:
            rows[identifier] = _field(row, "name", "rawName", "raw_name") or identifier

    # Display names that look alike (same after cleaning, NFC and casefolding)
    # get the id; other names that meet as folders get a number.
    name_counts: dict[str, int] = {}
    for name in rows.values():
        key = _name_key(name)
        name_counts[key] = name_counts.get(key, 0) + 1

    result: dict[str, str] = {}
    claimed: list[Path] = []
    for identifier in sorted(rows):
        base = _clean(rows[identifier])
        tag = ""
        if name_counts[_name_key(rows[identifier])] > 1:
            tag = _id_tag(identifier)
        taken = _taken_by_others(root, identifier, synced_paths, remembered_paths) + claimed
        taken_keys = {_name_key(other.name) for other in taken if other.parent == root}
        for counter in range(1, MAX_COUNTER + 1):
            suffix = tag if counter == 1 else f"{tag} {counter}"
            candidate = root / _finish(base, suffix)
            if _name_key(candidate.name) in taken_keys:
                continue
            if not any(paths_overlap(candidate, other, by_inode=False) for other in taken):
                result[identifier] = str(candidate)
                claimed.append(candidate)
                break
    return result


def uses_default(tresor_path: PathInput | None, default_path: PathInput | None) -> bool:
    """True when both paths resolve to the same folder."""
    first = _loose(tresor_path)
    second = _loose(default_path)
    if first is None or second is None:
        return False
    if first == second:
        return True
    try:
        one, two = os.stat(first), os.stat(second)
    except OSError:
        return False
    return (one.st_dev, one.st_ino) == (two.st_dev, two.st_ino)


# --- creating the folder ---------------------------------------------------


def _creation_error(error: OSError, detail: str) -> PathPolicyError:
    if isinstance(error, PermissionError) or error.errno in (errno.EROFS, errno.EACCES, errno.EPERM):
        return PathPolicyError("plugin.pathNotWritable", detail)
    return PathPolicyError("plugin.pathInvalid", detail)


def _make_dirs(path: Path, detail: str) -> list[Path]:
    """Create the missing folders of the resolved `path` with mode 0700.

    Walks from `/` with `O_NOFOLLOW`, so a component that turned into a
    symlink since validation stops the walk instead of being followed.
    Existing folders are left as they are. Returns the folders created,
    outermost first. On error, removes what it created and raises.
    """
    created: list[Path] = []
    current = Path("/")
    fd = -1
    old_umask: int | None = None
    try:
        fd = os.open("/", _DIR_FLAGS)
        # The helper is single-threaded, so a process-wide umask is safe here;
        # it makes mkdir's 0700 exact without a chmod after the fact.
        old_umask = os.umask(0o077)
        for name in path.parts[1:]:
            current = current / name
            try:
                os.mkdir(name, 0o700, dir_fd=fd)
            except FileExistsError:
                pass
            else:
                created.append(current)
            child = os.open(name, _DIR_FLAGS, dir_fd=fd)
            os.close(fd)
            fd = child
    except OSError as error:
        _remove(created)
        raise _creation_error(error, detail) from error
    finally:
        if fd >= 0:
            os.close(fd)
        if old_umask is not None:
            os.umask(old_umask)
    return created


def _open_dir(path: Path) -> int:
    """Open the resolved folder `path` from `/` without following symlinks."""
    fd = os.open("/", _DIR_FLAGS)
    try:
        for name in path.parts[1:]:
            child = os.open(name, _DIR_FLAGS, dir_fd=fd)
            os.close(fd)
            fd = child
    except OSError:
        os.close(fd)
        raise
    return fd


def _remove(created: list[Path]) -> None:
    """Remove folders this module created, innermost first, if still empty.

    Each is removed relative to its parent opened without following
    symlinks, so a path swapped for a symlink can't redirect the removal.
    """
    for folder in reversed(created):
        try:
            parent = _open_dir(folder.parent)
        except OSError:
            continue
        try:
            os.rmdir(folder.name, dir_fd=parent)
        except OSError:
            pass
        finally:
            os.close(parent)


def prepare_default_folder(
    path: PathInput,
    sync_root: PathInput,
    *,
    home: PathInput,
    drive_mount_path: PathInput | None = None,
    synced_paths: Mapping[str, PathInput] | None = None,
    remembered_paths: Mapping[str, PathInput] | None = None,
    target_id: str | None = None,
    created: list[Path] | None = None,
) -> Path:
    """Create a tresor's default folder and return its resolved path.

    When `created` is given, the folders this call created (outermost first)
    are appended to it, so a caller can remove them again on a later failure
    (`remove_created`).

    `path` must be a direct child of `sync_root` (as `default_paths` returns).
    Order of work:
    1. Validate the root (`validate_sync_root`); a failure raises
       `SyncRootError` (`plugin.syncRootInvalid`, with the specific code in
       `reason`) and creates nothing.
    2. Validate the folder (`validate_sync_folder`, `must_exist=False`); a
       failure raises its `PathPolicyError` and creates nothing. A folder
       outside the root, or the root itself, raises `plugin.pathInvalid`.
    3. Create the missing root and folder with mode 0700 without following
       symlinks (`plugin.pathNotWritable`/`plugin.pathInvalid` on failure).
    4. Validate both again, now as existing folders. On failure the folders
       created in step 3 are removed again.

    Existing folders are reused as they are; whether a non-empty one needs a
    merge confirmation is the caller's decision (contracts §9).
    """
    context = {
        "home": home,
        "drive_mount_path": drive_mount_path,
        "synced_paths": synced_paths,
        "remembered_paths": remembered_paths,
    }
    detail = os.fspath(path) if isinstance(path, (str, os.PathLike)) else repr(path)

    def check_root(must_exist: bool) -> Path:
        try:
            return validate_sync_root(sync_root, must_exist=must_exist, **context)
        except PathPolicyError as error:
            raise SyncRootError(error) from error

    def check_folder(must_exist: bool) -> Path:
        return validate_sync_folder(
            path, must_exist=must_exist, target_id=target_id, sync_root=root, **context
        )

    root = check_root(False)
    folder = check_folder(False)
    if folder.parent != root:
        raise PathPolicyError("plugin.pathInvalid", detail)

    made = _make_dirs(folder, detail)
    try:
        if check_root(True) != root or check_folder(True) != folder:
            raise PathPolicyError("plugin.pathInvalid", detail)
    except PathPolicyError:
        _remove(made)
        raise
    if created is not None:
        created.extend(made)
    return folder


def remove_created(created: list[Path]) -> None:
    """Remove folders `prepare_default_folder` created, innermost first, if still empty.

    Never follows symlinks (see `_remove`); a folder that isn't empty stays.
    """
    _remove(created)
