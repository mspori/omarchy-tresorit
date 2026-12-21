"""Tests for tresorit_helper.cli (finding and running tresorit-cli)."""

from __future__ import annotations

import os
import signal
import stat
import tempfile
import threading
import time
import unittest
from pathlib import Path
from unittest import mock

from tests.fake_cli.fake import CLI_PATH, FakeCli
from tresorit_helper import cli

FIXTURES = Path(__file__).resolve().parents[1] / "fixtures" / "cli"


def make_executable(path: Path, executable: bool = True) -> Path:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text("#!/bin/sh\nexit 0\n")
    path.chmod(stat.S_IRWXU if executable else stat.S_IRUSR | stat.S_IWUSR)
    return path


def wait_until_gone(pid: int, seconds: float) -> bool:
    """True once `pid` no longer exists or is a zombie waiting to be reaped."""
    deadline = time.monotonic() + seconds
    while True:
        try:
            with open(f"/proc/{pid}/stat", encoding="utf-8") as handle:
                state = handle.read().rsplit(")", 1)[1].split()[0]
        except (FileNotFoundError, ProcessLookupError):
            return True
        if state in ("Z", "X"):
            return True
        if time.monotonic() >= deadline:
            return False
        time.sleep(0.05)


class TempDirTest(unittest.TestCase):
    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self._tmp.cleanup)
        self.tmp = Path(self._tmp.name)


class FindCliTest(TempDirTest):
    def env(self, **extra: str) -> dict[str, str]:
        env = {"HOME": str(self.tmp / "home"), "PATH": str(self.tmp / "empty")}
        env.update(extra)
        return env

    def test_override_wins_over_path_and_default(self) -> None:
        override = make_executable(self.tmp / "custom" / "my-cli")
        on_path = make_executable(self.tmp / "bin" / "tresorit-cli")
        make_executable(cli.default_cli_path(self.env()))
        env = self.env(TRESORIT_CLI=str(override), PATH=str(on_path.parent))
        self.assertEqual(cli.find_cli(env), str(override))

    def test_override_expands_user(self) -> None:
        target = make_executable(self.tmp / "home" / "bin" / "tresorit-cli")
        with mock.patch.dict(os.environ, {"HOME": str(self.tmp / "home")}):
            self.assertEqual(cli.find_cli(self.env(TRESORIT_CLI="~/bin/tresorit-cli")), str(target))

    def test_override_must_be_executable_file_without_fallback(self) -> None:
        on_path = make_executable(self.tmp / "bin" / "tresorit-cli")
        make_executable(cli.default_cli_path(self.env()))
        not_exec = make_executable(self.tmp / "custom" / "cli", executable=False)
        for override in (str(not_exec), str(self.tmp / "missing"), str(self.tmp / "custom")):
            with self.subTest(override=override):
                env = self.env(TRESORIT_CLI=override, PATH=str(on_path.parent))
                self.assertIsNone(cli.find_cli(env))

    def test_blank_override_is_ignored(self) -> None:
        on_path = make_executable(self.tmp / "bin" / "tresorit-cli")
        self.assertEqual(cli.find_cli(self.env(TRESORIT_CLI="  ", PATH=str(on_path.parent))), str(on_path))

    def test_path_before_default(self) -> None:
        on_path = make_executable(self.tmp / "bin" / "tresorit-cli")
        make_executable(cli.default_cli_path(self.env()))
        self.assertEqual(cli.find_cli(self.env(PATH=str(on_path.parent))), str(on_path))

    def test_default_install_location(self) -> None:
        default = make_executable(self.tmp / "home" / ".local" / "share" / "tresorit" / "tresorit-cli")
        self.assertEqual(cli.find_cli(self.env()), str(default))

    def test_non_executable_default_is_not_found(self) -> None:
        make_executable(cli.default_cli_path(self.env()), executable=False)
        self.assertIsNone(cli.find_cli(self.env()))

    def test_relative_path_entry_gives_absolute_path(self) -> None:
        on_path = make_executable(self.tmp / "bin" / "tresorit-cli")
        old_cwd = os.getcwd()
        os.chdir(self.tmp)
        self.addCleanup(os.chdir, old_cwd)
        found = cli.find_cli(self.env(PATH="bin"))
        self.assertEqual(found, str(on_path))
        assert found is not None
        self.assertTrue(os.path.isabs(found))

    def test_nothing_found(self) -> None:
        self.assertIsNone(cli.find_cli(self.env()))

    def test_fake_env_finds_fake(self) -> None:
        fake = FakeCli(self.tmp / "sandbox", "live")
        self.assertEqual(cli.find_cli(fake.env), str(CLI_PATH))


