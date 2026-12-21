"""Tests for tresorit_helper.daemon_process: paused vs. unreachable by /proc."""

from __future__ import annotations

import os
import tempfile
import unittest
from pathlib import Path

from tresorit_helper import daemon_process
from tresorit_helper.daemon_process import DaemonProcess, find_daemon, read_status, refine_status
from tresorit_helper.parse import parse_status

UNREACHABLE = "Tresorit daemon:\tunreachable\nDrive mount path:\t-\nLogged in as:\t-\nRestriction state:\t-\n"
RUNNING = "Tresorit daemon:\trunning\nDrive mount path:\t-\nLogged in as:\tuser@example.com\nRestriction state:\tNormal\n"


class ProcCase(unittest.TestCase):
    def setUp(self) -> None:
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name) / "proc"
        self.root.mkdir()
        (self.root / "uptime").write_text("1000.00 900.00\n")
        self.env = {daemon_process.ENV_PROC_ROOT: str(self.root)}
        self.hertz = os.sysconf("SC_CLK_TCK")

    def process(
        self, pid: int, comm: str, argv0: str = "", started: float = 400.0, uid: int | None = None
    ) -> Path:
        folder = self.root / str(pid)
        folder.mkdir()
        owner = os.getuid() if uid is None else uid
        (folder / "status").write_text(f"Name:\t{comm}\nUmask:\t0022\nUid:\t{owner}\t{owner}\t{owner}\t{owner}\n")
        (folder / "comm").write_text(comm + "\n")
        (folder / "cmdline").write_bytes(argv0.encode() + b"\0--flag\0" if argv0 else b"")
        ticks = int(started * self.hertz)
        # The comm field may hold spaces and parentheses.
        (folder / "stat").write_text(f"{pid} ({comm}) x) S 1 1 1 0 -1 0 0 0 0 0 0 0 0 0 20 0 1 0 {ticks} 0 0\n")
        return folder


class FindDaemon(ProcCase):
    def test_no_daemon(self) -> None:
        self.process(10, "tresorit", "/home/u/.local/share/tresorit/tresorit")
        self.process(11, "tresorit-cli")
        self.assertEqual(find_daemon(self.env), DaemonProcess(found=False))

    def test_daemon_by_comm_with_age(self) -> None:
        self.process(12, "tresorit-daemon", started=400.0)
        found = find_daemon(self.env)
        self.assertTrue(found.found)
        self.assertAlmostEqual(found.age, 600.0, delta=1.0)

    def test_daemon_by_argv0_when_comm_differs(self) -> None:
        self.process(13, "worker", "/opt/x/tresorit-daemon")
        self.assertTrue(find_daemon(self.env).found)

    def test_youngest_daemon_counts(self) -> None:
        self.process(14, "tresorit-daemon", started=100.0)
        self.process(15, "tresorit-daemon", started=990.0)
        self.assertAlmostEqual(find_daemon(self.env).age, 10.0, delta=1.0)

    def test_other_users_daemon_does_not_count(self) -> None:
        self.process(16, "tresorit-daemon")
        self.assertFalse(find_daemon(self.env, uid=os.getuid() + 1).found)

    def test_uid_comes_from_the_status_file(self) -> None:
        # The folder belongs to us, but status says another user runs it.
        self.process(19, "tresorit-daemon", uid=os.getuid() + 1)
        self.assertFalse(find_daemon(self.env).found)

    def test_missing_status_does_not_count(self) -> None:
        folder = self.process(20, "tresorit-daemon")
        (folder / "status").unlink()
        self.assertFalse(find_daemon(self.env).found)

    def test_non_numeric_entries_are_ignored(self) -> None:
        (self.root / "self").mkdir()
        (self.root / "self" / "comm").write_text("tresorit-daemon\n")
        self.assertFalse(find_daemon(self.env).found)

    def test_unreadable_stat_gives_unknown_age(self) -> None:
        folder = self.process(17, "tresorit-daemon")
        (folder / "stat").write_text("garbage")
        self.assertEqual(find_daemon(self.env), DaemonProcess(found=True, age=None))

    def test_missing_root_is_unknown(self) -> None:
        env = {daemon_process.ENV_PROC_ROOT: str(self.root / "nowhere")}
        self.assertEqual(find_daemon(env), DaemonProcess(found=None))

    def test_real_proc_is_readable(self) -> None:
        # Read-only look at the real /proc: it must answer True or False.
        self.assertIn(find_daemon({}).found, (True, False))


class Partial(unittest.TestCase):
    def test_list_may_be_partial(self) -> None:
        self.assertTrue(daemon_process.list_may_be_partial(["Docs"], ["Docs", "Photos"], []))
        self.assertTrue(daemon_process.list_may_be_partial(["Docs"], ["Docs"], ["shared"]))
        self.assertFalse(daemon_process.list_may_be_partial(["DOCS", "Shared"], ["docs"], ["shared"]))
        self.assertFalse(daemon_process.list_may_be_partial([], [], []))

    def test_is_young(self) -> None:
        self.assertTrue(daemon_process.is_young(DaemonProcess(True, 60.0)))
        self.assertFalse(daemon_process.is_young(DaemonProcess(True, 600.0)))
        self.assertFalse(daemon_process.is_young(DaemonProcess(True, None)))
        self.assertFalse(daemon_process.is_young(DaemonProcess(None)))


class Refine(ProcCase):
    def test_unreachable_without_process_is_stopped(self) -> None:
        info = refine_status(parse_status(UNREACHABLE), DaemonProcess(found=False))
        self.assertEqual(info.daemon_state, "stopped")
        self.assertFalse(info.running)
        self.assertFalse(info.authenticated)

    def test_unreachable_with_process_or_unknown_stays(self) -> None:
        for process in (DaemonProcess(found=True, age=5.0), DaemonProcess(found=None)):
            with self.subTest(process=process):
                info = refine_status(parse_status(UNREACHABLE), process)
                self.assertEqual(info.daemon_state, "unreachable")

    def test_running_is_never_changed(self) -> None:
        info = refine_status(parse_status(RUNNING), DaemonProcess(found=False))
        self.assertEqual(info.daemon_state, "running")
        self.assertTrue(info.running)

    def test_read_status_scans_only_when_unreachable(self) -> None:
        self.assertEqual(read_status(UNREACHABLE, self.env).daemon_state, "stopped")
        self.process(18, "tresorit-daemon")
        self.assertEqual(read_status(UNREACHABLE, self.env).daemon_state, "unreachable")
        self.assertEqual(read_status(RUNNING, {daemon_process.ENV_PROC_ROOT: "/nowhere"}).daemon_state, "running")


if __name__ == "__main__":
    unittest.main()
