"""Tests for helper.py, tresorit_helper/main.py and tresorit_helper/protocol.py."""

from __future__ import annotations

import io
import json
import os
import subprocess
import sys
import tempfile
import textwrap
import unittest
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path
from unittest import mock

from tests.fake_cli.fake import FakeCli
from tresorit_helper import errors, main, protocol
from tresorit_helper.errors import PluginError

ROOT = Path(__file__).resolve().parents[2]
HELPER = ROOT / "helper.py"
ENVELOPE_KEYS = {"schema", "ok", "result", "error", "confirmation", "data"}


class ProcessCase(unittest.TestCase):
    """Shared helpers: runs `python3 -I helper.py …` the way QML does (no tests here)."""

    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.fake = FakeCli(self.tmp.name, "syncing")

    def run_helper(self, *args: str, env: dict[str, str] | None = None) -> subprocess.CompletedProcess[str]:
        return subprocess.run(
            [sys.executable, "-I", "-B", str(HELPER), *args],
            cwd=self.tmp.name,  # not the repo: -I must still find the package
            env=self.fake.env if env is None else env,
            capture_output=True,
            text=True,
            timeout=30,
        )

    def envelope(self, proc: subprocess.CompletedProcess[str]) -> dict:
        lines = proc.stdout.splitlines()
        self.assertEqual(len(lines), 1, proc.stdout + proc.stderr)
        payload = json.loads(lines[0])
        self.assertEqual(set(payload), ENVELOPE_KEYS)
        self.assertEqual(payload["schema"], 3)
        return payload

    def assert_usage(self, proc: subprocess.CompletedProcess[str]) -> dict:
        self.assertEqual(proc.returncode, protocol.EXIT_USAGE, proc.stderr)
        payload = self.envelope(proc)
        self.assertEqual(payload["result"], "failed")
        self.assertFalse(payload["ok"])
        self.assertEqual(payload["error"]["code"], "plugin.usage")
        self.assertEqual(payload["error"]["messageKey"], "error.plugin.usage")
        return payload


class HelperProcess(ProcessCase):
    def test_selftest_done(self) -> None:
        proc = self.run_helper("selftest")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(
            self.envelope(proc),
            {"schema": 3, "ok": True, "result": "done", "error": None, "confirmation": None, "data": {"ok": True}},
        )
        self.assertEqual(proc.stderr, "")

    def test_global_options_before_command(self) -> None:
        proc = self.run_helper("--sync-root", "~/Sync", "--recent-limit", "40", "selftest")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertTrue(self.envelope(proc)["ok"])

    def test_unknown_command_is_usage_error(self) -> None:
        payload = self.assert_usage(self.run_helper("no-such-command"))
        self.assertIn("no-such-command", payload["error"]["detail"])

    def test_missing_command_is_usage_error(self) -> None:
        self.assert_usage(self.run_helper())

    def test_bad_option_is_usage_error(self) -> None:
        self.assert_usage(self.run_helper("--recent-limit", "0", "selftest"))
        self.assert_usage(self.run_helper("--recent-limit", "many", "selftest"))
        self.assert_usage(self.run_helper("selftest", "--nope"))

    def test_help_keeps_stdout_json(self) -> None:
        proc = self.run_helper("--help")
        self.assert_usage(proc)
        self.assertIn("usage:", proc.stderr)

    def test_crash_is_one_envelope(self) -> None:
        proc = self.run_helper("selftest", "--crash")
        self.assertEqual(proc.returncode, protocol.EXIT_FAILED)
        payload = self.envelope(proc)  # the handler's print() went to stderr
        self.assertEqual(payload["result"], "failed")
        self.assertEqual(payload["error"]["code"], "plugin.unknown")
        self.assertEqual(payload["error"]["detail"], "RuntimeError")
        self.assertIn("Traceback", proc.stderr)
        self.assertIn("printed to stdout by a handler", proc.stderr)

    def test_list_message_keys(self) -> None:
        proc = self.run_helper("--list-message-keys")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(proc.stdout.splitlines(), errors.all_message_keys())

    def test_list_message_keys_with_command_is_usage_error(self) -> None:
        self.assert_usage(self.run_helper("--list-message-keys", "selftest"))

    def test_tresor_id_after_double_dash(self) -> None:
        proc = self.run_helper(
            "--sync-root=-odd", "selftest-tresor",
            "--account-key", "K", "--path", "/home/u/Tresorit/Documents", "--confirmed", "--", "Documents",
        )
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(self.envelope(proc)["data"], {
            "tresorId": "Documents", "accountKey": "K",
            "path": "/home/u/Tresorit/Documents", "confirmed": True,
        })

    def test_tresor_id_that_looks_like_an_option(self) -> None:
        # Without --confirmed before '--', an id spelled "--confirmed" must not confirm.
        for tresor_id in ("--confirmed", "-x", "--", "--path=/etc", "selftest", "Foo [1]"):
            with self.subTest(tresor_id=tresor_id):
                proc = self.run_helper("selftest-tresor", "--account-key", "K", "--", tresor_id)
                self.assertEqual(proc.returncode, 0, proc.stderr)
                data = self.envelope(proc)["data"]
                self.assertEqual(data["tresorId"], tresor_id)
                self.assertFalse(data["confirmed"])
                self.assertEqual(data["path"], "")

    def test_tresor_id_usage_errors(self) -> None:
        cases = {
            "no '--'": ["selftest-tresor", "Documents"],
            "nothing after '--'": ["selftest-tresor", "--"],
            "two ids": ["selftest-tresor", "--", "Documents", "Photos"],
            "empty id": ["selftest-tresor", "--", ""],
            "options after '--'": ["selftest-tresor", "--", "Documents", "--confirmed"],
            "command without id": ["selftest", "--", "Documents"],
            "'--' without command": ["--", "Documents"],
        }
        for name, argv in cases.items():
            with self.subTest(name):
                self.assert_usage(self.run_helper(*argv))

    def test_runs_through_symlink(self) -> None:
        link = Path(self.tmp.name) / "helper.py"
        link.symlink_to(HELPER)
        proc = subprocess.run(
            [sys.executable, "-I", "-B", str(link), "selftest"],
            cwd=self.tmp.name, env=self.fake.env, capture_output=True, text=True, timeout=30,
        )
        self.assertEqual(proc.returncode, 0, proc.stderr)


