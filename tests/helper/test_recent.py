"""Tests for tresorit_helper.recent."""

from __future__ import annotations

import errno
import hashlib
import os
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock

from tresorit_helper import recent
from tresorit_helper.recent import scan_recent

BASE_TS = 1_766_150_000


def make_file(root: Path, rel: str, mtime: int, data: bytes = b"x") -> Path:
    path = root / rel
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(data)
    os.utime(path, (mtime, mtime))
    return path


class ScanRecentTest(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self._tmp.cleanup)
        self.tmp = Path(self._tmp.name)
        self.docs = self.tmp / "Documents"
        self.docs.mkdir()

    def folders(self) -> list[tuple[str, str, str]]:
        return [("t1", "Documents", str(self.docs))]

    def names(self, scan: recent.RecentScan) -> list[str]:
        return [row["name"] for row in scan.files]

    def test_orders_newest_first_and_shapes_rows(self) -> None:
        make_file(self.docs, "old.txt", BASE_TS)
        report = make_file(self.docs, "Reports/2026/report.pdf", BASE_TS + 20, b"1234")
        make_file(self.docs, "mid.txt", BASE_TS + 10)

        scan = scan_recent(self.folders(), 10)

        self.assertFalse(scan.truncated)
        self.assertEqual(self.names(scan), ["report.pdf", "mid.txt", "old.txt"])
        expected_key = hashlib.sha256(b"t1\0Reports/2026/report.pdf").hexdigest()
        self.assertEqual(
            scan.files[0],
            {
                "key": expected_key,
                "tresorId": "t1",
                "tresorName": "Documents",
                "name": "report.pdf",
                "folder": "Reports/2026",
                "path": str(report),
                "modifiedTs": BASE_TS + 20,
                "sizeBytes": 4,
            },
        )
        self.assertEqual(scan.files[1]["folder"], "")
        self.assertIsInstance(scan.files[1]["modifiedTs"], int)

    def test_limit_keeps_newest(self) -> None:
        for i in range(20):
            make_file(self.docs, f"d{i % 3}/f{i}.txt", BASE_TS + i)

        scan = scan_recent(self.folders(), 5)

        self.assertEqual(self.names(scan), [f"f{i}.txt" for i in (19, 18, 17, 16, 15)])
        self.assertFalse(scan.truncated)

    def test_zero_limit(self) -> None:
        make_file(self.docs, "a.txt", BASE_TS)
        self.assertEqual(scan_recent(self.folders(), 0), recent.RecentScan([], False))

    def test_skips_symlinked_files_and_dirs(self) -> None:
        outside = self.tmp / "outside"
        target = make_file(outside, "secret.txt", BASE_TS + 100)
        make_file(outside, "sub/deep.txt", BASE_TS + 100)
        make_file(self.docs, "real.txt", BASE_TS)
        os.symlink(target, self.docs / "link.txt")
        os.symlink(outside / "sub", self.docs / "linkdir")
        os.symlink(self.docs, self.docs / "loop")

        scan = scan_recent(self.folders(), 10)

        self.assertEqual(self.names(scan), ["real.txt"])

    def test_skips_tresorit_metadata_but_keeps_user_dotfiles(self) -> None:
        make_file(self.docs, ".tresorit/Temp/partial.bin", BASE_TS + 50)
        make_file(self.docs, ".Tresorit-other", BASE_TS + 50)
        make_file(self.docs, "sub/.tresorit/x", BASE_TS + 3)
        make_file(self.docs, ".gitignore", BASE_TS + 2)
        make_file(self.docs, ".notes/todo.md", BASE_TS + 1)
        make_file(self.docs, "a.txt", BASE_TS)

        scan = scan_recent(self.folders(), 10)

        # Only the tresor root's .tresorit* entries are Tresorit's.
        self.assertEqual(self.names(scan), ["x", ".gitignore", "todo.md", "a.txt"])

    def test_skips_non_regular_files(self) -> None:
        make_file(self.docs, "a.txt", BASE_TS)
        os.mkfifo(self.docs / "pipe")

        self.assertEqual(self.names(scan_recent(self.folders(), 10)), ["a.txt"])

    def test_multiple_tresors_merge(self) -> None:
        photos = self.tmp / "Photos"
        make_file(self.docs, "doc.txt", BASE_TS + 1)
        make_file(photos, "img.jpg", BASE_TS + 2)
        make_file(photos, "same/doc.txt", BASE_TS)

        scan = scan_recent(
            [("t1", "Documents", str(self.docs)), ("t2", "Photos", str(photos))], 10
        )

        self.assertEqual(
            [(r["tresorId"], r["tresorName"], r["name"]) for r in scan.files],
            [("t2", "Photos", "img.jpg"), ("t1", "Documents", "doc.txt"), ("t2", "Photos", "doc.txt")],
        )
        self.assertEqual(len({r["key"] for r in scan.files}), 3)

    def test_missing_root_is_ignored(self) -> None:
        make_file(self.docs, "a.txt", BASE_TS)
        scan = scan_recent(
            [("t0", "Gone", str(self.tmp / "missing")), ("t9", "Empty", "")] + self.folders(), 10
        )
        self.assertEqual(self.names(scan), ["a.txt"])
        self.assertFalse(scan.truncated)

    @unittest.skipIf(hasattr(os, "geteuid") and os.geteuid() == 0, "root ignores permissions")
    def test_unreadable_subdirectory_is_ignored(self) -> None:
        make_file(self.docs, "a.txt", BASE_TS)
        make_file(self.docs, "locked/b.txt", BASE_TS + 5)
        locked = self.docs / "locked"
        locked.chmod(0)
        self.addCleanup(locked.chmod, 0o755)

        scan = scan_recent(self.folders(), 10)

        self.assertEqual(self.names(scan), ["a.txt"])
        self.assertFalse(scan.truncated)

    def test_entry_limit_truncates(self) -> None:
        for i in range(10):
            make_file(self.docs, f"f{i}.txt", BASE_TS + i)

        scan = scan_recent(self.folders(), 100, max_entries=4)

        self.assertTrue(scan.truncated)
        self.assertEqual(len(scan.files), 4)

    def test_time_budget_truncates(self) -> None:
        for i in range(10):
            make_file(self.docs, f"f{i}.txt", BASE_TS + i)
        clock = iter(range(1000))  # each call advances one second

        with mock.patch.object(recent, "_now", lambda: float(next(clock))):
            scan = scan_recent(self.folders(), 100, time_budget_s=3.5)

        # Start t=0 (deadline 3.5), tresor share computed at t=1 (deadline
        # 1 + 2.5); entry checks at t=2,3 pass, t=4 stops.
        self.assertTrue(scan.truncated)
        self.assertEqual(len(scan.files), 2)

    def test_each_tresor_gets_its_own_entry_share(self) -> None:
        big = self.tmp / "Big"
        for i in range(30):
            make_file(big, f"f{i}.txt", BASE_TS)
        make_file(self.docs, "sub/small.txt", BASE_TS - 100)

        # 20 entries over 2 tresors: the flat Big folder gets 10 in round one,
        # Docs uses 2 of its 10, and Big resumes mid-folder with the other 8.
        scan = scan_recent(
            [("tb", "Big", str(big)), ("t1", "Documents", str(self.docs))], 100, max_entries=20
        )

        self.assertTrue(scan.truncated)
        self.assertIn("small.txt", self.names(scan))
        big_rows = [r["path"] for r in scan.files if r["tresorId"] == "tb"]
        self.assertEqual(len(big_rows), 18)
        self.assertEqual(len(set(big_rows)), 18)

    def test_unused_entry_share_passes_on(self) -> None:
        big = self.tmp / "Big"
        for i in range(30):
            make_file(big, f"f{i}.txt", BASE_TS)
        make_file(self.docs, "small.txt", BASE_TS - 100)

        scan = scan_recent(
            [("t1", "Documents", str(self.docs)), ("tb", "Big", str(big))], 100, max_entries=20
        )

        self.assertTrue(scan.truncated)
        self.assertEqual(sum(r["tresorId"] == "tb" for r in scan.files), 19)

    def test_each_tresor_gets_its_own_time_share(self) -> None:
        big = self.tmp / "Big"
        for i in range(10):
            make_file(big, f"f{i}.txt", BASE_TS)
        make_file(self.docs, "small.txt", BASE_TS - 100)
        clock = iter(range(1000))

        with mock.patch.object(recent, "_now", lambda: float(next(clock))):
            scan = scan_recent(
                [("tb", "Big", str(big)), ("t1", "Documents", str(self.docs))], 100,
                time_budget_s=10,
            )

        # Big: share computed at t=1 -> deadline 5.5, entries at t=2..5.
        # Docs: share computed at t=7 -> deadline 10, entry at t=8.
        self.assertTrue(scan.truncated)
        self.assertEqual(sum(r["tresorId"] == "tb" for r in scan.files), 4)
        self.assertIn("small.txt", self.names(scan))

    def _swap_on_open(self, target: Path, swap) -> mock._patch:
        real_open = os.open
        done = []

        def wrapped(path, flags, *args, **kwargs):
            if os.fspath(path) == str(target) and not done:
                done.append(True)
                swap()
            return real_open(path, flags, *args, **kwargs)

        return mock.patch.object(os, "open", wrapped)

    def test_dir_swapped_for_symlink_before_descent_is_not_followed(self) -> None:
        outside = self.tmp / "outside"
        make_file(outside, "secret.txt", BASE_TS + 100)
        make_file(self.docs, "a.txt", BASE_TS)
        sub = self.docs / "sub"
        make_file(sub, "b.txt", BASE_TS + 1)

        def swap() -> None:
            os.rename(sub, self.tmp / "moved")
            os.symlink(outside, sub)

        with self._swap_on_open(sub, swap):
            scan = scan_recent(self.folders(), 10)

        self.assertEqual(self.names(scan), ["a.txt"])

    def test_dir_replaced_by_other_dir_before_descent_is_skipped(self) -> None:
        make_file(self.docs, "a.txt", BASE_TS)
        sub = self.docs / "sub"
        make_file(sub, "b.txt", BASE_TS + 1)

        def swap() -> None:
            os.rename(sub, self.tmp / "moved")  # keeps the old inode alive
            make_file(sub, "intruder.txt", BASE_TS + 2)

        with self._swap_on_open(sub, swap):
            scan = scan_recent(self.folders(), 10)

        self.assertEqual(self.names(scan), ["a.txt"])

    def test_no_file_descriptors_leak(self) -> None:
        if not os.path.isdir("/proc/self/fd"):
            self.skipTest("needs /proc/self/fd")
        make_file(self.docs, "a.txt", BASE_TS)
        for d in range(5):
            make_file(self.docs, f"d{d}/x/y.txt", BASE_TS)
        sub = self.docs / "d0"
        before = len(os.listdir("/proc/self/fd"))

        def swap() -> None:
            os.rename(sub, self.tmp / "moved")
            sub.mkdir()

        with self._swap_on_open(sub, swap):
            scan_recent(self.folders(), 10)
        scan_recent(self.folders(), 10, max_entries=3)

        self.assertEqual(len(os.listdir("/proc/self/fd")), before)

    def test_name_too_long_marks_truncated(self) -> None:
        make_file(self.docs, "a.txt", BASE_TS)
        sub = self.docs / "sub"
        make_file(sub, "b.txt", BASE_TS + 1)
        real_open = os.open

        def failing(path, flags, *args, **kwargs):
            if os.fspath(path) == str(sub):
                raise OSError(errno.ENAMETOOLONG, "File name too long")
            return real_open(path, flags, *args, **kwargs)

        with mock.patch.object(os, "open", failing):
            scan = scan_recent(self.folders(), 10)

        self.assertEqual(self.names(scan), ["a.txt"])
        self.assertTrue(scan.truncated)

    def test_far_future_mtimes_are_ignored(self) -> None:
        now = int(time.time())
        make_file(self.docs, "bogus.txt", now + 2 * 86_400)
        make_file(self.docs, "skew.txt", now + 3600)
        make_file(self.docs, "a.txt", BASE_TS)

        self.assertEqual(self.names(scan_recent(self.folders(), 10)), ["skew.txt", "a.txt"])

    def test_pre_1970_mtime_is_floored(self) -> None:
        path = make_file(self.docs, "old.txt", 0)
        os.utime(path, ns=(-1_500_000_000, -1_500_000_000))
        if os.stat(path).st_mtime_ns != -1_500_000_000:
            self.skipTest("filesystem can't store pre-1970 times")

        self.assertEqual(scan_recent(self.folders(), 10).files[0]["modifiedTs"], -2)

    def test_rows_built_only_for_heap_entries(self) -> None:
        make_file(self.docs, "newest.txt", BASE_TS + 100)
        for i in range(20):
            make_file(self.docs, f"sub/f{i}.txt", BASE_TS + i)

        with mock.patch.object(recent, "file_key", wraps=recent.file_key) as key:
            scan = scan_recent(self.folders(), 1)

        # The root is listed before sub/, so nothing in sub/ beats newest.txt.
        self.assertEqual(self.names(scan), ["newest.txt"])
        self.assertEqual(key.call_count, 1)

    def test_symlinked_root_is_followed(self) -> None:
        make_file(self.docs, "sub/a.txt", BASE_TS)
        link = self.tmp / "DocsLink"
        os.symlink(self.docs, link)

        scan = scan_recent([("t1", "Documents", str(link))], 10)

        self.assertEqual(self.names(scan), ["a.txt"])
        self.assertEqual(scan.files[0]["path"], str(link / "sub" / "a.txt"))
        self.assertEqual(scan.files[0]["folder"], "sub")

    def test_non_utf8_names_are_skipped(self) -> None:
        make_file(self.docs, "a.txt", BASE_TS)
        try:
            (Path(os.fsdecode(os.fsencode(self.docs) + b"/bad\xff.txt"))).write_bytes(b"x")
        except OSError:
            self.skipTest("filesystem rejects non-UTF-8 names")

        self.assertEqual(self.names(scan_recent(self.folders(), 10)), ["a.txt"])


if __name__ == "__main__":
    unittest.main()
