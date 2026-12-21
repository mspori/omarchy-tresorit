"""Tests for the sync history behind RECENT (tresorit_helper/synced.py, T58).

`activity` remembers the files it sees transferring and records the ones a
later poll no longer lists; `recent` lists those first, newest sync first.
"""

from __future__ import annotations

import json
import os
import stat
import tempfile
import time
import unittest
from pathlib import Path
from typing import Any
from unittest import mock

from tests.helper.test_activity import Case
from tresorit_helper import activity, state, synced

ACCOUNT = "user@example.com"


def watch(seen: int, *files: tuple[str, str, str]) -> dict[str, Any]:
    return {"seenTs": seen, "files": [{"tresorId": t, "fileName": f, "direction": d} for t, f, d in files]}


class Observe(unittest.TestCase):
    def setUp(self) -> None:
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = os.path.realpath(tmp.name)
        Path(self.root, "a.txt").write_text("a")
        self.tresors = {"T": synced.TresorState(self.root, "idle", 0)}

    def test_first_poll_only_watches(self) -> None:
        obs = synced.observe(None, [synced.Transfer("T", "a.txt", "uploading")], self.tresors, 1000)
        self.assertEqual(obs.watched, watch(1000, ("T", "a.txt", "upload")))
        self.assertEqual(obs.recorded, [])
        self.assertTrue(obs.changed)

    def test_disappeared_download_is_recorded_at_now(self) -> None:
        obs = synced.observe(watch(990, ("T", "a.txt", "download")), [], self.tresors, 1000)
        self.assertIsNone(obs.watched)
        self.assertEqual(obs.recorded, [{
            "tresorId": "T", "path": os.path.join(self.root, "a.txt"), "direction": "download", "syncedTs": 1000,
        }])

    def test_stale_download_needs_a_ctime_after_the_last_sighting(self) -> None:
        ctime = int(os.stat(os.path.join(self.root, "a.txt")).st_ctime)
        obs = synced.observe(watch(ctime - 7200, ("T", "a.txt", "download")), [], self.tresors, ctime + 7200)
        self.assertEqual(obs.recorded[0]["syncedTs"], ctime)
        obs = synced.observe(watch(ctime, ("T", "a.txt", "download")), [], self.tresors, ctime + 7200)
        self.assertEqual(obs.recorded[0]["syncedTs"], ctime, "at the last sighting counts")
        # The local file is older than the last sighting: an old copy, not this download.
        obs = synced.observe(watch(ctime + 100, ("T", "a.txt", "download")), [], self.tresors, ctime + 7200)
        self.assertEqual(obs.recorded, [])
        self.assertIsNone(obs.watched, "dropped, not kept")

    def test_upload_needs_a_fresh_sighting_and_an_idle_tresor(self) -> None:
        for direction in ("upload", ""):  # an unknown direction is held to the upload rule
            previous = watch(990, ("T", "a.txt", direction))
            obs = synced.observe(previous, [], self.tresors, 1000)
            self.assertEqual(len(obs.recorded), 1, direction)
            self.assertEqual(obs.recorded[0]["syncedTs"], 1000)
            stale = synced.observe(previous, [], self.tresors, 990 + synced.FRESH_S + 1)
            self.assertEqual(stale.recorded, [], direction)
            self.assertIsNone(stale.watched)
            for status in ("syncing", "indexing", ""):
                busy = {"T": synced.TresorState(self.root, status, 0)}
                obs = synced.observe(previous, [], busy, 1000)
                self.assertEqual(obs.recorded, [], (direction, status))
                self.assertIsNone(obs.watched, "dropped, not kept")

    def test_missing_file_errors_and_unsynced_tresors_are_not_recorded(self) -> None:
        previous = watch(990, ("T", "gone.txt", "download"), ("U", "a.txt", "download"))
        obs = synced.observe(previous, [], self.tresors, 1000)
        self.assertEqual(obs.recorded, [])
        self.assertIsNone(obs.watched)
        failing = {"T": synced.TresorState(self.root, "syncing", 2)}
        obs = synced.observe(watch(990, ("T", "a.txt", "download")), [], failing, 1000)
        self.assertEqual(obs.recorded, [])
        self.assertIsNone(obs.watched)

    def test_unsettled_tresor_keeps_watching_a_download(self) -> None:
        paused = {"T": synced.TresorState(self.root, "", 0)}  # no transfers row
        previous = watch(990, ("T", "a.txt", "download"))
        obs = synced.observe(previous, [], paused, 1000)
        self.assertEqual(obs.recorded, [])
        self.assertEqual(obs.watched, watch(990, ("T", "a.txt", "download")))
        self.assertFalse(obs.changed)

    def test_unsafe_names_are_never_recorded(self) -> None:
        Path(self.root, "sub").mkdir()
        Path(self.root, "out.txt").symlink_to("/etc/hostname")
        for name in ("sub/../../" + os.path.basename(self.root) + "-x", "/etc/hostname", "out.txt", "sub"):
            obs = synced.observe(watch(990, ("T", name, "download")), [], self.tresors, 1000)
            self.assertEqual(obs.recorded, [], name)

    def test_unchanged_list_rewrites_seen_time_only_now_and_then(self) -> None:
        current = [synced.Transfer("T", "a.txt", "uploading")]
        previous = watch(1000, ("T", "a.txt", "upload"))
        quiet = synced.observe(previous, current, self.tresors, 1000 + synced.SEEN_REFRESH_S - 1)
        self.assertFalse(quiet.changed)
        later = synced.observe(previous, current, self.tresors, 1000 + synced.SEEN_REFRESH_S)
        self.assertTrue(later.changed)
        self.assertEqual(later.watched["seenTs"], 1000 + synced.SEEN_REFRESH_S)

    def test_direction_is_kept_through_other_statuses(self) -> None:
        previous = watch(1000, ("T", "a.txt", "download"))
        obs = synced.observe(previous, [synced.Transfer("T", "a.txt", "waiting")], self.tresors, 1001)
        self.assertEqual(obs.watched["files"][0]["direction"], "download")
        self.assertEqual(synced.direction_of("Uploading"), "upload")
        self.assertEqual(synced.direction_of("queued"), "")

    def test_files_of_unsynced_tresors_are_not_watched(self) -> None:
        obs = synced.observe(None, [synced.Transfer("X", "a.txt", "uploading")], self.tresors, 1000)
        self.assertIsNone(obs.watched)
        self.assertFalse(obs.changed)


