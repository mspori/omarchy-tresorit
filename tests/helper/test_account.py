"""Tests for `logout`, `unlink` and `login` (tresorit_helper/actions_account.py)."""

from __future__ import annotations

import argparse
import contextlib
import io
import json
import os
import select
import signal
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path
from typing import Any
from unittest import mock

from tests.fake_cli.fake import FakeCli
from tresorit_helper import actions_account, cli, main, protocol, state
from tresorit_helper.errors import lookup

ROOT = Path(__file__).resolve().parents[2]
HELPER = ROOT / "helper.py"
PACKAGE = ROOT / "tresorit_helper"
ACCOUNT = "user@example.com"

SIGNED_IN = "Signed in. You can close this window."
CANCELLED = "Sign-in cancelled."


class FakeCase(unittest.TestCase):
    """A fresh fake CLI per test; no test may ever send `--wipe`."""

    scenario = "live"

    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.fake = FakeCli(self.tmp.name, self.scenario)
        self.fake.update(account=ACCOUNT)
        self.fake.clear_calls()
        self.addCleanup(self._assert_never_wiped)

    def _assert_never_wiped(self) -> None:
        for argv in self.fake.calls():
            self.assertFalse(
                any("--wipe" in arg for arg in argv), f"--wipe reached the CLI: {argv}"
            )

    def helper(self, *args: str, stdin: str = "", timeout: float = 30) -> subprocess.CompletedProcess[str]:
        return subprocess.run(
            [sys.executable, "-I", str(HELPER), *args],
            input=stdin, capture_output=True, text=True, env=self.fake.env, timeout=timeout,
        )

    def envelope(self, *args: str) -> tuple[dict[str, Any], int]:
        result = self.helper(*args)
        lines = result.stdout.splitlines()
        self.assertEqual(len(lines), 1, result.stdout + result.stderr)
        return json.loads(lines[0]), result.returncode

    def ctx(self) -> main.Context:
        return main.Context(
            cli_path=cli.find_cli(self.fake.env),
            settings=main.Settings(Path(self.fake.env["HOME"]) / "Tresorit"),
            env=self.fake.env,
        )


# --- logout -----------------------------------------------------------------


class LogoutTest(FakeCase):
    def test_asks_first_then_signs_out(self) -> None:
        payload, code = self.envelope("logout")
        self.assertEqual(code, protocol.EXIT_NEEDS_CONFIRMATION)
        self.assertEqual(payload["result"], "needs-confirmation")
        self.assertFalse(payload["ok"])
        self.assertEqual(payload["confirmation"]["kind"], "sign-out")
        self.assertEqual(self.fake.calls(), [["-p", "status"]])
        self.assertEqual(self.fake.state()["account"], ACCOUNT)

        self.fake.clear_calls()
        payload, code = self.envelope("logout", "--confirmed")
        self.assertEqual(code, protocol.EXIT_DONE, payload)
        self.assertEqual(payload["result"], "done")
        self.assertEqual(self.fake.calls(), [["-p", "status"], ["-p", "logout"]])
        self.assertIsNone(self.fake.state()["account"])
        self.assertNotEqual(self.fake.state().get("unlinked"), True)

    def test_daemon_stopped(self) -> None:
        self.fake.update(running=False)
        payload, code = self.envelope("logout", "--confirmed")
        self.assertEqual(code, protocol.EXIT_FAILED)
        self.assertEqual(payload["error"]["code"], "plugin.daemonStopped")
        self.assertEqual(self.fake.calls(), [["-p", "status"]])

    def test_signed_out(self) -> None:
        self.fake.update(account=None)
        payload, code = self.envelope("logout")
        self.assertEqual(code, protocol.EXIT_FAILED)
        self.assertEqual(payload["error"]["code"], "plugin.signedOut")
        self.assertEqual(self.fake.calls(), [["-p", "status"]])

    def test_cli_error_is_reported(self) -> None:
        self.fake.fail("logout", "CLIModalNotification")
        payload, code = self.envelope("logout", "--confirmed")
        self.assertEqual(code, protocol.EXIT_FAILED)
        self.assertEqual(payload["error"]["code"], "CLIModalNotification")
        self.assertEqual(payload["error"]["messageKey"], "error.cli.modalNotification")

    def test_status_unreadable(self) -> None:
        self.fake.respond("status", "garbage\n")
        payload, _ = self.envelope("logout")
        self.assertEqual(payload["error"]["code"], "plugin.parseFailed")
        self.assertNotIn(["-p", "logout"], self.fake.calls())

    def test_timeout_is_indeterminate(self) -> None:
        self.fake.delay("logout", 5, after=True)
        args = argparse.Namespace(confirmed=True)
        with mock.patch.object(cli, "MUTATION_TIMEOUT_SECONDS", 0.5), \
                mock.patch.object(cli, "KILL_GRACE_SECONDS", 0.5):
            payload, code = actions_account.logout(args, self.ctx())
        self.assertEqual(code, protocol.EXIT_INDETERMINATE)
        self.assertEqual(payload["result"], "indeterminate")
        self.assertEqual(payload["error"]["code"], "plugin.indeterminate")