class FindAppTest(TempDirTest):
    def test_app_beside_cli(self) -> None:
        cli_path = make_executable(self.tmp / "tresorit" / "tresorit-cli")
        app = make_executable(self.tmp / "tresorit" / "tresorit")
        self.assertEqual(cli.find_app(str(cli_path)), str(app))

    def test_missing_or_not_executable_app(self) -> None:
        cli_path = make_executable(self.tmp / "tresorit" / "tresorit-cli")
        self.assertEqual(cli.find_app(str(cli_path)), "")
        make_executable(self.tmp / "tresorit" / "tresorit", executable=False)
        self.assertEqual(cli.find_app(str(cli_path)), "")
        (self.tmp / "tresorit" / "tresorit").unlink()
        (self.tmp / "tresorit" / "tresorit").mkdir()
        self.assertEqual(cli.find_app(str(cli_path)), "")

    def test_app_beside_symlink_target(self) -> None:
        real = make_executable(self.tmp / "install" / "tresorit-cli")
        app = make_executable(self.tmp / "install" / "tresorit")
        link = self.tmp / "bin" / "tresorit-cli"
        link.parent.mkdir()
        link.symlink_to(real)
        self.assertEqual(cli.find_app(str(link)), str(app))

    def test_no_cli(self) -> None:
        self.assertEqual(cli.find_app(None), "")
        self.assertEqual(cli.find_app(""), "")


class ParseErrorBlockTest(unittest.TestCase):
    def test_every_recorded_error_code(self) -> None:
        files = sorted((FIXTURES / "error-codes").glob("*.stdout"))
        self.assertTrue(files)
        for path in files:
            with self.subTest(code=path.stem):
                error = cli.parse_error_block(path.read_text())
                self.assertIsNotNone(error)
                assert error is not None
                self.assertEqual(error.code, path.stem)
                self.assertTrue(error.description)

    def test_block_fields(self) -> None:
        text = "Error code:\tCLIInvalidTresorId\nDescription:\tThe specified Tresor doesn't exist\nTrace:\t-\n"
        self.assertEqual(
            cli.parse_error_block(text),
            cli.CliError("CLIInvalidTresorId", "The specified Tresor doesn't exist"),
        )

    def test_lenient_forms(self) -> None:
        self.assertEqual(cli.parse_error_block("\nError code:\tCLIX\r\n"), cli.CliError("CLIX", ""))
        self.assertEqual(
            cli.parse_error_block("Error code:\t CLIX \nDescription:\t  spaced  \n"),
            cli.CliError("CLIX", "spaced"),
        )

    def test_trace(self) -> None:
        recorded = FIXTURES / "unexpected-error"
        trace = (
            '["AsyncAPILibraryNotFound","drive_commands.cpp",60,{},'
            '[["AsyncAPILibraryNotFound","async_tresorit.hpp",251,{},[],{}]],{}]'
        )
        expected = cli.CliError("UnexpectedError", "unexpected error", trace)
        for name in ("library-not-found.stdout", "library-not-found.plain.txt"):
            with self.subTest(fixture=name):
                self.assertEqual(cli.parse_error_block((recorded / name).read_text()), expected)
        self.assertEqual(
            cli.parse_error_block("Error code:\tCLIX\nDescription:\td\nTrace:\t-\n"),
            cli.CliError("CLIX", "d", ""),
        )
        self.assertEqual(
            cli.parse_error_block("Error code:\tCLIX\nTrace:\t[\"A\"]\n"), cli.CliError("CLIX", "", '["A"]')
        )
        long = cli.parse_error_block("Error code:\tX\nTrace:\t" + "x" * 10000 + "\n")
        assert long is not None
        self.assertEqual(len(long.trace), cli.TRACE_MAX)

    def test_not_a_block(self) -> None:
        for text in (
            "",
            "\n\n",
            "Tresorit daemon:\trunning\n",
            # A tresors row whose name reads like the label: three cells.
            "Error code:\t/home/u/Tresorit/x\tuser@example.com\nDescription:\ty\tz\n",
            # The block must start the output.
            "Documents\tidle\t0\t0\nError code:\tCLIX\nDescription:\ty\n",
            "Error code:\t\nDescription:\ty\n",
            "Error code: CLIX\n",
        ):
            with self.subTest(text=text):
                self.assertIsNone(cli.parse_error_block(text))


