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
        self.dir = self.root / "state" / "omarchy" / "io.github.mspori.tresorit"
        self.file = self.dir / "state.json"
        self.old_dir = self.root / "state" / "omarchy" / "mspori.tresorit"
        self.legacy_dir = self.root / "state" / "omarchy" / "michaelspori.tresorit"

    def read(self) -> dict:
        return json.loads(self.file.read_text(encoding="utf-8"))

    def write_old(self, directory: Path, data: object, name: str = "sync-paths.json") -> Path:
        directory.mkdir(parents=True, exist_ok=True)
        path = directory / name
        path.write_text(data if isinstance(data, str) else json.dumps(data), encoding="utf-8")
        return path


class PathsTests(StateTestCase):
    def test_paths_follow_xdg_state_home_at_call_time(self) -> None:
        self.assertEqual(state.state_file(), self.file)
        self.assertEqual(state.lock_file(), self.dir / "state.lock")
        with mock.patch.dict(os.environ, {"XDG_STATE_HOME": str(self.root / "elsewhere")}):
            self.assertEqual(
                state.state_file(),
                self.root / "elsewhere" / "omarchy" / "io.github.mspori.tresorit" / "state.json",
            )

    def test_unset_or_relative_xdg_state_home_falls_back_to_home(self) -> None:
        expected = self.root / "home" / ".local" / "state" / "omarchy" / "io.github.mspori.tresorit"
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


def tree(directory: Path) -> dict[str, tuple]:
    """Every entry below ``directory``: mode, inode, mtime and content."""
    found = {}
    for path in sorted([directory, *directory.rglob("*")]):
        info = os.lstat(path)
        content = path.read_bytes() if stat.S_ISREG(info.st_mode) else None
        found[str(path)] = (info.st_mode, info.st_ino, info.st_mtime_ns, content)
    return found


class PluginIdTests(unittest.TestCase):
    def test_every_file_uses_the_manifest_id(self) -> None:
        manifest = json.loads((REPO / "manifest.json").read_text(encoding="utf-8"))["id"]
        self.assertEqual(state.PLUGIN_ID, manifest)
        for name, line in (
            ("Panel.qml", f'moduleName: "{manifest}"'),
            ("ui/NotificationRules.js", f'var PLUGIN_ID = "{manifest}"'),
            ("tools/dev-install.sh", f'plugin_id="{manifest}"'),
        ):
            self.assertTrue(line in (REPO / name).read_text(encoding="utf-8"), f"{name} lacks {line}")


