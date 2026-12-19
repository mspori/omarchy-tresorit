"""Sync-folder safety policy.

Every action that points Tresorit at a local folder (enable, move, the default
root) goes through this module first, so no action can make Tresorit sync the
filesystem root, the home folder, a system directory, a whole drive, Tresorit
Drive or a folder that overlaps another tresor's folder.

The functions here are pure apart from reading the filesystem: they create,
change and delete nothing. Overlap checks compare fully resolved paths and,
where both exist, device and inode numbers, so neither a symlink, a bind mount
nor a case-insensitive drive can slip a folder past them.
"""

from __future__ import annotations

import os
from collections.abc import Mapping
from pathlib import Path

from .errors import PLUGIN_ERRORS, PluginError

__all__ = [
    "PathPolicyError",
    "SYSTEM_DIRS",
    "folder_entry_count",
    "paths_overlap",
    "safe_local_file",
    "validate_drive_folder",
    "validate_sync_folder",
    "validate_sync_root",
]

# Plugin error code -> English text for the path codes, from the error
# catalog (tresorit_helper/errors.py), which owns the text and the i18n keys.
MESSAGES: dict[str, str] = {
    code: english
    for code, (_key, english) in PLUGIN_ERRORS.items()
    if code.startswith("plugin.path")
}

# Resolved top-level locations nothing may sync into. `/lib*` is matched by
# prefix in `_is_system_path` (lib, lib32, lib64, libx32, ...). `/tmp` is
# world-writable and wiped on reboot.
SYSTEM_DIRS: tuple[str, ...] = (
    "/proc",
    "/sys",
    "/dev",
    "/run",
    "/boot",
    "/etc",
    "/usr",
    "/bin",
    "/sbin",
    "/var",
    "/tmp",
)

# Immutable distros (Fedora Silverblue, Bazzite, ...) keep home folders here
# and link /home to it, so it is the one allowed place under /var.
VAR_HOME = Path("/var/home")

# Where removable and extra drives get mounted. A folder strictly inside a
# mount point below these is fine; the mount point itself (a whole drive) and
# the per-user folders above it are not.
RUN_MEDIA = Path("/run/media")
MOUNT_BASES: tuple[Path, ...] = (RUN_MEDIA, Path("/media"), Path("/mnt"))
# Bases with a per-user level (`/run/media/<user>`, `/media/<user>`).
USER_LEVEL_BASES: tuple[Path, ...] = (RUN_MEDIA, Path("/media"))

ROOT = Path("/")
NAME_MAX = 255
PATH_MAX = 4096

PathInput = str | os.PathLike[str]


class PathPolicyError(PluginError, ValueError):
    """A folder failed the sync-path policy.

    A `PluginError` (`code` is a `plugin.path*` code, `message_key` its i18n
    key, `message` the English text) and, for older callers, a `ValueError`.
    `detail` is the offending path, for logs.
    """


# --- comparisons -----------------------------------------------------------


def _identity(path: Path) -> tuple[int, int] | None:
    try:
        info = os.stat(path)
    except (OSError, ValueError):
        return None
    return info.st_dev, info.st_ino


def _inside(inner: Path, outer: Path, *, by_inode: bool = True) -> bool:
    """True when `inner` equals `outer` or lies inside it.

    Compares the paths as strings and, when `by_inode`, also walks `inner` and
    its existing ancestors looking for `outer`'s device and inode, which
    catches bind mounts and case-insensitive filesystems.
    """
    if inner == outer or inner.is_relative_to(outer):
        return True
    if not by_inode:
        return False
    target = _identity(outer)
    if target is None:
        return False
    for candidate in (inner, *inner.parents):
        identity = _identity(candidate)
        if identity == target:
            return True
    return False


def _same(first: Path, second: Path) -> bool:
    if first == second:
        return True
    identity = _identity(first)
    return identity is not None and identity == _identity(second)


def paths_overlap(first: Path, second: Path, *, by_inode: bool = True) -> bool:
    """True when the paths are equal or one is inside the other."""
    return _inside(first, second, by_inode=by_inode) or _inside(second, first, by_inode=by_inode)


# --- input -----------------------------------------------------------------