class FakeTest(TempDirTest):
    scenario = "live"

    def setUp(self) -> None:
        super().setUp()
        self.fake = FakeCli(self.tmp / "sandbox", self.scenario)
        self.cli = str(CLI_PATH)

    def run_cli(self, args: list[str], mutating: bool = False) -> cli.CliResult:
        return cli.run(self.cli, args, mutating=mutating, env=self.fake.env)

    def fast_timeouts(self, read: float = 0.5, mutation: float = 0.5, grace: float = 0.5) -> None:
        for name, value in (
            ("READ_TIMEOUT_SECONDS", read),
            ("MUTATION_TIMEOUT_SECONDS", mutation),
            ("KILL_GRACE_SECONDS", grace),
        ):
            patcher = mock.patch.object(cli, name, value)
            patcher.start()
            self.addCleanup(patcher.stop)


class ScriptTest(FakeTest):
    """Stand-in CLIs as shell scripts, for process behaviour the fake can't show."""

    def script(self, name: str, body: str) -> str:
        path = self.tmp / name
        path.write_text("#!/bin/sh\n" + body)
        path.chmod(stat.S_IRWXU)
        return str(path)

    def kill_later(self, pid_file: Path) -> None:
        def cleanup() -> None:
            try:
                os.kill(int(pid_file.read_text().strip()), signal.SIGKILL)
            except (OSError, ValueError):
                pass

        self.addCleanup(cleanup)