# --- unlink -----------------------------------------------------------------


class UnlinkTest(FakeCase):
    def key(self) -> str:
        return state.account_key(ACCOUNT)

    def test_asks_first_then_unlinks(self) -> None:
        payload, code = self.envelope("unlink", f"--account-key={self.key()}")
        self.assertEqual(code, protocol.EXIT_NEEDS_CONFIRMATION)
        self.assertEqual(payload["confirmation"]["kind"], "unlink-device")
        self.assertEqual(self.fake.calls(), [["-p", "status"]])

        self.fake.clear_calls()
        payload, code = self.envelope("unlink", f"--account-key={self.key()}", "--confirmed")
        self.assertEqual(code, protocol.EXIT_DONE, payload)
        self.assertEqual(self.fake.calls(), [["-p", "status"], ["-p", "logout", "--unlink"]])
        after = self.fake.state()
        self.assertIsNone(after["account"])
        self.assertTrue(after["unlinked"])

    def test_account_mismatch(self) -> None:
        other = state.account_key("someone@example.com")
        payload, code = self.envelope("unlink", f"--account-key={other}", "--confirmed")
        self.assertEqual(code, protocol.EXIT_FAILED)
        self.assertEqual(payload["error"]["code"], "plugin.accountChanged")
        self.assertEqual(self.fake.calls(), [["-p", "status"]])
        self.assertEqual(self.fake.state()["account"], ACCOUNT)

    def test_account_key_required(self) -> None:
        payload, code = self.envelope("unlink", "--confirmed")
        self.assertEqual(code, protocol.EXIT_USAGE)
        self.assertEqual(payload["error"]["code"], "plugin.usage")
        self.assertEqual(self.fake.calls(), [])

    def test_empty_account_key_never_matches(self) -> None:
        payload, _ = self.envelope("unlink", "--account-key=", "--confirmed")
        self.assertEqual(payload["error"]["code"], "plugin.accountChanged")

    def test_signed_out(self) -> None:
        self.fake.update(account=None)
        payload, _ = self.envelope("unlink", f"--account-key={self.key()}", "--confirmed")
        self.assertEqual(payload["error"]["code"], "plugin.signedOut")
        self.assertEqual(self.fake.calls(), [["-p", "status"]])

    def test_wipe_is_not_an_option(self) -> None:
        payload, code = self.envelope("unlink", f"--account-key={self.key()}", "--wipe")
        self.assertEqual(code, protocol.EXIT_USAGE)
        self.assertEqual(self.fake.calls(), [])


# --- --wipe is never built -----------------------------------------------------


class NeverWipeTest(FakeCase):
    def test_no_argv_the_helper_builds_contains_wipe(self) -> None:
        built: list[list[str]] = []
        real = cli.build_argv

        def spy(path: str, args: Any) -> list[str]:
            argv = real(path, args)
            built.append(argv)
            return argv

        key = state.account_key(ACCOUNT)
        with mock.patch.object(cli, "build_argv", spy), \
                contextlib.redirect_stdout(io.StringIO()):
            for handler, args in (
                (actions_account.logout, argparse.Namespace(confirmed=False)),
                (actions_account.unlink, argparse.Namespace(account_key=key, confirmed=False)),
                (actions_account.unlink, argparse.Namespace(account_key=key, confirmed=True)),
            ):
                handler(args, self.ctx())
            self.fake.update(account=ACCOUNT)
            actions_account.logout(argparse.Namespace(confirmed=True), self.ctx())
            self.fake.update(account=None)
            with mock.patch.object(actions_account, "_ask", side_effect=["", ACCOUNT]), \
                    mock.patch.object(cli, "run_interactive", wraps=self._no_tty_login):
                actions_account.login(argparse.Namespace(method=""), self.ctx())
            actions_account.login(argparse.Namespace(method=""), self.ctx())  # already signed in

        self.assertIn(["-p", "logout"], [argv[1:] for argv in built])
        self.assertIn(["-p", "logout", "--unlink"], [argv[1:] for argv in built])
        self.assertTrue(any("login" in argv for argv in built))
        for argv in built:
            self.assertFalse(any("wipe" in arg for arg in argv), argv)

    def _no_tty_login(self, path: str, args: Any, *, env: Any = None) -> cli.CliResult:
        argv = cli.build_argv(path, args)
        done = subprocess.run(argv, input="pw\n", capture_output=True, text=True, env=env)
        return cli.CliResult(done.returncode, done.stdout, done.stderr)

    def test_source_never_spells_wipe_as_an_argument(self) -> None:
        source = (PACKAGE / "actions_account.py").read_text(encoding="utf-8")
        for line in source.splitlines():
            if '"--wipe"' in line or "'--wipe'" in line:
                self.fail(f"actions_account.py builds --wipe: {line.strip()}")

    def test_runners_refuse_wipe(self) -> None:
        path = cli.find_cli(self.fake.env)
        assert path is not None
        for args in (["logout", "--wipe"], ["--wipe", "logout"], ["logout", "--wipe=yes"]):
            with self.assertRaises(ValueError):
                cli.run(path, args, mutating=True, env=self.fake.env)
            with self.assertRaises(ValueError):
                cli.run_interactive(path, args, env=self.fake.env)
        self.assertEqual(self.fake.calls(), [])