def _home_path(home: PathInput) -> Path:
    """The resolved home folder. A missing or unusable home is a caller bug."""
    try:
        text = os.fspath(home)
    except TypeError as error:
        raise ValueError("home must be a path") from error
    if not isinstance(text, str) or not text.strip() or "\0" in text:
        raise ValueError("home must be a non-empty path")
    path = Path(text)
    if not path.is_absolute() or path == ROOT:
        raise ValueError("home must be an absolute path other than /")
    try:
        return path.resolve(strict=False)
    except (OSError, RuntimeError):
        return path


def _expand(text: str, home: Path) -> Path:
    """Expand a leading `~` from `home` (never $HOME); `~user` stays as is."""
    if text == "~" or text.startswith("~/"):
        return Path(str(home) + text[1:])
    return Path(text)


def _resolve_loose(value: PathInput | None, home: Path) -> Path | None:
    """Fully resolve a stored path that may no longer exist. None if unusable."""
    if not value:
        return None
    try:
        text = os.fspath(value)
    except TypeError:
        return None
    if not isinstance(text, str) or "\0" in text:
        return None
    path = _expand(text, home)
    if not path.is_absolute():
        return None
    try:
        return path.resolve(strict=False)
    except (OSError, RuntimeError):
        return path


def _check_raw(raw: PathInput, home: Path) -> tuple[Path, str]:
    try:
        text = os.fspath(raw)
    except TypeError as error:
        raise PathPolicyError("plugin.pathInvalid", repr(raw)) from error
    if not isinstance(text, str) or not text.strip():
        raise PathPolicyError("plugin.pathInvalid", repr(text))
    if any(char in text for char in ("\0", "\n", "\r")):
        raise PathPolicyError("plugin.pathInvalid", repr(text))
    candidate = _expand(text, home)
    if not candidate.is_absolute():
        raise PathPolicyError("plugin.pathNotAbsolute", text)
    return candidate, text


# --- resolution ------------------------------------------------------------


def _resolve_error(error: BaseException, raw: str) -> PathPolicyError:
    if isinstance(error, (FileNotFoundError, NotADirectoryError)):
        return PathPolicyError("plugin.pathMissing", raw)
    if isinstance(error, PermissionError):
        return PathPolicyError("plugin.pathNotWritable", raw)
    return PathPolicyError("plugin.pathInvalid", raw)  # loops, other OS errors


def _resolve_existing(candidate: Path, raw: str) -> tuple[Path, Path]:
    """Resolve an existing directory. Returns (resolved, nearest existing)."""
    try:
        resolved = candidate.resolve(strict=True)
    except (OSError, RuntimeError) as error:
        raise _resolve_error(error, raw) from error
    if not resolved.is_dir():
        raise PathPolicyError("plugin.pathNotDirectory", raw)
    return resolved, resolved


def _resolve_missing(candidate: Path, raw: str) -> tuple[Path, Path]:
    """Resolve a path that may not exist yet. Returns (resolved, nearest existing).

    The nearest existing ancestor is resolved (it may itself be a symlink, e.g.
    `~/Tresorit -> /data/Tresorit`); the missing part below it must be plain
    names: no `..`, no dangling symlinks and no name over NAME_MAX bytes, and
    the whole path must fit in PATH_MAX, so creating it later can't fail
    half-way or end up outside that ancestor. The ancestor must be a directory.
    """
    if os.path.exists(candidate):
        return _resolve_existing(candidate, raw)
    if ".." in candidate.parts:
        raise PathPolicyError("plugin.pathInvalid", raw)

    missing: list[str] = []
    ancestor = candidate
    while not os.path.exists(ancestor):
        if os.path.lexists(ancestor):  # dangling symlink: points somewhere unknown
            raise PathPolicyError("plugin.pathInvalid", raw)
        if len(os.fsencode(ancestor.name)) > NAME_MAX:
            raise PathPolicyError("plugin.pathInvalid", raw)
        missing.append(ancestor.name)
        ancestor = ancestor.parent
    try:
        base = ancestor.resolve(strict=True)
    except (OSError, RuntimeError) as error:
        raise _resolve_error(error, raw) from error
    if not base.is_dir():
        raise PathPolicyError("plugin.pathNotDirectory", raw)
    resolved = base.joinpath(*reversed(missing))
    if len(os.fsencode(str(resolved))) >= PATH_MAX:  # PATH_MAX counts the NUL
        raise PathPolicyError("plugin.pathInvalid", raw)
    return resolved, base


