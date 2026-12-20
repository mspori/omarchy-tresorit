"""Tests for start/stop and Drive mount/unmount (tresorit_helper/actions_daemon.py)."""

from __future__ import annotations

import io
import json
import os
import signal
import stat
import subprocess
import sys
import tempfile
import time
import unittest
from contextlib import redirect_stdout
from pathlib import Path
from typing import Any
from unittest import mock

from tests.fake_cli.fake import FakeCli
from tresorit_helper import actions_daemon, cli, main, paths, state
from tresorit_helper.paths import PathPolicyError, validate_drive_folder

ROOT = Path(__file__).resolve().parents[2]
HELPER = ROOT / "helper.py"
FAKE_CLI = ROOT / "tests" / "fake_cli" / "tresorit-cli"
ENVELOPE_KEYS = {"schema", "ok", "result", "error", "confirmation", "data"}
NO_TMP = tuple(entry for entry in paths.SYSTEM_DIRS if entry != "/tmp")


class DaemonCase(unittest.TestCase):
    scenario = "live"

    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.fake = FakeCli(self.root / "sandbox", self.scenario)
        self.home = Path(self.fake.env["HOME"])

    def check(self, payload: dict[str, Any]) -> dict[str, Any]:
        self.assertEqual(set(payload), ENVELOPE_KEYS)
        self.assertEqual(payload["schema"], 3)
        self.assertEqual(payload["ok"], payload["result"] == "done")
        return payload

    def helper(self, *argv: str, env: dict[str, str] | None = None) -> tuple[dict[str, Any], int]:
        """The helper as a subprocess (the path policy treats the /tmp sandbox as system)."""
        proc = subprocess.run(
            [sys.executable, "-I", "-B", str(HELPER), *argv],
            cwd=self.tmp.name,
            env=self.fake.env if env is None else env,
            capture_output=True,
            text=True,
            timeout=60,
        )
        lines = proc.stdout.splitlines()
        self.assertEqual(len(lines), 1, proc.stdout + proc.stderr)
        return self.check(json.loads(lines[0])), proc.returncode

    def in_process(self, *argv: str) -> tuple[dict[str, Any], int]:
        """The helper in this process, with /tmp allowed so sandbox folders can pass."""
        environ = {key: self.fake.env[key] for key in ("HOME", "XDG_STATE_HOME")}
        out = io.StringIO()
        with mock.patch.object(paths, "SYSTEM_DIRS", NO_TMP), \
                mock.patch.dict(os.environ, environ), redirect_stdout(out):
            code = main.main(list(argv), env=self.fake.env)
        return self.check(json.loads(out.getvalue())), code

    def fast_mutations(self, seconds: float = 0.5) -> None:
        for name, value in (("MUTATION_TIMEOUT_SECONDS", seconds), ("KILL_GRACE_SECONDS", 0.5)):
            patcher = mock.patch.object(cli, name, value)
            patcher.start()
            self.addCleanup(patcher.stop)

    def mutations(self) -> list[list[str]]:
        return [call for call in self.fake.calls() if call[1] not in ("status", "tresors")]


