"""Tests for the default sync location (tresorit_helper/locations.py)."""

from __future__ import annotations

import errno
import os
import random
import stat
import tempfile
import unittest
from pathlib import Path
from unittest import mock

from tresorit_helper import locations, paths
from tresorit_helper.locations import (
    MAX_NAME_BYTES,
    SyncRootError,
    default_paths,
    folder_name,
    prepare_default_folder,
    uses_default,
)
from tresorit_helper.parse import TresorRow
from tresorit_helper.paths import PathPolicyError

IS_ROOT = hasattr(os, "geteuid") and os.geteuid() == 0


def row(identifier: str, name: str | None = None) -> dict[str, str]:
    return {"id": identifier, "name": identifier if name is None else name}


class FolderNameTests(unittest.TestCase):
    def test_plain_names_stay(self):
        for name in ("Documents", "Team files", "v1.0", "a\\b", "x:y*z?"):
            self.assertEqual(folder_name(name), name)

    def test_trims_whitespace(self):
        self.assertEqual(folder_name("  Documents \t\n"), "Documents")

    def test_slashes_become_dashes(self):
        self.assertEqual(folder_name("a/b"), "a-b")
        self.assertEqual(folder_name("/etc/passwd"), "-etc-passwd")
        self.assertEqual(folder_name("../../x"), "-..-x")

    def test_control_characters_become_dashes(self):
        self.assertEqual(folder_name("a\x00b\x07c\x1bd\x7fe"), "a-b-c-d-e")
        self.assertEqual(folder_name("a\nb"), "a-b")
        self.assertEqual(folder_name("a b c\x85d"), "a-b-c-d")

    def test_leading_dots_are_stripped(self):
        self.assertEqual(folder_name(".hidden"), "hidden")
        self.assertEqual(folder_name("...dots"), "dots")
        self.assertEqual(folder_name(". spaced"), "spaced")
        self.assertEqual(folder_name("v1.0"), "v1.0")

    def test_empty_and_dot_names_become_tresor(self):
        for name in ("", "   ", ".", "..", "...", " . ", None, 42):
            self.assertEqual(folder_name(name), "Tresor", repr(name))

    def test_emoji_and_rtl_are_kept(self):
        self.assertEqual(folder_name("📁 Photos 🎉"), "📁 Photos 🎉")
        self.assertEqual(folder_name("مستندات"), "مستندات")
        self.assertEqual(folder_name("מסמכים 2024"), "מסמכים 2024")

    def test_markup_is_kept_as_text(self):
        name = '<b>Bold</b> & <img src=x onerror="alert(1)">'
        self.assertEqual(folder_name(name), '<b>Bold<-b> & <img src=x onerror="alert(1)">')

    def test_long_names_are_cut_to_200_bytes(self):
        result = folder_name("a" * 300)
        self.assertEqual(result, "a" * 200)

    def test_cut_respects_character_boundaries(self):
        for char in ("é", "€", "😀", "ש"):
            result = folder_name(char * 300)
            encoded = result.encode("utf-8")
            self.assertLessEqual(len(encoded), MAX_NAME_BYTES)
            self.assertGreater(len(encoded), MAX_NAME_BYTES - 4)
            self.assertEqual(set(result), {char})

    def test_cut_keeps_combining_marks_with_their_letter(self):
        name = "é" * 150  # 3 bytes per pair
        result = folder_name(name)
        self.assertLessEqual(len(result.encode("utf-8")), MAX_NAME_BYTES)
        self.assertFalse(result.endswith("e"))

    def test_trailing_space_and_dots_trimmed_after_cut(self):
        self.assertEqual(folder_name("a" * 197 + " . . x" + "y" * 100), "a" * 197)
        self.assertEqual(folder_name("a" * 196 + ". . . x" + "y" * 100), "a" * 196)

    def test_lone_surrogates_are_replaced(self):
        result = folder_name("a\ud800b")
        result.encode("utf-8")  # must not raise
        self.assertTrue(result.startswith("a") and result.endswith("b"))