# --- location rules --------------------------------------------------------


def _mount_base(path: Path) -> Path | None:
    for base in MOUNT_BASES:
        if path.is_relative_to(base):
            return base
    return None


def _drive_location_allowed(path: Path, existing: Path) -> bool | None:
    """Rule for folders under /run/media, /media and /mnt.

    None when `path` is not under those locations. Otherwise True only when it
    lies strictly inside a mount point below the base (found with
    `os.path.ismount`, starting at `existing`, the nearest existing folder).
    The bases, the per-user levels and mount points themselves are rejected.
    Under /media and /mnt a plain folder with no mount point is allowed too;
    under /run it is not, since the rest of /run is a system location.
    """
    base = _mount_base(path)
    if base is None:
        return None
    if path == base:
        return False
    if base in USER_LEVEL_BASES and path.parent == base:
        return False
    for candidate in (existing, *existing.parents):
        if candidate == base or not candidate.is_relative_to(base):
            break
        if os.path.ismount(candidate):
            return path != candidate
    return base != RUN_MEDIA


def _is_system_path(path: Path) -> bool:
    parts = path.parts
    if len(parts) < 2:
        return False
    top = parts[1]
    if top.startswith("lib"):
        return True
    if "/" + top not in SYSTEM_DIRS:
        return False
    if top == "var" and path != VAR_HOME and path.is_relative_to(VAR_HOME):
        return False
    return True


def _check_location(path: Path, existing: Path, home: Path, raw: str) -> None:
    """Root, home, the folders above home, system, drive and install locations."""
    if _same(path, ROOT) or _same(path, home) or _inside(home, path):
        raise PathPolicyError("plugin.pathRootOrHome", raw)
    drive_rule = _drive_location_allowed(path, existing)
    if drive_rule is False:
        raise PathPolicyError("plugin.pathSystem", raw)
    if drive_rule is None and _is_system_path(path):
        raise PathPolicyError("plugin.pathSystem", raw)
    install_dir = _resolve_loose(home / ".local" / "share" / "tresorit", home)
    if install_dir is not None and paths_overlap(path, install_dir):
        raise PathPolicyError("plugin.pathSystem", raw)


def _check_access(path: Path, detail: str) -> None:
    if not os.access(path, os.R_OK | os.W_OK | os.X_OK):
        raise PathPolicyError("plugin.pathNotWritable", detail)


def _check_drive(path: Path, drive_mount_path: PathInput | None, home: Path, raw: str) -> None:
    drive = _resolve_loose(drive_mount_path, home)
    # String comparison only: stat()ing a hung FUSE mount would hang the helper.
    if drive is not None and paths_overlap(path, drive, by_inode=False):
        raise PathPolicyError("plugin.pathInDrive", raw)


def _others(paths: Mapping[str, PathInput] | None, target_id: str | None, home: Path) -> list[Path]:
    result = []
    for identifier, value in (paths or {}).items():
        if identifier == target_id:
            continue
        resolved = _resolve_loose(value, home)
        if resolved is not None:
            result.append(resolved)
    return result


def _prepare(raw: PathInput, home: PathInput, must_exist: bool) -> tuple[Path, Path]:
    home_path = _home_path(home)
    candidate, text = _check_raw(raw, home_path)
    if must_exist:
        resolved, existing = _resolve_existing(candidate, text)
    else:
        resolved, existing = _resolve_missing(candidate, text)
    # Location before access, so /etc reads as "system folder", not "no permission".
    _check_location(resolved, existing, home_path, text)
    _check_access(existing, text)
    return resolved, home_path


# --- public API ------------------------------------------------------------