# --- login --------------------------------------------------------------------


class LoginTest(FakeCase):
    def setUp(self) -> None:
        super().setUp()
        self.fake.update(account=None)
        self.fake.clear_calls()

    def assert_no_error_block(self, text: str) -> None:
        self.assertNotIn("Error code:", text)
        self.assertNotIn("Trace:", text)

    def test_menu_email_with_two_factor(self) -> None:
        self.fake.update(login={"email": ACCOUNT, "password": "pw", "totp": "123456"})
        result = self.helper("login", stdin=f"1\n{ACCOUNT}\npw\n123456\n")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("1) Email and password", result.stdout)
        self.assertIn("Two-factor authentication code:", result.stdout)  # the CLI's own prompt
        self.assertTrue(result.stdout.rstrip().endswith(SIGNED_IN), result.stdout)
        self.assertEqual(
            self.fake.calls(),
            [["-p", "status"], ["-p", "login", "--email", ACCOUNT, "--password-on-stdin"]],
        )
        self.assertEqual(self.fake.state()["account"], ACCOUNT)
        self.assertNotIn("{", result.stdout)  # plain text, no JSON

    def test_method_email_skips_the_menu_and_reprompts_empty_email(self) -> None:
        result = self.helper("login", "--method", "email", stdin=f"\n  \n{ACCOUNT}\npw\n")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertNotIn("1) Email", result.stdout)
        self.assertEqual(result.stdout.count("Email: "), 3)
        self.assertIn(SIGNED_IN, result.stdout)

    def test_sso(self) -> None:
        self.fake.update(login={"ssoAccount": ACCOUNT})
        result = self.helper("login", "--method", "sso")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(self.fake.calls(), [["-p", "status"], ["-p", "login", "--sso"]])
        self.assertIn(SIGNED_IN, result.stdout)

    def test_menu_sso_after_a_wrong_choice(self) -> None:
        result = self.helper("login", stdin="3\n2\n")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("Type 1 or 2", result.stdout)
        self.assertEqual(self.fake.calls()[-1], ["-p", "login", "--sso"])

    def test_starts_the_daemon_first(self) -> None:
        self.fake.update(running=False)
        result = self.helper("login", "--method", "sso")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertTrue(result.stdout.startswith("Starting Tresorit…"), result.stdout)
        self.assertEqual(
            self.fake.calls(),
            [["-p", "status"], ["-p", "start"], ["-p", "status"], ["-p", "login", "--sso"]],
        )

    def test_start_failure_is_explained(self) -> None:
        self.fake.update(running=False)
        self.fake.fail("start", "CLIVersionMismatch")
        result = self.helper("login", "--method", "sso")
        self.assertEqual(result.returncode, 1)
        self.assertIn(lookup("CLIVersionMismatch")[1], result.stdout)
        self.assertNotIn(["-p", "login", "--sso"], self.fake.calls())

    def test_already_signed_in(self) -> None:
        self.fake.update(account=ACCOUNT)
        result = self.helper("login", "--method", "email")
        self.assertEqual(result.returncode, 0)
        self.assertEqual(result.stdout.strip(), f"Already signed in as {ACCOUNT}.")
        self.assertEqual(self.fake.calls(), [["-p", "status"]])

    def test_already_signed_in_account_is_printed_safely(self) -> None:
        self.fake.update(account="user@example.com\x1b]0;evil\x07")
        result = self.helper("login")
        self.assertNotIn("\x1b", result.stdout)
        self.assertNotIn("\x07", result.stdout)

    def test_wrong_password_shows_the_catalog_message(self) -> None:
        self.fake.update(login={"email": ACCOUNT, "password": "right"})
        result = self.helper("login", "--method", "email", stdin=f"{ACCOUNT}\nwrong\n")
        self.assertEqual(result.returncode, 1)
        self.assertIn("Sign-in failed. " + lookup("CLIBadPasswordOrEmail")[1], result.stdout)
        self.assert_no_error_block(result.stdout)
        self.assertNotIn(SIGNED_IN, result.stdout)

    def test_wrong_two_factor_code(self) -> None:
        self.fake.update(login={"totp": "123456"})
        result = self.helper("login", "--method", "email", stdin=f"{ACCOUNT}\npw\n000000\n")
        self.assertEqual(result.returncode, 1)
        self.assertIn(lookup("CLIInvalidTwoFactor")[1], result.stdout)
        self.assert_no_error_block(result.stdout)

    def test_unknown_cli_code_gets_the_generic_message(self) -> None:
        self.fake.fail("login", "CLISomethingNew", "Brand new failure")
        result = self.helper("login", "--method", "sso")
        self.assertEqual(result.returncode, 1)
        self.assertIn("Sign-in failed. " + lookup("CLISomethingNew")[1], result.stdout)
        self.assert_no_error_block(result.stdout)

    def test_failure_without_an_error_block(self) -> None:
        self.fake.respond("login", "", exit=3, stderr="boom\n")
        result = self.helper("login", "--method", "sso")
        self.assertEqual(result.returncode, 3)
        self.assertIn("boom", result.stdout)  # the CLI's own words stay visible
        self.assertIn("Sign-in failed. " + lookup("plugin.unknown")[1], result.stdout)

    def test_eof_at_the_menu(self) -> None:
        result = self.helper("login", stdin="")
        self.assertEqual(result.returncode, 2)
        self.assertTrue(result.stdout.rstrip().endswith(CANCELLED), result.stdout)
        self.assertEqual(self.fake.calls(), [["-p", "status"]])

    def test_eof_at_the_email_prompt(self) -> None:
        result = self.helper("login", "--method", "email", stdin="user@exa")
        self.assertEqual(result.returncode, 2)
        self.assertIn(CANCELLED, result.stdout)
        self.assertEqual(self.fake.calls(), [["-p", "status"]])

    def test_ctrl_c_at_the_email_prompt(self) -> None:
        proc = subprocess.Popen(
            [sys.executable, "-I", str(HELPER), "login", "--method", "email"],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
            env=self.fake.env,
        )
        self.addCleanup(proc.kill)
        output = self._read_until(proc, b"Email: ")
        proc.send_signal(signal.SIGINT)
        rest, _ = proc.communicate(timeout=10)
        self.assertEqual(proc.returncode, 130, output + rest)
        self.assertIn(CANCELLED.encode(), rest)

    def test_ctrl_c_while_the_cli_runs(self) -> None:
        self.fake.delay("login", 30)
        proc = subprocess.Popen(
            [sys.executable, "-I", str(HELPER), "login", "--method", "sso"],
            stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
            env=self.fake.env, start_new_session=True,
        )
        self.addCleanup(proc.kill)
        self._read_until(proc, b"browser")
        deadline = time.monotonic() + 10
        while ["-p", "login", "--sso"] not in self.fake.calls() and time.monotonic() < deadline:
            time.sleep(0.05)
        os.killpg(proc.pid, signal.SIGINT)  # what Ctrl-C in the terminal does
        rest, _ = proc.communicate(timeout=15)
        self.assertEqual(proc.returncode, 130)
        self.assertIn(CANCELLED.encode(), rest)
        self.assertIsNone(self.fake.state()["account"])

    def _read_until(self, proc: subprocess.Popen[bytes], marker: bytes) -> bytes:
        assert proc.stdout is not None
        data = b""
        deadline = time.monotonic() + 10
        while marker not in data:
            remaining = deadline - time.monotonic()
            self.assertGreater(remaining, 0, f"never saw {marker!r} in {data!r}")
            ready, _, _ = select.select([proc.stdout], [], [], remaining)
            if ready:
                chunk = os.read(proc.stdout.fileno(), 4096)
                self.assertTrue(chunk, f"output ended before {marker!r}: {data!r}")
                data += chunk
        return data

    def test_not_installed_is_plain_text(self) -> None:
        env = dict(self.fake.env, TRESORIT_CLI=str(Path(self.tmp.name) / "missing"))
        result = subprocess.run(
            [sys.executable, "-I", str(HELPER), "login"],
            input="", capture_output=True, text=True, env=env, timeout=30,
        )
        self.assertEqual(result.returncode, 1)
        self.assertEqual(result.stdout.strip(), lookup("plugin.notInstalled")[1])

    def test_bad_method_is_a_usage_error(self) -> None:
        payload, code = self.envelope("login", "--method", "carrier-pigeon")
        self.assertEqual(code, protocol.EXIT_USAGE)
        self.assertEqual(payload["error"]["code"], "plugin.usage")
        self.assertEqual(self.fake.calls(), [])

    def test_email_that_looks_like_an_option_is_refused(self) -> None:
        result = self.helper("login", "--method", "email", stdin=f"--sso\n{ACCOUNT}\npw\n")
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertIn("doesn't look like an email", result.stdout)
        self.assertEqual(
            self.fake.calls()[-1], ["-p", "login", "--email", ACCOUNT, "--password-on-stdin"]
        )