class StartStopTest(DaemonCase):
    scenario = "stopped"

    def test_start_runs_the_daemon(self) -> None:
        payload, code = self.helper("start")
        self.assertEqual((payload["result"], code), ("done", 0))
        self.assertEqual(payload["data"], {})
        self.assertTrue(self.fake.state()["running"])
        self.assertEqual(self.fake.calls(), [["-p", "start"]])

    def test_stop_stops_the_daemon(self) -> None:
        self.fake.update(running=True)
        payload, code = self.helper("stop")
        self.assertEqual((payload["result"], code), ("done", 0))
        self.assertFalse(self.fake.state()["running"])

    def test_both_are_idempotent(self) -> None:
        self.assertEqual(self.helper("stop")[1], 0)
        self.assertEqual(self.helper("start")[1], 0)
        self.assertEqual(self.helper("start")[1], 0)
        self.assertTrue(self.fake.state()["running"])

    def test_cli_error_fails(self) -> None:
        self.fake.fail("start", "CLIVersionMismatch")
        payload, code = self.helper("start")
        self.assertEqual((payload["result"], code), ("failed", 1))
        self.assertEqual(payload["error"]["code"], "CLIVersionMismatch")
        self.assertEqual(payload["error"]["messageKey"], "error.cli.versionMismatch")

    def test_exit_without_error_block_fails_as_unknown(self) -> None:
        self.fake.respond("stop", "", exit=3)
        payload, code = self.helper("stop")
        self.assertEqual((payload["result"], code), ("failed", 1))
        self.assertEqual(payload["error"]["code"], "plugin.unknown")
        self.assertIn("exited with 3", payload["error"]["detail"])

    def test_timeouts_are_indeterminate(self) -> None:
        self.fast_mutations()
        for command in ("start", "stop"):
            with self.subTest(command=command):
                self.fake.delay(command, 30, after=True)
                payload, code = self.in_process(command)
                self.assertEqual((payload["result"], code), ("indeterminate", 4))
                self.assertFalse(payload["ok"])
                self.assertEqual(payload["error"]["code"], "plugin.indeterminate")
        # `after=True`: start ran, then stop ran; the state shows the last one.
        self.assertFalse(self.fake.state()["running"])

    def test_takes_no_arguments(self) -> None:
        payload, code = self.helper("start", "--path", "/x")
        self.assertEqual(code, 2)
        self.assertEqual(payload["error"]["code"], "plugin.usage")
        self.assertEqual(self.fake.calls(), [])

    def test_not_installed(self) -> None:
        env = dict(self.fake.env, TRESORIT_CLI=str(self.root / "missing"))
        payload, code = self.helper("start", env=env)
        self.assertEqual((payload["error"]["code"], code), ("plugin.notInstalled", 1))


class BackgroundChildTest(DaemonCase):
    """From the T9 review: a daemon that keeps the CLI's stdout open must not block `start`."""

    scenario = "stopped"

    def wrapper(self) -> tuple[dict[str, str], Path]:
        pid_file = self.root / "child.pid"
        script = self.root / "cli-with-child"
        script.write_text(
            "#!/bin/sh\n"
            f"sleep 30 &\necho $! > '{pid_file}'\n"
            f"exec '{FAKE_CLI}' \"$@\"\n"
        )
        script.chmod(stat.S_IRWXU)

        def kill_child() -> None:
            try:
                os.kill(int(pid_file.read_text().strip()), signal.SIGKILL)
            except (OSError, ValueError):
                pass

        self.addCleanup(kill_child)
        return dict(self.fake.env, TRESORIT_CLI=str(script)), pid_file

    def test_start_returns_promptly(self) -> None:
        env, pid_file = self.wrapper()
        began = time.monotonic()
        payload, code = self.helper("start", env=env)
        elapsed = time.monotonic() - began
        self.assertEqual((payload["result"], code), ("done", 0))
        self.assertLess(elapsed, 5)  # about PIPE_GRACE_SECONDS, not the 30 s child or 60 s timeout
        self.assertTrue(self.fake.state()["running"])
        os.kill(int(pid_file.read_text().strip()), 0)  # the child really was still alive

    def test_start_keeps_the_real_exit_code(self) -> None:
        env, _ = self.wrapper()
        self.fake.fail("start", "CLIModalNotification")
        began = time.monotonic()
        payload, code = self.helper("start", env=env)
        self.assertLess(time.monotonic() - began, 5)
        self.assertEqual((payload["result"], code), ("failed", 1))
        self.assertEqual(payload["error"]["code"], "CLIModalNotification")


