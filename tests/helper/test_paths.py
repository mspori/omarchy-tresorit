"""Tests for the sync-path safety policy (tresorit_helper/paths.py)."""

from __future__ import annotations

import os
import tempfile
import unittest
from pathlib import Path
from unittest import mock

from tresorit_helper import paths
from tresorit_helper.paths import (
    PathPolicyError,
    folder_entry_count,
    safe_local_file,
    validate_sync_folder,
    validate_sync_root,
)

IS_ROOT = hasattr(os, "geteuid") and os.geteuid() == 0
SYSTEM_DIRS_ORIGINAL = paths.SYSTEM_DIRS


def without_tmp(test: unittest.TestCase, base: Path) -> None:
    """Temp dirs live under /tmp, a system location; let these tests use them."""
    if base.is_relative_to("/tmp"):
        system = tuple(entry for entry in paths.SYSTEM_DIRS if entry != "/tmp")
        patcher = mock.patch.object(paths, "SYSTEM_DIRS", system)
        patcher.start()
        test.addCleanup(patcher.stop)


def check_location(path, *, home="/home/u", existing=None, mounts=()):
    """Run the location rules on paths that need not exist; `mounts` fakes ismount."""
    mounted = {Path(entry) for entry in mounts}
    with mock.patch.object(paths.os.path, "ismount", side_effect=lambda value: Path(value) in mounted):
        paths._check_location(Path(path), Path(existing or path), Path(home), str(path))