# --- cli.py pieces ----------------------------------------------------------------


class ErrorBlockFilterTest(unittest.TestCase):
    def run_filter(self, chunks: list[bytes]) -> bytes:
        gate = cli.ErrorBlockFilter()
        return b"".join(gate.feed(chunk) for chunk in chunks) + gate.flush()

    def test_plain_output_passes_unchanged(self) -> None:
        text = b"Password: \r\nTwo-factor code: Error\r\nE"
        for size in (1, 3, len(text)):
            chunks = [text[i:i + size] for i in range(0, len(text), size)]
            self.assertEqual(self.run_filter(chunks), text, size)

    def test_block_is_dropped_even_when_split(self) -> None:
        text = b"Password: Error code:\tCLIBadPasswordOrEmail\r\nDescription:\tx\r\nTrace:\t-\r\n"
        for size in (1, 4, len(text)):
            chunks = [text[i:i + size] for i in range(0, len(text), size)]
            self.assertEqual(self.run_filter(chunks), b"Password: ", size)

    def test_possible_start_is_held_until_resolved(self) -> None:
        gate = cli.ErrorBlockFilter()
        self.assertEqual(gate.feed(b"Hello Err"), b"Hello ")
        self.assertEqual(gate.feed(b"and"), b"Errand")


class FindErrorBlockTest(unittest.TestCase):
    def test_block_after_a_prompt(self) -> None:
        error = cli.find_error_block(
            "Password: Error code:\tCLIBadPasswordOrEmail\r\nDescription:\tWrong\r\nTrace:\t-\r\n"
        )
        self.assertEqual(error, cli.CliError("CLIBadPasswordOrEmail", "Wrong"))

    def test_no_block(self) -> None:
        self.assertIsNone(cli.find_error_block("Password: \r\n"))