class SyncedRows(unittest.TestCase):
    def setUp(self) -> None:
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = os.path.realpath(tmp.name)
        Path(self.root, "Reports").mkdir()
        Path(self.root, "Reports", "r.pdf").write_bytes(b"12345")
        os.utime(Path(self.root, "Reports", "r.pdf"), (1000, 1000))

    def entry(self, rel: str, ts: int, tresor: str = "T", direction: str = "download") -> dict[str, Any]:
        return {"tresorId": tresor, "path": os.path.join(self.root, rel), "direction": direction, "syncedTs": ts}

    def test_row_shape_and_pruning(self) -> None:
        Path(self.root, "link.pdf").symlink_to(Path(self.root, "Reports", "r.pdf"))
        entries = [
            self.entry("Reports/r.pdf", 500),
            self.entry("gone.pdf", 400),
            self.entry("link.pdf", 300),
            self.entry("Reports/r.pdf", 200, tresor="Unsynced"),
            {"tresorId": "T", "path": "/etc/passwd", "direction": "", "syncedTs": 100},
        ]
        rows, kept = synced.synced_rows(entries, {"T": ("Documents", self.root)})
        self.assertEqual(kept, [self.entry("Reports/r.pdf", 500)])
        self.assertEqual(rows, [{
            "key": activity.recent.file_key("T", "Reports/r.pdf"),
            "tresorId": "T",
            "tresorName": "Documents",
            "name": "r.pdf",
            "folder": "Reports",
            "path": os.path.join(self.root, "Reports", "r.pdf"),
            "modifiedTs": 1000,
            "sizeBytes": 5,
            "syncedTs": 500,
            "direction": "download",
        }])

    def test_unknown_direction_is_left_out(self) -> None:
        rows, _ = synced.synced_rows([self.entry("Reports/r.pdf", 500, direction="")], {"T": ("D", self.root)})
        self.assertNotIn("direction", rows[0])

    def test_symlinked_root_is_followed(self) -> None:
        link = Path(self.root).parent / (Path(self.root).name + "-link")
        link.symlink_to(self.root)
        self.addCleanup(link.unlink)
        rows, kept = synced.synced_rows([self.entry("Reports/r.pdf", 500)], {"T": ("D", str(link))})
        self.assertEqual(len(kept), 1)
        self.assertEqual(rows[0]["key"], activity.recent.file_key("T", "Reports/r.pdf"))


