"""Tests for the fake tresorit-cli (tests/fake_cli)."""

from __future__ import annotations

import fcntl
import os
import signal
import stat
import subprocess
import tempfile
import threading
import time
import unittest
from pathlib import Path

from unittest import mock

from tests.fake_cli import fake as fake_module
from tests.fake_cli.fake import CLI_PATH, FakeCli, check_sandbox_root, scenario_names

FIXTURES = Path(__file__).resolve().parents[1] / "fixtures" / "cli"

# Fixture slug -> fake argv (scenario-independent ones).
SLUG_ARGS = {
    "status": ["-p", "status"],
    "tresors": ["-p", "tresors"],
    "transfers": ["-p", "transfers"],
    "transfers-files": ["-p", "transfers", "--files"],
    "transfers-tresor-missing": ["-p", "transfers", "--tresor", "__no_such_tresor__"],
    "logging-status": ["-p", "logging", "--status"],
    "proxy-status": ["-p", "proxy", "--status"],
}


def first_synced_label(scenario: str) -> str:
    """The first row of the scenario's `transfers` fixture (what T3 captured with --tresor)."""
    return (FIXTURES / scenario / "transfers.stdout").read_text().splitlines()[0].split("\t")[0]


def fixture(scenario: str, slug: str) -> tuple[str, int]:
    folder = FIXTURES / scenario
    return (folder / f"{slug}.stdout").read_text(), int((folder / f"{slug}.exit").read_text())


class FakeCliCase(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)

    def fake(self, scenario: str = "live") -> FakeCli:
        return FakeCli(self.root, scenario)

    def make_dir(self, name: str) -> str:
        path = self.root / name
        path.mkdir(parents=True)
        return str(path)

    def assertOk(self, result: subprocess.CompletedProcess[str]) -> None:
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def assertCliError(self, result: subprocess.CompletedProcess[str], code: str) -> None:
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertTrue(
            result.stdout.startswith(f"Error code:\t{code}\nDescription:\t"), result.stdout
        )
        self.assertTrue(result.stdout.endswith("\nTrace:\t-\n"), result.stdout)


class FixtureParityTest(FakeCliCase):
    def test_every_fixture_scenario_has_a_starting_state(self) -> None:
        folders = {path.name for path in FIXTURES.iterdir() if path.is_dir()} - {"error-codes", "drive-errors"}
        self.assertEqual(folders, set(scenario_names()))

    def test_output_matches_fixtures(self) -> None:
        for scenario in scenario_names():
            fake = self.fake(scenario)
            slugs = sorted(path.stem for path in (FIXTURES / scenario).glob("*.stdout"))
            self.assertTrue({"status", "tresors", "transfers", "transfers-files"} <= set(slugs))
            for slug in slugs:
                if slug in ("help", "file-request-list"):
                    continue  # Not emulated.
                if slug in SLUG_ARGS:
                    args = SLUG_ARGS[slug]
                elif slug == "transfers-tresor":
                    args = ["-p", "transfers", "--tresor", first_synced_label(scenario)]
                elif slug == "transfers-files-tresor":
                    args = ["-p", "transfers", "--files", "--tresor", first_synced_label(scenario)]
                else:
                    self.fail(f"no fake command for fixture {scenario}/{slug}")
                with self.subTest(scenario=scenario, slug=slug):
                    stdout, exit_code = fixture(scenario, slug)
                    result = fake.run(*args)
                    self.assertEqual(result.stdout, stdout)
                    self.assertEqual(result.returncode, exit_code)
                    self.assertEqual(result.stderr, "")

    def test_injected_error_codes_match_fixtures(self) -> None:
        fake = self.fake()
        for path in sorted((FIXTURES / "error-codes").glob("*.stdout")):
            code = path.stem
            with self.subTest(code=code):
                fake.fail("status", code)
                stdout, exit_code = fixture("error-codes", code)
                result = fake.run("-p", "status")
                self.assertEqual(result.stdout, stdout)
                self.assertEqual(result.returncode, exit_code)

    def test_reads_do_not_change_state(self) -> None:
        fake = self.fake("syncing")
        before = fake.state()
        for args in SLUG_ARGS.values():
            fake.run(*args)
        self.assertEqual(fake.state(), before)


