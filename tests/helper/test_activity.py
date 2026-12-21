"""Tests for the `activity` and `recent` commands (tresorit_helper/activity.py, contracts §5)."""

from __future__ import annotations

import io
import json
import os
import subprocess
import sys
import tempfile
import unittest
from contextlib import redirect_stdout
from pathlib import Path
from typing import Any
from unittest import mock

from tests.fake_cli.fake import FakeCli
from tresorit_helper import activity, main, recent, state
from tresorit_helper.parse import TresorRow

ROOT = Path(__file__).resolve().parents[2]
HELPER = ROOT / "helper.py"

ACTIVITY_TOP = {"schema", "ok", "totals", "activeFiles", "error"}
ACTIVITY_ROW = {"key", "tresorId", "tresorName", "fileName", "status", "progress", "localPath", "canOpen"}
RECENT_TOP = {"schema", "ok", "recentFiles", "truncated", "error"}
RECENT_ROW = {"key", "tresorId", "tresorName", "name", "folder", "path", "modifiedTs", "sizeBytes"}


def tresors_calls(calls: list[list[str]]) -> int:
    return sum(1 for call in calls if call[1:] == ["tresors"])


class Case(unittest.TestCase):
    scenario = "syncing"

    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.fake = FakeCli(self.tmp.name, self.scenario)
        self.folders = self.fake.materialize_sync_paths()
        self.state_path = (
            Path(self.fake.env["XDG_STATE_HOME"]) / "omarchy" / "mspori.tresorit" / state.STATE_NAME
        )

    def run_helper(self, *argv: str) -> tuple[dict[str, Any], int, str]:
        proc = subprocess.run(
            [sys.executable, "-I", "-B", str(HELPER), *argv],
            cwd=self.tmp.name,
            env=self.fake.env,
            capture_output=True,
            text=True,
            timeout=60,
        )
        lines = proc.stdout.splitlines()
        self.assertEqual(len(lines), 1, proc.stdout + proc.stderr)
        return json.loads(lines[0]), proc.returncode, proc.stderr

    def activity(self) -> dict[str, Any]:
        payload, code, stderr = self.run_helper("activity")
        self.assertEqual(set(payload), ACTIVITY_TOP)
        self.assertEqual(payload["schema"], 3)
        self.assertEqual(set(payload["totals"]), {"filesLeft", "errors"})
        for row in payload["activeFiles"]:
            self.assertEqual(set(row), ACTIVITY_ROW)
        self.assertEqual(code, 0 if payload["ok"] else 1, stderr)
        return payload

    def recent(self, *options: str, global_options: tuple[str, ...] = ()) -> dict[str, Any]:
        payload, code, stderr = self.run_helper(*global_options, "recent", *options)
        self.assertEqual(set(payload), RECENT_TOP)
        self.assertEqual(payload["schema"], 3)
        for row in payload["recentFiles"]:
            self.assertEqual(set(row) - {"syncedTs", "direction"}, RECENT_ROW)  # T58 extras
        self.assertEqual(code, 0 if payload["ok"] else 1, stderr)
        return payload

    def in_process(self, *argv: str) -> dict[str, Any]:
        environ = {key: self.fake.env[key] for key in ("HOME", "XDG_STATE_HOME")}
        out = io.StringIO()
        with mock.patch.dict(os.environ, environ), redirect_stdout(out):
            main.main(list(argv), env=self.fake.env)
        return json.loads(out.getvalue())

    def cache(self, account: str = "user@example.com") -> dict[str, Any] | None:
        if not self.state_path.exists():
            return None
        data = json.loads(self.state_path.read_text(encoding="utf-8"))
        return data["accounts"].get(state.account_key(account), {}).get("tresorCache")

    def seed_cache(self, rows: list[dict[str, str]], account: str = "user@example.com") -> None:
        self.state_path.parent.mkdir(parents=True, exist_ok=True)
        data = {
            "version": 3,
            "accounts": {
                state.account_key(account): {"tresorCache": {"rows": rows, "savedAt": "2026-12-01T00:00:00Z"}}
            },
        }
        self.state_path.write_text(json.dumps(data), encoding="utf-8")