class RunTest(ScriptTest):
    def test_defaults(self) -> None:
        self.assertEqual(cli.READ_TIMEOUT_SECONDS, 10)
        self.assertEqual(cli.MUTATION_TIMEOUT_SECONDS, 60)
        self.assertEqual(cli.KILL_GRACE_SECONDS, 2)
        self.assertEqual(cli.MAX_CONCURRENT_READS, 4)

    def test_read_output_is_raw(self) -> None:
        result = self.run_cli(["status"])
        self.assertEqual(result.stdout, (FIXTURES / "live" / "status.stdout").read_text())
        self.assertEqual(result.exit_code, 0)
        self.assertFalse(result.timed_out)
        self.assertIsNone(result.error)
        self.assertTrue(result.ok)

    def test_porcelain_always_first(self) -> None:
        self.run_cli(["status"])
        self.run_cli(["transfers", "--files"])
        self.run_cli(["-p", "tresors"])
        self.run_cli(["--porcelain", "tresors"])
        self.run_cli(["stop"], mutating=True)
        self.assertEqual(
            self.fake.calls(),
            [
                ["-p", "status"],
                ["-p", "transfers", "--files"],
                ["-p", "tresors"],
                ["-p", "tresors"],
                ["-p", "stop"],
            ],
        )

    def test_option_like_name_is_one_argument(self) -> None:
        self.run_cli(["sync", "--stop", "--stop"], mutating=True)
        self.run_cli(["sync", "--stop", "a b; rm -rf ~"], mutating=True)
        self.assertEqual(
            self.fake.calls(),
            [["-p", "sync", "--stop", "--stop"], ["-p", "sync", "--stop", "a b; rm -rf ~"]],
        )

    def test_mutation_success(self) -> None:
        result = self.run_cli(["stop"], mutating=True)
        self.assertTrue(result.ok)
        self.assertFalse(self.fake.state()["running"])

    def test_error_block_on_stdout(self) -> None:
        result = self.run_cli(["transfers", "--tresor", "__no_such_tresor__"])
        self.assertEqual(result.exit_code, 1)
        self.assertFalse(result.ok)
        self.assertEqual(result.error, cli.CliError("CLIInvalidTresorId", "The specified Tresor doesn't exist"))

    def test_error_from_fail_rule(self) -> None:
        self.fake.fail("sync --start Documents", "CLICantSyncTresor", description="Nope")
        result = self.run_cli(["sync", "--start", "Documents", "--path", "/home/u/x"], mutating=True)
        self.assertEqual(result.error, cli.CliError("CLICantSyncTresor", "Nope"))

    def test_error_block_on_stderr(self) -> None:
        block = "Error code:\tCLIDaemonNotRunning\nDescription:\tNot running\nTrace:\t-\n"
        self.fake.respond("tresors", "", exit=1, stderr=block)
        result = self.run_cli(["tresors"])
        self.assertEqual(result.exit_code, 1)
        self.assertEqual(result.stderr, block)
        self.assertEqual(result.error, cli.CliError("CLIDaemonNotRunning", "Not running"))

    def test_stdout_block_preferred_over_stderr(self) -> None:
        self.fake.respond(
            "tresors",
            "Error code:\tCLINotLoggedIn\nDescription:\tA\n",
            exit=1,
            stderr="Error code:\tCLIOther\nDescription:\tB\n",
        )
        self.assertEqual(self.run_cli(["tresors"]).error, cli.CliError("CLINotLoggedIn", "A"))

    def test_no_error_parsed_on_success(self) -> None:
        self.fake.respond("tresors", "Error code:\tCLIX\nDescription:\ty\n", exit=0)
        result = self.run_cli(["tresors"])
        self.assertIsNone(result.error)
        self.assertTrue(result.ok)

    def test_failure_without_block(self) -> None:
        result = self.run_cli(["no-such-command"])
        self.assertEqual(result.exit_code, 2)
        self.assertIsNone(result.error)
        self.assertFalse(result.ok)

    def test_stdin_is_closed(self) -> None:
        self.fake.update(running=True, account=None)
        self.fast_timeouts(read=5, mutation=5)
        started = time.monotonic()
        result = self.run_cli(["login", "--email", "user@example.com", "--password-on-stdin"], mutating=True)
        self.assertLess(time.monotonic() - started, 4)
        self.assertFalse(result.timed_out)

    def test_carriage_return_in_name_stays_raw(self) -> None:
        # A lone \r inside a name must not become a line break (it would forge a row).
        output = "Docu\rForged\t/home/u/x\tuser@example.com\nPhotos\t-\tuser@example.com\n"
        self.fake.respond("tresors", output)
        result = self.run_cli(["tresors"])
        self.assertEqual(result.stdout, output)
        self.assertEqual(len(result.stdout.split("\n")), 3)
        self.assertEqual(result.stdout.split("\n")[0].split("\t")[0], "Docu\rForged")

    def test_carriage_return_on_stderr_stays_raw(self) -> None:
        self.fake.respond("tresors", "", exit=1, stderr="a\rb\r\n")
        self.assertEqual(self.run_cli(["tresors"]).stderr, "a\rb\r\n")

    def test_undecodable_output_is_replaced(self) -> None:
        script = self.tmp / "bytes-cli"
        script.write_text("#!/bin/sh\nprintf 'caf\\351\\tidle\\n'\n")
        script.chmod(stat.S_IRWXU)
        result = cli.run(str(script), ["tresors"], mutating=False, env=self.fake.env)
        self.assertEqual(result.stdout, "caf�\tidle\n")

    def test_missing_cli_is_not_runnable(self) -> None:
        result = cli.run(str(self.tmp / "missing"), ["status"], mutating=False)
        self.assertEqual(result.exit_code, 127)
        self.assertFalse(result.timed_out)
        self.assertIsNotNone(result.error)
        assert result.error is not None
        self.assertEqual(result.error.code, "plugin.cliNotRunnable")
        self.assertIn("missing", result.error.description)

    def test_non_executable_cli_is_not_runnable(self) -> None:
        path = make_executable(self.tmp / "cli", executable=False)
        result = cli.run(str(path), ["status"], mutating=True)
        self.assertEqual(result.exit_code, 127)
        assert result.error is not None
        self.assertEqual(result.error.code, "plugin.cliNotRunnable")


