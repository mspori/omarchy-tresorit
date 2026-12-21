"""Tests for start/stop (tresorit_helper/actions_daemon.py)."""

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
from tresorit_helper import cli, main

ROOT = Path(__file__).resolve().parents[2]
HELPER = ROOT / "helper.py"
FAKE_CLI = ROOT / "tests" / "fake_cli" / "tresorit-cli"
ENVELOPE_KEYS = {"schema", "ok", "result", "error", "confirmation", "data"}


class DaemonCase(unittest.TestCase):
    scenario = "live"

    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.fake = FakeCli(self.root / "sandbox", self.scenario)

    def check(self, payload: dict[str, Any]) -> dict[str, Any]:
        self.assertEqual(set(payload), ENVELOPE_KEYS)
        self.assertEqual(payload["schema"], 3)
        self.assertEqual(payload["ok"], payload["result"] == "done")
        return payload

    def helper(self, *argv: str, env: dict[str, str] | None = None) -> tuple[dict[str, Any], int]:
        """The helper as a subprocess."""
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
        """The helper in this process, so the CLI timeouts can be patched."""
        environ = {key: self.fake.env[key] for key in ("HOME", "XDG_STATE_HOME")}
        out = io.StringIO()
        with mock.patch.dict(os.environ, environ), redirect_stdout(out):
            code = main.main(list(argv), env=self.fake.env)
        return self.check(json.loads(out.getvalue())), code

    def fast_mutations(self, seconds: float = 0.5) -> None:
        for name, value in (("MUTATION_TIMEOUT_SECONDS", seconds), ("KILL_GRACE_SECONDS", 0.5)):
            patcher = mock.patch.object(cli, name, value)
            patcher.start()
            self.addCleanup(patcher.stop)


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