class TakeoverTests(StateTestCase):
    """State stored under the plugin's earlier ids."""

    # Shapes v1.0.0's helper wrote (its migrate_state and tests).
    def v1(self, paths: dict | None = None) -> dict:
        return {"version": 1, "accounts": {
            account_key(ACCOUNT): {"folder-id": "/sync", "bad": "relative"} if paths is None else paths,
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

    def v3(self, paths: dict | None = None) -> dict:
        return {"version": 3, "accounts": {account_key(ACCOUNT): {
            "syncPaths": {"folder-id": "/sync"} if paths is None else paths,
        }}}

    def saved_paths(self) -> dict:
        return self.read()["accounts"][account_key(ACCOUNT)]["syncPaths"]

    def codes(self, store: StateStore) -> list[tuple[str, str]]:
        root = self.root / "state" / "omarchy"
        return [(w["code"], str(Path(w["source"]).relative_to(root))) for w in store.warnings]

    # what is taken over

    def test_v3_state_of_an_intermediate_build(self) -> None:
        """The real case: full v3 state, a key we dropped since, and v1 backups."""
        bucket = {
            "syncPaths": {"t1": "/home/u/Tresorit/Documents", "t2": "/home/u/Photos"},
            "tresorCache": {
                "rows": [{"id": "t1", "name": "Documents", "rawName": "Documents", "syncPath": "/home/u/Tresorit/Documents"}],
                "savedAt": "2026-12-20T10:00:00Z",
            },
            "syncedFiles": [{"tresorId": "t1", "path": "/home/u/Tresorit/Documents/a.txt",
                             "direction": "upload", "syncedTs": 1766150100}],
        }
        old = {"version": 3, "accounts": {account_key(ACCOUNT): {**bucket, "unsyncable": ["t3"]}}}
        self.write_old(self.old_dir, old, "state.json")
        self.write_old(self.old_dir, "", "state.lock")
        self.write_old(self.old_dir, self.v1({"stale": "/stale"}), "sync-paths.json.migrated-20261220T000000Z")
        self.write_old(self.old_dir, self.v2({"t1": "/older"}), "sync-paths.json.migrated-20261220T000000Z-1")
        before = tree(self.old_dir)
        with StateStore() as store:
            self.assertEqual(store.sync_paths(ACCOUNT), bucket["syncPaths"])
            self.assertEqual(store.tresor_cache(ACCOUNT), bucket["tresorCache"])
            self.assertEqual(store.synced_files(ACCOUNT), bucket["syncedFiles"])
            self.assertEqual(store.warnings, [])
        self.assertEqual(self.read(), {"version": 3, "accounts": {account_key(ACCOUNT): bucket}})
        self.assertEqual((mode(self.dir), mode(self.file)), (0o700, 0o600))
        self.assertEqual(sorted(p.name for p in self.dir.iterdir()), ["state.json", "state.lock"])
        self.assertEqual(tree(self.old_dir), before)

    def test_old_v3_goes_through_the_normal_checks(self) -> None:
        old = self.v3({"t1": "/home/u/a", "t2": "relative", "t3": 7})
        old["accounts"]["junk"] = "text"
        old["extra"] = True
        self.write_old(self.old_dir, old, "state.json")
        with StateStore():
            pass
        self.assertEqual(self.read(), self.v3({"t1": "/home/u/a"}))

    def test_v1_and_v2_files_in_either_folder(self) -> None:
        for shape in (self.v1(), self.v2()):
            for directory in (self.old_dir, self.legacy_dir):
                with self.subTest(version=shape["version"], directory=directory.name):
                    old = self.write_old(directory, shape)
                    self.write_old(directory, "", "sync-paths.lock")
                    before = tree(directory)
                    with StateStore() as store:
                        self.assertEqual(store.warnings, [])
                    self.assertEqual(self.read(), self.v3())  # no file history
                    self.assertEqual(tree(directory), before)
                    old.unlink()
                    self.file.unlink()

    def test_first_source_wins_and_others_add_what_is_missing(self) -> None:
        self.write_old(self.old_dir, self.v3({"t": "/v3", "a": "/a"}), "state.json")
        self.write_old(self.old_dir, {"version": 1, "accounts": {
            account_key(ACCOUNT): {"t": "/v1", "b": "/b"}, account_key(OTHER): {"o": "/o"}}})
        self.write_old(self.legacy_dir, self.v1({"b": "/legacy", "c": "/c"}))
        with StateStore() as store:
            self.assertEqual(store.sync_paths(ACCOUNT), {"t": "/v3", "a": "/a", "b": "/b", "c": "/c"})
            self.assertEqual(store.sync_paths(OTHER), {"o": "/o"})
            self.assertEqual(
                [(w["code"], w["tresorId"], w["keptPath"], w["ignoredPath"], w["source"]) for w in store.warnings],
                [("state.syncPathConflict", "t", "/v3", "/v1", str(self.old_dir / "sync-paths.json")),
                 ("state.syncPathConflict", "b", "/b", "/legacy", str(self.legacy_dir / "sync-paths.json"))],
            )

    def test_nothing_to_take_over_writes_nothing(self) -> None:
        self.write_old(self.old_dir, self.v1(), "sync-paths.json.migrated-20261220T000000Z")
        with StateStore() as store:
            self.assertEqual((store.sync_paths(ACCOUNT), store.warnings), ({}, []))
        self.assertFalse(self.file.exists())

    # only once

    def test_happens_only_once(self) -> None:
        self.write_old(self.old_dir, self.v3(), "state.json")
        with StateStore() as store:
            store.remove_sync_path(ACCOUNT, "folder-id")
            store.save()
        # v1, still installed, goes on writing its own file.
        self.write_old(self.old_dir, self.v2({"new": "/new"}))
        with StateStore() as store:
            self.assertEqual((store.sync_paths(ACCOUNT), store.warnings), ({}, []))

    def test_an_empty_old_state_counts_too(self) -> None:
        self.write_old(self.old_dir, {"version": 2, "accounts": {}})
        with StateStore():
            pass
        self.assertEqual(self.read(), {"version": 3, "accounts": {}})

    def test_existing_state_is_never_replaced(self) -> None:
        for content in (json.dumps(self.v3({"mine": "/mine"})), "{trunc", json.dumps({"version": 9, "accounts": {}})):
            with self.subTest(content=content[:20]):
                self.write_old(self.old_dir, self.v3(), "state.json")
                self.write_old(self.dir, content, "state.json")
                with StateStore() as store:
                    self.assertNotIn("folder-id", store.sync_paths(ACCOUNT))
                self.assertEqual(self.file.read_text(), content)

    def test_failed_write_is_retried_on_the_next_open(self) -> None:
        self.write_old(self.old_dir, self.v3(), "state.json")
        before = tree(self.old_dir)
        with mock.patch.object(state, "atomic_write", side_effect=OSError(13, "Permission denied")):
            with self.assertRaises(StateUnavailable) as caught:
                with StateStore():
                    pass
        self.assertEqual(caught.exception.code, "plugin.stateWriteFailed")
        self.assertFalse(self.file.exists())
        with StateStore():
            pass
        self.assertEqual(self.saved_paths(), {"folder-id": "/sync"})
        self.assertEqual(tree(self.old_dir), before)

    # broken and unsafe sources

    def test_broken_old_state_starts_empty_and_says_so_once(self) -> None:
        for content in ("{trunc", json.dumps({"version": 9, "accounts": {}}), "[" * 100000, "9" * 5000, "[]", ""):
            for name in ("state.json", "sync-paths.json"):
                with self.subTest(content=content[:20], name=name):
                    old = self.write_old(self.old_dir, content, name)
                    before = tree(self.old_dir)
                    with StateStore() as store:
                        self.assertEqual(store.sync_paths(ACCOUNT), {})
                        self.assertEqual(self.codes(store), [("state.oldStateUnreadable", f"mspori.tresorit/{name}")])
                    self.assertEqual(self.read(), {"version": 3, "accounts": {}})
                    with StateStore() as store:
                        self.assertEqual(store.warnings, [])
                    self.assertEqual(tree(self.old_dir), before)
                    old.unlink()
                    self.file.unlink()

    def test_broken_v3_falls_back_to_the_older_files(self) -> None:
        self.write_old(self.old_dir, "{trunc", "state.json")
        self.write_old(self.old_dir, self.v2())
        self.write_old(self.legacy_dir, self.v1({"leg": "/leg"}))
        with StateStore() as store:
            self.assertEqual(store.sync_paths(ACCOUNT), {"folder-id": "/sync", "leg": "/leg"})
            self.assertEqual(self.codes(store), [("state.oldStateUnreadable", "mspori.tresorit/state.json")])

    @unittest.skipIf(os.geteuid() == 0, "root reads everything")
    def test_unreadable_file_or_folder(self) -> None:
        for target in ("file", "folder"):
            with self.subTest(target=target):
                path = self.write_old(self.old_dir, self.v3(), "state.json")
                locked = path if target == "file" else self.old_dir
                normal = mode(locked)
                os.chmod(locked, 0)
                try:
                    with StateStore() as store:
                        self.assertEqual(store.sync_paths(ACCOUNT), {})
                        self.assertIn(("state.oldStateUnreadable", "mspori.tresorit/state.json"), self.codes(store))
                finally:
                    os.chmod(locked, normal)
                self.file.unlink()

    def test_symlinks_are_not_followed(self) -> None:
        real = self.root / "real"
        self.write_old(real, self.v3(), "state.json")
        self.write_old(real, self.v2())
        for name in ("state.json", "sync-paths.json"):
            with self.subTest(link=name):
                self.old_dir.mkdir(parents=True)
                (self.old_dir / name).symlink_to(real / name)
                with StateStore() as store:
                    self.assertEqual(store.sync_paths(ACCOUNT), {})
                    self.assertEqual(self.codes(store), [("state.oldStateUnreadable", f"mspori.tresorit/{name}")])
                (self.old_dir / name).unlink()
                self.old_dir.rmdir()
                self.file.unlink()
        for directory in (self.old_dir, self.legacy_dir):
            with self.subTest(link=directory.name):
                directory.symlink_to(real)
                with StateStore() as store:
                    self.assertEqual(store.sync_paths(ACCOUNT), {})
                    self.assertIn(("state.oldStateUnreadable", f"{directory.name}/sync-paths.json"), self.codes(store))
                directory.unlink()
                self.file.unlink()

    def test_folder_or_fifo_in_place_of_the_old_file(self) -> None:
        for make in (os.mkdir, os.mkfifo):
            with self.subTest(make=make.__name__):
                self.old_dir.mkdir(parents=True, exist_ok=True)
                path = self.old_dir / "state.json"
                make(path)
                with StateStore() as store:
                    self.assertEqual(self.codes(store), [("state.oldStateUnreadable", "mspori.tresorit/state.json")])
                os.rmdir(path) if make is os.mkdir else path.unlink()
                self.file.unlink()

    # shared readers

    def test_shared_reader_takes_over_in_memory_only(self) -> None:
        self.write_old(self.old_dir, self.v3(), "state.json")
        with StateStore(shared=True) as store:
            self.assertEqual(store.sync_paths(ACCOUNT), {"folder-id": "/sync"})
            with self.assertRaises(RuntimeError):
                store.save()
        self.assertFalse(self.file.exists())
        with StateStore():
            pass
        self.assertEqual(self.saved_paths(), {"folder-id": "/sync"})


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

    def test_helpers_starting_together_take_over_once(self) -> None:
        old = {"version": 3, "accounts": {account_key(ACCOUNT): {"syncPaths": {"old": "/old"}}}}
        path = self.write_old(self.old_dir, old, "state.json")
        original = path.read_text()
        env = dict(os.environ, PYTHONDONTWRITEBYTECODE="1")
        names = [f"w{index}" for index in range(6)]
        workers = [
            subprocess.Popen([sys.executable, "-c", WORKER, name, "3"], cwd=REPO, env=env, stderr=subprocess.PIPE, text=True)
            for name in names
        ]
        for worker in workers:
            _, errors = worker.communicate(timeout=60)
            self.assertEqual(worker.returncode, 0, errors)
        expected = {"old": "/old"} | {f"{name}-{i}": f"/home/u/{name}/{i}" for name in names for i in range(3)}
        with StateStore() as store:
            self.assertEqual(store.sync_paths(ACCOUNT), expected)
        self.assertEqual(path.read_text(), original)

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