def validate_sync_folder(
    raw: PathInput,
    *,
    home: PathInput,
    drive_mount_path: PathInput | None,
    synced_paths: Mapping[str, PathInput] | None,
    remembered_paths: Mapping[str, PathInput] | None,
    target_id: str | None,
    must_exist: bool = True,
    sync_root: PathInput | None = None,
) -> Path:
    """Check a folder a tresor would sync to and return its resolved path.

    `~` expands from `home`, not $HOME. Raises `ValueError` (not a policy
    error) when `home` is empty or unusable. Raises `PathPolicyError` when the
    folder:
    - is empty or contains NUL/newlines (`pathInvalid`);
    - is not absolute after `~` expansion (`pathNotAbsolute`);
    - doesn't exist (`pathMissing`) or isn't a directory (`pathNotDirectory`),
      when `must_exist`. Without `must_exist`, its nearest existing ancestor
      must be a directory and the missing part may not contain `..`, dangling
      symlinks, names over 255 bytes or exceed PATH_MAX (`pathInvalid`);
    - is `/`, `home` or a folder above `home` (`pathRootOrHome`);
    - is a system location, a whole drive or the per-user folder above it
      under /run/media, /media or /mnt, or the Tresorit install dir
      (`pathSystem`). Folders strictly inside a drive mounted there are fine;
    - isn't readable, writable and searchable (`pathNotWritable`; for a
      missing folder, its nearest existing ancestor);
    - is inside or contains Tresorit Drive (`pathInDrive`);
    - overlaps another tresor's synced folder (`pathOverlapsSynced`) or
      remembered folder (`pathOverlapsRemembered`). `target_id`'s own entries
      are ignored, so a tresor may reuse its own folder;
    - equals or contains `sync_root`, when given (`pathOverlapsSyncRoot`):
      a custom folder there would swallow every later default folder.

    With `must_exist=False` the folder is only checked, not created. Callers
    must create it without following symlinks (e.g. `os.mkdir` component by
    component, `dir_fd`/`O_NOFOLLOW`) and validate again afterwards, since the
    filesystem can change between this check and their use.
    """
    resolved, home_path = _prepare(raw, home, must_exist)
    text = os.fspath(raw)
    _check_drive(resolved, drive_mount_path, home_path, text)
    for existing in _others(synced_paths, target_id, home_path):
        if paths_overlap(resolved, existing):
            raise PathPolicyError("plugin.pathOverlapsSynced", text)
    for existing in _others(remembered_paths, target_id, home_path):
        if paths_overlap(resolved, existing):
            raise PathPolicyError("plugin.pathOverlapsRemembered", text)
    root = _resolve_loose(sync_root, home_path)
    if root is not None and _inside(root, resolved):
        raise PathPolicyError("plugin.pathOverlapsSyncRoot", text)
    return resolved


def validate_sync_root(
    raw: PathInput,
    *,
    home: PathInput,
    drive_mount_path: PathInput | None,
    synced_paths: Mapping[str, PathInput] | None,
    remembered_paths: Mapping[str, PathInput] | None,
    must_exist: bool = False,
) -> Path:
    """Check the default sync root (`~/Tresorit`) and return its resolved path.

    The root gets the same checks as a sync folder with one asymmetry. A sync
    folder may not overlap any other tresor's folder in either direction. The
    root is not synced itself: it is the parent the default layout puts tresor
    folders in (`<root>/<name>`), so it **may contain** tresor folders that are
    its direct children, which is where the default layout puts them. It may
    not be inside or equal to any tresor folder, and it may not contain one
    deeper down (`<root>/a/b`): that is a tresor synced to a custom location
    that happens to lie inside the root, and a default folder created next to
    it could end up nested in it. Drive may not overlap in either direction.

    `must_exist` defaults to False because the root is created on first use;
    the creation note on `validate_sync_folder` applies.
    """
    resolved, home_path = _prepare(raw, home, must_exist)
    text = os.fspath(raw)
    _check_drive(resolved, drive_mount_path, home_path, text)
    for code, paths in (
        ("plugin.pathOverlapsSynced", synced_paths),
        ("plugin.pathOverlapsRemembered", remembered_paths),
    ):
        for existing in _others(paths, None, home_path):
            if existing != resolved and _same(existing.parent, resolved):
                continue  # default layout: <root>/<name>
            if paths_overlap(resolved, existing):
                raise PathPolicyError(code, text)
    return resolved