class DriveMountTest(DaemonCase):
    scenario = "live"

    def setUp(self) -> None:
        super().setUp()
        self.fake.materialize_sync_paths()
        self.synced = {row["name"]: row["syncPath"] for row in self.fake.state()["tresors"] if row.get("syncPath")}
        self.assertTrue(self.synced)

    def mounted(self) -> str:
        return self.fake.state()["drive"]

    def test_default_path(self) -> None:
        payload, code = self.in_process("drive-mount")
        target = str(self.home / "TresoritDrive")
        self.assertEqual((payload["result"], code), ("done", 0))
        self.assertEqual(payload["data"], {"path": target})
        self.assertEqual(self.mounted(), target)
        self.assertTrue((self.home / "TresoritDrive").is_dir())  # the CLI created it
        self.assertEqual(self.mutations(), [["-p", "drive", "--mount", target]])

    def test_custom_new_folder(self) -> None:
        target = self.home / "Cloud"
        payload, code = self.in_process("drive-mount", "--path", str(target))
        self.assertEqual((payload["data"], code), ({"path": str(target)}, 0))
        self.assertEqual(self.mounted(), str(target))

    def test_custom_empty_folder_with_tilde(self) -> None:
        (self.home / "Empty").mkdir()
        payload, code = self.in_process("drive-mount", "--path=~/Empty")
        self.assertEqual((payload["data"], code), ({"path": str(self.home / "Empty")}, 0))

    def test_symlink_is_resolved(self) -> None:
        (self.home / "real").mkdir()
        (self.home / "link").symlink_to(self.home / "real")
        payload, _ = self.in_process("drive-mount", "--path", str(self.home / "link"))
        self.assertEqual(payload["data"], {"path": str(self.home / "real")})

    def test_same_folder_again_is_done_without_the_cli(self) -> None:
        self.in_process("drive-mount")
        (self.home / "TresoritDrive" / "file.txt").write_text("x")  # as a mounted Drive looks
        self.fake.clear_calls()
        payload, code = self.in_process("drive-mount", "--path=~/TresoritDrive/")
        self.assertEqual((payload["result"], code), ("done", 0))
        self.assertEqual(payload["data"], {"path": str(self.home / "TresoritDrive")})
        self.assertEqual(self.mutations(), [])

    def test_remount_elsewhere(self) -> None:
        self.in_process("drive-mount")
        payload, code = self.in_process("drive-mount", "--path", str(self.home / "Other"))
        self.assertEqual(code, 0)
        self.assertEqual(self.mounted(), str(self.home / "Other"))

    def refused(self, argv: list[str], code: str) -> dict[str, Any]:
        payload, exit_code = self.in_process("drive-mount", *argv)
        self.assertEqual((payload["result"], exit_code), ("failed", 1))
        self.assertEqual(payload["error"]["code"], code, payload["error"])
        self.assertEqual(self.mutations(), [])
        self.assertEqual(self.mounted(), "")
        return payload

    def test_refuses_inside_a_synced_tresor(self) -> None:
        inside = Path(self.synced["Tresor 3"]) / "Drive"
        self.refused(["--path", str(inside)], "plugin.driveOverlapsTresor")

    def test_refuses_a_folder_containing_a_synced_tresor(self) -> None:
        # The sync root elsewhere, so only the synced tresors in ~/Tresorit overlap.
        elsewhere = str(self.root / "elsewhere")
        payload, code = self.in_process("--sync-root", elsewhere, "drive-mount", "--path", "~/Tresorit")
        self.assertEqual((payload["error"]["code"], code), ("plugin.driveOverlapsTresor", 1))
        self.assertEqual(self.mutations(), [])

    def test_refuses_the_sync_root_and_folders_in_it(self) -> None:
        root = self.root / "root"
        root.mkdir()
        for target in (root, root / "Drive"):
            with self.subTest(target=target):
                payload, code = self.in_process("--sync-root", str(root), "drive-mount", "--path", str(target))
                self.assertEqual((payload["error"]["code"], code), ("plugin.driveOverlapsTresor", 1))
        self.assertEqual(self.mutations(), [])

    def test_refuses_a_remembered_folder(self) -> None:
        old = self.root / "old-photos"
        old.mkdir()
        with mock.patch.dict(os.environ, {"XDG_STATE_HOME": self.fake.env["XDG_STATE_HOME"]}):
            with state.StateStore() as store:
                store.set_sync_path("user@example.com", "Gone", str(old))
                store.save()
        self.refused(["--path", str(old / "Drive")], "plugin.driveOverlapsTresor")

    def test_refuses_a_non_empty_folder(self) -> None:
        folder = self.home / "Full"
        folder.mkdir()
        (folder / ".hidden").write_text("x")
        self.refused(["--path", str(folder)], "plugin.driveFolderNotEmpty")

    def test_refuses_a_file(self) -> None:
        (self.home / "file").write_text("x")
        self.refused(["--path", str(self.home / "file")], "plugin.pathNotDirectory")

    def test_refuses_a_missing_parent(self) -> None:
        self.refused(["--path", str(self.home / "a" / "b")], "plugin.pathMissing")

    def test_refuses_relative_and_invalid(self) -> None:
        self.refused(["--path", "Drive"], "plugin.pathNotAbsolute")
        self.refused(["--path", str(self.home / "x" / ".." / "y" / "z")], "plugin.pathInvalid")

    def test_refuses_root_home_and_system(self) -> None:
        for path in ("/", str(self.home), "~", "/etc/drive", "/usr", "/proc/x"):
            with self.subTest(path=path):
                payload = self.refused(["--path", path], "CLIInvalidDriveMountPath")
                self.assertEqual(payload["error"]["messageKey"], "error.cli.invalidDriveMountPath")
                self.assertRegex(payload["error"]["detail"], r"^plugin\.path(RootOrHome|System): ")

    def test_refuses_the_tmp_system_dir_without_the_test_exception(self) -> None:
        payload, code = self.helper("drive-mount", "--path", str(self.home / "Drive"))
        self.assertEqual((payload["error"]["code"], code), ("CLIInvalidDriveMountPath", 1))
        self.assertIn("plugin.pathSystem", payload["error"]["detail"])
        self.assertEqual(self.mutations(), [])

    def test_refuses_a_read_only_parent(self) -> None:
        if os.geteuid() == 0:
            self.skipTest("root ignores permissions")
        locked = self.home / "locked"
        locked.mkdir()
        locked.chmod(0o500)
        self.addCleanup(locked.chmod, 0o700)
        self.refused(["--path", str(locked / "Drive")], "plugin.pathNotWritable")

    def test_refuses_inside_the_current_mount_without_touching_it(self) -> None:
        self.in_process("drive-mount")
        self.fake.clear_calls()
        with mock.patch.object(actions_daemon, "validate_drive_folder", side_effect=AssertionError):
            payload, code = self.in_process("drive-mount", "--path", "~/TresoritDrive/sub")
        self.assertEqual((payload["error"]["code"], code), ("CLIInvalidDriveMountPath", 1))
        self.assertEqual(self.mutations(), [])

    def test_unreadable_tresor_list_refuses(self) -> None:
        self.fake.respond("tresors", "Documents\tonly-two-columns\n")
        self.refused([], "plugin.parseFailed")

    def test_cli_refusal_is_reported(self) -> None:
        self.fake.fail("drive --mount *", "CLIInvalidDriveMountPath")
        payload, code = self.in_process("drive-mount")
        self.assertEqual((payload["error"]["code"], code), ("CLIInvalidDriveMountPath", 1))

    def test_timeout_is_indeterminate(self) -> None:
        self.fast_mutations()
        self.fake.delay("drive --mount *", 30, after=True)
        payload, code = self.in_process("drive-mount")
        self.assertEqual((payload["result"], code), ("indeterminate", 4))
        self.assertEqual(payload["error"]["code"], "plugin.indeterminate")
        self.assertEqual(self.mounted(), str(self.home / "TresoritDrive"))