class DaemonAndAccountTest(FakeCliCase):
    def test_stop_and_start(self) -> None:
        fake = self.fake()
        self.assertOk(fake.run("stop"))
        self.assertEqual(fake.run("-p", "status").stdout, fixture("stopped", "status")[0])
        self.assertCliError(fake.run("-p", "tresors"), "CLIDaemonNotRunning")
        self.assertOk(fake.run("stop"))  # idempotent, like the real CLI
        self.assertOk(fake.run("start"))
        self.assertOk(fake.run("start"))
        self.assertEqual(fake.run("-p", "status").stdout, fixture("live", "status")[0])
        self.assertEqual(fake.run("-p", "tresors").stdout, fixture("live", "tresors")[0])

    def test_proc_follows_the_daemon(self) -> None:
        # The helper tells paused from hung by this (TRESORIT_PROC_ROOT).
        fake = self.fake()
        proc = Path(fake.env["TRESORIT_PROC_ROOT"])
        daemon = proc / "4242" / "comm"
        self.assertEqual(daemon.read_text(), "tresorit-daemon\n")
        self.assertEqual((proc / "4241" / "comm").read_text(), "tresorit\n")  # the app never counts
        self.assertOk(fake.run("stop"))
        self.assertFalse(daemon.exists())
        self.assertOk(fake.run("start"))
        self.assertTrue(daemon.exists())
        fake.update(running=False)  # state edits from the test update it too
        self.assertFalse(daemon.exists())

    def test_unreachable_while_the_process_runs(self) -> None:
        fake = self.fake()
        fake.update(reachable=False)
        self.assertTrue(fake.run("-p", "status").stdout.startswith("Tresorit daemon:\tunreachable\n"))
        self.assertCliError(fake.run("-p", "tresors"), "CLIDaemonNotRunning")
        self.assertTrue((Path(fake.env["TRESORIT_PROC_ROOT"]) / "4242").is_dir())

    def test_tresors_loaded_lists_the_first_n(self) -> None:
        fake = self.fake()
        full = fake.run("-p", "tresors").stdout.splitlines()
        fake.update(tresorsLoaded=2)
        self.assertEqual(fake.run("-p", "tresors").stdout.splitlines(), full[:2])

    def test_logout_keeps_sync_config_and_login_restores_it(self) -> None:
        fake = self.fake("drive-mounted")
        self.assertOk(fake.run("logout"))
        self.assertEqual(fake.run("-p", "status").stdout, fixture("signed-out", "status")[0])
        self.assertCliError(fake.run("-p", "transfers"), "CLINotLoggedIn")
        self.assertCliError(fake.run("logout"), "CLINotLoggedIn")
        result = fake.run(
            "login", "--email", "user@example.com", "--password-on-stdin", input="secret\n"
        )
        self.assertOk(result)
        self.assertIn("Logged in as:\tuser@example.com\n", fake.run("-p", "status").stdout)
        self.assertIn("Drive mount path:\t-\n", fake.run("-p", "status").stdout)
        self.assertEqual(fake.run("-p", "tresors").stdout, fixture("drive-mounted", "tresors")[0])

    def test_unlink_clears_sync_paths(self) -> None:
        fake = self.fake()
        self.assertOk(fake.run("logout", "--unlink"))
        self.assertTrue(fake.state()["unlinked"])
        self.assertOk(fake.run("login", "--sso"))
        self.assertNotIn("/home/u/", fake.run("-p", "tresors").stdout)
        self.assertEqual(fake.run("-p", "transfers").stdout, "")

    def test_wipe_is_refused(self) -> None:
        fake = self.fake()
        before = fake.state()
        result = fake.run("logout", "--wipe")
        self.assertEqual(result.returncode, 2)
        self.assertEqual(fake.state(), before)

    def test_login_rules(self) -> None:
        fake = self.fake("signed-out")
        fake.update(login={"email": "user@example.com", "password": "pw", "totp": "123456"})
        args = ["login", "--email", "user@example.com", "--password-on-stdin"]
        self.assertCliError(fake.run(*args, input="wrong\n"), "CLIBadPasswordOrEmail")
        self.assertCliError(
            fake.run("login", "--email", "other@example.com", "--password-on-stdin", input="pw\n"),
            "CLIBadPasswordOrEmail",
        )
        self.assertCliError(fake.run(*args, input="pw\n"), "CLIInvalidTwoFactor")
        self.assertCliError(fake.run(*args, "--totp", "000000", input="pw\n"), "CLIInvalidTwoFactor")
        self.assertIsNone(fake.state()["account"])
        self.assertOk(fake.run(*args, "--totp", "123456", input="pw\n"))
        self.assertEqual(fake.state()["account"], "user@example.com")
        self.assertCliError(fake.run(*args, "--totp", "123456", input="pw\n"), "CLIAlreadyLoggedIn")

    def test_login_needs_daemon(self) -> None:
        fake = self.fake("signed-out")
        fake.update(running=False)
        self.assertCliError(fake.run("login", "--sso"), "CLIDaemonNotRunning")

    def test_sso_login_uses_scenario_account(self) -> None:
        fake = self.fake("signed-out")
        fake.update(login={"ssoAccount": "sso@example.com"})
        self.assertOk(fake.run("login", "--sso"))
        self.assertIn("Logged in as:\tsso@example.com\n", fake.run("-p", "status").stdout)