def validate_drive_folder(
    raw: PathInput,
    *,
    home: PathInput,
    synced_paths: Mapping[str, PathInput] | None,
    remembered_paths: Mapping[str, PathInput] | None,
    sync_root: PathInput | None,
) -> Path:
    """Check a folder to mount Tresorit Drive at and return its resolved path.

    `~` expands from `home`. Raises `ValueError` when `home` is unusable and
    `PathPolicyError` when the folder:
    - is empty, has NUL/newlines, a `..` or a dangling symlink in its missing
      part (`pathInvalid`), or is relative (`pathNotAbsolute`);
    - is missing and so is its parent (`pathMissing`): the CLI creates only
      the last folder;
    - exists but isn't a directory (`pathNotDirectory`) or isn't empty
      (`plugin.driveFolderNotEmpty`);
    - is `/`, `home` or above it, a system location, a whole drive or the
      Tresorit install dir (`CLIInvalidDriveMountPath`, the original
      `plugin.path*` code in `detail`: those messages talk about syncing);
    - isn't writable (`pathNotWritable`; for a missing folder, its parent);
    - is inside or contains a synced or remembered tresor folder or the sync
      root, which holds the default tresor folders (`plugin.driveOverlapsTresor`).

    Only checks; it creates nothing. Callers compare against the current
    Drive mount by string first: this stats the path, and stat()ing a hung
    FUSE mount would hang.
    """
    home_path = _home_path(home)
    candidate, text = _check_raw(raw, home_path)
    resolved, existing = _resolve_missing(candidate, text)
    if existing != resolved and existing != resolved.parent:
        raise PathPolicyError("plugin.pathMissing", str(resolved.parent))
    try:
        _check_location(resolved, existing, home_path, text)
    except PathPolicyError as error:
        raise PathPolicyError("CLIInvalidDriveMountPath", f"{error.code}: {text}") from error
    _check_access(existing, text)
    overlapping = [
        *_others(synced_paths, None, home_path),
        *_others(remembered_paths, None, home_path),
    ]
    root = _resolve_loose(sync_root, home_path)
    if root is not None and not _inside(home_path, root):  # a root of ~ or / is unusable anyway
        overlapping.append(root)
    for folder in overlapping:
        if paths_overlap(resolved, folder):
            raise PathPolicyError("plugin.driveOverlapsTresor", text)
    if existing == resolved:
        try:
            if folder_entry_count(resolved, limit=1):
                raise PathPolicyError("plugin.driveFolderNotEmpty", text)
        except PermissionError as error:
            raise PathPolicyError("plugin.pathNotWritable", text) from error
        except OSError as error:
            raise PathPolicyError("plugin.pathInvalid", text) from error
    return resolved


def safe_local_file(root: PathInput, name: str) -> str:
    """Resolve `name` inside `root` to an existing regular file.

    Returns the resolved path, or "" when the name is empty or contains NUL,
    the root or file doesn't exist, the file isn't a regular file, or it
    resolves outside the root (`../`, absolute names, symlinks out).
    """
    if not root or not name or "\0" in name or "\0" in os.fspath(root):
        return ""
    try:
        base = Path(root).resolve(strict=True)
        supplied = Path(name)
        candidate = supplied if supplied.is_absolute() else base / supplied
        resolved = candidate.resolve(strict=True)
    except (OSError, RuntimeError):
        return ""
    if not base.is_dir() or not resolved.is_file() or not resolved.is_relative_to(base):
        return ""
    return str(resolved)


def folder_entry_count(path: PathInput, limit: int = 1000) -> int:
    """Count the entries directly in `path`, stopping at `limit`.

    Hidden entries count too. A missing folder counts as 0; other errors
    (e.g. no permission) raise `OSError`, so an unreadable folder is never
    mistaken for an empty one. Used for the merge confirmation.
    """
    if limit <= 0:
        return 0
    count = 0
    try:
        with os.scandir(path) as entries:
            for _entry in entries:
                count += 1
                if count >= limit:
                    break
    except FileNotFoundError:
        return 0
    return count