class TimeoutTest(FakeTest):
    def test_read_times_out_and_is_killed(self) -> None:
        self.fast_timeouts(read=0.5, grace=5)
        self.fake.delay("status", 30, ignore_term=True)
        started = time.monotonic()
        result = self.run_cli(["status"])
        elapsed = time.monotonic() - started
        self.assertLess(elapsed, 3)  # SIGKILL straight away, no grace period
        self.assertTrue(result.timed_out)
        self.assertFalse(result.indeterminate)
        self.assertEqual(result.exit_code, 124)
        self.assertFalse(result.ok)
        assert result.error is not None
        self.assertEqual(result.error.code, "plugin.timeout")

    def test_mutation_gets_its_own_longer_timeout(self) -> None:
        self.fast_timeouts(read=0.4, mutation=10)
        self.fake.delay("stop", 1.2)
        result = self.run_cli(["stop"], mutating=True)
        self.assertTrue(result.ok)
        self.assertFalse(self.fake.state()["running"])

        self.fake.delay("status", 1.2)
        self.assertTrue(self.run_cli(["status"]).timed_out)

    def test_mutation_timeout_is_indeterminate(self) -> None:
        self.fast_timeouts(mutation=0.8, grace=5)
        # The CLI makes the change, prints, then hangs: the change happened.
        self.fake.delay("stop", 30, after=True)
        started = time.monotonic()
        result = self.run_cli(["stop"], mutating=True)
        elapsed = time.monotonic() - started
        self.assertLess(elapsed, 4)  # SIGTERM was enough, no wait for the grace period
        self.assertTrue(result.timed_out)
        self.assertTrue(result.indeterminate)
        self.assertEqual(result.exit_code, 124)
        assert result.error is not None
        self.assertEqual(result.error.code, "plugin.indeterminate")
        self.assertFalse(self.fake.state()["running"])

    def test_mutation_ignoring_sigterm_is_killed_after_grace(self) -> None:
        self.fast_timeouts(mutation=0.5, grace=1.0)
        self.fake.delay("start", 30, ignore_term=True)
        self.fake.update(running=False)
        started = time.monotonic()
        result = self.run_cli(["start"], mutating=True)
        elapsed = time.monotonic() - started
        self.assertGreaterEqual(elapsed, 1.4)  # timeout + grace
        self.assertLess(elapsed, 5)
        self.assertTrue(result.timed_out)
        self.assertTrue(result.indeterminate)
        self.assertFalse(self.fake.state()["running"])


