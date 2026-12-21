"""Tests for tresorit_helper/state.py (state file v3, contracts §8)."""

from __future__ import annotations

import json
import os
import stat
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock

from tresorit_helper import state
from tresorit_helper.state import StateStore, StateUnavailable, account_key

REPO = Path(__file__).resolve().parents[2]
ACCOUNT = "user@example.com"
OTHER = "other@example.com"


def mode(path: Path) -> int:
    return stat.S_IMODE(os.lstat(path).st_mode)


class StateTestCase(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        patcher = mock.patch.dict(
            os.environ,
            {"XDG_STATE_HOME": str(self.root / "state"), "HOME": str(self.root / "home")},
        )
        patcher.start()
        self.addCleanup(patcher.stop)
        self.dir = self.root / "state" / "omarchy" / "mspori.tresorit"
        self.file = self.dir / "state.json"
        self.legacy_dir = self.root / "state" / "omarchy" / "michaelspori.tresorit"

    def read(self) -> dict:
        return json.loads(self.file.read_text(encoding="utf-8"))

    def write_old(self, directory: Path, data: object, lock: bool = True) -> Path:
        directory.mkdir(parents=True, exist_ok=True)
        path = directory / "sync-paths.json"
        path.write_text(json.dumps(data), encoding="utf-8")
        if lock:
            (directory / "sync-paths.lock").write_text("", encoding="utf-8")
        return path


class PathsTests(StateTestCase):
    def test_paths_follow_xdg_state_home_at_call_time(self) -> None:
        self.assertEqual(state.state_file(), self.file)
        self.assertEqual(state.lock_file(), self.dir / "state.lock")
        with mock.patch.dict(os.environ, {"XDG_STATE_HOME": str(self.root / "elsewhere")}):
            self.assertEqual(
                state.state_file(),
                self.root / "elsewhere" / "omarchy" / "mspori.tresorit" / "state.json",
            )

    def test_unset_or_relative_xdg_state_home_falls_back_to_home(self) -> None:
        expected = self.root / "home" / ".local" / "state" / "omarchy" / "mspori.tresorit"
        for value in ("", "relative/state"):
            with mock.patch.dict(os.environ, {"XDG_STATE_HOME": value}):
                self.assertEqual(state.state_dir(), expected)

    def test_account_key_matches_v1(self) -> None:
        import hashlib

        expected = hashlib.sha256(b"user@example.com").hexdigest()
        self.assertEqual(account_key("  User@Example.COM \n"), expected)


class PermissionTests(StateTestCase):
    def test_dir_lock_and_file_are_private(self) -> None:
        with StateStore() as store:
            store.set_sync_path(ACCOUNT, "t1", "/home/u/Tresorit/Documents")
            self.assertTrue(store.save())
        self.assertEqual(mode(self.dir), 0o700)
        self.assertEqual(mode(self.dir / "state.lock"), 0o600)
        self.assertEqual(mode(self.file), 0o600)

    def test_existing_dir_mode_is_left_alone_but_lock_is_tightened(self) -> None:
        self.dir.mkdir(parents=True)
        os.chmod(self.dir, 0o750)
        lock = self.dir / "state.lock"
        lock.write_text("")
        os.chmod(lock, 0o644)
        with StateStore():
            pass
        self.assertEqual(mode(self.dir), 0o750)
        self.assertEqual(mode(lock), 0o600)

    def test_read_only_existing_dir_is_not_made_writable(self) -> None:
        self.dir.mkdir(parents=True)
        (self.dir / "state.lock").write_text("")
        os.chmod(self.dir / "state.lock", 0o600)
        os.chmod(self.dir, 0o500)
        self.addCleanup(os.chmod, self.dir, 0o700)
        with StateStore() as store:
            store.set_sync_path(ACCOUNT, "t1", "/home/u/a")
            if os.geteuid() != 0:
                with self.assertRaises(StateUnavailable) as caught:
                    store.save()
                self.assertEqual(caught.exception.code, "plugin.stateWriteFailed")
        self.assertEqual(mode(self.dir), 0o500)

    def test_new_dir_is_0700_despite_umask(self) -> None:
        old = os.umask(0o022)
        try:
            with StateStore():
                pass
        finally:
            os.umask(old)
        self.assertEqual(mode(self.dir), 0o700)

    def test_uncreatable_dir_raises_state_unavailable(self) -> None:
        blocker = self.root / "state"
        blocker.write_text("not a dir")
        with self.assertRaises(StateUnavailable) as caught:
            with StateStore():
                pass
        self.assertEqual(caught.exception.code, "plugin.stateUnavailable")
        self.assertIsInstance(caught.exception.error, OSError)


class WriteTests(StateTestCase):
    def test_round_trip_shape(self) -> None:
        with StateStore() as store:
            store.set_sync_path(ACCOUNT, "t1", "/home/u/Tresorit/Documents")
            store.set_tresor_cache(
                ACCOUNT,
                [{"id": "t1", "name": "Documents", "rawName": "Documents",
                  "syncPath": "/home/u/Tresorit/Documents", "status": "synced"}],
            )
            store.save()
        data = self.read()
        self.assertEqual(data["version"], 3)
        bucket = data["accounts"][account_key(ACCOUNT)]
        self.assertEqual(bucket["syncPaths"], {"t1": "/home/u/Tresorit/Documents"})
        self.assertEqual(
            bucket["tresorCache"]["rows"],
            [{"id": "t1", "name": "Documents", "rawName": "Documents",
              "syncPath": "/home/u/Tresorit/Documents"}],
        )
        self.assertRegex(bucket["tresorCache"]["savedAt"], r"^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$")
        with StateStore() as store:
            self.assertEqual(store.sync_paths(ACCOUNT), {"t1": "/home/u/Tresorit/Documents"})
            self.assertEqual(store.tresor_cache(ACCOUNT)["rows"][0]["name"], "Documents")

    def test_atomic_write_leaves_no_temp_files(self) -> None:
        for index in range(3):
            with StateStore() as store:
                store.set_sync_path(ACCOUNT, f"t{index}", f"/home/u/{index}")
                store.save()
        self.assertEqual(sorted(p.name for p in self.dir.iterdir()), ["state.json", "state.lock"])

    def test_failed_write_leaves_no_temp_file_and_keeps_old_state(self) -> None:
        with StateStore() as store:
            store.set_sync_path(ACCOUNT, "t1", "/home/u/a")
            store.save()
        before = self.file.read_text()
        with mock.patch.object(state.os, "replace", side_effect=OSError(28, "No space left")):
            with StateStore() as store:
                store.set_sync_path(ACCOUNT, "t2", "/home/u/b")
                with self.assertRaises(StateUnavailable) as caught:
                    store.save()
        self.assertEqual(caught.exception.code, "plugin.stateWriteFailed")
        self.assertEqual(caught.exception.error.errno, 28)
        self.assertEqual(self.file.read_text(), before)
        self.assertEqual(sorted(p.name for p in self.dir.iterdir()), ["state.json", "state.lock"])

    def test_no_write_when_unchanged(self) -> None:
        with StateStore() as store:
            self.assertFalse(store.save())  # empty state, no file yet
        self.assertFalse(self.file.exists())
        with StateStore() as store:
            store.set_sync_path(ACCOUNT, "t1", "/home/u/a")
            store.set_tresor_cache(ACCOUNT, [{"id": "t1", "name": "A"}])
            self.assertTrue(store.save())
        stamp = os.stat(self.file).st_mtime_ns
        inode = os.stat(self.file).st_ino
        with StateStore() as store:
            store.set_sync_path(ACCOUNT, "t1", "/home/u/a")
            store.set_tresor_cache(ACCOUNT, [{"id": "t1", "name": "A"}])
            store.replace_sync_paths(ACCOUNT, {"t1": "/home/u/a"})
            self.assertFalse(store.changed)
            self.assertFalse(store.save())
        self.assertEqual(os.stat(self.file).st_mtime_ns, stamp)
        self.assertEqual(os.stat(self.file).st_ino, inode)

    def test_unsyncable_key_of_an_older_build_is_ignored_and_dropped(self) -> None:
        # A v2 preview build remembered refused tresors under this key.
        self.dir.mkdir(parents=True)
        data = {"version": 3, "accounts": {
            account_key(ACCOUNT): {"syncPaths": {"t1": "/home/u/a"}, "unsyncable": {"t2": 1766150000}},
            account_key(OTHER): {"unsyncable": {"t3": 1766150000}},
        }}
        self.file.write_text(json.dumps(data), encoding="utf-8")
        with StateStore() as store:
            self.assertEqual(store.sync_paths(ACCOUNT), {"t1": "/home/u/a"})
            store.set_sync_path(ACCOUNT, "t2", "/home/u/b")
            self.assertTrue(store.save())
        self.assertEqual(
            self.read()["accounts"],
            {account_key(ACCOUNT): {"syncPaths": {"t1": "/home/u/a", "t2": "/home/u/b"}}},
        )
        self.assertEqual(sorted(p.name for p in self.dir.iterdir()), ["state.json", "state.lock"])

    def test_save_twice_writes_once(self) -> None:
        with StateStore() as store:
            store.set_sync_path(ACCOUNT, "t1", "/home/u/a")
            self.assertTrue(store.save())
            self.assertFalse(store.save())


class AccountTests(StateTestCase):
    def test_accounts_are_scoped(self) -> None:
        with StateStore() as store:
            store.set_sync_path(ACCOUNT, "t1", "/home/u/a")
            store.set_sync_path(OTHER, "t1", "/home/u/b")
            store.set_tresor_cache(OTHER, [{"id": "t1", "name": "B"}])
            store.save()
        with StateStore() as store:
            self.assertEqual(store.sync_paths(" USER@example.com"), {"t1": "/home/u/a"})
            self.assertEqual(store.sync_paths(OTHER), {"t1": "/home/u/b"})
            self.assertIsNone(store.tresor_cache(ACCOUNT))
            self.assertEqual(store.sync_paths("nobody@example.com"), {})
        self.assertEqual(
            set(self.read()["accounts"]), {account_key(ACCOUNT), account_key(OTHER)}
        )

    def test_remove_and_replace(self) -> None:
        with StateStore() as store:
            store.set_sync_path(ACCOUNT, "t1", "/home/u/a")
            store.set_sync_path(ACCOUNT, "t2", "/home/u/b")
            store.remove_sync_path(ACCOUNT, "t1")
            store.remove_sync_path(ACCOUNT, "missing")
            self.assertEqual(store.sync_paths(ACCOUNT), {"t2": "/home/u/b"})
            store.replace_sync_paths(ACCOUNT, {"t3": "/home/u/c", "t4": "relative", "t5": 7})
            self.assertEqual(store.sync_paths(ACCOUNT), {"t3": "/home/u/c"})
            store.replace_sync_paths(ACCOUNT, {})
            self.assertFalse(store.save())  # net change from an empty file: none
        self.assertFalse(self.file.exists())

    def test_returned_values_are_copies(self) -> None:
        with StateStore() as store:
            store.set_sync_path(ACCOUNT, "t1", "/home/u/a")
            store.set_tresor_cache(ACCOUNT, [{"id": "t1", "name": "A"}])
            store.sync_paths(ACCOUNT)["t9"] = "/x"
            store.tresor_cache(ACCOUNT)["rows"][0]["name"] = "changed"
            self.assertEqual(store.sync_paths(ACCOUNT), {"t1": "/home/u/a"})
            self.assertEqual(store.tresor_cache(ACCOUNT)["rows"][0]["name"], "A")

    def test_relative_paths_rejected_and_filtered(self) -> None:
        with StateStore() as store:
            with self.assertRaises(ValueError):
                store.set_sync_path(ACCOUNT, "t1", "relative/path")
            with self.assertRaises(ValueError):
                store.set_sync_path(ACCOUNT, "", "/home/u/a")
        self.dir.mkdir(parents=True, exist_ok=True)
        self.file.write_text(json.dumps({"version": 3, "accounts": {
            account_key(ACCOUNT): {"syncPaths": {"t1": "/home/u/a", "t2": "rel", "t3": None}}}}))
        with StateStore() as store:
            self.assertEqual(store.sync_paths(ACCOUNT), {"t1": "/home/u/a"})

    def test_cache_saved_at_moves_only_when_rows_change(self) -> None:
        with StateStore() as store:
            store.set_tresor_cache(ACCOUNT, [{"id": "t1", "name": "A"}])
            store.save()
        first = self.read()["accounts"][account_key(ACCOUNT)]["tresorCache"]
        with StateStore() as store, mock.patch.object(state, "utc_now", return_value="2099-01-01T00:00:00Z"):
            store.set_tresor_cache(ACCOUNT, [{"id": "t1", "name": "A"}])
            self.assertFalse(store.save())
            store.set_tresor_cache(ACCOUNT, [{"id": "t1", "name": "B"}, "junk", {"name": "no id"}])
            self.assertTrue(store.save())
        second = self.read()["accounts"][account_key(ACCOUNT)]["tresorCache"]
        self.assertNotEqual(first["savedAt"], "2099-01-01T00:00:00Z")
        self.assertEqual(second["savedAt"], "2099-01-01T00:00:00Z")
        self.assertEqual(
            second["rows"], [{"id": "t1", "name": "B", "rawName": "", "syncPath": ""}]
        )

    def test_use_outside_with_block_fails(self) -> None:
        store = StateStore()
        with self.assertRaises(RuntimeError):
            store.sync_paths(ACCOUNT)


class SafetyTests(StateTestCase):
    def test_symlinked_state_file_is_refused(self) -> None:
        self.dir.mkdir(parents=True)
        target = self.root / "target.json"
        target.write_text(json.dumps({"version": 3, "accounts": {}}))
        self.file.symlink_to(target)
        with self.assertRaises(StateUnavailable) as caught:
            with StateStore():
                pass
        self.assertEqual(caught.exception.code, "plugin.stateUnavailable")
        self.assertTrue(self.file.is_symlink())
        self.assertEqual(json.loads(target.read_text()), {"version": 3, "accounts": {}})

    def test_symlinked_state_dir_is_refused(self) -> None:
        target = self.root / "real-dir"
        target.mkdir(mode=0o755)
        os.chmod(target, 0o755)
        self.dir.parent.mkdir(parents=True)
        self.dir.symlink_to(target)
        with self.assertRaises(StateUnavailable) as caught:
            with StateStore():
                pass
        self.assertEqual(caught.exception.code, "plugin.stateUnavailable")
        self.assertEqual(mode(target), 0o755)  # not chmodded through the link
        self.assertEqual(list(target.iterdir()), [])  # no lock created in it

    def test_symlinked_lock_is_refused(self) -> None:
        self.dir.mkdir(parents=True)
        target = self.root / "elsewhere.lock"
        target.write_text("")
        (self.dir / "state.lock").symlink_to(target)
        with self.assertRaises(StateUnavailable):
            with StateStore():
                pass

    def test_directory_in_place_of_state_file_is_refused(self) -> None:
        self.file.mkdir(parents=True)
        with self.assertRaises(StateUnavailable):
            with StateStore():
                pass

    def test_lock_is_released_after_a_refused_load(self) -> None:
        self.file.mkdir(parents=True)
        with self.assertRaises(StateUnavailable):
            with StateStore():
                pass
        self.file.rmdir()
        with StateStore() as store:  # would deadlock if the lock were held
            store.set_sync_path(ACCOUNT, "t1", "/home/u/a")
            store.save()

    def check_preserved(self, content: str) -> None:
        self.dir.mkdir(parents=True)
        self.file.write_text(content, encoding="utf-8")
        with StateStore() as store:
            self.assertEqual(store.sync_paths(ACCOUNT), {})
            self.assertFalse(store.save())  # nothing changed: corrupt file untouched
        self.assertEqual(self.file.read_text(encoding="utf-8"), content)
        with StateStore() as store:
            store.set_sync_path(ACCOUNT, "t1", "/home/u/a")
            self.assertTrue(store.save())
        kept = sorted(self.dir.glob("state.json.corrupt-*"))
        self.assertEqual(len(kept), 1)
        self.assertEqual(kept[0].read_text(encoding="utf-8"), content)
        self.assertEqual(self.read()["version"], 3)
        with StateStore() as store:
            self.assertEqual(store.sync_paths(ACCOUNT), {"t1": "/home/u/a"})

    def test_corrupt_json_is_preserved(self) -> None:
        self.check_preserved("{not json")

    def test_huge_number_counts_as_corrupt(self) -> None:
        # int() refuses > 4300 digits with ValueError (not JSONDecodeError).
        self.check_preserved('{"version": ' + "9" * 5000 + ', "accounts": {}}')

    def test_deep_nesting_counts_as_corrupt(self) -> None:
        self.check_preserved("[" * 200000 + "]" * 200000)

    def test_future_version_is_preserved(self) -> None:
        self.check_preserved(json.dumps({"version": 4, "accounts": {}}))

    def test_wrong_shape_is_preserved(self) -> None:
        self.check_preserved(json.dumps(["version", 3]))

    def test_corrupt_backups_do_not_collide(self) -> None:
        with mock.patch.object(state, "datetime") as fake_datetime:
            fake_datetime.now.return_value.strftime.return_value = "20261219T000000Z"
            for index in range(2):
                self.dir.mkdir(parents=True, exist_ok=True)
                self.file.write_text(f"broken {index}")
                with StateStore() as store:
                    store.set_sync_path(ACCOUNT, f"t{index}", "/home/u/a")
                    store.save()
        names = sorted(p.name for p in self.dir.glob("state.json.corrupt-*"))
        self.assertEqual(
            names, ["state.json.corrupt-20261219T000000Z", "state.json.corrupt-20261219T000000Z-1"]
        )


class MigrationTests(StateTestCase):
    # Shapes v1.0.0's helper wrote (its migrate_state and tests).
    def v1(self) -> dict:
        return {"version": 1, "accounts": {
            account_key(ACCOUNT): {"folder-id": "/sync", "bad": "relative"},
            account_key(OTHER): {"other-id": "/home/u/other"},
        }}

    def v2(self, paths: dict | None = None) -> dict:
        return {"version": 2, "accounts": {
            account_key(ACCOUNT): {
                "syncPaths": {"folder-id": "/sync"} if paths is None else paths,
                "activeFiles": {"abc": {"fileName": "keep.txt", "status": "downloading"}},
                "completedFiles": [{"fileName": "keep.txt"}],
            },
            account_key(OTHER): {"syncPaths": {}, "activeFiles": {}, "completedFiles": []},
        }}

    @staticmethod
    def backups(directory: Path) -> list[Path]:
        return sorted(directory.glob("sync-paths.json.migrated-*"))

    def assert_retired(self, directory: Path, original: str, count: int = 1) -> None:
        self.assertFalse((directory / "sync-paths.json").exists())
        self.assertFalse((directory / "sync-paths.lock").exists())
        backups = self.backups(directory)
        self.assertEqual(len(backups), count)
        self.assertIn(original, [path.read_text() for path in backups])

    def save_v3(self, paths: dict) -> None:
        with StateStore() as store:
            store.replace_sync_paths(ACCOUNT, paths)
            store.save()

    # plain migrations

    def test_v1_migration(self) -> None:
        old = self.write_old(self.dir, self.v1())
        original = old.read_text()
        with StateStore() as store:
            self.assertEqual(store.sync_paths(ACCOUNT), {"folder-id": "/sync"})
            self.assertEqual(store.sync_paths(OTHER), {"other-id": "/home/u/other"})
            self.assertEqual(store.warnings, [])
        data = self.read()
        self.assertEqual(data["version"], 3)
        self.assertEqual(data["accounts"][account_key(ACCOUNT)], {"syncPaths": {"folder-id": "/sync"}})
        self.assert_retired(self.dir, original)
        self.assertEqual(mode(self.file), 0o600)

    def test_v2_migration_drops_file_history(self) -> None:
        old = self.write_old(self.dir, self.v2())
        original = old.read_text()
        with StateStore() as store:
            self.assertEqual(store.sync_paths(ACCOUNT), {"folder-id": "/sync"})
        data = self.read()
        self.assertEqual(
            data, {"version": 3, "accounts": {account_key(ACCOUNT): {"syncPaths": {"folder-id": "/sync"}}}}
        )
        self.assertNotIn("activeFiles", json.dumps(data))
        self.assertNotIn("completedFiles", json.dumps(data))
        self.assert_retired(self.dir, original)

    def test_empty_v2_still_writes_v3_before_retiring(self) -> None:
        old = self.write_old(self.dir, {"version": 2, "accounts": {}})
        original = old.read_text()
        with StateStore():
            pass
        self.assertEqual(self.read(), {"version": 3, "accounts": {}})
        self.assert_retired(self.dir, original)

    def test_legacy_dir_migration(self) -> None:
        old = self.write_old(self.legacy_dir, self.v2())
        original = old.read_text()
        (self.legacy_dir / "unrelated.txt").write_text("keep")
        with StateStore() as store:
            self.assertEqual(store.sync_paths(ACCOUNT), {"folder-id": "/sync"})
        self.assertEqual(self.read()["accounts"][account_key(ACCOUNT)]["syncPaths"], {"folder-id": "/sync"})
        self.assert_retired(self.legacy_dir, original)
        self.assertEqual((self.legacy_dir / "unrelated.txt").read_text(), "keep")

    def test_both_dirs_are_merged_and_retired(self) -> None:
        current = self.write_old(self.dir, {"version": 1, "accounts": {account_key(ACCOUNT): {"new": "/new", "t": "/cur"}}})
        legacy = self.write_old(self.legacy_dir, {"version": 1, "accounts": {account_key(ACCOUNT): {"old": "/old", "t": "/leg"}}})
        current_text, legacy_text = current.read_text(), legacy.read_text()
        with StateStore() as store:
            # This plugin's dir is merged first, so it wins over the legacy one.
            self.assertEqual(store.sync_paths(ACCOUNT), {"new": "/new", "old": "/old", "t": "/cur"})
            [warning] = store.warnings
        self.assertEqual((warning["tresorId"], warning["keptPath"], warning["ignoredPath"]), ("t", "/cur", "/leg"))
        self.assertEqual(Path(warning["source"]), self.backups(self.legacy_dir)[0])
        self.assert_retired(self.dir, current_text)
        self.assert_retired(self.legacy_dir, legacy_text)

    def test_broken_current_file_falls_back_to_legacy(self) -> None:
        for content in ("{trunc", json.dumps({"version": 9, "accounts": {}}), "[" * 100000):
            with self.subTest(content=content[:20]):
                self.dir.mkdir(parents=True, exist_ok=True)
                current = self.dir / "sync-paths.json"
                current.write_text(content)
                (self.dir / "sync-paths.lock").write_text("")
                self.write_old(self.legacy_dir, self.v2())
                with StateStore() as store:
                    self.assertEqual(store.sync_paths(ACCOUNT), {"folder-id": "/sync"})
                self.assertEqual(current.read_text(), content)  # broken file left alone
                self.assertTrue((self.dir / "sync-paths.lock").exists())
                self.assertFalse((self.legacy_dir / "sync-paths.json").exists())
                for path in (current, self.file, *self.backups(self.legacy_dir)):
                    path.unlink()

    def test_legacy_paths_are_not_reimported_after_state_is_lost(self) -> None:
        self.write_old(self.legacy_dir, self.v2())
        with StateStore() as store:
            store.remove_sync_path(ACCOUNT, "folder-id")
            store.save()
        self.file.unlink()
        with StateStore() as store:
            self.assertEqual(store.sync_paths(ACCOUNT), {})

    # the rule: never retire an old file whose entries aren't in v3

    def test_corrupt_state_json_imports_old_file(self) -> None:
        """Round-2 repro: the only copy of /P1 must survive both opens."""
        contents = (
            "{trunc",
            json.dumps({"version": 4, "accounts": {}}),
            json.dumps(["not", "v3"]),
            "9" * 5000,
        )
        for content in contents:
            with self.subTest(content=content[:20]):
                self.dir.mkdir(parents=True, exist_ok=True)
                self.file.write_text(content)
                old = self.write_old(self.dir, {"version": 1, "accounts": {account_key(ACCOUNT): {"t1": "/P1"}}})
                original = old.read_text()
                with StateStore() as store:  # open 1
                    self.assertEqual(store.sync_paths(ACCOUNT), {"t1": "/P1"})
                    store.set_sync_path(OTHER, "t9", "/home/u/z")
                    store.save()
                with StateStore() as store:  # open 2
                    self.assertEqual(store.sync_paths(ACCOUNT), {"t1": "/P1"})
                self.assertEqual(self.read()["accounts"][account_key(ACCOUNT)]["syncPaths"], {"t1": "/P1"})
                corrupt = list(self.dir.glob("state.json.corrupt-*"))
                self.assertEqual([p.read_text() for p in corrupt], [content])
                self.assert_retired(self.dir, original)
                for path in (self.file, *corrupt, *self.backups(self.dir)):
                    path.unlink()

    def test_corrupt_state_json_is_kept_even_without_a_save(self) -> None:
        self.dir.mkdir(parents=True)
        self.file.write_text("{trunc")
        self.write_old(self.dir, self.v1())
        with StateStore():
            pass  # the import itself writes v3, moving the bad file aside
        self.assertEqual([p.read_text() for p in self.dir.glob("state.json.corrupt-*")], ["{trunc"])
        self.assertEqual(self.read()["accounts"][account_key(ACCOUNT)]["syncPaths"], {"folder-id": "/sync"})

    def test_downgrade_entries_are_merged_and_conflicts_reported(self) -> None:
        self.save_v3({"T": "/OLD"})
        # A downgraded v1.0.0 plugin then writes its own file (v2 shape).
        old = self.write_old(self.dir, self.v2({"T": "/NEW", "U": "/U1"}))
        original = old.read_text()
        with StateStore() as store:
            self.assertEqual(store.sync_paths(ACCOUNT), {"T": "/OLD", "U": "/U1"})
            [warning] = store.warnings
        self.assertEqual(warning["code"], "state.syncPathConflict")
        self.assertEqual(warning["accountKey"], account_key(ACCOUNT))
        self.assertEqual((warning["tresorId"], warning["keptPath"], warning["ignoredPath"]), ("T", "/OLD", "/NEW"))
        self.assertEqual(self.read()["accounts"][account_key(ACCOUNT)]["syncPaths"], {"T": "/OLD", "U": "/U1"})
        self.assert_retired(self.dir, original)
        [backup] = self.backups(self.dir)
        self.assertEqual(Path(warning["source"]), backup)  # /NEW is still on disk
        self.assertIn("/NEW", backup.read_text())

    def test_downgrade_in_v1_shape_too(self) -> None:
        self.save_v3({"T": "/OLD"})
        self.write_old(self.dir, {"version": 1, "accounts": {account_key(ACCOUNT): {"T": "/NEW", "U": "/U1"}}})
        with StateStore() as store:
            self.assertEqual(store.sync_paths(ACCOUNT), {"T": "/OLD", "U": "/U1"})
            self.assertEqual([w["ignoredPath"] for w in store.warnings], ["/NEW"])

    def test_old_file_already_contained_is_retired_without_rewrite(self) -> None:
        self.save_v3({"folder-id": "/sync"})
        inode = os.stat(self.file).st_ino
        old = self.write_old(self.dir, self.v2())
        original = old.read_text()
        with StateStore() as store:
            self.assertEqual(store.warnings, [])
        self.assertEqual(os.stat(self.file).st_ino, inode)  # nothing new to write
        self.assert_retired(self.dir, original)

    def test_legacy_file_beside_v3_is_merged_then_retired(self) -> None:
        self.save_v3({"t1": "/home/u/a"})
        legacy = self.write_old(self.legacy_dir, self.v2())
        original = legacy.read_text()
        with StateStore() as store:
            self.assertEqual(store.sync_paths(ACCOUNT), {"t1": "/home/u/a", "folder-id": "/sync"})
        self.assertEqual(
            self.read()["accounts"][account_key(ACCOUNT)]["syncPaths"],
            {"t1": "/home/u/a", "folder-id": "/sync"},
        )
        self.assert_retired(self.legacy_dir, original)

    def test_backups_never_overwrite_each_other(self) -> None:
        with mock.patch.object(state, "datetime") as fake_datetime:
            fake_datetime.now.return_value.strftime.return_value = "20261219T000000Z"
            texts = []
            for index in range(3):
                old = self.write_old(self.dir, {"version": 1, "accounts": {account_key(ACCOUNT): {f"t{index}": f"/p{index}"}}})
                texts.append(old.read_text())
                with StateStore():
                    pass
        backups = self.backups(self.dir)
        self.assertEqual(
            [p.name for p in backups],
            [
                "sync-paths.json.migrated-20261219T000000Z",
                "sync-paths.json.migrated-20261219T000000Z-1",
                "sync-paths.json.migrated-20261219T000000Z-2",
            ],
        )
        self.assertEqual(sorted(p.read_text() for p in backups), sorted(texts))
        with StateStore() as store:
            self.assertEqual(store.sync_paths(ACCOUNT), {"t0": "/p0", "t1": "/p1", "t2": "/p2"})

    def test_existing_backup_name_is_not_overwritten(self) -> None:
        with mock.patch.object(state, "datetime") as fake_datetime:
            fake_datetime.now.return_value.strftime.return_value = "20261219T000000Z"
            self.dir.mkdir(parents=True)
            squatter = self.dir / "sync-paths.json.migrated-20261219T000000Z"
            squatter.write_text("someone else's")
            self.write_old(self.dir, self.v1())
            with StateStore():
                pass
        self.assertEqual(squatter.read_text(), "someone else's")
        self.assertTrue((self.dir / "sync-paths.json.migrated-20261219T000000Z-1").exists())

    def test_failed_rename_leaves_file_for_next_time(self) -> None:
        old = self.write_old(self.dir, self.v2())
        with mock.patch.object(state.os, "link", side_effect=OSError(1, "Operation not permitted")):
            with StateStore() as store:
                self.assertEqual(store.sync_paths(ACCOUNT), {"folder-id": "/sync"})
        self.assertTrue(old.exists())
        self.assertTrue((self.dir / "sync-paths.lock").exists())
        with StateStore():
            pass
        self.assertFalse(old.exists())
        self.assertEqual(len(self.backups(self.dir)), 1)

    def test_old_files_kept_until_successful_write(self) -> None:
        for setup in ("missing", "corrupt", "v3"):
            with self.subTest(state_json=setup):
                if setup == "v3":
                    self.save_v3({"t1": "/home/u/a"})
                elif setup == "corrupt":
                    self.dir.mkdir(parents=True, exist_ok=True)
                    self.file.write_text("{trunc")
                old = self.write_old(self.dir, self.v2())
                with mock.patch.object(state, "atomic_write", side_effect=OSError(13, "Permission denied")):
                    with self.assertRaises(StateUnavailable) as caught:
                        with StateStore():
                            pass
                self.assertEqual(caught.exception.code, "plugin.stateWriteFailed")
                self.assertTrue(old.exists())
                self.assertTrue((self.dir / "sync-paths.lock").exists())
                self.assertEqual(self.backups(self.dir), [])
                with StateStore() as store:  # retried on the next use
                    self.assertEqual(store.sync_paths(ACCOUNT)["folder-id"], "/sync")
                self.assertFalse(old.exists())
                for path in (self.file, *self.dir.glob("state.json.corrupt-*"), *self.backups(self.dir)):
                    path.unlink()

    # files that are left alone

    def test_unknown_old_file_beside_v3_is_left_alone(self) -> None:
        self.save_v3({"t1": "/home/u/a"})
        self.dir.joinpath("sync-paths.json").write_text('{"version": 9, "accounts": {}}')
        with StateStore():
            pass
        self.assertTrue(self.dir.joinpath("sync-paths.json").exists())

    def test_unknown_version_starts_empty_and_leaves_old_file(self) -> None:
        for content in (json.dumps({"version": 7, "accounts": {}}), "{broken"):
            with self.subTest(content=content):
                self.dir.mkdir(parents=True, exist_ok=True)
                old = self.dir / "sync-paths.json"
                old.write_text(content)
                (self.dir / "sync-paths.lock").write_text("")
                with StateStore() as store:
                    self.assertEqual(store.sync_paths(ACCOUNT), {})
                self.assertEqual(old.read_text(), content)
                self.assertTrue((self.dir / "sync-paths.lock").exists())
                self.assertFalse(self.file.exists())
                old.unlink()

    def test_symlinked_old_file_is_not_migrated(self) -> None:
        self.dir.mkdir(parents=True)
        target = self.root / "v1.json"
        target.write_text(json.dumps(self.v1()))
        (self.dir / "sync-paths.json").symlink_to(target)
        with StateStore() as store:
            self.assertEqual(store.sync_paths(ACCOUNT), {})
        self.assertTrue((self.dir / "sync-paths.json").is_symlink())
        self.assertTrue(target.exists())

    def test_symlinked_legacy_dir_is_not_migrated(self) -> None:
        target = self.root / "real-legacy"
        self.write_old(target, self.v2())
        self.legacy_dir.parent.mkdir(parents=True, exist_ok=True)
        self.legacy_dir.symlink_to(target)
        with StateStore() as store:
            self.assertEqual(store.sync_paths(ACCOUNT), {})
        self.assertTrue((target / "sync-paths.json").exists())
        self.assertTrue((target / "sync-paths.lock").exists())
        self.assertEqual(self.backups(target), [])

    # shared readers

    def test_shared_reader_merges_in_memory_only(self) -> None:
        self.save_v3({"T": "/OLD"})
        old = self.write_old(self.dir, self.v2({"T": "/NEW", "U": "/U1"}))
        legacy = self.write_old(self.legacy_dir, self.v2())
        before = self.file.read_text()
        with StateStore(shared=True) as store:
            self.assertEqual(store.sync_paths(ACCOUNT), {"T": "/OLD", "U": "/U1", "folder-id": "/sync"})
            self.assertEqual(len(store.warnings), 1)
            with self.assertRaises(RuntimeError):
                store.save()
        self.assertTrue(old.exists())
        self.assertTrue(legacy.exists())
        self.assertEqual(self.file.read_text(), before)

    def test_shared_reader_falls_back_to_legacy_in_memory(self) -> None:
        self.dir.mkdir(parents=True)
        (self.dir / "sync-paths.json").write_text("{trunc")
        self.write_old(self.legacy_dir, self.v2())
        with StateStore(shared=True) as store:
            self.assertEqual(store.sync_paths(ACCOUNT), {"folder-id": "/sync"})
        self.assertTrue((self.legacy_dir / "sync-paths.json").exists())
        self.assertFalse(self.file.exists())


HOLDER = """
import fcntl, os, sys, time
descriptor = os.open(sys.argv[1], os.O_RDWR)
fcntl.flock(descriptor, int(sys.argv[2]))
print("held", flush=True)
seconds = float(sys.argv[3])
if seconds > 0:
    time.sleep(seconds)
else:
    sys.stdin.read()
"""


def hold_lock(operation: int, seconds: float = 0) -> subprocess.Popen:
    """Hold the state lock from another process until release() (or for seconds)."""
    holder = subprocess.Popen(
        [sys.executable, "-c", HOLDER, str(state.lock_file()), str(operation), str(seconds)],
        stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True,
    )
    assert holder.stdout.readline().strip() == "held"
    return holder


def release(holder: subprocess.Popen) -> None:
    try:
        holder.stdin.close()
    except OSError:
        pass
    holder.wait(10)
    holder.stdout.close()


WORKER = """
import sys
from tresorit_helper.state import StateStore
name, count = sys.argv[1], int(sys.argv[2])
for index in range(count):
    with StateStore() as store:
        paths = store.sync_paths("user@example.com")
        paths[f"{name}-{index}"] = f"/home/u/{name}/{index}"
        store.replace_sync_paths("user@example.com", paths)
        store.save()
"""


class ConcurrencyTests(StateTestCase):
    def test_concurrent_writers_do_not_lose_updates(self) -> None:
        count = 40
        env = dict(os.environ, PYTHONDONTWRITEBYTECODE="1")
        workers = [
            subprocess.Popen(
                [sys.executable, "-c", WORKER, name, str(count)], cwd=REPO, env=env,
                stderr=subprocess.PIPE, text=True,
            )
            for name in ("a", "b")
        ]
        for worker in workers:
            _, errors = worker.communicate(timeout=60)
            self.assertEqual(worker.returncode, 0, errors)
        with StateStore() as store:
            paths = store.sync_paths(ACCOUNT)
        self.assertEqual(len(paths), 2 * count)
        self.assertEqual(sorted(p.name for p in self.dir.iterdir()), ["state.json", "state.lock"])

    def test_shared_readers_wait_for_writer(self) -> None:
        import fcntl

        with StateStore() as store:
            store.set_sync_path(ACCOUNT, "t1", "/home/u/a")
            store.save()
            descriptor = os.open(state.lock_file(), os.O_RDWR)
            try:
                with self.assertRaises(BlockingIOError):
                    fcntl.flock(descriptor, fcntl.LOCK_SH | fcntl.LOCK_NB)
            finally:
                os.close(descriptor)
        held = hold_lock(fcntl.LOCK_SH)
        try:
            with StateStore(shared=True) as reader:  # shared with another process
                self.assertEqual(reader.sync_paths(ACCOUNT), {"t1": "/home/u/a"})
        finally:
            release(held)

    def test_lock_wait_times_out(self) -> None:
        import fcntl

        with StateStore():
            pass
        for operation, shared in ((fcntl.LOCK_EX, True), (fcntl.LOCK_EX, False), (fcntl.LOCK_SH, False)):
            with self.subTest(other=operation, shared=shared):
                held = hold_lock(operation)
                try:
                    with mock.patch.object(state, "LOCK_TIMEOUT_SECONDS", 0.3):
                        started = time.monotonic()
                        with self.assertRaises(StateUnavailable) as caught:
                            with StateStore(shared=shared):
                                pass
                        elapsed = time.monotonic() - started
                finally:
                    release(held)
                self.assertEqual(caught.exception.code, "plugin.stateUnavailable")
                self.assertGreaterEqual(elapsed, 0.3)
                self.assertLess(elapsed, 3)
        with StateStore() as store:  # usable again, guard was reset
            self.assertEqual(store.sync_paths(ACCOUNT), {})

    def test_waits_for_a_lock_released_in_time(self) -> None:
        import fcntl

        with StateStore():
            pass
        held = hold_lock(fcntl.LOCK_EX, seconds=0.3)
        started = time.monotonic()
        with StateStore() as store:
            store.set_sync_path(ACCOUNT, "t1", "/home/u/a")
            store.save()
        self.assertGreaterEqual(time.monotonic() - started, 0.2)
        release(held)

    def test_default_timeout_is_about_five_seconds(self) -> None:
        self.assertEqual(state.LOCK_TIMEOUT_SECONDS, 5.0)


class NestingTests(StateTestCase):
    def test_nested_stores_raise_instead_of_hanging(self) -> None:
        for outer, inner in ((True, False), (False, False), (True, True), (False, True)):
            with self.subTest(outer_shared=outer, inner_shared=inner):
                with StateStore(shared=outer):
                    with self.assertRaises(RuntimeError):
                        with StateStore(shared=inner):
                            pass
        with StateStore() as store:  # the guard is released afterwards
            store.set_sync_path(ACCOUNT, "t1", "/home/u/a")
            store.save()

    def test_shared_read_then_exclusive_write_in_sequence(self) -> None:
        with StateStore(shared=True) as reader:
            cache = reader.tresor_cache(ACCOUNT)
        self.assertIsNone(cache)
        with StateStore() as writer:
            writer.set_tresor_cache(ACCOUNT, [{"id": "t1", "name": "A"}])
            self.assertTrue(writer.save())

    def test_guard_is_released_when_open_fails(self) -> None:
        self.file.mkdir(parents=True)
        with self.assertRaises(StateUnavailable):
            with StateStore():
                pass
        self.file.rmdir()
        with StateStore():
            pass

    def test_other_threads_wait_rather_than_raise(self) -> None:
        import threading

        results: list[object] = []
        with StateStore():
            def worker() -> None:
                try:
                    with StateStore(shared=True) as store:
                        results.append(store.sync_paths(ACCOUNT))
                except BaseException as error:  # pragma: no cover - reported below
                    results.append(error)

            thread = threading.Thread(target=worker)
            thread.start()
            time.sleep(0.2)
            self.assertEqual(results, [])  # blocked on the lock, not raised
        thread.join(10)
        self.assertEqual(results, [{}])


class StaleTempTests(StateTestCase):
    def test_old_temp_files_are_removed_on_exclusive_open(self) -> None:
        with StateStore():
            pass
        old = self.dir / ".state.json.abc123.tmp"
        fresh = self.dir / ".state.json.def456.tmp"
        other = self.dir / ".other.old.tmp"
        for path in (old, fresh, other):
            path.write_text("{")
        past = time.time() - 120
        os.utime(old, (past, past))
        os.utime(other, (past, past))
        with StateStore(shared=True):
            pass
        self.assertTrue(old.exists())  # readers don't clean up
        with StateStore():
            pass
        self.assertFalse(old.exists())
        self.assertTrue(fresh.exists())
        self.assertTrue(other.exists())


if __name__ == "__main__":
    unittest.main()