class SyncTest(FakeCliCase):
    def test_start_and_stop_sync(self) -> None:
        fake = self.fake("restricted")
        target = self.make_dir("Shared Projects")
        self.assertOk(fake.run("sync", "--start", "Shared Projects", "--path", target))
        self.assertIn(f"Shared Projects\t{target}\towner1@example.com\n", fake.run("-p", "tresors").stdout)
        self.assertIn("Shared Projects\tidle\t0\t0\n", fake.run("-p", "transfers").stdout)
        self.assertCliError(
            fake.run("sync", "--start", "Shared Projects", "--path", target), "CLIAlreadySynced"
        )
        self.assertOk(fake.run("-p", "sync", "--stop", "Shared Projects"))
        self.assertIn("Shared Projects\t-\towner1@example.com\n", fake.run("-p", "tresors").stdout)
        self.assertCliError(fake.run("sync", "--stop", "Shared Projects"), "CLITresorNotSynced")

    def test_stop_removes_active_files(self) -> None:
        fake = self.fake("syncing")
        self.assertOk(fake.run("sync", "--stop", "Photos"))
        files = fake.run("-p", "transfers", "--files").stdout
        self.assertNotIn("Photos\t", files)
        self.assertIn("Documents\t", files)

    def test_unknown_and_ambiguous_tresors(self) -> None:
        fake = self.fake("duplicates")
        target = self.make_dir("p")
        self.assertCliError(fake.run("sync", "--start", "Nope", "--path", target), "CLIInvalidTresorId")
        self.assertCliError(fake.run("sync", "--start", "Projects", "--path", target), "CLIAmbiguousTresorId")
        # The printed label is not an id: callers must extract the id (assumed CLI behaviour).
        self.assertCliError(fake.run("sync", "--start", "Projects (id2)", "--path", target), "CLIInvalidTresorId")
        self.assertOk(fake.run("sync", "--start", "id2", "--path", target))
        self.assertIn(f"Projects (id2)\t{target}\t", fake.run("-p", "tresors").stdout)
        self.assertCliError(fake.run("sync", "--stop", "Projects (id2)"), "CLIInvalidTresorId")
        self.assertOk(fake.run("sync", "--stop", "id2"))
        self.assertOk(fake.run("sync", "--stop", "Notes (draft)"))

    def test_invalid_paths(self) -> None:
        fake = self.fake("restricted")
        name = "Shared Projects"
        missing = str(self.root / "missing")
        a_file = self.root / "file"
        a_file.write_text("x")
        for path in ("", "relative/dir", missing, str(a_file)):
            with self.subTest(path=path):
                self.assertCliError(fake.run("sync", "--start", name, "--path", path), "CLIInvalidSyncPath")
        self.assertCliError(fake.run("sync", "--start", name), "CLIInvalidSyncPath")
        if os.geteuid() != 0:
            readonly = self.make_dir("readonly")
            os.chmod(readonly, stat.S_IRUSR | stat.S_IXUSR)
            self.addCleanup(os.chmod, readonly, stat.S_IRWXU)
            self.assertCliError(fake.run("sync", "--start", name, "--path", readonly), "CLIInvalidSyncPath")
        self.assertIsNone(fake.tresor(name)["syncPath"])

    def test_overlapping_paths(self) -> None:
        fake = self.fake("restricted")
        outer = self.make_dir("outer")
        inner = self.make_dir("outer/inner")
        data = fake.state()
        data["tresors"][0]["syncPath"] = inner
        fake.set_state(data)
        self.assertCliError(fake.run("sync", "--start", "Shared Projects", "--path", outer), "CLICantSyncTresor")
        self.assertCliError(fake.run("sync", "--start", "Shared Projects", "--path", inner), "CLICantSyncTresor")
        fake.update(drive=outer)
        self.assertCliError(
            fake.run("sync", "--start", "Shared Projects", "--path", self.make_dir("outer/other")),
            "CLIInvalidSyncPath",
        )

    def test_needs_daemon_and_account(self) -> None:
        target = self.make_dir("t")
        fake = self.fake("stopped")
        self.assertCliError(fake.run("sync", "--start", "Shared Projects", "--path", target), "CLIDaemonNotRunning")
        self.assertCliError(fake.run("drive", "--unmount"), "CLIDaemonNotRunning")
        fake = FakeCli(self.root / "second", "signed-out")
        self.assertCliError(fake.run("sync", "--stop", "Documents"), "CLINotLoggedIn")

    def test_transfers_for_one_tresor(self) -> None:
        fake = self.fake("syncing")
        self.assertEqual(fake.run("-p", "transfers", "--tresor", "Photos").stdout, "Photos\tindexing\t2\t0\n")
        files = fake.run("-p", "transfers", "--files", "--tresor", "Photos").stdout
        self.assertEqual(len(files.splitlines()), 2)
        self.assertCliError(fake.run("-p", "transfers", "--tresor", "Shared Projects"), "CLITresorNotSynced")