# Registers one command, then runs the real entry point. {handler} is the
# body of `handle(args, ctx)`.
DRIVER = """\
import os, subprocess, sys
sys.path.insert(0, {root!r})
from tresorit_helper import main, protocol

def handle(args, ctx):
{handler}

main.register("probe", None, handle, requires_cli=False)
sys.exit(main.main(sys.argv[1:]))
"""


class ServiceArgv(unittest.TestCase):
    def test_service_runs_helper_without_bytecode(self) -> None:
        # -B just keeps the plugin folder clean: no __pycache__ next to the
        # code. (The shell already ignores __pycache__ when it watches plugins.)
        line = next(l for l in (ROOT / "Service.qml").read_text(encoding="utf-8").splitlines()
                    if "property var helperCommand:" in l)
        self.assertIn('"python3", "-I", "-B",', line)


class Review(ProcessCase):
    """r2 review fixes: encoding, fd-level redirect, broken pipes, parsing."""

    def run_driver(self, handler: str, *args: str) -> subprocess.CompletedProcess[str]:
        driver = Path(self.tmp.name) / "driver.py"
        driver.write_text(DRIVER.format(root=str(ROOT), handler=textwrap.indent(textwrap.dedent(handler), "    ")))
        return subprocess.run(
            [sys.executable, "-I", "-B", str(driver), "probe", *args],
            cwd=self.tmp.name, env=self.fake.env, capture_output=True, text=True, timeout=30,
        )

    # 1. Lone surrogates can't break the output.

    def test_surrogate_tresor_id(self) -> None:
        raw = b"Doc\xffs"  # not UTF-8: Python decodes argv with surrogateescape
        proc = subprocess.run(
            [sys.executable, "-I", "-B", str(HELPER), "selftest-tresor", "--", raw],
            cwd=self.tmp.name, env=self.fake.env, capture_output=True, timeout=30,
        )
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(proc.stderr, b"")
        self.assertEqual(len(proc.stdout.splitlines()), 1)
        payload = json.loads(proc.stdout.decode("utf-8"))  # valid UTF-8 on the wire
        self.assertEqual(payload["data"]["tresorId"], os.fsdecode(raw))
        self.assertIn(b"\\udcff", proc.stdout)

    def test_surrogate_data_from_handler(self) -> None:
        proc = self.run_driver(
            'return protocol.done({"name": os.fsdecode(b"caf\\xe9.txt"), "ok": "\u00e9\u2713"})'
        )
        self.assertEqual(proc.returncode, 0, proc.stderr)
        data = self.envelope(proc)["data"]
        self.assertEqual(data, {"name": "caf\udce9.txt", "ok": "\u00e9\u2713"})

    def test_unserializable_payload_falls_back(self) -> None:
        proc = self.run_driver('return protocol.done({"path": object()})')
        self.assertEqual(proc.returncode, protocol.EXIT_FAILED)
        payload = self.envelope(proc)
        self.assertEqual((payload["error"]["code"], payload["error"]["detail"]), ("plugin.unknown", "TypeError"))
        self.assertIn("Traceback", proc.stderr)

    # 2. fd 1 itself is redirected while a handler runs.

    def test_handler_child_process_and_raw_fd_writes_stay_off_stdout(self) -> None:
        proc = self.run_driver("""
            print("from print")
            sys.stdout.write("buffered on sys.stdout\\n")
            sys.__stdout__.write("buffered on sys.__stdout__\\n")
            os.write(1, b"from os.write\\n")
            subprocess.run([sys.executable, "-c", "print('from a child')"], check=True)
            return protocol.done({"ok": True})
        """)
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(proc.stdout, '{"schema":3,"ok":true,"result":"done","error":null,"confirmation":null,"data":{"ok":true}}\n')
        for text in ("from print", "buffered on sys.stdout", "buffered on sys.__stdout__", "from os.write", "from a child"):
            self.assertIn(text, proc.stderr)

    # 3. A reader that went away keeps the intended exit code, without noise.

    def run_into_closed_pipe(self, *args: str) -> subprocess.CompletedProcess[str]:
        read_end, write_end = os.pipe()
        os.close(read_end)  # every write to stdout now fails with EPIPE
        try:
            return subprocess.run(
                [sys.executable, "-I", "-B", str(HELPER), *args],
                cwd=self.tmp.name, env=self.fake.env, stdout=write_end, stderr=subprocess.PIPE,
                text=True, timeout=30,
            )
        finally:
            os.close(write_end)

    def test_broken_pipe_keeps_exit_code(self) -> None:
        for args, code in ((["selftest"], 0), (["--list-message-keys"], 0), (["no-such-command"], 2),
                           (["selftest", "--crash"], 1)):
            with self.subTest(args=args):
                proc = self.run_into_closed_pipe(*args)
                self.assertEqual(proc.returncode, code, proc.stderr)
                self.assertNotIn("BrokenPipe", proc.stderr)
                self.assertNotIn("Exception ignored", proc.stderr)

    # 4. No option abbreviations.

    def test_abbreviated_options_are_usage_errors(self) -> None:
        for argv in (["--sync", "/home/u/T", "selftest"], ["--recent", "5", "selftest"],
                     ["--list", "selftest"], ["selftest-tresor", "--conf", "--", "Documents"],
                     ["selftest-tresor", "--account", "K", "--", "Documents"]):
            with self.subTest(argv=argv):
                self.assert_usage(self.run_helper(*argv))

    # 5. --recent-limit takes plain ASCII digits only.

    def test_recent_limit_ascii_digits_only(self) -> None:
        for value in ("+5", " 5", "5 ", "1_0", "\u0663", "5\n", "-5", "5.0", "", "0", "1001"):
            with self.subTest(value=value):
                self.assert_usage(self.run_helper(f"--recent-limit={value}", "selftest"))
        for value in ("1", "05", "1000"):
            with self.subTest(value=value):
                self.assertEqual(self.run_helper(f"--recent-limit={value}", "selftest").returncode, 0)

    # 6. Snapshot commands print their own object, not an envelope.

    def test_non_envelope_payload_printed_as_is(self) -> None:
        proc = self.run_driver('return {"schema": 3, "phase": "idle", "tresors": []}, 0')
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(json.loads(proc.stdout), {"schema": 3, "phase": "idle", "tresors": []})