class DriveNeedsFuseTest(DaemonCase):
    """The real CLI without FUSE 2 (T50 7.1): it creates the folder, then fails with exit 2."""

    scenario = "live"
    EN = json.loads((ROOT / "i18n" / "en.json").read_text(encoding="utf-8"))

    def setUp(self) -> None:
        super().setUp()
        self.fake.materialize_sync_paths()
        self.fake.drive_needs_fuse()

    def assert_needs_fuse(self, payload: dict[str, Any], code: int) -> None:
        self.assertEqual((payload["result"], code), ("failed", 1))
        error = payload["error"]
        self.assertEqual(error["code"], "plugin.driveNeedsFuse")
        self.assertEqual(error["messageKey"], "error.plugin.driveNeedsFuse")
        self.assertEqual(
            error["message"],
            "Tresorit Drive needs FUSE 2 on this computer. Install the fuse2 package, then try again.",
        )
        self.assertEqual(error["message"], self.EN[error["messageKey"]])
        self.assertIn("AsyncAPILibraryNotFound", error["detail"])
        self.assertNotIn("drive_commands.cpp", error["detail"])

    def test_created_empty_folder_is_removed(self) -> None:
        payload, code = self.in_process("drive-mount")
        self.assert_needs_fuse(payload, code)
        self.assertFalse(os.path.lexists(self.home / "TresoritDrive"))
        self.assertEqual(self.fake.state()["drive"], "")

    def test_existing_empty_folder_is_kept(self) -> None:
        (self.home / "Empty").mkdir()
        payload, code = self.in_process("drive-mount", "--path", str(self.home / "Empty"))
        self.assert_needs_fuse(payload, code)
        self.assertTrue((self.home / "Empty").is_dir())

    def test_created_folder_that_is_not_empty_is_kept(self) -> None:
        target = self.home / "TresoritDrive"
        real_run = cli.run

        def run(cli_path: str, args: list[str], **kwargs: Any) -> cli.CliResult:
            result = real_run(cli_path, args, **kwargs)
            if args[:2] == ["drive", "--mount"]:
                (target / "left.txt").write_text("x")
            return result

        with mock.patch.object(cli, "run", run):
            payload, code = self.in_process("drive-mount")
        self.assert_needs_fuse(payload, code)
        self.assertEqual([entry.name for entry in target.iterdir()], ["left.txt"])

    def test_other_failure_also_removes_created_empty_folder(self) -> None:
        self.fake.drive_needs_fuse(False)
        real_run = cli.run
        target = self.home / "TresoritDrive"

        def run(cli_path: str, args: list[str], **kwargs: Any) -> cli.CliResult:
            if args[:2] == ["drive", "--mount"]:
                target.mkdir()
                return cli.CliResult(1, "", "", error=cli.CliError("CLIInvalidDriveMountPath", "x"))
            return real_run(cli_path, args, **kwargs)

        with mock.patch.object(cli, "run", run):
            payload, code = self.in_process("drive-mount")
        self.assertEqual((payload["error"]["code"], code), ("CLIInvalidDriveMountPath", 1))
        self.assertFalse(os.path.lexists(target))

    def test_symlink_created_by_the_cli_is_kept(self) -> None:
        self.fake.drive_needs_fuse(False)
        real_run = cli.run
        target = self.home / "TresoritDrive"
        (self.home / "elsewhere").mkdir()

        def run(cli_path: str, args: list[str], **kwargs: Any) -> cli.CliResult:
            if args[:2] == ["drive", "--mount"]:
                target.symlink_to(self.home / "elsewhere")
                return cli.CliResult(1, "", "", error=cli.CliError("CLIInvalidDriveMountPath", "x"))
            return real_run(cli_path, args, **kwargs)

        with mock.patch.object(cli, "run", run):
            self.in_process("drive-mount")
        self.assertTrue(target.is_symlink())
        self.assertTrue((self.home / "elsewhere").is_dir())

    def test_indeterminate_mount_keeps_the_folder(self) -> None:
        self.fake.drive_needs_fuse(False)
        self.fast_mutations()
        self.fake.delay("drive --mount *", 30, after=True)
        payload, code = self.in_process("drive-mount")
        self.assertEqual((payload["result"], code), ("indeterminate", 4))
        self.assertTrue((self.home / "TresoritDrive").is_dir())

    def test_unmount_with_missing_library(self) -> None:
        stdout = (ROOT / "tests/fixtures/cli/drive-errors/drive-mount-no-fuse.stdout").read_text()
        self.fake.fail("drive --unmount", "UnexpectedError", stdout=stdout, exit=2)
        payload, code = self.in_process("drive-unmount")
        self.assert_needs_fuse(payload, code)

    def test_other_unexpected_error_stays_generic(self) -> None:
        self.fake.drive_needs_fuse(False)
        stdout = 'Error code:\tUnexpectedError\nDescription:\tunexpected error\nTrace:\t["SomethingElse","x.cpp",1]\n'
        self.fake.fail("drive --mount *", "UnexpectedError", stdout=stdout, exit=2)
        payload, code = self.in_process("drive-mount")
        self.assertEqual((payload["result"], code), ("failed", 1))
        self.assertEqual(payload["error"]["code"], "UnexpectedError")
        self.assertEqual(payload["error"]["messageKey"], "error.cli.unknown")
        self.assertEqual(payload["error"]["detail"], "UnexpectedError: unexpected error; trace: SomethingElse")