class BackgroundChildTest(ScriptTest):
    def test_exit_with_child_holding_stdout_is_not_a_timeout(self) -> None:
        # Like `start` launching a daemon that inherits stdout.
        self.fast_timeouts(read=8, mutation=8)
        pid_file = self.tmp / "child.pid"
        self.kill_later(pid_file)
        script = self.script(
            "starts-daemon",
            f"printf 'started\\n'\nprintf 'note\\n' >&2\nsleep 30 &\necho $! > '{pid_file}'\nexit 0\n",
        )
        started = time.monotonic()
        result = cli.run(script, ["start"], mutating=True, env=self.fake.env)
        elapsed = time.monotonic() - started
        self.assertLess(elapsed, 4)  # about PIPE_GRACE_SECONDS, not the 8 s timeout
        self.assertEqual(result.exit_code, 0)
        self.assertFalse(result.timed_out)
        self.assertFalse(result.indeterminate)
        self.assertEqual(result.stdout, "started\n")
        self.assertEqual(result.stderr, "note\n")
        self.assertTrue(result.ok)

    def test_real_exit_code_with_child_holding_stdout(self) -> None:
        self.fast_timeouts(read=8)
        pid_file = self.tmp / "child.pid"
        self.kill_later(pid_file)
        script = self.script(
            "fails-with-child",
            "printf 'Error code:\\tCLIDaemonNotRunning\\nDescription:\\tx\\n'\n"
            f"sleep 30 &\necho $! > '{pid_file}'\nexit 1\n",
        )
        result = cli.run(script, ["tresors"], mutating=False, env=self.fake.env)
        self.assertEqual(result.exit_code, 1)
        self.assertFalse(result.timed_out)
        assert result.error is not None
        self.assertEqual(result.error.code, "CLIDaemonNotRunning")

    def test_partial_output_kept_on_timeout(self) -> None:
        self.fast_timeouts(mutation=0.5, grace=0.5)
        script = self.script(
            "hangs", "trap '' TERM\nprintf 'partial\\n'\nprintf 'err\\n' >&2\nsleep 30\n"
        )
        result = cli.run(script, ["stop"], mutating=True, env=self.fake.env)
        self.assertTrue(result.indeterminate)
        self.assertEqual(result.stdout, "partial\n")
        self.assertEqual(result.stderr, "err\n")

    def test_group_child_ignoring_term_is_killed(self) -> None:
        # The CLI dies on SIGTERM, but a child in its process group ignores
        # SIGTERM and holds stdout: the SIGKILL after the grace must reach it.
        self.fast_timeouts(mutation=0.5, grace=0.5)
        pid_file = self.tmp / "child.pid"
        self.kill_later(pid_file)
        script = self.script(
            "term-dies-child-stays",
            "printf 'partial\\n'\n"
            f"(trap '' TERM; exec sleep 30) &\necho $! > '{pid_file}'\nsleep 30\n",
        )
        started = time.monotonic()
        result = cli.run(script, ["stop"], mutating=True, env=self.fake.env)
        self.assertLess(time.monotonic() - started, 5)
        self.assertTrue(result.indeterminate)
        self.assertEqual(result.stdout, "partial\n")
        child = int(pid_file.read_text().strip())
        self.assertTrue(wait_until_gone(child, 3), f"child {child} survived")

    def test_partial_output_kept_when_pipes_outlive_the_kill(self) -> None:
        # A child in its own session survives the group kill and keeps the
        # pipes open, so the wait after SIGKILL also runs out.
        self.fast_timeouts(read=0.5, grace=0.5)
        pid_file = self.tmp / "child.pid"
        self.kill_later(pid_file)
        script = self.script(
            "hangs-with-child",
            f"printf 'partial\\n'\nsetsid sleep 30 &\necho $! > '{pid_file}'\nsleep 30\n",
        )
        started = time.monotonic()
        result = cli.run(script, ["status"], mutating=False, env=self.fake.env)
        self.assertLess(time.monotonic() - started, 4)
        self.assertTrue(result.timed_out)
        self.assertEqual(result.stdout, "partial\n")