class DriveTest(FakeCliCase):
    def test_mount_creates_folder_and_unmount(self) -> None:
        fake = self.fake()
        mount = self.root / "TresoritDrive"
        self.assertOk(fake.run("drive", "--mount", str(mount)))
        self.assertTrue(mount.is_dir())
        self.assertIn(f"Drive mount path:\t{mount}\n", fake.run("-p", "status").stdout)
        self.assertOk(fake.run("drive", "--unmount"))
        self.assertIn("Drive mount path:\t-\n", fake.run("-p", "status").stdout)

    def test_invalid_mount_paths(self) -> None:
        fake = self.fake()
        synced = self.make_dir("synced")
        data = fake.state()
        data["tresors"][2]["syncPath"] = synced
        fake.set_state(data)
        for path in ("relative", str(self.root / "no" / "parent"), f"{synced}/drive"):
            with self.subTest(path=path):
                self.assertCliError(fake.run("drive", "--mount", path), "CLIInvalidDriveMountPath")
        self.assertEqual(fake.state()["drive"], "")

    def test_drive_needs_fuse_is_switchable(self) -> None:
        fake = self.fake()
        mount = self.root / "TresoritDrive"
        fake.drive_needs_fuse()
        result = fake.run("-p", "drive", "--mount", str(mount))
        stdout, exit_code = fixture("drive-errors", "drive-mount-no-fuse")
        self.assertEqual((result.stdout, result.returncode, result.stderr), (stdout, exit_code, ""))
        self.assertTrue(mount.is_dir())  # created before the mount failed, like the real CLI
        self.assertEqual(fake.state()["drive"], "")
        self.assertTrue(fake.state()["driveNeedsFuse"])  # stays on
        fake.drive_needs_fuse(False)
        self.assertOk(fake.run("drive", "--mount", str(mount)))
        self.assertEqual(fake.state()["drive"], str(mount))


class ScriptingTest(FakeCliCase):
    def test_failure_rules_are_matched_by_token_prefix(self) -> None:
        fake = self.fake("restricted")
        target = self.make_dir("t")
        fake.fail("sync --start 'Shared Projects'", "CLICantSyncTresor", description="custom text")
        result = fake.run("sync", "--start", "Shared Projects", "--path", target)
        self.assertEqual(
            result.stdout, "Error code:\tCLICantSyncTresor\nDescription:\tcustom text\nTrace:\t-\n"
        )
        self.assertIsNone(fake.tresor("Shared Projects")["syncPath"])
        # Other commands are unaffected; the rule stays until removed.
        self.assertOk(fake.run("-p", "status"))
        self.assertEqual(fake.run("sync", "--start", "Shared Projects", "--path", target).returncode, 1)

    def test_most_specific_rule_wins_and_times_expire(self) -> None:
        fake = self.fake("restricted")
        target = self.make_dir("t")
        fake.fail("sync *", "CLIForbiddenByPolicy")
        fake.fail("sync --start *", "CLIUserRestricted", times=1)
        self.assertCliError(fake.run("sync", "--start", "Shared Projects", "--path", target), "CLIUserRestricted")
        self.assertNotIn("sync --start *", fake.state()["failures"])
        self.assertCliError(fake.run("sync", "--start", "Shared Projects", "--path", target), "CLIForbiddenByPolicy")
        self.assertCliError(fake.run("sync", "--stop", "Documents"), "CLIForbiddenByPolicy")

    def test_failure_raw_output_and_exit(self) -> None:
        fake = self.fake()
        fake.fail("status", "x", stdout="garbage\n", stderr="boom\n", exit=7)
        result = fake.run("-p", "status")
        self.assertEqual((result.stdout, result.stderr, result.returncode), ("garbage\n", "boom\n", 7))

    def test_delay_before(self) -> None:
        fake = self.fake()
        fake.delay("stop", 5)
        with self.assertRaises(subprocess.TimeoutExpired):
            fake.run("stop", timeout=0.5)
        self.assertTrue(fake.state()["running"])  # killed before it ran
        fake.delay("status", 0.3)
        start = time.monotonic()
        self.assertOk(fake.run("-p", "status"))
        self.assertGreaterEqual(time.monotonic() - start, 0.3)

    def test_delay_after_applies_the_mutation(self) -> None:
        fake = self.fake()
        fake.delay("stop", 5, after=True)
        with self.assertRaises(subprocess.TimeoutExpired):
            fake.run("stop", timeout=1)
        self.assertFalse(fake.state()["running"])

    def test_call_log(self) -> None:
        fake = self.fake()
        fake.run("-p", "status")
        fake.run("-p", "transfers", "--files")
        fake.run("logout", "--unlink")
        self.assertEqual(
            fake.calls(),
            [["-p", "status"], ["-p", "transfers", "--files"], ["logout", "--unlink"]],
        )
        record = fake.call_records()[0]
        self.assertIsInstance(record["ts"], float)
        fake.clear_calls()
        self.assertEqual(fake.calls(), [])

    def test_password_is_not_logged(self) -> None:
        fake = self.fake("signed-out")
        fake.run("login", "--email", "user@example.com", "--password-on-stdin", input="hunter2\n")
        self.assertNotIn("hunter2", fake.log_path.read_text())

    def test_selected_through_env(self) -> None:
        fake = self.fake()
        self.assertEqual(fake.env["TRESORIT_CLI"], str(CLI_PATH))
        self.assertTrue(os.access(CLI_PATH, os.X_OK))
        result = subprocess.run(
            [fake.env["TRESORIT_CLI"], "-p", "status"], env=fake.env,
            capture_output=True, text=True, check=False,
        )
        self.assertOk(result)

    def test_usage_errors(self) -> None:
        fake = self.fake()
        for args in (["bogus"], ["sync", "--start", "Documents", "--stop", "Documents"], ["drive"], ["status", "--nope"]):
            with self.subTest(args=args):
                result = fake.run(*args)
                self.assertEqual(result.returncode, 2)
                self.assertIn("fake tresorit-cli", result.stderr)
        self.assertEqual(fake.run("--help").returncode, 1)
        env = dict(fake.env)
        del env["FAKE_TRESORIT_STATE"]
        result = subprocess.run([str(CLI_PATH), "status"], env=env, capture_output=True, text=True, check=False)
        self.assertEqual(result.returncode, 2)

    def test_parallel_mutations_do_not_lose_updates(self) -> None:
        fake = self.fake("many-tresors")
        data = fake.state()
        unsynced = [row["name"] for row in data["tresors"] if not row["syncPath"]][:8]
        processes = [
            subprocess.Popen(
                [str(CLI_PATH), "sync", "--start", name, "--path", self.make_dir(f"par/{name}")],
                env=fake.env, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
            )
            for name in unsynced
        ]
        for process in processes:
            process.communicate(timeout=30)
            self.assertEqual(process.returncode, 0)
        synced = {row["name"] for row in fake.state()["tresors"] if row["syncPath"]}
        self.assertTrue(set(unsynced) <= synced)