class ActivityCache(Case):
    def test_cold_cache_calls_tresors_then_warms_it(self) -> None:
        self.assertIsNone(self.cache())
        self.activity()
        calls = self.fake.calls()
        self.assertEqual(tresors_calls(calls), 1)
        cache = self.cache()
        assert cache is not None
        self.assertEqual(
            [(row["id"], row["syncPath"]) for row in cache["rows"]],
            [
                ("Documents", self.folders["Documents"]),
                ("Photos", self.folders["Photos"]),
                ("Shared Projects", ""),
            ],
        )

    def test_warm_cache_skips_tresors_and_never_writes(self) -> None:
        self.activity()
        before = self.state_path.read_bytes(), self.state_path.stat().st_mtime_ns
        self.fake.clear_calls()
        payload = self.activity()
        calls = self.fake.calls()
        self.assertEqual(tresors_calls(calls), 0, calls)
        self.assertEqual(
            sorted(call[1:] for call in calls),
            [["status"], ["transfers"], ["transfers", "--files"]],
        )
        self.assertEqual((self.state_path.read_bytes(), self.state_path.stat().st_mtime_ns), before)
        self.assertEqual({row["tresorId"] for row in payload["activeFiles"]}, {"Documents", "Photos"})

    def test_unknown_transfer_name_refreshes_cache(self) -> None:
        # The cache predates Photos: its transfers row has no owner there.
        self.seed_cache([{"id": "Documents", "name": "Documents", "rawName": "Documents",
                          "syncPath": self.folders["Documents"]}])
        payload = self.activity()
        self.assertEqual(tresors_calls(self.fake.calls()), 1)
        cache = self.cache()
        assert cache is not None
        self.assertIn("Photos", [row["id"] for row in cache["rows"]])
        photos = [row for row in payload["activeFiles"] if row["fileName"].startswith("2026/12/")]
        self.assertEqual({row["tresorId"] for row in photos}, {"Photos"})

    def test_name_still_unknown_after_refresh_stays_unmatched(self) -> None:
        self.fake.respond(["transfers", "--files"], "Gone\tx.txt\tuploading\t10%\n")
        payload = self.activity()
        self.assertEqual(tresors_calls(self.fake.calls()), 1)
        [row] = payload["activeFiles"]
        self.assertEqual((row["tresorId"], row["tresorName"], row["localPath"], row["canOpen"]),
                         ("", "Gone", "", False))
        self.assertEqual(row["key"], recent.file_key("Gone", "x.txt"))

    def test_tresors_failure_still_lists_files(self) -> None:
        self.fake.fail("tresors", "CLIModalNotification")
        payload = self.activity()
        self.assertTrue(payload["ok"])
        self.assertEqual(len(payload["activeFiles"]), 5)
        self.assertEqual({row["tresorId"] for row in payload["activeFiles"]}, {""})
        self.assertEqual(payload["totals"], {"filesLeft": 7, "errors": 0})
        self.assertIsNone(self.cache())

    def test_corrupt_state_file_falls_back_to_tresors(self) -> None:
        self.state_path.parent.mkdir(parents=True, exist_ok=True)
        self.state_path.write_text("{not json", encoding="utf-8")
        payload = self.activity()
        self.assertTrue(payload["ok"])
        self.assertEqual(tresors_calls(self.fake.calls()), 1)
        self.assertEqual({row["tresorId"] for row in payload["activeFiles"]}, {"Documents", "Photos"})