class DriveRefusalStateTest(DaemonCase):
    def test_stopped(self) -> None:
        self.fake.update(running=False)
        payload, code = self.in_process("drive-mount")
        self.assertEqual((payload["error"]["code"], code), ("plugin.daemonStopped", 1))
        self.assertEqual(self.mutations(), [])

    def test_signed_out(self) -> None:
        self.fake.update(account=None)
        payload, code = self.in_process("drive-mount")
        self.assertEqual((payload["error"]["code"], code), ("plugin.signedOut", 1))
        self.assertEqual(self.mutations(), [])

    def test_unreachable(self) -> None:
        self.fake.respond("status", "Tresorit daemon:\tunreachable\n")
        payload, _ = self.in_process("drive-mount")
        self.assertEqual(payload["error"]["code"], "plugin.daemonUnreachable")

    def test_status_garbage(self) -> None:
        self.fake.respond("status", "garbage\n")
        payload, _ = self.in_process("drive-mount")
        self.assertEqual(payload["error"]["code"], "plugin.parseFailed")
        self.assertEqual(self.mutations(), [])


class DriveUnmountTest(DaemonCase):
    scenario = "drive-mounted"

    def test_unmount(self) -> None:
        payload, code = self.helper("drive-unmount")
        self.assertEqual((payload["result"], payload["data"], code), ("done", {}, 0))
        self.assertEqual(self.fake.state()["drive"], "")
        self.assertEqual(self.fake.calls(), [["-p", "drive", "--unmount"]])

    def test_unmount_when_not_mounted(self) -> None:
        self.fake.update(drive="")
        self.assertEqual(self.helper("drive-unmount")[1], 0)

    def test_signed_out_refusal(self) -> None:
        self.fake.update(account=None)
        payload, code = self.helper("drive-unmount")
        self.assertEqual((payload["error"]["code"], code), ("CLINotLoggedIn", 1))

    def test_timeout_is_indeterminate(self) -> None:
        self.fast_mutations()
        self.fake.delay("drive --unmount", 30, after=True)
        payload, code = self.in_process("drive-unmount")
        self.assertEqual((payload["result"], code), ("indeterminate", 4))