class SandboxTest(FakeCliCase):
    def outside(self) -> str:
        """An existing folder next to (not inside) the sandbox."""
        folder = tempfile.mkdtemp(prefix="fake-outside-")
        self.addCleanup(os.rmdir, folder)
        return folder

    def assertRefused(self, result: subprocess.CompletedProcess[str]) -> None:
        self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
        self.assertIn("REFUSED", result.stderr)
        self.assertEqual(result.stdout, "")

    def test_env_points_home_and_xdg_into_the_sandbox(self) -> None:
        fake = self.fake()
        root = str(self.root.resolve())
        for name in ("HOME", "XDG_STATE_HOME", "XDG_CONFIG_HOME", "XDG_DATA_HOME", "XDG_CACHE_HOME"):
            with self.subTest(name=name):
                self.assertTrue(fake.env[name].startswith(root + os.sep), fake.env[name])
                self.assertTrue(os.path.isdir(fake.env[name]))
        self.assertEqual(fake.env["FAKE_TRESORIT_ROOT"], root)
        self.assertEqual(fake.env["XDG_STATE_HOME"], os.path.join(fake.env["HOME"], ".local", "state"))

    def test_overrides_win(self) -> None:
        fake = FakeCli(self.root, "live", overrides={"XDG_STATE_HOME": str(self.root / "elsewhere")})
        self.assertEqual(fake.env["XDG_STATE_HOME"], str(self.root / "elsewhere"))

    def test_path_drops_tresorit_folders(self) -> None:
        with_cli = self.root / "bin-with-cli"
        with_cli.mkdir()
        (with_cli / "tresorit-cli").write_text("")
        plain = self.root / "bin"
        plain.mkdir()
        base = {"PATH": os.pathsep.join([str(with_cli), "/opt/Tresorit/bin", str(plain), "/usr/bin"])}
        fake = FakeCli(self.root / "sandbox", "live", base_env=base)
        self.assertEqual(fake.env["PATH"], os.pathsep.join([str(plain), "/usr/bin"]))

    def test_drive_mount_outside_is_refused(self) -> None:
        fake = self.fake()
        sibling = os.path.join(os.path.dirname(self.outside()), "fake-sibling-drive")
        for path in (sibling, "/"):
            with self.subTest(path=path):
                self.assertRefused(fake.run("drive", "--mount", path))
        self.assertFalse(os.path.exists(sibling))
        self.assertEqual(fake.state()["drive"], "")

    def test_sync_path_outside_is_refused(self) -> None:
        fake = self.fake("restricted")
        before = fake.state()
        self.assertRefused(fake.run("sync", "--start", "Shared Projects", "--path", self.outside()))
        link = self.root / "link"
        link.symlink_to(self.outside())
        self.assertRefused(fake.run("sync", "--start", "Shared Projects", "--path", str(link)))
        self.assertRefused(fake.run("sync", "--start", "Shared Projects", "--path", str(self.root)))
        self.assertEqual(fake.state(), before)

    def test_bad_root_state_or_log_is_refused(self) -> None:
        fake = self.fake()
        real_home_parent = os.path.dirname(os.path.realpath(os.path.expanduser("~")))
        cases = {
            "no root": {"FAKE_TRESORIT_ROOT": ""},
            "relative root": {"FAKE_TRESORIT_ROOT": "sandbox"},
            "slash root": {"FAKE_TRESORIT_ROOT": "/"},
            "root above home": {"FAKE_TRESORIT_ROOT": real_home_parent},
            "state outside": {"FAKE_TRESORIT_STATE": os.path.join(self.outside(), "s.json")},
            "log outside": {"FAKE_TRESORIT_LOG": os.path.join(self.outside(), "log")},
        }
        for name, change in cases.items():
            with self.subTest(case=name):
                env = dict(fake.env, **change)
                result = subprocess.run(
                    [str(CLI_PATH), "-p", "status"], env=env, capture_output=True, text=True, check=False
                )
                self.assertRefused(result)
        self.assertEqual(fake.calls(), [])

    def test_missing_or_malformed_state(self) -> None:
        fake = self.fake()
        fake.state_path.write_text("{not json")
        result = fake.run("-p", "status")
        self.assertEqual(result.returncode, 2)
        self.assertIn("state file unreadable", result.stderr)
        self.assertNotIn("Traceback", result.stderr)
        fake.state_path.write_text("[]")
        self.assertEqual(fake.run("-p", "status").returncode, 2)
        missing = fake.dir / "missing.json"
        result = subprocess.run(
            [str(CLI_PATH), "-p", "status"], env=dict(fake.env, FAKE_TRESORIT_STATE=str(missing)),
            capture_output=True, text=True, check=False,
        )
        self.assertEqual(result.returncode, 2)
        self.assertIn("state file not found", result.stderr)
        self.assertFalse(Path(f"{missing}.lock").exists())