class ActivityRows(Case):
    def test_progress_and_totals(self) -> None:
        payload = self.activity()
        self.assertTrue(payload["ok"])
        self.assertIsNone(payload["error"])
        self.assertEqual(payload["totals"], {"filesLeft": 7, "errors": 0})
        self.assertEqual(
            [(row["tresorId"], row["fileName"], row["status"], row["progress"]) for row in payload["activeFiles"]],
            [
                ("Documents", "Reports/2026/q4-summary.pdf", "uploading", 0.42),
                ("Documents", "Reports/2026/budget.xlsx", "uploading", 0.0),
                ("Documents", "notes.txt", "downloading", 1.0),
                ("Photos", "2026/12/IMG_0042.jpg", "downloading", 0.07),
                ("Photos", "2026/12/IMG_0043.jpg", "downloading", None),
            ],
        )
        first = payload["activeFiles"][0]
        self.assertEqual(first["key"], recent.file_key("Documents", "Reports/2026/q4-summary.pdf"))
        self.assertEqual(first["tresorName"], "Documents")

    def test_existing_file_gets_local_path(self) -> None:
        root = Path(self.folders["Documents"])
        (root / "Reports" / "2026").mkdir(parents=True)
        (root / "Reports" / "2026" / "q4-summary.pdf").write_bytes(b"x")
        payload = self.activity()
        by_name = {row["fileName"]: row for row in payload["activeFiles"]}
        done = by_name["Reports/2026/q4-summary.pdf"]
        self.assertEqual(done["localPath"], str((root / "Reports/2026/q4-summary.pdf").resolve()))
        self.assertTrue(done["canOpen"])
        missing = by_name["Reports/2026/budget.xlsx"]
        self.assertEqual((missing["localPath"], missing["canOpen"]), ("", False))

    def test_unsafe_names_never_get_a_local_path(self) -> None:
        root = Path(self.folders["Documents"])
        outside = root.parent / "x"
        outside.write_bytes(b"secret")
        (root / "link").symlink_to(outside)
        (root / "folder").mkdir()
        self.fake.respond(
            ["transfers", "--files"],
            "Documents\t../x\tuploading\t5%\n"
            f"Documents\t{outside}\tuploading\t5%\n"
            "Documents\tlink\tuploading\t5%\n"
            "Documents\tfolder\tuploading\t5%\n",
        )
        payload = self.activity()
        self.assertEqual(len(payload["activeFiles"]), 4)
        for row in payload["activeFiles"]:
            self.assertEqual((row["localPath"], row["canOpen"]), ("", False), row["fileName"])

    def test_unsynced_tresor_files_have_no_local_path(self) -> None:
        self.fake.respond(["transfers", "--files"], "Shared Projects\ta.txt\tdownloading\t1%\n")
        [row] = self.activity()["activeFiles"]
        self.assertEqual((row["tresorId"], row["localPath"]), ("Shared Projects", ""))

    def test_repeated_rows_are_listed_once(self) -> None:
        self.fake.respond(
            ["transfers", "--files"],
            "Documents\ta.txt\tuploading\t5%\nDocuments\ta.txt\tuploading\t6%\n",
        )
        [row] = self.activity()["activeFiles"]
        self.assertEqual(row["progress"], 0.05)

    def test_totals_count_only_synced_tresors(self) -> None:
        self.fake.respond(["transfers"], "Documents\tsyncing\t5\t1\nShared Projects\tsyncing\t9\t9\nGone\tsyncing\t4\t4\n")
        self.assertEqual(self.activity()["totals"], {"filesLeft": 5, "errors": 1})

    def test_markup_passes_through_verbatim(self) -> None:
        self.fake.respond(["transfers", "--files"], "Documents\t<b>x</b>.txt\tuploading\t5%\n")
        [row] = self.activity()["activeFiles"]
        self.assertEqual(row["fileName"], "<b>x</b>.txt")


class ActivityCap(Case):
    def test_rows_are_capped_and_only_kept_rows_are_resolved(self) -> None:
        count = activity.ACTIVE_FILES_CAP * 5
        lines = "".join(f"Documents\tf{index:05}.txt\tuploading\t5%\n" for index in range(count))
        self.fake.respond(["transfers", "--files"], lines)
        self.fake.respond(["transfers"], f"Documents\tsyncing\t{count}\t3\n")
        real = activity.paths.safe_local_file
        with mock.patch.object(activity.paths, "safe_local_file", side_effect=real) as lookup, \
                mock.patch.object(activity.recent, "file_key", side_effect=recent.file_key) as key:
            payload = self.in_process("activity")
        self.assertEqual(len(payload["activeFiles"]), 200)
        self.assertEqual(activity.ACTIVE_FILES_CAP, 200)  # T33 activeFilesCap
        self.assertEqual(payload["activeFiles"][0]["fileName"], "f00000.txt")
        self.assertEqual(payload["activeFiles"][-1]["fileName"], "f00199.txt")
        self.assertEqual(payload["totals"], {"filesLeft": count, "errors": 3})
        self.assertEqual(lookup.call_count, 200)
        self.assertEqual(key.call_count, 200)
        self.assertEqual(set(payload), ACTIVITY_TOP)

    def test_duplicates_dont_use_up_the_cap(self) -> None:
        lines = "Documents\tsame.txt\tuploading\t5%\n" * 300 + "Documents\tother.txt\tuploading\t5%\n"
        self.fake.respond(["transfers", "--files"], lines)
        names = [row["fileName"] for row in self.activity()["activeFiles"]]
        self.assertEqual(names, ["same.txt", "other.txt"])