class PolicyCase(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self.base = Path(self._tmp.name).resolve()
        without_tmp(self, self.base)
        self.home = self.base / "home" / "u"
        self.home.mkdir(parents=True)
        self.drive = self.home / "TresoritDrive"

    def tearDown(self) -> None:
        for directory, _dirs, _files in os.walk(self.base):
            os.chmod(directory, 0o700)
        self._tmp.cleanup()

    def folder(self, *parts: str) -> Path:
        path = self.home.joinpath(*parts)
        path.mkdir(parents=True, exist_ok=True)
        return path

    def validate(self, raw, *, synced=None, remembered=None, target="t1", drive="", must_exist=True):
        return validate_sync_folder(
            str(raw),
            home=self.home,
            drive_mount_path=drive,
            synced_paths=synced or {},
            remembered_paths=remembered or {},
            target_id=target,
            must_exist=must_exist,
        )

    def root(self, raw, *, synced=None, remembered=None, drive="", must_exist=False):
        return validate_sync_root(
            str(raw),
            home=self.home,
            drive_mount_path=drive,
            synced_paths=synced or {},
            remembered_paths=remembered or {},
            must_exist=must_exist,
        )

    def assertCode(self, code: str, func, *args, **kwargs) -> PathPolicyError:
        with self.assertRaises(PathPolicyError) as caught:
            func(*args, **kwargs)
        self.assertEqual(caught.exception.code, code)
        self.assertEqual(caught.exception.message_key, "error." + code)
        self.assertTrue(caught.exception.message)
        return caught.exception


class ErrorTests(unittest.TestCase):
    def test_every_code_has_english_text(self):
        for code, text in paths.MESSAGES.items():
            self.assertTrue(code.startswith("plugin.path"), code)
            self.assertTrue(text.endswith("."), code)
            self.assertEqual(PathPolicyError(code).message, text)

    def test_is_a_value_error_with_detail(self):
        error = PathPolicyError("plugin.pathMissing", "/home/u/x")
        self.assertIsInstance(error, ValueError)
        self.assertEqual(error.detail, "/home/u/x")


class BasicValidationTests(PolicyCase):
    # Ported from v1 test_sync_start_at_validates_remembers_and_uses_selected_path.
    def test_valid_folder_returns_resolved_path(self):
        selected = self.folder("selected")
        self.assertEqual(self.validate(selected), selected)

    def test_tilde_is_expanded_from_home_argument_not_env(self):
        selected = self.folder("Docs")
        with mock.patch.dict(os.environ, {"HOME": str(self.base / "elsewhere")}):
            self.assertEqual(self.validate("~/Docs"), selected)
            self.assertEqual(self.validate(Path("~/Docs")), selected)
            self.assertCode("plugin.pathRootOrHome", self.validate, "~")
            self.assertCode("plugin.pathNotAbsolute", self.validate, "~root/Docs")

    def test_path_objects_are_accepted(self):
        selected = self.folder("Docs")
        other = self.folder("Other")
        result = validate_sync_folder(
            selected,
            home=self.home,
            drive_mount_path=Path(self.drive),
            synced_paths={"t2": other},
            remembered_paths={"t3": Path(self.home / "gone")},
            target_id="t1",
        )
        self.assertEqual(result, selected)
        self.assertCode("plugin.pathOverlapsSynced", self.validate, other, synced={"t2": other})
        self.assertEqual(self.root(Path(self.home / "Tresorit")), self.home / "Tresorit")
        self.assertCode(
            "plugin.pathInvalid", validate_sync_folder, b"/home/u/x", home=self.home,
            drive_mount_path="", synced_paths={}, remembered_paths={}, target_id="t1",
        )

    def test_unusable_home_is_a_caller_error(self):
        selected = self.folder("Docs")
        for home in ("", "   ", "relative/home", "/", "/home/u\0x"):
            with self.subTest(home=home):
                with self.assertRaises(ValueError) as caught:
                    validate_sync_folder(
                        str(selected), home=home, drive_mount_path="", synced_paths={},
                        remembered_paths={}, target_id="t1",
                    )
                self.assertNotIsInstance(caught.exception, PathPolicyError)
                with self.assertRaises(ValueError):
                    validate_sync_root(
                        str(selected), home=home, drive_mount_path="", synced_paths={},
                        remembered_paths={},
                    )

    def test_symlinked_folder_resolves_to_target(self):
        target = self.folder("real")
        link = self.home / "link"
        link.symlink_to(target)
        self.assertEqual(self.validate(link), target)

    def test_empty_and_control_characters_are_invalid(self):
        for raw in ("", "   ", "/home/u/a\0b", "/home/u/a\nb", "/home/u/a\rb"):
            with self.subTest(raw=raw):
                self.assertCode("plugin.pathInvalid", self.validate, raw)

    def test_relative_path_is_rejected(self):
        for raw in ("Documents", "./Documents", "../u/Documents"):
            with self.subTest(raw=raw):
                self.assertCode("plugin.pathNotAbsolute", self.validate, raw)

    def test_missing_folder(self):
        self.assertCode("plugin.pathMissing", self.validate, self.home / "nope")

    def test_missing_below_a_file(self):
        (self.home / "file.txt").write_text("x")
        self.assertCode("plugin.pathMissing", self.validate, self.home / "file.txt" / "x")

    def test_file_is_not_a_directory(self):
        file = self.home / "file.txt"
        file.write_text("x")
        self.assertCode("plugin.pathNotDirectory", self.validate, file)

    def test_symlink_loop_is_invalid(self):
        loop = self.home / "loop"
        loop.symlink_to(loop)
        self.assertCode("plugin.pathInvalid", self.validate, loop)

    @unittest.skipIf(IS_ROOT, "root bypasses permission checks")
    def test_read_only_folder_is_rejected(self):
        selected = self.folder("readonly")
        selected.chmod(0o500)
        self.assertCode("plugin.pathNotWritable", self.validate, selected)

    @unittest.skipIf(IS_ROOT, "root bypasses permission checks")
    def test_unsearchable_or_unreadable_folder_is_rejected(self):
        for mode in (0o600, 0o300):
            with self.subTest(mode=oct(mode)):
                selected = self.folder(f"mode{mode:o}")
                selected.chmod(mode)
                self.assertCode("plugin.pathNotWritable", self.validate, selected)


class LocationTests(PolicyCase):
    def test_filesystem_root_and_home_are_rejected(self):
        self.assertCode("plugin.pathRootOrHome", self.validate, "/")
        self.assertCode("plugin.pathRootOrHome", self.validate, self.home)
        self.assertCode("plugin.pathRootOrHome", self.validate, str(self.home) + "/")

    def test_folders_above_home_are_rejected(self):
        self.assertCode("plugin.pathRootOrHome", self.validate, self.home.parent)

    def test_symlink_to_home_is_rejected(self):
        link = self.base / "home-link"
        link.symlink_to(self.home)
        self.assertCode("plugin.pathRootOrHome", self.validate, link)

    def test_system_directories_are_rejected(self):
        for raw in ("/etc", "/usr", "/usr/share", "/proc", "/sys", "/dev"):
            if Path(raw).is_dir():
                with self.subTest(raw=raw):
                    self.assertCode("plugin.pathSystem", self.validate, raw)

    def test_system_directories_are_rejected_before_they_exist(self):
        for raw in ("/etc/tresor", "/var/lib/tresor", "/run/user/tresor", "/usr/a/b", "/lib64/x"):
            with self.subTest(raw=raw):
                self.assertCode("plugin.pathSystem", self.validate, raw, must_exist=False)

    def test_symlink_into_system_directory_is_rejected(self):
        link = self.home / "etc-link"
        link.symlink_to("/etc")
        self.assertCode("plugin.pathSystem", self.validate, link)

    def test_system_path_matcher(self):
        patcher = mock.patch.object(paths, "SYSTEM_DIRS", SYSTEM_DIRS_ORIGINAL)
        patcher.start()
        self.addCleanup(patcher.stop)
        rejected = [
            "/proc/1", "/sys/x", "/dev/shm/x", "/run/media/u/disk", "/boot", "/etc/x",
            "/usr/local/x", "/bin/x", "/sbin/x", "/lib/x", "/lib64/x", "/lib32", "/libx32/x",
            "/var", "/var/lib/x", "/var/tmp/x", "/var/home", "/tmp", "/tmp/x",
        ]
        allowed = ["/home/u/x", "/var/home/u/Tresorit", "/var/home/u", "/srv/x",
                   "/opt/x", "/data/var/x", "/home/u/lib/x", "/data/tmp/x"]
        for raw in rejected:
            with self.subTest(rejected=raw):
                self.assertTrue(paths._is_system_path(Path(raw)))
        for raw in allowed:
            with self.subTest(allowed=raw):
                self.assertFalse(paths._is_system_path(Path(raw)))

    def test_var_home_is_allowed_for_immutable_distros(self):
        home = "/var/home/u"
        check_location("/var/home/u/Tresorit", home=home)  # no error
        self.assertCode("plugin.pathRootOrHome", check_location, home, home=home)
        self.assertCode("plugin.pathRootOrHome", check_location, "/var/home", home=home)
        self.assertCode("plugin.pathSystem", check_location, "/var/lib/u", home=home)

    def test_tresorit_install_dir_is_rejected_both_ways(self):
        install = self.folder(".local", "share", "tresorit")
        self.assertCode("plugin.pathSystem", self.validate, install)
        self.assertCode("plugin.pathSystem", self.validate, self.folder(".local", "share", "tresorit", "sub"))
        self.assertCode("plugin.pathSystem", self.validate, self.home / ".local" / "share")
        self.assertEqual(self.validate(self.folder(".local", "share", "other")),
                         self.home / ".local" / "share" / "other")

    def test_real_tmp_is_rejected(self):
        # No without_tmp() here: this is the unpatched system list.
        for raw in ("/tmp", "/tmp/", "/tmp/../tmp"):
            with self.subTest(raw=raw):
                self.assertCode("plugin.pathSystem", self.validate_unpatched, raw)
        self.assertCode("plugin.pathSystem", self.validate_unpatched, "/tmp/new-tresor", must_exist=False)
        self.assertCode("plugin.pathSystem", self.validate_unpatched, self.folder("in-tmp"))

    def validate_unpatched(self, raw, must_exist=True):
        # The test home lives under /tmp; use one outside it so /tmp isn't "above home".
        with mock.patch.object(paths, "SYSTEM_DIRS", SYSTEM_DIRS_ORIGINAL):
            return validate_sync_folder(
                str(raw), home="/home/nobody-t15", drive_mount_path="", synced_paths={},
                remembered_paths={}, target_id="t1", must_exist=must_exist,
            )


class RemovableDriveTests(unittest.TestCase):
    """Folders on removable or extra drives: inside a mount point, never the drive itself."""

    def test_folders_inside_a_mounted_drive_are_allowed(self):
        cases = [
            ("/run/media/u/USB/Tresorit", "/run/media/u/USB"),
            ("/run/media/u/USB/a/b", "/run/media/u/USB"),
            ("/media/u/USB/Tresorit", "/media/u/USB"),
            ("/media/usb0/Tresorit", "/media/usb0"),
            ("/mnt/data/Tresorit", "/mnt/data"),
        ]
        for path, mount in cases:
            with self.subTest(path=path):
                check_location(path, mounts=[mount])

    def test_bases_user_levels_and_mount_points_are_rejected(self):
        cases = [
            ("/run/media", []),
            ("/run/media/u", []),
            ("/run/media/u/USB", ["/run/media/u/USB"]),
            ("/media", []),
            ("/media/u", []),
            ("/media/u/USB", ["/media/u/USB"]),  # e.g. a FAT stick mounted with uid=
            ("/mnt", []),
            ("/mnt/data", ["/mnt/data"]),
            ("/mnt/data/nested", ["/mnt/data", "/mnt/data/nested"]),
        ]
        for path, mounts in cases:
            with self.subTest(path=path):
                self.assertCode("plugin.pathSystem", check_location, path, mounts=mounts)

    def test_rest_of_run_stays_a_system_location(self):
        for path in ("/run/user/1000", "/run/user/1000/x", "/run/mount/x", "/run/media/u/folder/x"):
            with self.subTest(path=path):
                self.assertCode("plugin.pathSystem", check_location, path, mounts=["/run/user/1000"])

    def test_plain_folders_under_media_and_mnt_are_allowed(self):
        check_location("/mnt/backup/Tresorit")
        check_location("/media/u/folder/Tresorit")

    def test_missing_folder_uses_nearest_existing_ancestor(self):
        check_location("/media/u/USB/New/Deeper", existing="/media/u/USB", mounts=["/media/u/USB"])
        check_location("/run/media/u/USB/New", existing="/run/media/u/USB", mounts=["/run/media/u/USB"])
        self.assertCode(
            "plugin.pathSystem", check_location, "/run/media/u/NotMounted",
            existing="/run/media/u", mounts=[],
        )

    def test_ismount_is_only_consulted_under_mount_bases(self):
        with mock.patch.object(paths.os.path, "ismount", return_value=True) as ismount:
            paths._check_location(Path("/srv/subvolume"), Path("/srv/subvolume"), Path("/home/u"), "x")
            paths._check_location(Path("/home/u/subvol"), Path("/home/u/subvol"), Path("/home/u"), "x")
        ismount.assert_not_called()

    def assertCode(self, code, func, *args, **kwargs):
        with self.assertRaises(PathPolicyError) as caught:
            func(*args, **kwargs)
        self.assertEqual(caught.exception.code, code)



class DriveTests(PolicyCase):
    # Ported from v1 test_sync_start_at_rejects_tresorit_drive.
    def test_folder_inside_drive_is_rejected(self):
        nested = self.folder("TresoritDrive", "nested")
        self.assertCode("plugin.pathInDrive", self.validate, nested, drive=str(self.drive))

    def test_drive_itself_is_rejected(self):
        self.folder("TresoritDrive")
        self.assertCode("plugin.pathInDrive", self.validate, self.drive, drive=str(self.drive))

    def test_folder_containing_drive_is_rejected(self):
        parent = self.folder("Cloud")
        drive = parent / "Drive"
        self.assertCode("plugin.pathInDrive", self.validate, parent, drive=str(drive))

    def test_drive_overlap_compares_resolved_paths(self):
        real = self.folder("real-drive")
        link = self.home / "drive-link"
        link.symlink_to(real)
        nested = self.folder("real-drive", "x")
        self.assertCode("plugin.pathInDrive", self.validate, nested, drive=str(link))
        via_link = link / "x"
        self.assertCode("plugin.pathInDrive", self.validate, via_link, drive=str(real))

    def test_sibling_of_drive_is_fine(self):
        selected = self.folder("Tresorit")
        self.assertEqual(self.validate(selected, drive=str(self.drive)), selected)


class OverlapTests(PolicyCase):
    # Ported from v1 test_sync_start_at_rejects_overlapping_tresor_path.
    def test_inside_other_synced_folder_is_rejected(self):
        existing = self.folder("existing")
        nested = self.folder("existing", "nested")
        self.assertCode("plugin.pathOverlapsSynced", self.validate, nested, synced={"t2": str(existing)})

    def test_containing_or_equal_to_other_synced_folder_is_rejected(self):
        parent = self.folder("parent")
        child = self.folder("parent", "child")
        self.assertCode("plugin.pathOverlapsSynced", self.validate, parent, synced={"t2": str(child)})
        self.assertCode("plugin.pathOverlapsSynced", self.validate, child, synced={"t2": str(child)})

    def test_own_synced_and_remembered_folder_is_allowed(self):
        own = self.folder("own")
        self.assertEqual(
            self.validate(own, synced={"t1": str(own)}, remembered={"t1": str(own)}, target="t1"), own
        )

    def test_sibling_folders_do_not_overlap(self):
        self.folder("Tresorit", "A")
        b = self.folder("Tresorit", "AB")
        self.assertEqual(self.validate(b, synced={"t2": str(self.home / "Tresorit" / "A")}), b)

    # Ported from v1 test_selected_path_cannot_overlap_stopped_remembered_tresor.
    def test_inside_remembered_folder_is_rejected(self):
        remembered = self.folder("remembered")
        nested = self.folder("remembered", "nested")
        self.assertCode(
            "plugin.pathOverlapsRemembered", self.validate, nested, remembered={"t2": str(remembered)}
        )

    def test_containing_remembered_folder_is_rejected(self):
        parent = self.folder("parent")
        self.assertCode(
            "plugin.pathOverlapsRemembered",
            self.validate,
            parent,
            remembered={"t2": str(parent / "gone-now")},
        )

    def test_synced_overlap_reported_before_remembered(self):
        shared = self.folder("shared")
        self.assertCode(
            "plugin.pathOverlapsSynced",
            self.validate,
            shared,
            synced={"t2": str(shared)},
            remembered={"t3": str(shared)},
        )

    def test_overlap_through_symlink_is_detected(self):
        real = self.folder("real")
        link = self.home / "alias"
        link.symlink_to(real)
        self.assertCode("plugin.pathOverlapsSynced", self.validate, link, synced={"t2": str(real)})
        self.assertCode("plugin.pathOverlapsSynced", self.validate, real, synced={"t2": str(link)})

    def test_unusable_stored_paths_are_ignored(self):
        selected = self.folder("selected")
        self.assertEqual(
            self.validate(selected, synced={"t2": "", "t3": "relative/x", "t4": "/a\0b"}), selected
        )


class MissingFolderTests(PolicyCase):
    def test_missing_folder_with_writable_ancestor(self):
        self.folder("Tresorit")
        target = self.home / "Tresorit" / "Docs" / "deep"
        self.assertEqual(self.validate(target, must_exist=False), target)
        self.assertFalse(target.exists())

    def test_existing_folder_still_fully_checked(self):
        file = self.home / "file"
        file.write_text("x")
        self.assertCode("plugin.pathNotDirectory", self.validate, file, must_exist=False)
        self.assertEqual(self.validate(self.folder("ok"), must_exist=False), self.home / "ok")

    def test_ancestor_symlink_is_resolved(self):
        data = self.base / "data"
        data.mkdir()
        (self.home / "Tresorit").symlink_to(data)
        self.assertEqual(self.validate(self.home / "Tresorit" / "Docs", must_exist=False), data / "Docs")

    def test_dangling_symlink_is_rejected(self):
        (self.home / "dangling").symlink_to(self.base / "elsewhere" / "x")
        self.assertCode("plugin.pathInvalid", self.validate, self.home / "dangling", must_exist=False)
        self.assertCode(
            "plugin.pathInvalid", self.validate, self.home / "dangling" / "sub", must_exist=False
        )

    def test_dot_dot_in_missing_path_is_rejected(self):
        self.assertCode(
            "plugin.pathInvalid", self.validate, f"{self.home}/new/../../escape", must_exist=False
        )

    def test_ancestor_must_be_a_directory(self):
        (self.home / "file").write_text("x")
        self.assertCode("plugin.pathNotDirectory", self.validate, self.home / "file" / "x", must_exist=False)

    @unittest.skipIf(IS_ROOT, "root bypasses permission checks")
    def test_ancestor_must_be_writable(self):
        locked = self.folder("locked")
        locked.chmod(0o500)
        self.assertCode("plugin.pathNotWritable", self.validate, locked / "new", must_exist=False)

    def test_missing_folder_overlap_checks_still_apply(self):
        synced = self.folder("synced")
        self.assertCode(
            "plugin.pathOverlapsSynced", self.validate, synced / "new", synced={"t2": str(synced)}, must_exist=False
        )
        self.assertCode(
            "plugin.pathInDrive", self.validate, self.drive / "new", drive=str(self.drive), must_exist=False
        )


class SyncRootTests(PolicyCase):
    def test_missing_root_is_allowed_by_default(self):
        root = self.home / "Tresorit"
        self.assertEqual(self.root(root), root)
        self.assertFalse(root.exists())

    def test_must_exist_root(self):
        self.assertCode("plugin.pathMissing", self.root, self.home / "Tresorit", must_exist=True)

    def test_root_may_contain_default_layout_folders(self):
        root = self.home / "Tresorit"
        self.assertEqual(
            self.root(
                root,
                synced={"t1": str(root / "Documents")},
                remembered={"t2": str(root / "Photos")},
            ),
            root,
        )

    def test_root_may_not_contain_custom_folder_deeper_down(self):
        root = self.home / "Tresorit"
        self.assertCode("plugin.pathOverlapsSynced", self.root, root, synced={"t1": str(root / "a" / "b")})
        self.assertCode(
            "plugin.pathOverlapsRemembered", self.root, root, remembered={"t1": str(root / "a" / "b")}
        )

    def test_root_may_not_be_inside_or_equal_to_a_tresor_folder(self):
        synced = self.folder("Work")
        self.assertCode("plugin.pathOverlapsSynced", self.root, synced, synced={"t1": str(synced)})
        self.assertCode("plugin.pathOverlapsSynced", self.root, synced / "root", synced={"t1": str(synced)})
        self.assertCode(
            "plugin.pathOverlapsRemembered", self.root, synced / "root", remembered={"t1": str(synced)}
        )

    def test_root_and_drive(self):
        self.assertCode("plugin.pathInDrive", self.root, self.drive / "root", drive=str(self.drive))
        self.assertCode("plugin.pathInDrive", self.root, self.home / "Cloud", drive=str(self.home / "Cloud" / "D"))

    def test_root_location_rules(self):
        self.assertCode("plugin.pathRootOrHome", self.root, self.home)
        self.assertCode("plugin.pathRootOrHome", self.root, "/")
        self.assertCode("plugin.pathSystem", self.root, "/etc/tresorit")
        self.assertCode("plugin.pathNotAbsolute", self.root, "Tresorit")

    def test_default_layout_compared_after_resolving(self):
        data = self.base / "data"
        data.mkdir()
        link = self.home / "Tresorit"
        link.symlink_to(data)
        self.assertEqual(self.root(link, synced={"t1": str(data / "Documents")}), data)


class ReviewFixTests(PolicyCase):
    @unittest.skipIf(IS_ROOT, "root bypasses permission checks")
    def test_permission_denied_while_resolving_is_not_writable(self):
        locked = self.folder("locked")
        self.folder("locked", "inner")
        locked.chmod(0o000)
        self.assertCode("plugin.pathNotWritable", self.validate, locked / "inner")
        self.assertCode("plugin.pathNotWritable", self.validate, locked / "inner" / "new", must_exist=False)

    def test_long_names_and_paths_are_invalid_for_missing_folders(self):
        self.assertEqual(
            self.validate(self.home / ("a" * 255), must_exist=False), self.home / ("a" * 255)
        )
        self.assertCode("plugin.pathInvalid", self.validate, self.home / ("a" * 256), must_exist=False)
        self.assertCode(
            "plugin.pathInvalid", self.validate, self.home / ("é" * 128) / "x", must_exist=False
        )  # 256 bytes
        deep = self.home.joinpath(*(["b" * 200] * 21))  # > 4096 bytes
        self.assertCode("plugin.pathInvalid", self.validate, deep, must_exist=False)

    def test_custom_folder_may_not_equal_or_contain_sync_root(self):
        root = self.home / "Tresorit"
        parent = self.folder("Cloud")
        nested_root = parent / "Tresorit"

        def check(folder, sync_root):
            return validate_sync_folder(
                str(folder), home=self.home, drive_mount_path="", synced_paths={},
                remembered_paths={}, target_id="t1", sync_root=sync_root,
            )

        self.folder("Tresorit")
        self.assertCode("plugin.pathOverlapsSyncRoot", check, root, str(root))
        self.assertCode("plugin.pathOverlapsSyncRoot", check, root, "~/Tresorit")
        self.assertCode("plugin.pathOverlapsSyncRoot", check, parent, nested_root)  # root may not exist yet
        self.assertEqual(check(self.folder("Tresorit", "Docs"), root), root / "Docs")
        self.assertEqual(check(self.folder("Elsewhere"), root), self.home / "Elsewhere")
        self.assertEqual(check(self.folder("Elsewhere"), None), self.home / "Elsewhere")


class InodeComparisonTests(PolicyCase):
    """Bind mounts and case-insensitive drives: different strings, same folder."""

    def fake_identities(self, *groups):
        real = paths._identity
        aliases = {}
        for number, group in enumerate(groups):
            for path in group:
                aliases[Path(path)] = (-1, number)

        def identity(path):
            return aliases.get(Path(path)) or real(path)

        patcher = mock.patch.object(paths, "_identity", side_effect=identity)
        patcher.start()
        self.addCleanup(patcher.stop)

    def test_bind_mount_of_home_is_rejected(self):
        bind = self.base / "bind"
        bind.mkdir()
        self.fake_identities([bind, self.home])
        self.assertCode("plugin.pathRootOrHome", self.validate, bind)

    def test_bind_mount_of_root_is_rejected(self):
        bind = self.base / "rootbind"
        bind.mkdir()
        self.fake_identities([bind, "/"])
        self.assertCode("plugin.pathRootOrHome", self.validate, bind)

    def test_case_insensitive_alias_of_synced_folder(self):
        docs = self.folder("Docs")
        alias = self.folder("DOCS")
        self.fake_identities([docs, alias])
        self.assertCode("plugin.pathOverlapsSynced", self.validate, alias, synced={"t2": str(docs)})
        inner = self.folder("DOCS", "inner")
        self.assertCode("plugin.pathOverlapsSynced", self.validate, inner, synced={"t2": str(docs)})
        self.assertCode("plugin.pathOverlapsRemembered", self.validate, docs, remembered={"t2": str(inner)})

    def test_folder_containing_home_through_alias(self):
        holder = self.base / "holder"
        holder.mkdir()
        self.fake_identities([holder, self.home.parent])
        self.assertCode("plugin.pathRootOrHome", self.validate, holder)

    def test_root_default_layout_uses_identity(self):
        root = self.folder("Tresorit")
        alias = self.folder("TRESORIT")
        self.fake_identities([root, alias])
        self.assertEqual(self.root(root, synced={"t1": str(alias / "Docs")}), root)


class SafeLocalFileTests(unittest.TestCase):
    # Ported from v1 test_local_file_must_exist_inside_sync_root, plus more escapes.
    def test_escapes_and_missing_files(self):
        with tempfile.TemporaryDirectory() as directory:
            base = Path(directory).resolve()
            root = base / "sync"
            (root / "sub").mkdir(parents=True)
            outside = base / "outside.txt"
            outside.write_text("outside")
            (root / "escape").symlink_to(outside)
            (root / "dir-escape").symlink_to(base)
            inside = root / "sub" / "file.txt"
            inside.write_text("inside")
            (root / "inner-link").symlink_to(inside)

            self.assertEqual(safe_local_file(str(root), "missing.txt"), "")
            self.assertEqual(safe_local_file(str(root), "../outside.txt"), "")
            self.assertEqual(safe_local_file(str(root), "sub/../../outside.txt"), "")
            self.assertEqual(safe_local_file(str(root), "escape"), "")
            self.assertEqual(safe_local_file(str(root), "dir-escape/outside.txt"), "")
            self.assertEqual(safe_local_file(str(root), str(outside)), "")
            self.assertEqual(safe_local_file(str(root), "sub"), "")
            self.assertEqual(safe_local_file(str(root), ""), "")
            self.assertEqual(safe_local_file("", "sub/file.txt"), "")
            self.assertEqual(safe_local_file(str(root), "sub/file\0.txt"), "")
            self.assertEqual(safe_local_file(str(base / "nope"), "x"), "")

            self.assertEqual(safe_local_file(str(root), "sub/file.txt"), str(inside))
            self.assertEqual(safe_local_file(str(root), str(inside)), str(inside))
            self.assertEqual(safe_local_file(str(root), "inner-link"), str(inside))
            self.assertEqual(safe_local_file(root, "sub/./file.txt"), str(inside))


class EntryCountTests(unittest.TestCase):
    def test_counts_up_to_limit(self):
        with tempfile.TemporaryDirectory() as directory:
            folder = Path(directory)
            self.assertEqual(folder_entry_count(folder), 0)
            for index in range(5):
                (folder / f"f{index}").write_text("x")
            (folder / ".hidden").write_text("x")
            (folder / "sub").mkdir()
            (folder / "sub" / "nested").write_text("x")
            self.assertEqual(folder_entry_count(folder), 7)
            self.assertEqual(folder_entry_count(str(folder), limit=3), 3)
            self.assertEqual(folder_entry_count(folder, limit=7), 7)
            self.assertEqual(folder_entry_count(folder, limit=0), 0)

    def test_default_limit_is_1000(self):
        with tempfile.TemporaryDirectory() as directory:
            folder = Path(directory)
            for index in range(1005):
                (folder / str(index)).touch()
            self.assertEqual(folder_entry_count(folder), 1000)

    def test_missing_folder_counts_zero(self):
        with tempfile.TemporaryDirectory() as directory:
            self.assertEqual(folder_entry_count(Path(directory) / "missing"), 0)

    @unittest.skipIf(IS_ROOT, "root bypasses permission checks")
    def test_unreadable_folder_raises(self):
        with tempfile.TemporaryDirectory() as directory:
            folder = Path(directory) / "locked"
            folder.mkdir()
            (folder / "x").touch()
            folder.chmod(0o300)
            try:
                with self.assertRaises(OSError):
                    folder_entry_count(folder)
            finally:
                folder.chmod(0o700)


if __name__ == "__main__":
    unittest.main()