class RuleKeyTest(FakeCliCase):
    def bracket_fake(self) -> FakeCli:
        fake = self.fake("restricted")
        with fake.edit() as data:
            data["tresors"] = [
                {"name": "Foo 1", "syncPath": None, "owner": "user@example.com"},
                {"name": "Foo [1]", "syncPath": None, "owner": "user@example.com"},
            ]
        return fake

    def start(self, fake: FakeCli, name: str) -> subprocess.CompletedProcess[str]:
        return fake.run("sync", "--start", name, "--path", self.make_dir(f"d/{len(fake.calls())}"))

    def test_argv_list_key_is_literal(self) -> None:
        fake = self.bracket_fake()
        fake.fail(["sync", "--start", "Foo [1]"], "CLIForbiddenByPolicy")
        self.assertCliError(self.start(fake, "Foo [1]"), "CLIForbiddenByPolicy")
        self.assertOk(self.start(fake, "Foo 1"))

    def test_exact_token_beats_pattern(self) -> None:
        fake = self.bracket_fake()
        fake.fail("sync --start 'Foo [1]'", "CLIForbiddenByPolicy")
        self.assertCliError(self.start(fake, "Foo [1]"), "CLIForbiddenByPolicy")

    def test_exact_rule_is_more_specific_than_glob(self) -> None:
        fake = self.bracket_fake()
        fake.fail("sync --start 'Foo*'", "CLIUserRestricted")
        fake.fail(["sync", "--start", "Foo 1"], "CLIForbiddenByPolicy")
        self.assertCliError(self.start(fake, "Foo 1"), "CLIForbiddenByPolicy")
        self.assertCliError(self.start(fake, "Foo [1]"), "CLIUserRestricted")

    def test_unparseable_keys_raise(self) -> None:
        fake = self.fake()
        for key in ("sync --start 'Foo", "", "-p"):
            with self.subTest(key=key), self.assertRaises(ValueError):
                fake.fail(key, "CLIForbiddenByPolicy")
        with self.assertRaises(ValueError):
            fake.delay([], 1)
        fake.update(failures={"sync --start 'Foo": {"code": "CLIForbiddenByPolicy"}})
        result = fake.run("-p", "status")
        self.assertEqual(result.returncode, 2)
        self.assertIn("rule key doesn't parse", result.stderr)


class InteractiveAndSignalTest(FakeCliCase):
    def test_two_factor_prompt_reads_second_line(self) -> None:
        fake = self.fake("signed-out")
        fake.update(login={"email": "user@example.com", "password": "pw", "totp": "123456"})
        args = ["login", "--email", "user@example.com", "--password-on-stdin"]
        result = fake.run(*args, input="pw\n000000\n")
        self.assertCliError(result, "CLIInvalidTwoFactor")
        self.assertIn("Two-factor authentication code:", result.stderr)
        self.assertOk(fake.run(*args, input="pw\n123456\n"))
        self.assertEqual(fake.state()["account"], "user@example.com")

    def test_ignore_term_needs_kill(self) -> None:
        fake = self.fake()
        fake.delay("stop", 30, ignore_term=True)
        process = fake.popen("stop")
        self.addCleanup(process.kill)
        deadline = time.monotonic() + 10
        while not self._ignores_term(process.pid):
            self.assertLess(time.monotonic(), deadline, "fake never ignored SIGTERM")
            time.sleep(0.02)
        process.terminate()
        with self.assertRaises(subprocess.TimeoutExpired):
            process.wait(timeout=0.5)
        process.kill()
        self.assertEqual(process.wait(timeout=5), -signal.SIGKILL)
        process.communicate()
        self.assertTrue(fake.state()["running"])

    def test_without_ignore_term_terminate_works(self) -> None:
        fake = self.fake()
        fake.delay("stop", 30)
        process = fake.popen("stop")
        self.addCleanup(process.kill)
        while not fake.calls():
            time.sleep(0.02)
        process.terminate()
        self.assertEqual(process.wait(timeout=5), -signal.SIGTERM)
        process.communicate()

    @staticmethod
    def _ignores_term(pid: int) -> bool:
        with open(f"/proc/{pid}/status", encoding="utf-8") as handle:
            for line in handle:
                if line.startswith("SigIgn:"):
                    return bool(int(line.split()[1], 16) & (1 << (signal.SIGTERM - 1)))
        return False