class StoreHistory(unittest.TestCase):
    def setUp(self) -> None:
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        patcher = mock.patch.dict(os.environ, {"XDG_STATE_HOME": tmp.name})
        patcher.start()
        self.addCleanup(patcher.stop)

    def entry(self, n: int, ts: int | None = None) -> dict[str, Any]:
        return {"tresorId": "T", "path": f"/home/u/Tresorit/T/f{n}", "direction": "upload",
                "syncedTs": ts if ts is not None else 1000 + n}

    def test_cap_keeps_the_newest(self) -> None:
        with state.StateStore() as store:
            store.add_synced_files(ACCOUNT, [self.entry(n) for n in range(60)])
            store.save()
        with state.StateStore(shared=True) as store:
            entries = store.synced_files(ACCOUNT)
        self.assertEqual(len(entries), state.SYNCED_FILES_CAP)
        self.assertEqual(entries[0]["syncedTs"], 1059)
        self.assertEqual(entries[-1]["syncedTs"], 1059 - state.SYNCED_FILES_CAP + 1)

    def test_same_path_keeps_the_newest_sync(self) -> None:
        with state.StateStore() as store:
            store.add_synced_files(ACCOUNT, [self.entry(1, 1000)])
            store.add_synced_files(ACCOUNT, [self.entry(1, 2000)])
            self.assertEqual([e["syncedTs"] for e in store.synced_files(ACCOUNT)], [2000])

    def test_file_mode_and_junk(self) -> None:
        with state.StateStore() as store:
            store.add_synced_files(ACCOUNT, [
                self.entry(1),
                {"tresorId": "T", "path": "relative", "syncedTs": 5},
                {"tresorId": "", "path": "/a", "syncedTs": 5},
                {"tresorId": "T", "path": "/a", "syncedTs": True},
                {"tresorId": "T", "path": "/b", "syncedTs": 5, "direction": "sideways"},
            ])
            store.save()
        self.assertEqual(stat.S_IMODE(os.stat(state.state_file()).st_mode), 0o600)
        with state.StateStore(shared=True) as store:
            entries = store.synced_files(ACCOUNT)
        self.assertEqual([e["path"] for e in entries], ["/home/u/Tresorit/T/f1", "/b"])
        self.assertEqual(entries[1]["direction"], "")

    def test_account_change_forgets_only_history(self) -> None:
        with state.StateStore() as store:
            store.set_sync_path(ACCOUNT, "T", "/home/u/Tresorit/T")
            store.add_synced_files(ACCOUNT, [self.entry(1)])
            store.set_watched_files(ACCOUNT, watch(1000, ("T", "a", "")))
            store.keep_recent_only_for("other@example.com")
            self.assertEqual(store.synced_files(ACCOUNT), [])
            self.assertIsNone(store.watched_files(ACCOUNT))
            self.assertEqual(store.sync_paths(ACCOUNT), {"T": "/home/u/Tresorit/T"})

    def test_v1_completed_files_are_not_migrated(self) -> None:
        old = state.state_root() / state.OLD_PLUGIN_ID / state.OLD_STATE_NAME
        old.parent.mkdir(parents=True)
        old.write_text(json.dumps({"version": 2, "accounts": {state.account_key(ACCOUNT): {
            "syncPaths": {"T": "/home/u/T"}, "completedFiles": [{"path": "/home/u/T/a"}]}}}))
        with state.StateStore() as store:
            self.assertEqual(store.synced_files(ACCOUNT), [])
            self.assertEqual(store.sync_paths(ACCOUNT), {"T": "/home/u/T"})