class ValidateDriveFolderTest(unittest.TestCase):
    """The policy function on its own, with /tmp allowed."""

    def setUp(self) -> None:
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.home = Path(tmp.name) / "home"
        self.home.mkdir()
        patcher = mock.patch.object(paths, "SYSTEM_DIRS", NO_TMP)
        patcher.start()
        self.addCleanup(patcher.stop)

    def validate(self, raw: str, **kwargs: Any) -> Path:
        options: dict[str, Any] = {"synced_paths": {}, "remembered_paths": {}, "sync_root": None}
        options.update(kwargs)
        return validate_drive_folder(raw, home=self.home, **options)

    def test_new_and_empty(self) -> None:
        self.assertEqual(self.validate("~/Drive"), self.home / "Drive")
        (self.home / "Empty").mkdir()
        self.assertEqual(self.validate(str(self.home / "Empty")), self.home / "Empty")

    def test_sync_root_of_home_is_ignored(self) -> None:
        # An unusable root (~) must not block every Drive folder.
        self.assertEqual(self.validate("~/Drive", sync_root=str(self.home)), self.home / "Drive")

    def test_sync_root_overlap_both_ways(self) -> None:
        root = self.home / "Tresorit"
        root.mkdir()
        for raw in ("~/Tresorit", "~/Tresorit/Drive"):
            with self.subTest(raw=raw), self.assertRaises(PathPolicyError) as caught:
                self.validate(raw, sync_root=str(root))
            self.assertEqual(caught.exception.code, "plugin.driveOverlapsTresor")

    def test_does_not_create_anything(self) -> None:
        self.validate("~/Drive")
        self.assertFalse((self.home / "Drive").exists())


if __name__ == "__main__":
    unittest.main()