class HelperApiTest(FakeCliCase):
    def test_state_edits_wait_for_the_lock(self) -> None:
        fake = self.fake()
        done = threading.Event()
        with open(fake.lock_path, "a+") as handle:
            fcntl.flock(handle, fcntl.LOCK_EX)
            worker = threading.Thread(target=lambda: (fake.update(drive="x"), done.set()))
            worker.start()
            self.assertFalse(done.wait(0.3))
            fcntl.flock(handle, fcntl.LOCK_UN)
        worker.join(5)
        self.assertTrue(done.is_set())
        self.assertEqual(fake.state()["drive"], "x")

    def test_clear_calls_waits_for_the_log_lock(self) -> None:
        fake = self.fake()
        fake.run("-p", "status")
        done = threading.Event()
        with open(fake.log_path, "a") as handle:
            fcntl.flock(handle, fcntl.LOCK_EX)
            worker = threading.Thread(target=lambda: (fake.clear_calls(), done.set()))
            worker.start()
            self.assertFalse(done.wait(0.3))
            fcntl.flock(handle, fcntl.LOCK_UN)
        worker.join(5)
        self.assertEqual(fake.calls(), [])

    def test_respond_for_other_daemon_states(self) -> None:
        fake = self.fake()
        fake.respond(
            "status",
            "Tresorit daemon:\tstarting\nDrive mount path:\t-\nLogged in as:\t-\nRestriction state:\t-\n",
        )
        result = fake.run("-p", "status")
        self.assertOk(result)
        self.assertTrue(result.stdout.startswith("Tresorit daemon:\tstarting\n"))

    def test_respond_for_synced_tresor_without_transfers_row(self) -> None:
        fake = self.fake("syncing")
        fake.respond("transfers", "Documents\tsyncing\t5\t0\n", times=1)
        self.assertEqual(fake.run("-p", "transfers").stdout, "Documents\tsyncing\t5\t0\n")
        self.assertIn("Photos\t", fake.run("-p", "transfers").stdout)  # rule used up

    def test_materialize_sync_paths(self) -> None:
        fake = self.fake("drive-mounted")
        moved = fake.materialize_sync_paths()
        home = fake.env["HOME"]
        self.assertEqual(
            moved,
            {"Documents": f"{home}/Tresorit/Documents", "Photos": f"{home}/Tresorit/Photos"},
        )
        for path in moved.values():
            self.assertTrue(os.path.isdir(path))
        self.assertEqual(fake.state()["drive"], f"{home}/TresoritDrive")
        self.assertIn(f"Documents\t{home}/Tresorit/Documents\t", fake.run("-p", "tresors").stdout)
        # The materialized folders are inside the sandbox, so syncing there works.
        self.assertOk(fake.run("sync", "--stop", "Documents"))
        self.assertOk(fake.run("sync", "--start", "Documents", "--path", moved["Documents"]))

    def test_materialize_keeps_odd_names_and_other_roots(self) -> None:
        fake = self.fake("markup-names")
        with fake.edit() as data:
            data["tresors"][1]["syncPath"] = "/srv/data/Bold"
        moved = fake.materialize_sync_paths()
        self.assertEqual(moved["<img src=x>"], f"{fake.env['HOME']}/Tresorit/<img src=x>")
        self.assertEqual(moved["<b>Bold</b>"], str(fake.root / "sync" / "1-Bold"))
        self.assertTrue(all(os.path.isdir(path) for path in moved.values()))