class History(Case):
    """End to end: the helper against the fake CLI's `syncing` scenario."""

    def stored(self, account: str = ACCOUNT) -> dict[str, Any]:
        data = json.loads(self.state_path.read_text(encoding="utf-8"))
        return data["accounts"].get(state.account_key(account), {})

    def finish(self, tresor: str, name: str) -> None:
        with self.fake.edit() as data:
            data["activeFiles"] = [
                f for f in data["activeFiles"] if not (f["tresor"] == tresor and f["file"] == name)
            ]

    def land(self, tresor: str, name: str, mtime: int = 1_000_000_000) -> Path:
        path = Path(self.folders[tresor], name)
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(name)
        os.utime(path, (mtime, mtime))
        return path

    def test_finished_download_tops_recent(self) -> None:
        self.activity()
        watched = self.stored()["watchedFiles"]["files"]
        self.assertEqual(len(watched), 5)
        self.assertIn({"tresorId": "Documents", "fileName": "notes.txt", "direction": "download"}, watched)

        # Newer files by date, and a download that keeps its old date.
        for n in range(3):
            self.land("Photos", f"new{n}.jpg", mtime=int(time.time()) - 60 + n)
        path = self.land("Documents", "notes.txt")
        self.finish("Documents", "notes.txt")
        before = int(time.time())
        payload = self.activity()
        self.assertEqual(len(payload["activeFiles"]), 4)
        history = self.stored()["syncedFiles"]
        self.assertEqual(len(history), 1)
        self.assertEqual(history[0]["path"], str(path.resolve()))
        self.assertEqual(history[0]["direction"], "download")
        self.assertGreaterEqual(history[0]["syncedTs"], before)
        self.assertEqual(len(self.stored()["watchedFiles"]["files"]), 4)

        files = self.recent_rows()
        self.assertEqual(files[0]["name"], "notes.txt")
        self.assertEqual(files[0]["direction"], "download")
        self.assertEqual(files[0]["modifiedTs"], 1_000_000_000)
        self.assertEqual(files[0]["key"], payload_key("Documents", "notes.txt"))
        self.assertEqual([f["name"] for f in files[1:4]], ["new2.jpg", "new1.jpg", "new0.jpg"])
        self.assertTrue(all("syncedTs" not in f for f in files[1:]))
        self.assertEqual(len({f["key"] for f in files}), len(files), "no duplicates")

    def recent_rows(self, *options: str) -> list[dict[str, Any]]:
        payload, code, stderr = self.run_helper("recent", *options)
        self.assertTrue(payload["ok"], stderr)
        self.assertEqual(code, 0)
        return payload["recentFiles"]

    def test_newest_sync_first_and_limit(self) -> None:
        self.activity()
        self.land("Documents", "notes.txt")
        self.finish("Documents", "notes.txt")
        self.activity()
        self.land("Photos", "2026/12/IMG_0042.jpg")
        self.finish("Photos", "2026/12/IMG_0042.jpg")
        with mock.patch.object(activity, "_wall", return_value=time.time() + 5):
            self.in_process("activity")
        for n in range(30):
            self.land("Documents", f"old{n}.txt", mtime=1_000_000_100 + n)
        files = self.recent_rows("--limit", "10")
        self.assertEqual(len(files), 10)
        self.assertEqual([f["name"] for f in files[:2]], ["IMG_0042.jpg", "notes.txt"])
        self.assertEqual(files[0]["folder"], "2026/12")
        self.assertEqual(files[0]["tresorName"], "Photos")
        self.assertEqual(files[2]["name"], "old29.txt")

    def test_missing_file_is_pruned(self) -> None:
        self.activity()
        path = self.land("Documents", "notes.txt")
        self.finish("Documents", "notes.txt")
        self.activity()
        self.assertEqual(len(self.stored()["syncedFiles"]), 1)
        path.unlink()
        self.assertEqual([f["name"] for f in self.recent_rows()], [])
        self.assertNotIn("syncedFiles", self.stored())

    def test_errors_or_never_landed_are_not_recorded(self) -> None:
        self.activity()
        self.finish("Photos", "2026/12/IMG_0043.jpg")  # never landed on disk
        self.land("Documents", "notes.txt")
        self.finish("Documents", "notes.txt")
        with self.fake.edit() as data:
            for tresor in data["tresors"]:
                if tresor["name"] == "Documents":
                    tresor["transfer"]["errors"] = 1
        self.activity()
        self.assertNotIn("syncedFiles", self.stored())

    def test_unsynced_tresor_and_other_account_forget_history(self) -> None:
        self.activity()
        self.land("Documents", "notes.txt")
        self.land("Photos", "2026/12/IMG_0042.jpg")
        self.finish("Documents", "notes.txt")
        self.finish("Photos", "2026/12/IMG_0042.jpg")
        self.activity()
        self.assertEqual({e["tresorId"] for e in self.stored()["syncedFiles"]}, {"Documents", "Photos"})

        with self.fake.edit() as data:
            for tresor in data["tresors"]:
                if tresor["name"] == "Photos":
                    tresor["syncPath"] = None
        self.run_helper("status")
        self.assertEqual({e["tresorId"] for e in self.stored()["syncedFiles"]}, {"Documents"})
        self.assertEqual({f["tresorId"] for f in self.stored()["watchedFiles"]["files"]}, {"Documents"})

        self.fake.update(account="other@example.com")
        self.run_helper("status")
        bucket = self.stored()
        self.assertNotIn("syncedFiles", bucket)
        self.assertNotIn("watchedFiles", bucket)
        self.assertIn("syncPaths", bucket, "remembered folders stay")

    def test_download_landed_with_the_tab_closed_still_shows(self) -> None:
        # No activity poll saw it: it ranks by when it landed (ctime), not its old date.
        self.land("Documents", "Reports/old-date.pdf", mtime=1_000_000_000)
        before = int(time.time())
        files = self.recent_rows()
        self.assertEqual(files[0]["name"], "old-date.pdf")
        self.assertGreaterEqual(files[0]["modifiedTs"], before - 60)
        self.assertNotIn("syncedTs", files[0])

    def record_notes(self) -> None:
        """One download recorded in the history (notes.txt in Documents)."""
        self.activity()
        self.land("Documents", "notes.txt")
        self.finish("Documents", "notes.txt")
        self.activity()
        self.assertEqual(len(self.stored()["syncedFiles"]), 1)

    def set_transfer(self, tresor: str, **fields: Any) -> None:
        with self.fake.edit() as data:
            for item in data["tresors"]:
                if item["name"] == tresor:
                    item["transfer"].update(fields)

    def test_interrupted_upload_is_never_recorded(self) -> None:
        # Review repro: watch an upload of a file that exists locally, stop the
        # daemon, then bring it back idle with nothing listed.
        self.land("Documents", "Reports/2026/q4-summary.pdf")
        self.activity()
        self.fake.update(running=False)
        self.activity()
        self.assertNotIn("watchedFiles", self.stored(), "a stopped daemon clears the watch")
        self.fake.update(running=True)
        self.set_transfer("Documents", status="idle", filesLeft=0)
        with self.fake.edit() as data:
            data["activeFiles"] = []
        self.activity()
        self.assertNotIn("syncedFiles", self.stored())

    def test_sign_out_clears_the_watch(self) -> None:
        self.activity()
        self.assertIn("watchedFiles", self.stored())
        self.fake.update(account=None)
        self.activity()
        self.assertNotIn("watchedFiles", self.stored())

    def test_daemon_gone_between_reads_clears_the_watch(self) -> None:
        self.activity()
        self.fake.fail("transfers", "CLIDaemonNotRunning")
        self.activity()
        self.assertNotIn("watchedFiles", self.stored())

    def test_unreachable_daemon_clears_the_watch(self) -> None:
        self.activity()
        self.fake.respond("status", "Tresorit daemon:\tunreachable\nDrive mount path:\t-\n"
                                    "Logged in as:\t-\nRestriction state:\t-\n")
        self.activity()
        self.assertNotIn("watchedFiles", self.stored())

    def test_finished_upload_while_tresor_still_syncing_is_dropped(self) -> None:
        self.land("Documents", "Reports/2026/q4-summary.pdf")
        self.activity()
        self.finish("Documents", "Reports/2026/q4-summary.pdf")  # Documents still syncing
        self.activity()
        self.assertNotIn("syncedFiles", self.stored())
        self.assertNotIn({"tresorId": "Documents", "fileName": "Reports/2026/q4-summary.pdf",
                          "direction": "upload"}, self.stored()["watchedFiles"]["files"])

    def test_finished_upload_with_tresor_idle_is_recorded(self) -> None:
        self.land("Documents", "Reports/2026/q4-summary.pdf")
        self.activity()
        with self.fake.edit() as data:
            data["activeFiles"] = [f for f in data["activeFiles"] if f["tresor"] != "Documents"]
        self.set_transfer("Documents", status="idle", filesLeft=0)
        self.activity()
        self.assertEqual([(e["direction"], os.path.basename(e["path"])) for e in self.stored()["syncedFiles"]],
                         [("upload", "q4-summary.pdf")])

    def test_never_in_syncing_now_and_recent_at_once(self) -> None:
        # An upload in progress has a fresh mtime; a recorded file starts syncing again.
        self.record_notes()
        self.land("Photos", "other.jpg")
        self.land("Documents", "Reports/2026/q4-summary.pdf", mtime=int(time.time()))
        with self.fake.edit() as data:
            data["activeFiles"].append({"tresor": "Documents", "file": "notes.txt",
                                        "status": "downloading", "progress": "5%"})
        active = {row["key"] for row in self.activity()["activeFiles"]}
        self.assertIn(payload_key("Documents", "notes.txt"), active)
        self.assertIn(payload_key("Documents", "Reports/2026/q4-summary.pdf"), active)
        recent_keys = {row["key"] for row in self.recent_rows()}
        self.assertEqual(recent_keys & active, set())
        self.assertTrue(recent_keys, "other files still listed")

    def test_recent_scan_uses_the_plain_limit(self) -> None:
        self.record_notes()
        with mock.patch.object(activity.recent, "scan_recent",
                               return_value=activity.recent.RecentScan([], False)) as scan:
            self.in_process("recent", "--limit", "10")
        self.assertEqual(scan.call_args.args[1], 10, "the mass-change guard's threshold")
        self.assertGreaterEqual(scan.call_args.kwargs["extra"], 1, "extra rows for the history")

    def test_logout_and_unlink_clear_the_history(self) -> None:
        self.record_notes()
        self.run_helper("status")  # remembers the folders
        self.assertIn("watchedFiles", self.stored())
        payload, code, stderr = self.run_helper("logout", "--confirmed")
        self.assertEqual(code, 0, stderr)
        bucket = self.stored()
        self.assertNotIn("syncedFiles", bucket)
        self.assertNotIn("watchedFiles", bucket)
        self.assertIn("syncPaths", bucket, "remembered folders stay")

        self.fake.update(account=ACCOUNT)
        self.activity()
        self.land("Photos", "2026/12/IMG_0042.jpg")
        self.finish("Photos", "2026/12/IMG_0042.jpg")
        self.activity()
        self.assertEqual(len(self.stored()["syncedFiles"]), 1)
        payload, code, stderr = self.run_helper(
            "unlink", "--account-key", state.account_key(ACCOUNT), "--confirmed")
        self.assertEqual(code, 0, stderr)
        self.assertNotIn("syncedFiles", self.stored())

    def test_failed_logout_keeps_the_history(self) -> None:
        self.record_notes()
        self.fake.fail("logout", "CLIModalNotification")
        payload, code, stderr = self.run_helper("logout", "--confirmed")
        self.assertNotEqual(code, 0)
        self.assertEqual(len(self.stored()["syncedFiles"]), 1)

    def test_snapshot_prune_needs_a_complete_list_and_ignores_case(self) -> None:
        self.record_notes()
        # A tresor list that skipped a line: nothing is pruned.
        self.fake.respond(["tresors"], "Photos\t" + self.folders["Photos"] + "\tuser@example.com\nbroken line\n",
                          times=1)
        self.run_helper("status")
        self.assertEqual(len(self.stored()["syncedFiles"]), 1)
        # The same tresor with its id in another case still counts as synced.
        with mock.patch.dict(os.environ, {"XDG_STATE_HOME": self.fake.env["XDG_STATE_HOME"]}):
            with state.StateStore() as store:
                entries = store.synced_files(ACCOUNT)
                entries[0]["tresorId"] = "DOCUMENTS"
                store.set_synced_files(ACCOUNT, entries)
                store.save()
        self.run_helper("status")
        self.assertEqual([e["tresorId"] for e in self.stored()["syncedFiles"]], ["DOCUMENTS"])


def payload_key(tresor_id: str, file_name: str) -> str:
    return activity.recent.file_key(tresor_id, file_name)


if __name__ == "__main__":
    unittest.main()