class InteractiveRunnerTest(FakeCase):
    def test_not_runnable(self) -> None:
        result = cli.run_interactive(str(Path(self.tmp.name) / "missing"), ["login", "--sso"])
        self.assertEqual(result.exit_code, cli.EXIT_NOT_RUNNABLE)
        self.assertEqual(result.error and result.error.code, cli.CODE_NOT_RUNNABLE)

    def test_argument_checks_apply(self) -> None:
        path = cli.find_cli(self.fake.env)
        assert path is not None
        with self.assertRaises(ValueError):
            cli.run_interactive(path, ["login", "--email", "a\nb"], env=self.fake.env)
        with self.assertRaises(ValueError):
            cli.run_interactive(path, "login --sso", env=self.fake.env)  # type: ignore[arg-type]

    def test_output_is_forwarded_and_kept(self) -> None:
        path = cli.find_cli(self.fake.env)
        assert path is not None
        self.fake.update(account=ACCOUNT)
        read_fd, write_fd = os.pipe()
        try:
            result = cli.run_interactive(path, ["login", "--sso"], env=self.fake.env, out_fd=write_fd)
        finally:
            os.close(write_fd)
        with os.fdopen(read_fd, "rb") as shown:
            forwarded = shown.read()
        self.assertEqual(result.exit_code, 1)
        self.assertEqual(result.error and result.error.code, "CLIAlreadyLoggedIn")
        self.assertIn("CLIAlreadyLoggedIn", result.stdout)
        self.assertNotIn(b"Error code:", forwarded)


if __name__ == "__main__":
    unittest.main()