class InProcess(unittest.TestCase):
    """Registry, context and envelope behaviour, with `main.main` called directly."""

    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.fake = FakeCli(self.tmp.name, "syncing")
        saved = dict(main._COMMANDS)
        saved_keys = set(main._MESSAGE_KEYS)

        def restore() -> None:
            main._COMMANDS.clear()
            main._COMMANDS.update(saved)
            main._MESSAGE_KEYS.clear()
            main._MESSAGE_KEYS.update(saved_keys)

        self.addCleanup(restore)

    def call(self, *argv: str, env: dict[str, str] | None = None) -> tuple[int, str, str]:
        out, err = io.StringIO(), io.StringIO()
        with redirect_stdout(out), redirect_stderr(err):
            code = main.main(list(argv), env=self.fake.env if env is None else env)
        return code, out.getvalue(), err.getvalue()

    def call_json(self, *argv: str, env: dict[str, str] | None = None) -> tuple[int, dict]:
        code, out, err = self.call(*argv, env=env)
        lines = out.splitlines()
        self.assertEqual(len(lines), 1, out + err)
        return code, json.loads(lines[0])

    def test_registered_command_gets_args_and_context(self) -> None:
        seen = {}

        def configure(parser):
            parser.add_argument("tresor_id")

        def handle(args, ctx):
            seen["args"], seen["ctx"] = args, ctx
            return protocol.done({"id": args.tresor_id})

        main.register("probe", configure, handle)
        code, payload = self.call_json("--sync-root", "~/Sync", "--recent-limit", "40", "probe", "T1")
        self.assertEqual((code, payload["data"]), (0, {"id": "T1"}))
        ctx = seen["ctx"]
        home = Path(self.fake.env["HOME"])
        self.assertEqual(ctx.settings.sync_root, home / "Sync")
        self.assertEqual(ctx.settings.recent_limit, 40)
        self.assertEqual(ctx.cli_path, self.fake.env["TRESORIT_CLI"])
        self.assertIsNone(ctx.state)

    def test_default_settings(self) -> None:
        seen = {}
        main.register("probe", None, lambda args, ctx: (seen.setdefault("ctx", ctx), protocol.done())[1])
        self.assertEqual(self.call_json("probe")[0], 0)
        home = Path(self.fake.env["HOME"])
        self.assertEqual(seen["ctx"].settings.sync_root, home / "Tresorit")
        self.assertEqual(seen["ctx"].settings.recent_limit, main.DEFAULT_RECENT_LIMIT)

    def test_resolve_sync_root(self) -> None:
        env = {"HOME": "/home/u"}
        self.assertEqual(main.resolve_sync_root("", env), Path("/home/u/Tresorit"))
        self.assertEqual(main.resolve_sync_root("   ", env), Path("/home/u/Tresorit"))
        self.assertEqual(main.resolve_sync_root(None, env), Path("/home/u/Tresorit"))
        self.assertEqual(main.resolve_sync_root("~", env), Path("/home/u"))
        self.assertEqual(main.resolve_sync_root("~/Sync", env), Path("/home/u/Sync"))
        self.assertEqual(main.resolve_sync_root("/data/Tresorit", env), Path("/data/Tresorit"))

    def test_registered_tresor_id_command(self) -> None:
        seen = {}

        def configure(parser):
            parser.add_argument("--confirmed", action="store_true")

        def handle(args, ctx):
            seen["args"] = args
            return protocol.done()

        main.register("probe", configure, handle, tresor_id=True)
        self.assertEqual(self.call_json("probe", "--", "--confirmed")[0], 0)
        self.assertEqual((seen["args"].tresor_id, seen["args"].confirmed), ("--confirmed", False))
        self.assertEqual(self.call_json("probe", "--confirmed", "--", "-")[0], 0)
        self.assertEqual((seen["args"].tresor_id, seen["args"].confirmed), ("-", True))
        self.assertEqual(self.call_json("probe", "Documents")[0], protocol.EXIT_USAGE)

    def test_duplicate_registration_refused(self) -> None:
        with self.assertRaises(ValueError):
            main.register("selftest", None, lambda args, ctx: protocol.done())

    def no_cli_env(self) -> dict[str, str]:
        env = dict(self.fake.env)
        env["TRESORIT_CLI"] = str(Path(self.tmp.name) / "missing-cli")
        return env

    def test_missing_cli(self) -> None:
        called = []
        main.register("probe", None, lambda args, ctx: (called.append(1), protocol.done())[1])
        code, payload = self.call_json("probe", env=self.no_cli_env())
        self.assertEqual(code, protocol.EXIT_FAILED)
        self.assertEqual(payload["error"]["code"], "plugin.notInstalled")
        self.assertEqual(called, [])

    def test_command_without_cli_requirement_runs(self) -> None:
        seen = {}
        main.register(
            "probe", None,
            lambda args, ctx: (seen.setdefault("cli", ctx.cli_path), protocol.done())[1],
            requires_cli=False,
        )
        self.assertEqual(self.call_json("probe", env=self.no_cli_env())[0], 0)
        self.assertIsNone(seen["cli"])

    def test_plugin_error_becomes_failed(self) -> None:
        def handle(args, ctx):
            raise PluginError("plugin.tresorNotFound", "T1")

        main.register("probe", None, handle)
        code, payload = self.call_json("probe")
        self.assertEqual(code, protocol.EXIT_FAILED)
        self.assertEqual(payload["error"]["code"], "plugin.tresorNotFound")
        self.assertEqual(payload["error"]["detail"], "T1")

    def test_injected_crash(self) -> None:
        def handle(args, ctx):
            print("noise")
            raise KeyError("boom")

        main.register("probe", None, handle)
        code, out, err = self.call("probe")
        self.assertEqual(code, protocol.EXIT_FAILED)
        payload = json.loads(out)
        self.assertEqual(len(out.splitlines()), 1)
        self.assertEqual(payload["error"]["detail"], "KeyError")
        self.assertIn("noise", err)
        self.assertIn("Traceback", err)

    def test_sys_exit_in_handler_is_caught(self) -> None:
        main.register("probe", None, lambda args, ctx: sys.exit(5))
        code, payload = self.call_json("probe")
        self.assertEqual((code, payload["error"]["detail"]), (1, "SystemExit"))

    def test_bad_return_value_is_crash(self) -> None:
        main.register("probe", None, lambda args, ctx: {"ok": True})
        code, payload = self.call_json("probe")
        self.assertEqual((code, payload["error"]["detail"]), (1, "TypeError"))

    def test_handler_exit_codes_pass_through(self) -> None:
        main.register("confirm", None, lambda args, ctx: protocol.needs_confirmation("sign-out"))
        main.register(
            "unsure", None,
            lambda args, ctx: protocol.indeterminate(PluginError("plugin.indeterminate")),
        )
        self.assertEqual(self.call_json("confirm")[0], 3)
        self.assertEqual(self.call_json("unsure")[0], 4)

    def test_registered_message_keys_are_listed(self) -> None:
        main.register_message_keys(["error.plugin.zzExtra", "error.cli.unknown"])
        code, out, _ = self.call("--list-message-keys")
        self.assertEqual(code, 0)
        self.assertEqual(out.splitlines(), sorted(set(errors.all_message_keys()) | {"error.plugin.zzExtra"}))
        with self.assertRaises(ValueError):
            main.register_message_keys([""])

    def test_command_module_import_failure_is_envelope(self) -> None:
        with mock.patch.object(main, "_loaded", False), \
                mock.patch.object(main, "COMMAND_MODULES", (".does_not_exist",)):
            code, payload = self.call_json("selftest")
        self.assertEqual(code, protocol.EXIT_FAILED)
        self.assertEqual(payload["error"]["detail"], "ModuleNotFoundError")