class Revision2Test(FakeCliCase):
    """Second review: sandbox escapes and session isolation."""

    def box(self, scenario: str = "live") -> FakeCli:
        # The sandbox is a subfolder, so its parent (self.root) is a throwaway
        # place where an escape would land and can be detected.
        return FakeCli(self.root / "box", scenario)

    def test_materialize_refuses_dotdot_escapes(self) -> None:
        for field in ("syncPath", "drive"):
            with self.subTest(field=field):
                fake = self.box("drive-mounted")
                with fake.edit() as data:
                    if field == "drive":
                        data["drive"] = "/home/u/../../escaped-drive"
                    else:
                        data["tresors"][1]["syncPath"] = "/home/u/../../escaped-dir"
                before = fake.state()
                with self.assertRaises(ValueError):
                    fake.materialize_sync_paths()
                self.assertFalse((self.root / "escaped-dir").exists())
                self.assertFalse((self.root / "escaped-drive").exists())
                # Checked before creating anything: the valid rows weren't created either.
                self.assertFalse((fake.home / "Tresorit").exists())
                self.assertEqual(fake.state(), before)

    def test_materialize_refuses_symlink_escapes(self) -> None:
        fake = self.box("drive-mounted")
        outside = self.root / "outside"
        outside.mkdir()
        (fake.home / "Tresorit").symlink_to(outside)
        with self.assertRaises(ValueError):
            fake.materialize_sync_paths()
        self.assertEqual(list(outside.iterdir()), [])

    def test_materialize_inside_dotdot_is_fine(self) -> None:
        fake = self.box()
        with fake.edit() as data:
            data["tresors"][2]["syncPath"] = "/home/u/Tresorit/../Tresorit/Tresor 3"
            data["tresors"][5]["syncPath"] = "/srv/.."
        moved = fake.materialize_sync_paths()
        self.assertEqual(moved["Tresor 3"], str(fake.home / "Tresorit" / "Tresor 3"))
        self.assertEqual(moved["Tresor 6"], str(fake.root / "sync" / "1-.."))

    def test_materialize_keeps_same_named_outside_paths_apart(self) -> None:
        fake = self.box("restricted")
        with fake.edit() as data:
            data["tresors"][0]["syncPath"] = "/srv/a/Shared"
            data["tresors"][1]["syncPath"] = "/mnt/b/Shared"
        moved = fake.materialize_sync_paths()
        self.assertEqual(moved["Documents"], str(fake.root / "sync" / "1-Shared"))
        self.assertEqual(moved["Photos"], str(fake.root / "sync" / "2-Shared"))

    def test_lock_symlink_is_refused(self) -> None:
        fake = self.box()
        target = self.root / "outside-lock"
        target.write_text("")
        fake.lock_path.unlink()
        fake.lock_path.symlink_to(target)
        result = fake.run("-p", "status")
        self.assertEqual(result.returncode, 2)
        self.assertIn("REFUSED", result.stderr)
        self.assertEqual(target.read_text(), "")

    def test_lock_symlink_inside_sandbox_is_refused(self) -> None:
        fake = self.box()
        other = fake.root / "other-lock"
        other.write_text("")
        fake.lock_path.unlink()
        fake.lock_path.symlink_to(other)
        result = fake.run("-p", "status")
        self.assertEqual(result.returncode, 2)
        self.assertIn("symlink", result.stderr)

    def test_state_swapped_during_delay_is_refused(self) -> None:
        fake = self.box()
        outside = self.root / "outside-state.json"
        outside.write_text(fake.state_path.read_text())
        fake.delay("stop", 1)
        process = fake.popen("stop")
        self.addCleanup(process.kill)
        deadline = time.monotonic() + 10
        while not fake.calls():
            self.assertLess(time.monotonic(), deadline)
            time.sleep(0.02)
        fake.state_path.unlink()
        fake.state_path.symlink_to(outside)
        stdout, stderr = process.communicate(timeout=10)
        self.assertEqual(process.returncode, 2, stderr)
        self.assertIn("REFUSED", stderr)
        self.assertEqual(stdout, "")
        self.assertIn('"running": true', outside.read_text())  # not stopped

    def test_unsafe_sandbox_folder(self) -> None:
        with self.assertRaises(ValueError):
            check_sandbox_root(Path("/"))
        # Pretend the user's home is inside the throwaway dir; never use the real one.
        pretend_home = self.root / "pretend" / "home"
        pretend_home.mkdir(parents=True)
        entry = mock.Mock(pw_dir=str(pretend_home))
        with mock.patch.object(fake_module.pwd, "getpwuid", return_value=entry):
            for folder in (pretend_home, pretend_home.parent, self.root):
                with self.subTest(folder=folder), self.assertRaises(ValueError):
                    FakeCli(folder)
            self.assertFalse((pretend_home / "fake-cli").exists())
            FakeCli(pretend_home / "sub")  # inside home is fine (tmp dirs may live there)

    def test_session_variables_are_isolated(self) -> None:
        base = {
            "PATH": "/usr/bin",
            "XDG_RUNTIME_DIR": "/run/user/1000",
            "DBUS_SESSION_BUS_ADDRESS": "unix:path=/run/user/1000/bus",
            "WAYLAND_DISPLAY": "wayland-1",
            "HYPRLAND_INSTANCE_SIGNATURE": "abc",
            "DISPLAY": ":0",
        }
        fake = FakeCli(self.root / "box", "live", base_env=base)
        for name in ("XDG_RUNTIME_DIR", "WAYLAND_DISPLAY", "HYPRLAND_INSTANCE_SIGNATURE", "DISPLAY"):
            self.assertNotIn(name, fake.env)
        self.assertEqual(fake.env["DBUS_SESSION_BUS_ADDRESS"], "disabled:")

    def test_stub_commands_record_calls(self) -> None:
        fake = self.box()
        stubs = fake.stub_commands(["xdg-open", "uwsm-app", "omarchy-notification-send"])
        self.assertTrue(fake.env["PATH"].startswith(str(stubs.dir) + os.pathsep))
        for argv in (["xdg-open", "/x/y"], ["uwsm-app", "--", "folio", "/x"], ["omarchy-notification-send", "-g", "a", "Hi"]):
            result = subprocess.run(argv, env=fake.env, capture_output=True, text=True, check=False)
            self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(
            stubs.calls(),
            [
                {"command": "xdg-open", "argv": ["/x/y"]},
                {"command": "uwsm-app", "argv": ["--", "folio", "/x"]},
                {"command": "omarchy-notification-send", "argv": ["-g", "a", "Hi"]},
            ],
        )
        with self.assertRaises(ValueError):
            fake.stub_commands(["../evil"])

if __name__ == "__main__":
    unittest.main()