class LocalPathNeedsAbsoluteFolder(unittest.TestCase):
    def test_relative_sync_path_gets_no_local_path(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            (Path(tmp) / "rel").mkdir()
            (Path(tmp) / "rel" / "a.txt").write_bytes(b"x")
            item = activity.FileTransfer("Documents", "a.txt", "uploading", 0.5)
            relative = TresorRow("Documents", "Documents", "Documents", "rel", "", True)
            absolute = TresorRow("Documents", "Documents", "Documents", str(Path(tmp) / "rel"), "", True)
            cwd = os.getcwd()
            os.chdir(tmp)
            try:
                self.assertEqual(activity._file_row(item, relative)["localPath"], "")
                self.assertTrue(activity._file_row(item, absolute)["canOpen"])
            finally:
                os.chdir(cwd)


class UnknownNameMisses(Case):
    def setUp(self) -> None:
        super().setUp()
        self.fake.respond(["transfers", "--files"], "Gone\tx.txt\tuploading\t10%\n")
        self.now = 1_800_000_000.0

    def poll(self) -> int:
        """Run `activity` in process at `self.now`; the number of `tresors` calls it made."""
        self.fake.clear_calls()
        with mock.patch.object(activity, "_wall", return_value=self.now):
            payload = self.in_process("activity")
        self.assertTrue(payload["ok"])
        return tresors_calls(self.fake.calls())

    def test_unknown_name_is_not_looked_up_again_within_ttl(self) -> None:
        self.assertEqual(self.poll(), 1)
        self.now += 2
        self.assertEqual(self.poll(), 0)
        self.now += activity.MISS_TTL_S - 5
        self.assertEqual(self.poll(), 0)
        self.now += 5
        self.assertEqual(self.poll(), 1, "looked up again after the TTL")
        self.now += 2
        self.assertEqual(self.poll(), 0)

    def test_a_new_unknown_name_is_looked_up(self) -> None:
        self.assertEqual(self.poll(), 1)
        self.fake.respond(["transfers", "--files"], "Gone\tx.txt\tuploading\t10%\nNewer\ty.txt\tuploading\t1%\n")
        self.assertEqual(self.poll(), 1)

    def test_a_changed_cache_forgets_the_misses(self) -> None:
        self.assertEqual(self.poll(), 1)
        data = json.loads(self.state_path.read_text(encoding="utf-8"))
        bucket = data["accounts"][state.account_key("user@example.com")]
        bucket["tresorCache"]["savedAt"] = "2026-12-19T00:00:00Z"  # as if `status` saw new rows
        self.state_path.write_text(json.dumps(data), encoding="utf-8")
        self.assertEqual(self.poll(), 1)

    def test_found_names_clear_the_misses(self) -> None:
        self.assertEqual(self.poll(), 1)
        misses = self.state_path.parent / activity.MISSES_NAME
        self.assertTrue(misses.exists())
        self.assertEqual(misses.stat().st_mode & 0o777, 0o600)
        self.fake.respond(["transfers", "--files"], "Documents\tx.txt\tuploading\t10%\n")
        self.seed_cache([])  # cold again
        self.assertEqual(self.poll(), 1)
        self.assertFalse(misses.exists())

    def test_known_names_never_touch_the_misses(self) -> None:
        self.fake.respond(["transfers", "--files"], "Documents\tx.txt\tuploading\t10%\n")
        self.assertEqual(self.poll(), 1)
        self.assertEqual(self.poll(), 0)
        self.assertFalse((self.state_path.parent / activity.MISSES_NAME).exists())


class ActivityDuplicates(Case):
    scenario = "duplicates"

    def test_disambiguated_names_map_to_ids(self) -> None:
        self.fake.respond(["transfers", "--files"], "Projects (id1)\ta.txt\tuploading\t50%\n")
        [row] = self.activity()["activeFiles"]
        self.assertEqual((row["tresorId"], row["tresorName"]), ("id1", "Projects"))

    def test_resolve_labels_rules(self) -> None:
        def row(identifier: str, name: str, raw: str) -> TresorRow:
            return TresorRow(identifier, name, raw, "", "", False)

        rows = [row("id1", "Projects", "Projects (id1)"), row("id2", "Projects", "Projects (id2)"),
                row("Notes (draft)", "Notes (draft)", "Notes (draft)")]
        owners = activity.resolve_labels(rows, ["Projects (id1)", "Projects", "Notes (draft)", "Other"])
        self.assertEqual({label: owner.id for label, owner in owners.items()},
                         {"Projects (id1)": "id1", "Notes (draft)": "Notes (draft)"})


class ActivityStates(Case):
    def use(self, scenario: str) -> None:
        self.fake.set_state(FakeCli(Path(self.tmp.name) / "s", scenario).state())
        self.fake.clear_calls()

    def assert_empty_ok(self, payload: dict[str, Any]) -> None:
        self.assertTrue(payload["ok"])
        self.assertIsNone(payload["error"])
        self.assertEqual(payload["activeFiles"], [])
        self.assertEqual(payload["totals"], {"filesLeft": 0, "errors": 0})

    def test_stopped(self) -> None:
        self.use("stopped")
        self.assert_empty_ok(self.activity())
        self.assertEqual(tresors_calls(self.fake.calls()), 0)

    def test_signed_out(self) -> None:
        self.use("signed-out")
        self.assert_empty_ok(self.activity())
        recent_payload = self.recent()
        self.assertTrue(recent_payload["ok"])
        self.assertEqual(recent_payload["recentFiles"], [])

    def test_stopped_between_reads(self) -> None:
        self.fake.fail(["transfers", "--files"], "CLIDaemonNotRunning")
        self.assert_empty_ok(self.activity())

    def test_unreachable_daemon(self) -> None:
        self.fake.respond("status", "Tresorit daemon:\tunreachable\nDrive mount path:\t-\n"
                                    "Logged in as:\tuser@example.com\nRestriction state:\tNormal\n")
        self.assert_empty_ok(self.activity())

    def test_status_failure(self) -> None:
        self.fake.fail("status", "CLIVersionMismatch")
        payload = self.activity()
        self.assertFalse(payload["ok"])
        self.assertEqual(payload["error"]["code"], "CLIVersionMismatch")
        self.assertEqual(payload["activeFiles"], [])

    def test_transfers_failure(self) -> None:
        self.fake.fail(["transfers"], "CLIModalNotification")
        payload = self.activity()
        self.assertFalse(payload["ok"])
        self.assertEqual(payload["error"]["code"], "CLIModalNotification")

    def test_not_installed(self) -> None:
        env = dict(self.fake.env)
        env["TRESORIT_CLI"] = str(Path(self.tmp.name) / "missing")
        env["HOME"] = str(Path(self.tmp.name) / "nohome")
        proc = subprocess.run([sys.executable, "-I", "-B", str(HELPER), "activity"],
                              env=env, capture_output=True, text=True, timeout=60)
        payload = json.loads(proc.stdout)
        self.assertEqual(set(payload), ACTIVITY_TOP)
        self.assertFalse(payload["ok"])
        self.assertEqual(payload["error"]["code"], "plugin.notInstalled")


class Recent(Case):
    def make_files(self) -> None:
        # All 30 get a ctime of "now", far past their mtime: more than any
        # limit used here, so the mass-change guard (recent.py) ranks them by
        # mtime, which is what these tests check.
        docs = Path(self.folders["Documents"])
        photos = Path(self.folders["Photos"])
        (docs / "Reports" / "2026").mkdir(parents=True)
        for index in range(30):
            target = (docs / "Reports" / "2026" / f"r{index:02}.pdf") if index % 2 else (photos / f"p{index:02}.jpg")
            target.write_bytes(b"x" * index)
            os.utime(target, (1766000000 + index, 1766000000 + index))

    def test_lists_newest_first_with_default_limit(self) -> None:
        self.make_files()
        payload = self.recent()
        self.assertTrue(payload["ok"])
        self.assertFalse(payload["truncated"])
        files = payload["recentFiles"]
        self.assertEqual(len(files), 25)
        self.assertEqual(files[0]["name"], "r29.pdf")
        self.assertEqual(files[0]["folder"], "Reports/2026")
        self.assertEqual(files[0]["tresorId"], "Documents")
        self.assertEqual(files[0]["path"], os.path.join(self.folders["Documents"], "Reports/2026/r29.pdf"))
        self.assertEqual(files[0]["modifiedTs"], 1766000029)
        self.assertEqual(files[0]["sizeBytes"], 29)
        self.assertEqual(files[1]["tresorId"], "Photos")
        self.assertEqual([row["modifiedTs"] for row in files], sorted((row["modifiedTs"] for row in files), reverse=True))

    def test_limit_option_and_global_default_are_clamped(self) -> None:
        self.make_files()
        self.assertEqual(len(self.recent("--limit", "12")["recentFiles"]), 12)
        self.assertEqual(len(self.recent("--limit", "3")["recentFiles"]), 10)
        self.assertEqual(len(self.recent(global_options=("--recent-limit", "15"))["recentFiles"]), 15)
        self.assertEqual(len(self.recent(global_options=("--recent-limit", "5"))["recentFiles"]), 10)

    def test_large_limit_is_capped(self) -> None:
        with mock.patch.object(recent, "scan_recent", return_value=recent.RecentScan([], False)) as scan:
            self.in_process("recent", "--limit", "500")
        self.assertEqual(scan.call_args.args[1], 100)

    def test_bad_limit_is_a_usage_error(self) -> None:
        proc = subprocess.run([sys.executable, "-I", "-B", str(HELPER), "recent", "--limit", "x"],
                              env=self.fake.env, capture_output=True, text=True, timeout=60)
        self.assertEqual(proc.returncode, 2)

    def test_scans_only_synced_folders_from_the_cache(self) -> None:
        self.recent()  # cold: calls tresors, warms the cache
        self.assertEqual(tresors_calls(self.fake.calls()), 1)
        self.fake.clear_calls()
        with mock.patch.object(recent, "scan_recent", return_value=recent.RecentScan([], False)) as scan:
            self.in_process("recent")
        self.assertEqual(tresors_calls(self.fake.calls()), 0)
        folders = list(scan.call_args.args[0])
        self.assertEqual(folders, [
            ("Documents", "Documents", self.folders["Documents"]),
            ("Photos", "Photos", self.folders["Photos"]),
        ])

    def test_truncated_passes_through(self) -> None:
        row = {"key": "k", "tresorId": "Documents", "tresorName": "Documents", "name": "a", "folder": "",
               "path": "/home/u/Tresorit/Documents/a", "modifiedTs": 1, "sizeBytes": 1}
        with mock.patch.object(recent, "scan_recent", return_value=recent.RecentScan([row], True)):
            payload = self.in_process("recent")
        self.assertEqual(payload["recentFiles"], [row])
        self.assertTrue(payload["truncated"])

    def test_cold_cache_and_tresors_failure(self) -> None:
        self.fake.fail("tresors", "CLIModalNotification")
        payload = self.recent()
        self.assertFalse(payload["ok"])
        self.assertEqual(payload["error"]["code"], "CLIModalNotification")
        self.assertEqual(payload["recentFiles"], [])

    def test_stopped(self) -> None:
        self.fake.update(running=False)
        payload = self.recent()
        self.assertTrue(payload["ok"])
        self.assertEqual(payload["recentFiles"], [])


if __name__ == "__main__":
    unittest.main()