class Protocol(unittest.TestCase):
    def test_done(self) -> None:
        self.assertEqual(
            protocol.done(),
            ({"schema": 3, "ok": True, "result": "done", "error": None, "confirmation": None, "data": {}}, 0),
        )

    def test_needs_confirmation(self) -> None:
        payload, code = protocol.needs_confirmation(
            "merge-folder", tresor_id="T1", tresor_name="Documents", path="/home/u/Tresorit/Documents", entry_count=3,
        )
        self.assertEqual(code, 3)
        self.assertEqual(payload["result"], "needs-confirmation")
        self.assertFalse(payload["ok"])
        self.assertIsNone(payload["error"])
        self.assertEqual(payload["confirmation"], {
            "kind": "merge-folder", "tresorId": "T1", "tresorName": "Documents",
            "path": "/home/u/Tresorit/Documents", "entryCount": 3,
                "folderId": "",
        })

    def test_failed_and_indeterminate(self) -> None:
        error = PluginError("plugin.timeout", "status")
        payload, code = protocol.failed(error)
        self.assertEqual((code, payload["result"], payload["ok"]), (1, "failed", False))
        self.assertEqual(payload["error"], error.to_json())
        payload, code = protocol.indeterminate(error)
        self.assertEqual((code, payload["result"], payload["ok"]), (4, "indeterminate", False))

    def test_emit_surrogates_to_text_stream(self) -> None:
        out = io.StringIO()
        self.assertEqual(protocol.emit({"name": "a\udcffb"}, 0, out), 0)
        self.assertEqual(out.getvalue(), '{"name":"a\\udcffb"}\n')
        self.assertEqual(json.loads(out.getvalue()), {"name": "a\udcffb"})

    def test_emit_write_failure_falls_back(self) -> None:
        class Flaky(io.StringIO):
            calls = 0

            def write(self, text):
                Flaky.calls += 1
                if Flaky.calls == 1:
                    raise OSError("disk trouble")
                return super().write(text)

        out = Flaky()
        with redirect_stderr(io.StringIO()):
            code = protocol.emit({"ok": True}, 0, out)
        self.assertEqual(code, protocol.EXIT_FAILED)
        self.assertEqual(json.loads(out.getvalue())["error"]["detail"], "OSError")

    def test_emit_compact_unicode(self) -> None:
        out = io.StringIO()
        code = protocol.emit({"name": "Résumé ✓", "n": [1, 2]}, 3, out)
        self.assertEqual(code, 3)
        self.assertEqual(out.getvalue(), '{"name":"Résumé ✓","n":[1,2]}\n')


if __name__ == "__main__":
    unittest.main()