class DefaultPathsTests(unittest.TestCase):
    root = "/home/u/Tresorit"

    def defaults(self, rows, synced=None, remembered=None, root=None):
        return default_paths(rows, root or self.root, synced, remembered)

    def test_one_folder_per_tresor(self):
        result = self.defaults([row("Documents"), row("Photos")])
        self.assertEqual(
            result,
            {"Documents": "/home/u/Tresorit/Documents", "Photos": "/home/u/Tresorit/Photos"},
        )

    def test_accepts_tresor_rows(self):
        rows = [TresorRow("Docs (x1)", "Docs", "Docs (x1)", "", "user@example.com", False)]
        self.assertEqual(self.defaults(rows), {"Docs (x1)": "/home/u/Tresorit/Docs"})

    def test_name_falls_back_to_raw_name_then_id(self):
        result = self.defaults([{"id": "a", "rawName": "Raw"}, {"id": "b"}])
        self.assertEqual(result, {"a": "/home/u/Tresorit/Raw", "b": "/home/u/Tresorit/b"})

    def test_rows_without_id_are_skipped(self):
        self.assertEqual(self.defaults([{"name": "x"}, {"id": "", "name": "y"}]), {})

    def test_names_are_sanitised(self):
        result = self.defaults([row("1", "../etc"), row("2", ".")])
        self.assertEqual(result, {"1": "/home/u/Tresorit/-etc", "2": "/home/u/Tresorit/Tresor"})

    def test_duplicate_display_names_get_the_id(self):
        result = self.defaults([row("Docs (b)", "Docs"), row("Docs (a)", "Docs"), row("Other")])
        self.assertEqual(
            result,
            {
                "Docs (a)": "/home/u/Tresorit/Docs (Docs (a))",
                "Docs (b)": "/home/u/Tresorit/Docs (Docs (b))",
                "Other": "/home/u/Tresorit/Other",
            },
        )

    def test_duplicate_long_names_keep_the_whole_suffix(self):
        name = "n" * 300
        result = self.defaults([row("id1", name), row("id2", name)])
        for identifier, path in result.items():
            leaf = Path(path).name
            self.assertTrue(leaf.endswith(f" ({identifier})"), leaf)
            self.assertLessEqual(len(leaf.encode("utf-8")), MAX_NAME_BYTES)

    def test_collision_with_another_synced_folder(self):
        result = self.defaults(
            [row("a", "Docs"), row("b", "Other")],
            synced={"b": "/home/u/Tresorit/Docs"},
        )
        self.assertEqual(result["a"], "/home/u/Tresorit/Docs 2")
        self.assertEqual(result["b"], "/home/u/Tresorit/Other")

    def test_collision_with_another_remembered_folder(self):
        result = self.defaults(
            [row("a", "Docs")],
            remembered={"gone": "/home/u/Tresorit/Docs", "gone2": "/home/u/Tresorit/Docs 2"},
        )
        self.assertEqual(result["a"], "/home/u/Tresorit/Docs 3")

    def test_folder_inside_or_around_another_folder_collides(self):
        result = self.defaults([row("a", "Docs")], synced={"b": "/home/u/Tresorit/Docs/inner"})
        self.assertEqual(result["a"], "/home/u/Tresorit/Docs 2")

    def test_own_folders_never_collide(self):
        result = self.defaults(
            [row("a", "Docs")],
            synced={"a": "/home/u/Tresorit/Docs"},
            remembered={"a": "/home/u/Tresorit/Docs"},
        )
        self.assertEqual(result["a"], "/home/u/Tresorit/Docs")

    def test_names_that_clean_alike_get_the_id(self):
        result = self.defaults([row("b", "x/y"), row("a", "x-y")])
        self.assertEqual(result, {"a": "/home/u/Tresorit/x-y (a)", "b": "/home/u/Tresorit/x-y (b)"})

    def test_collision_between_two_defaults(self):
        result = self.defaults([row("b", "Docs"), row("Docs", "Other")])
        self.assertEqual(result, {"Docs": "/home/u/Tresorit/Other", "b": "/home/u/Tresorit/Docs"})
        result = self.defaults([row("a", "Docs (x)"), row("x", "Docs"), row("y", "Docs")])
        self.assertEqual(
            result,
            {"a": "/home/u/Tresorit/Docs (x)", "x": "/home/u/Tresorit/Docs (x) 2", "y": "/home/u/Tresorit/Docs (y)"},
        )

    def test_folders_at_or_above_root_dont_block_every_name(self):
        result = self.defaults([row("a", "Docs")], synced={"b": "/home/u/Tresorit", "c": "/home/u"})
        self.assertEqual(result, {"a": "/home/u/Tresorit/Docs"})

    def test_unusable_stored_paths_are_ignored(self):
        result = self.defaults([row("a", "Docs")], synced={"b": "relative/Docs", "c": "", "d": "/x\0"})
        self.assertEqual(result, {"a": "/home/u/Tresorit/Docs"})

    def test_deterministic_for_any_input_order(self):
        rows = [row(f"id{n}", "Same" if n % 2 else f"Name{n % 3}") for n in range(12)]
        synced = {"id3": "/home/u/Tresorit/Name0", "zz": "/home/u/Tresorit/Name1 2"}
        expected = self.defaults(rows, synced=synced)
        generator = random.Random(4)
        for _ in range(20):
            shuffled = rows[:]
            generator.shuffle(shuffled)
            self.assertEqual(self.defaults(shuffled, synced=dict(reversed(synced.items()))), expected)
        self.assertEqual(len(set(expected.values())), len(expected))

    def test_root_must_be_absolute(self):
        for root in ("", "Tresorit", "~/Tresorit"):
            with self.assertRaises(ValueError):
                default_paths([row("a")], root)

    def test_root_is_resolved(self):
        with tempfile.TemporaryDirectory() as tmp:
            real = Path(tmp).resolve() / "real"
            real.mkdir()
            link = Path(tmp) / "link"
            link.symlink_to(real)
            self.assertEqual(default_paths([row("a")], link), {"a": str(real / "a")})