class ArgumentCheckTest(FakeTest):
    def test_refuses_logout_wipe(self) -> None:
        for args in (
            ["logout", "--wipe"],
            ["-p", "logout", "--wipe"],
            ["logout", "--unlink", "--wipe"],
            ["logout", "--wipe=yes"],
            ["--wipe", "logout"],
            ["-p", "--wipe", "logout", "--unlink"],
            ["--wipe=yes", "logout"],
        ):
            with self.subTest(args=args):
                with self.assertRaises(ValueError):
                    self.run_cli(args, mutating=True)
        self.assertEqual(self.fake.calls(), [])

    def test_tresor_named_wipe_still_works(self) -> None:
        self.fake.update(running=True)
        with self.fake.edit() as state:
            state["tresors"].append(
                {"name": "--wipe", "syncPath": None, "owner": "user@example.com",
                 "transfer": {"status": "idle", "filesLeft": 0, "errors": 0}}
            )
        self.assertEqual(
            cli.build_argv("c", ["transfers", "--tresor", "--wipe"]), ["c", "-p", "transfers", "--tresor", "--wipe"]
        )
        self.assertEqual(cli.build_argv("c", ["sync", "--stop", "logout"])[-1], "logout")
        result = self.run_cli(["transfers", "--tresor", "--wipe"])
        self.assertEqual(self.fake.calls(), [["-p", "transfers", "--tresor", "--wipe"]])
        assert result.error is not None
        self.assertEqual(result.error.code, "CLITresorNotSynced")
        self.run_cli(["logout", "--unlink"], mutating=True)
        self.assertTrue(self.fake.state().get("unlinked"))

    def test_rejects_nul_and_line_breaks(self) -> None:
        for bad in ("a\0b", "a\nb", "a\rb", "\n"):
            with self.subTest(arg=bad):
                with self.assertRaises(ValueError):
                    self.run_cli(["sync", "--stop", bad], mutating=True)
        self.assertEqual(self.fake.calls(), [])

    def test_rejects_string_and_non_string_args(self) -> None:
        with self.assertRaises(ValueError):
            cli.run(self.cli, "status", mutating=False, env=self.fake.env)  # type: ignore[arg-type]
        with self.assertRaises(ValueError):
            cli.run(self.cli, ["sync", "--stop", 3], mutating=True, env=self.fake.env)  # type: ignore[list-item]
        with self.assertRaises(ValueError):
            cli.run("cli\nx", ["status"], mutating=False)
        self.assertEqual(self.fake.calls(), [])

    def test_run_many_checks_everything_first(self) -> None:
        with self.assertRaises(ValueError):
            cli.run_many(self.cli, [["status"], ["tresors"], ["transfers", "--tresor", "x\ny"]], env=self.fake.env)
        self.assertEqual(self.fake.calls(), [])


class RunManyTest(FakeTest):
    def test_results_in_input_order(self) -> None:
        self.fake.delay("status", 0.8)
        commands = [["status"], ["tresors"], ["transfers"], ["transfers", "--files"]]
        results = cli.run_many(self.cli, commands, env=self.fake.env)
        slugs = ["status", "tresors", "transfers", "transfers-files"]
        self.assertEqual(
            [result.stdout for result in results],
            [(FIXTURES / "live" / f"{slug}.stdout").read_text() for slug in slugs],
        )
        self.assertEqual(sorted(self.fake.calls()), sorted(["-p", *args] for args in commands))

    def test_empty(self) -> None:
        self.assertEqual(cli.run_many(self.cli, [], env=self.fake.env), [])

    def test_runs_concurrently_at_most_four(self) -> None:
        lock = threading.Lock()
        active = 0
        peak = 0
        real_run = cli.run

        def tracking_run(*args, **kwargs):  # type: ignore[no-untyped-def]
            nonlocal active, peak
            with lock:
                active += 1
                peak = max(peak, active)
            try:
                return real_run(*args, **kwargs)
            finally:
                with lock:
                    active -= 1

        self.fake.delay("status", 0.6)
        with mock.patch.object(cli, "run", side_effect=tracking_run) as patched:
            results = cli.run_many(self.cli, [["status"]] * 6, env=self.fake.env)
        self.assertEqual(peak, 4)
        self.assertEqual(len(results), 6)
        self.assertTrue(all(result.ok for result in results))
        for call in patched.call_args_list:
            self.assertEqual(call.kwargs["mutating"], False)

    def test_timeouts_and_errors_per_command(self) -> None:
        self.fast_timeouts(read=0.5)
        self.fake.delay("status", 30)
        results = cli.run_many(
            self.cli, [["status"], ["transfers", "--tresor", "__no_such_tresor__"], ["tresors"]],
            env=self.fake.env,
        )
        self.assertTrue(results[0].timed_out)
        assert results[1].error is not None
        self.assertEqual(results[1].error.code, "CLIInvalidTresorId")
        self.assertTrue(results[2].ok)


if __name__ == "__main__":
    unittest.main()