class UsesDefaultTests(unittest.TestCase):
    def test_equal_paths(self):
        self.assertTrue(uses_default("/home/u/Tresorit/Docs", "/home/u/Tresorit/Docs"))
        self.assertTrue(uses_default("/home/u/Tresorit/Docs/", "/home/u/Tresorit/./Docs"))

    def test_different_or_missing_paths(self):
        self.assertFalse(uses_default("/home/u/Tresorit/Docs", "/home/u/Tresorit/Docs 2"))
        self.assertFalse(uses_default("", "/home/u/Tresorit/Docs"))
        self.assertFalse(uses_default(None, None))
        self.assertFalse(uses_default("Docs", "Docs"))

    def test_symlinked_path_matches(self):
        with tempfile.TemporaryDirectory() as tmp:
            real = Path(tmp) / "Tresorit" / "Docs"
            real.mkdir(parents=True)
            link = Path(tmp) / "link"
            link.symlink_to(Path(tmp) / "Tresorit")
            self.assertTrue(uses_default(link / "Docs", real))


class PrepareCase(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self.base = Path(self._tmp.name).resolve()
        if self.base.is_relative_to("/tmp"):
            system = tuple(entry for entry in paths.SYSTEM_DIRS if entry != "/tmp")
            patcher = mock.patch.object(paths, "SYSTEM_DIRS", system)
            patcher.start()
            self.addCleanup(patcher.stop)
        self.home = self.base / "home" / "u"
        self.home.mkdir(parents=True)
        self.root = self.home / "Tresorit"

    def tearDown(self) -> None:
        for directory, _dirs, _files in os.walk(self.base):
            os.chmod(directory, 0o700)
        self._tmp.cleanup()

    def prepare(self, path, root=None, **kwargs):
        kwargs.setdefault("drive_mount_path", str(self.home / "TresoritDrive"))
        return prepare_default_folder(path, root or self.root, home=self.home, **kwargs)

    def mode(self, path: Path) -> int:
        return stat.S_IMODE(os.lstat(path).st_mode)


class PrepareDefaultFolderTests(PrepareCase):
    def test_creates_root_and_folder_with_0700(self):
        old_umask = os.umask(0o022)
        self.addCleanup(os.umask, old_umask)
        result = self.prepare(self.root / "Docs")
        self.assertEqual(result, self.root / "Docs")
        self.assertTrue(result.is_dir())
        self.assertEqual(self.mode(self.root), 0o700)
        self.assertEqual(self.mode(result), 0o700)

    def test_mode_is_0700_even_with_a_strict_umask(self):
        old_umask = os.umask(0o777)
        self.addCleanup(os.umask, old_umask)
        result = self.prepare(self.root / "Docs")
        os.umask(old_umask)
        self.assertEqual(self.mode(self.root), 0o700)
        self.assertEqual(self.mode(result), 0o700)

    def test_existing_folders_are_reused_unchanged(self):
        (self.root / "Docs").mkdir(parents=True)
        os.chmod(self.root, 0o755)
        (self.root / "Docs" / "file.txt").write_text("keep")
        result = self.prepare(self.root / "Docs", target_id="a")
        self.assertEqual(result, self.root / "Docs")
        self.assertEqual(self.mode(self.root), 0o755)
        self.assertEqual((result / "file.txt").read_text(), "keep")

    def test_symlinked_root_is_followed_once_validated(self):
        real = self.home / "data" / "Tresorit"
        real.mkdir(parents=True)
        self.root.symlink_to(real)
        result = self.prepare(self.root / "Docs")
        self.assertEqual(result, real / "Docs")
        self.assertTrue(result.is_dir())

    def test_refuses_folder_outside_root(self):
        for path in (self.home / "Elsewhere", self.home / "Tresorit2" / "Docs", self.root):
            with self.assertRaises(PathPolicyError) as caught:
                self.prepare(path)
            self.assertNotIsInstance(caught.exception, SyncRootError)
            self.assertFalse(path.exists(), path)
        self.assertFalse(self.root.exists())

    def test_refuses_nested_folder_and_dotdot(self):
        for path in (self.root / "a" / "b", self.root / ".." / "Escape", self.root / "a" / ".." / "b"):
            with self.assertRaises(PathPolicyError):
                self.prepare(path)
        self.assertFalse(self.root.exists())
        self.assertFalse((self.home / "Escape").exists())

    def test_refuses_folder_overlapping_another_tresor(self):
        with self.assertRaises(PathPolicyError) as caught:
            self.prepare(self.root / "Docs", synced_paths={"b": str(self.root / "Docs")}, target_id="a")
        self.assertEqual(caught.exception.code, "plugin.pathOverlapsSynced")
        self.assertFalse(self.root.exists())

    def test_own_remembered_folder_is_fine(self):
        result = self.prepare(self.root / "Docs", remembered_paths={"a": str(self.root / "Docs")}, target_id="a")
        self.assertTrue(result.is_dir())

    def test_folder_name_must_fit(self):
        with self.assertRaises(PathPolicyError):
            self.prepare(self.root / ("x" * 300))
        self.assertFalse(self.root.exists())

    def test_symlink_folder_is_not_followed(self):
        self.root.mkdir()
        outside = self.home / "outside"
        (self.root / "Docs").symlink_to(outside)  # dangling
        with self.assertRaises(PathPolicyError):
            self.prepare(self.root / "Docs")
        self.assertFalse(outside.exists())

    def test_symlink_swapped_in_after_validation_is_refused(self):
        outside = self.home / "outside"
        outside.mkdir()
        original = os.mkdir

        def racing_mkdir(name, mode=0o777, *, dir_fd=None):
            if name == "Docs":
                os.symlink(outside, "Docs", dir_fd=dir_fd)
                raise FileExistsError(name)
            return original(name, mode, dir_fd=dir_fd)

        with mock.patch("tresorit_helper.locations.os.mkdir", side_effect=racing_mkdir):
            with self.assertRaises(PathPolicyError) as caught:
                self.prepare(self.root / "Docs")
        self.assertEqual(caught.exception.code, "plugin.pathInvalid")
        self.assertEqual(list(outside.iterdir()), [])
        self.assertTrue((self.root / "Docs").is_symlink(), "the planted link is left alone")

    def test_failed_revalidation_removes_created_folders(self):
        real_validate = paths.validate_sync_folder
        calls = []

        def flaky(*args, **kwargs):
            calls.append(kwargs["must_exist"])
            if kwargs["must_exist"]:
                raise PathPolicyError("plugin.pathOverlapsSynced", "x")
            return real_validate(*args, **kwargs)

        with mock.patch("tresorit_helper.locations.validate_sync_folder", side_effect=flaky):
            with self.assertRaises(PathPolicyError):
                self.prepare(self.root / "Docs")
        self.assertEqual(calls, [False, True])
        self.assertFalse(self.root.exists())

    @unittest.skipIf(IS_ROOT, "root ignores permissions")
    def test_unwritable_root_is_a_root_problem(self):
        self.root.mkdir()
        os.chmod(self.root, 0o500)
        with self.assertRaises(SyncRootError) as caught:
            self.prepare(self.root / "Docs")
        self.assertEqual(caught.exception.reason, "plugin.pathNotWritable")
        self.assertFalse((self.root / "Docs").exists())

    def test_creation_failure_reports_and_rolls_back(self):
        with mock.patch("tresorit_helper.locations.os.open", side_effect=[os.open("/", os.O_RDONLY), PermissionError()]):
            with self.assertRaises(PathPolicyError) as caught:
                self.prepare(self.root / "Docs")
        self.assertEqual(caught.exception.code, "plugin.pathNotWritable")
        self.assertFalse(self.root.exists())


class PrepareRootFailureTests(PrepareCase):
    def assert_root_invalid(self, reason: str, root, **kwargs) -> None:
        before = sorted(str(path) for path in self.base.rglob("*"))
        with self.assertRaises(SyncRootError) as caught:
            self.prepare(Path(root) / "Docs", root=root, **kwargs)
        error = caught.exception
        self.assertIsInstance(error, PathPolicyError)
        self.assertEqual(error.code, "plugin.syncRootInvalid")
        self.assertEqual(error.message_key, "error.plugin.syncRootInvalid")
        self.assertTrue(error.message.endswith("."))
        self.assertEqual(error.reason, reason)
        self.assertEqual(error.reason_key, "error." + reason)
        self.assertEqual(sorted(str(path) for path in self.base.rglob("*")), before, "nothing created")

    def test_root_inside_drive(self):
        drive = self.home / "TresoritDrive"
        self.assert_root_invalid("plugin.pathInDrive", drive / "Tresorit", drive_mount_path=str(drive))

    def test_root_is_home(self):
        self.assert_root_invalid("plugin.pathRootOrHome", self.home)

    def test_root_inside_a_synced_folder(self):
        synced = self.home / "Work"
        synced.mkdir()
        self.assert_root_invalid("plugin.pathOverlapsSynced", synced / "Tresorit", synced_paths={"b": str(synced)})

    def test_root_holding_a_nested_custom_folder(self):
        self.assert_root_invalid(
            "plugin.pathOverlapsRemembered",
            self.root,
            remembered_paths={"b": str(self.root / "deep" / "Custom")},
        )

    def test_root_is_a_file(self):
        self.root.write_text("not a folder")
        self.assert_root_invalid("plugin.pathNotDirectory", self.root)

    def test_root_relative(self):
        self.assert_root_invalid("plugin.pathNotAbsolute", "Tresorit")

    def test_root_holding_default_folders_is_fine(self):
        result = self.prepare(self.root / "Docs", synced_paths={"b": str(self.root / "Photos")}, target_id="a")
        self.assertTrue(result.is_dir())


class ReviewR1NameTests(unittest.TestCase):
    """Fixes from the T16 r1 review."""

    root = "/home/u/Tresorit"

    # 1. Invisible format characters (Cf) become "-".
    def test_format_characters_become_dashes(self):
        for char in ("\u202e", "\u202a", "\u202d", "\u2066", "\u2067", "\u2068", "\u2069",
                     "\u200b", "\u200c", "\u200d", "\ufeff"):
            self.assertEqual(folder_name(f"a{char}b"), "a-b", hex(ord(char)))

    def test_rtl_override_cannot_disguise_an_extension(self):
        self.assertEqual(folder_name("invoice\u202efdp.exe"), "invoice-fdp.exe")

    def test_names_of_only_separators_and_spaces_get_the_default(self):
        for name in ("\u202e", "\u2066\u2069", "\u200b", "\ufeff", " \u200b \u200b ", "/", "/ /",
                     "\x00\x01", "\u2028", ". \u200b .", "\ufeff.\u202e"):
            self.assertEqual(folder_name(name), "Tresor", repr(name))

    def test_zwj_emoji_split_is_accepted(self):
        self.assertEqual(folder_name("\U0001F468\u200d\U0001F4BB"), "\U0001F468-\U0001F4BB")

    # 2. Dots and whitespace are stripped until nothing changes.
    def test_no_hidden_folders_from_dots_after_spaces(self):
        for name, expected in ((". . x", "x"), (".. ..x", "x"), (" . . . .hidden", "hidden"),
                               ("\t.\n.x", "-.x"), (". \u3000.x", "x")):
            result = folder_name(name)
            self.assertEqual(result, expected, repr(name))
            self.assertFalse(result.startswith("."), repr(name))

    # 3. NFC normalisation and look-alike duplicates.
    def test_names_are_nfc(self):
        self.assertEqual(folder_name("Cafe\u0301"), "Caf\u00e9")

    def test_nfc_and_nfd_names_are_duplicates(self):
        result = default_paths([row("a", "Caf\u00e9"), row("b", "Cafe\u0301")], self.root)
        self.assertEqual(result, {"a": "/home/u/Tresorit/Caf\u00e9 (a)", "b": "/home/u/Tresorit/Caf\u00e9 (b)"})

    def test_names_differing_in_case_are_duplicates(self):
        result = default_paths([row("a", "Foo"), row("b", "foo"), row("c", "FOO ")], self.root)
        self.assertEqual(
            result,
            {"a": "/home/u/Tresorit/Foo (a)", "b": "/home/u/Tresorit/foo (b)", "c": "/home/u/Tresorit/FOO (c)"},
        )

    def test_look_alike_existing_folder_collides(self):
        synced = {"other": "/home/u/Tresorit/foo", "nfd": "/home/u/Tresorit/Cafe\u0301"}
        result = default_paths([row("a", "Foo"), row("b", "Caf\u00e9")], self.root, synced)
        self.assertEqual(result, {"a": "/home/u/Tresorit/Foo 2", "b": "/home/u/Tresorit/Caf\u00e9 2"})

    # 6. Suffixes are capped and the name never starts with a space.
    def test_long_ids_are_capped(self):
        identifier = "i" * 400
        result = default_paths([row(identifier, "Docs"), row("b", "Docs")], self.root)
        leaf = Path(result[identifier]).name
        self.assertLessEqual(len(leaf.encode("utf-8")), MAX_NAME_BYTES)
        self.assertTrue(leaf.startswith("Docs ("), leaf)

    def test_long_name_and_long_id_with_counter_fit(self):
        name, identifier = "\u00e9" * 300, "\U0001F600" * 100
        synced = {}
        for counter in ("", " 2", " 3"):
            result = default_paths([row(identifier, name), row("b", name)], self.root, synced)
            leaf = Path(result[identifier]).name
            self.assertLessEqual(len(leaf.encode("utf-8")), MAX_NAME_BYTES)
            self.assertTrue(leaf.endswith(")" + counter), leaf)
            synced[f"other{counter}"] = result[identifier]

    def test_empty_names_with_suffix_use_tresor(self):
        result = default_paths([row("a", "\u200b"), row("c", "")], self.root)
        self.assertEqual(result, {"a": "/home/u/Tresorit/Tresor", "c": "/home/u/Tresorit/c"})
        result = default_paths([row("a", "."), row("b", "."), row("..", ".")], self.root)
        for path in result.values():
            leaf = Path(path).name
            self.assertTrue(leaf.startswith("Tresor ("), leaf)
            self.assertFalse(leaf.startswith(" "), leaf)
        self.assertRegex(Path(result[".."]).name, r"^Tresor \([0-9a-f]{8}\)$")

    # 7. Trailing dots and spaces are always stripped (vfat).
    def test_trailing_dots_and_spaces_always_stripped(self):
        for name, expected in (("foo.", "foo"), ("foo. . ", "foo"), ("foo...", "foo"), ("v1.0", "v1.0")):
            self.assertEqual(folder_name(name), expected, repr(name))

    def test_trailing_dot_names_are_duplicates(self):
        result = default_paths([row("a", "foo"), row("b", "foo.")], self.root)
        self.assertEqual(result, {"a": "/home/u/Tresorit/foo (a)", "b": "/home/u/Tresorit/foo (b)"})


class ReviewR1CreationTests(PrepareCase):
    # 4. The umask is restored whatever happens.
    def test_umask_restored_on_success_and_failure(self):
        old = os.umask(0o022)
        self.addCleanup(os.umask, old)
        self.prepare(self.root / "Docs")
        self.assertEqual(os.umask(0o022), 0o022)
        with mock.patch("tresorit_helper.locations.os.mkdir", side_effect=OSError(errno.EIO, "io")):
            with self.assertRaises(PathPolicyError):
                self.prepare(self.root / "Other")
        self.assertEqual(os.umask(0o022), 0o022)

    def test_umask_untouched_when_opening_root_fails(self):
        old = os.umask(0o022)
        self.addCleanup(os.umask, old)
        with mock.patch("tresorit_helper.locations.os.open", side_effect=OSError(errno.EMFILE, "fds")):
            with self.assertRaises(PathPolicyError) as caught:
                locations._make_dirs(self.root / "Docs", "x")
        self.assertEqual(caught.exception.code, "plugin.pathInvalid")
        self.assertEqual(os.umask(0o022), 0o022)

    # 5. Rollback removes folders relative to a parent opened without following symlinks.
    def test_rollback_uses_dir_fd(self):
        real_rmdir = os.rmdir
        calls = []

        def spy(path, *, dir_fd=None):
            calls.append((path, dir_fd))
            return real_rmdir(path, dir_fd=dir_fd)

        with mock.patch("tresorit_helper.locations.validate_sync_folder",
                        side_effect=[self.root / "Docs", PathPolicyError("plugin.pathInvalid", "x")]):
            with mock.patch("tresorit_helper.locations.os.rmdir", side_effect=spy):
                with self.assertRaises(PathPolicyError):
                    self.prepare(self.root / "Docs")
        self.assertEqual([name for name, _ in calls], ["Docs", "Tresorit"])
        self.assertTrue(all(fd is not None for _, fd in calls))
        self.assertFalse(self.root.exists())

    def test_rollback_does_not_follow_a_swapped_parent(self):
        created = locations._make_dirs(self.root / "Docs", "x")
        decoy = self.home / "decoy"
        (decoy / "Docs").mkdir(parents=True)
        os.rmdir(self.root / "Docs")
        os.rmdir(self.root)
        self.root.symlink_to(decoy)
        locations._remove(created)
        self.assertTrue((decoy / "Docs").is_dir(), "folder behind the symlink is left alone")


if __name__ == "__main__":
    unittest.main()
