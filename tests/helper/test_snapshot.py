"""Tests for the `status` command (tresorit_helper/snapshot.py, contracts §4)."""

from __future__ import annotations

import io
import json
import os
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
from tresorit_helper import main, paths, snapshot, state
from tresorit_helper.parse import TresorRow
from tresorit_helper.transfers import TransferInfo

ROOT = Path(__file__).resolve().parents[2]
HELPER = ROOT / "helper.py"

# --- schema (contracts §4) ----------------------------------------------------

TOP_LEVEL: dict[str, Any] = {
    "schema": int,
    "ok": bool,
    "snapshotValid": bool,
    "installed": bool,
    "running": bool,
    "authenticated": bool,
    "phase": str,
    "account": str,
    "accountKey": str,
    "restrictionState": str,
    "appPath": str,
    "syncRoot": str,
    "tresors": list,
    "totals": dict,
    "activeFiles": list,
    "daemonProcess": (bool, type(None)),
    "tresorsLoading": bool,
    "hiddenCount": int,
    "error": (dict, type(None)),
}
TRESOR = {
    "id": str,
    "name": str,
    "rawName": str,
    "owner": str,
    "synced": bool,
    "syncPath": str,
    "linkedPath": str,
    "linkedPathUsable": bool,
    "defaultPath": str,
    "usesDefaultPath": bool,
    "transfer": dict,
    "canEnable": bool,
    "canDisable": bool,
    "canMove": bool,
    "canForget": bool,
}
TRANSFER = {"status": str, "filesLeft": int, "errors": int}
TOTALS = {"filesLeft": int, "errors": int, "syncedCount": int, "tresorCount": int}
ERROR = {"code": str, "messageKey": str, "message": str, "detail": str}


def schema_problems(payload: Any) -> list[str]:
    """Every way `payload` differs from the §4 shape (exact keys, JSON types)."""
    problems: list[str] = []

    def check(value: Any, shape: dict[str, Any], where: str) -> None:
        if not isinstance(value, dict):
            problems.append(f"{where}: not an object")
            return
        if set(value) != set(shape):
            problems.append(
                f"{where}: keys differ, missing {sorted(set(shape) - set(value))}, "
                f"extra {sorted(set(value) - set(shape))}"
            )
        for key, kind in shape.items():
            if key not in value:
                continue
            item = value[key]
            # bool is an int subclass: an int field must not hold a bool.
            if kind is int and isinstance(item, bool):
                problems.append(f"{where}.{key}: bool where int expected")
            elif not isinstance(item, kind):
                problems.append(f"{where}.{key}: {type(item).__name__}")

    check(payload, TOP_LEVEL, "snapshot")
    if problems:
        return problems
    if payload["schema"] != 3:
        problems.append("schema != 3")
    if payload["phase"] not in snapshot.PHASES:
        problems.append(f"unknown phase {payload['phase']!r}")
    check(payload["totals"], TOTALS, "totals")
    if payload["error"] is not None:
        check(payload["error"], ERROR, "error")
    for index, row in enumerate(payload["tresors"]):
        check(row, TRESOR, f"tresors[{index}]")
        if isinstance(row, dict) and isinstance(row.get("transfer"), dict):
            check(row["transfer"], TRANSFER, f"tresors[{index}].transfer")
    if payload["activeFiles"]:
        problems.append("status lists no active files")
    return problems


class SchemaChecker(unittest.TestCase):
    def test_accepts_contract_example(self) -> None:
        example = {
            "schema": 3, "ok": True, "snapshotValid": True, "installed": True, "running": True,
            "authenticated": True, "phase": "idle", "account": "user@example.com",
            "accountKey": "k", "restrictionState": "", "appPath": "", "syncRoot": "/home/u/Tresorit",
            "tresors": [{
                "id": "Documents", "name": "Documents", "rawName": "Documents",
                "owner": "user@example.com", "synced": True, "syncPath": "/a", "linkedPath": "/a",
                "linkedPathUsable": True, "defaultPath": "/a", "usesDefaultPath": True,
                "transfer": {"status": "idle", "filesLeft": 0, "errors": 0},
                "canEnable": False, "canDisable": True, "canMove": True, "canForget": False,
            }],
            "totals": {"filesLeft": 0, "errors": 0, "syncedCount": 1, "tresorCount": 1},
            "activeFiles": [], "daemonProcess": True, "tresorsLoading": False,
            "hiddenCount": 0, "error": None,
        }
        self.assertEqual(schema_problems(example), [])
        example["tresors"][0]["transfer"]["filesLeft"] = True
        example["extra"] = 1
        self.assertEqual(len(schema_problems(example)), 1)  # stops at the top level first
        del example["extra"]
        self.assertEqual(len(schema_problems(example)), 1)


# --- process tests ---------------------------------------------------------------


class StatusCase(unittest.TestCase):
    scenario = "live"

    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.fake = FakeCli(self.tmp.name, self.scenario)
        self.state_dir = Path(self.fake.env["XDG_STATE_HOME"]) / "omarchy" / "mspori.tresorit"

    def run_status(self, *options: str, env: dict[str, str] | None = None) -> tuple[dict[str, Any], int]:
        proc = subprocess.run(
            [sys.executable, "-I", "-B", str(HELPER), *options, "status"],
            cwd=self.tmp.name,
            env=self.fake.env if env is None else env,
            capture_output=True,
            text=True,
            timeout=60,
        )
        lines = proc.stdout.splitlines()
        self.assertEqual(len(lines), 1, proc.stdout + proc.stderr)
        payload = json.loads(lines[0])
        self.assertEqual(schema_problems(payload), [], proc.stderr)
        return payload, proc.returncode

    def status(self, *options: str) -> dict[str, Any]:
        return self.run_status(*options)[0]

    def status_in_process(self, *options: str) -> dict[str, Any]:
        """`status` run in this process, with `/tmp` allowed as a sync location.

        The sandbox lives under /tmp, which the path policy (T15) rightly
        treats as a system folder, so no sandbox folder could ever count as
        usable in a subprocess. Like test_paths/test_locations, this lifts
        only that rule. The CLI is still the fake, run as a subprocess.
        """
        system = tuple(entry for entry in paths.SYSTEM_DIRS if entry != "/tmp")
        environ = {key: self.fake.env[key] for key in ("HOME", "XDG_STATE_HOME")}
        out = io.StringIO()
        with mock.patch.object(paths, "SYSTEM_DIRS", system), \
                mock.patch.dict(os.environ, environ), redirect_stdout(out):
            main.main([*options, "status"], env=self.fake.env)
        payload = json.loads(out.getvalue())
        self.assertEqual(schema_problems(payload), [])
        return payload

    @staticmethod
    def row(payload: dict[str, Any], tresor_id: str) -> dict[str, Any]:
        matches = [row for row in payload["tresors"] if row["id"] == tresor_id]
        assert len(matches) == 1, (tresor_id, [row["id"] for row in payload["tresors"]])
        return matches[0]

    def saved_state(self) -> dict[str, Any]:
        return json.loads((self.state_dir / state.STATE_NAME).read_text(encoding="utf-8"))

    def bucket(self, account: str = "user@example.com") -> dict[str, Any]:
        return self.saved_state()["accounts"].get(state.account_key(account), {})

    def seed_state(self, sync_paths: dict[str, str], account: str = "user@example.com") -> None:
        self.state_dir.mkdir(parents=True, exist_ok=True)
        data = {"version": 3, "accounts": {state.account_key(account): {"syncPaths": sync_paths}}}
        (self.state_dir / state.STATE_NAME).write_text(json.dumps(data), encoding="utf-8")


class Phases(StatusCase):
    def phase_of(self, scenario: str) -> dict[str, Any]:
        self.fake.set_state(FakeCli(Path(self.tmp.name) / "s", scenario).state())
        self.fake.clear_calls()
        return self.status()

    def test_not_installed(self) -> None:
        empty = Path(self.tmp.name) / "empty-bin"
        empty.mkdir()
        env = dict(self.fake.env, TRESORIT_CLI=str(Path(self.tmp.name) / "nowhere"), PATH=str(empty))
        payload, code = self.run_status(env=env)
        self.assertEqual(code, 0)
        self.assertEqual(payload["phase"], "notInstalled")
        self.assertFalse(payload["installed"])
        self.assertTrue(payload["ok"])
        self.assertTrue(payload["snapshotValid"])
        self.assertIsNone(payload["error"])
        self.assertEqual(payload["tresors"], [])
        self.assertEqual(self.fake.calls(), [])

    def test_unavailable_when_status_fails(self) -> None:
        self.fake.fail("status", "CLIVersionMismatch")
        payload, code = self.run_status()
        self.assertEqual(code, 1)
        self.assertEqual(payload["phase"], "unavailable")
        self.assertFalse(payload["ok"])
        self.assertFalse(payload["snapshotValid"])
        self.assertEqual(payload["error"]["code"], "CLIVersionMismatch")
        self.assertEqual(payload["error"]["messageKey"], "error.cli.versionMismatch")
        self.assertEqual(self.fake.calls(), [["-p", "status"]])

    def test_unavailable_when_status_is_unparseable(self) -> None:
        self.fake.respond("status", "Tresorit daemon:\tstarting\n")
        payload = self.status()
        self.assertEqual(payload["phase"], "unavailable")
        self.assertFalse(payload["snapshotValid"])
        self.assertEqual(payload["error"]["code"], "plugin.parseFailed")
        self.assertEqual(payload["error"]["messageKey"], "error.plugin.parseFailed")

    def test_unavailable_on_failure_without_error_block(self) -> None:
        self.fake.respond("status", "", exit=1, stderr="boom")
        payload = self.status()
        self.assertEqual(payload["phase"], "unavailable")
        self.assertEqual(payload["error"]["code"], "plugin.unknown")

    def test_unreachable_with_daemon_process_is_unavailable_not_stopped(self) -> None:
        # The fake's daemon process runs (live scenario): starting up or hung.
        for word in ("unreachable", "Unreachable"):
            with self.subTest(word=word):
                self.fake.respond(
                    "status",
                    f"Tresorit daemon:\t{word}\nDrive mount path:\t-\n"
                    "Logged in as:\t-\nRestriction state:\t-\n",
                )
                self.fake.clear_calls()
                payload, code = self.run_status()
                self.assertEqual(code, 1)
                self.assertEqual(payload["phase"], "unavailable")
                self.assertTrue(payload["snapshotValid"])  # shown, not kept back
                self.assertFalse(payload["ok"])
                self.assertFalse(payload["running"])
                self.assertEqual(payload["error"]["code"], "plugin.daemonUnreachable")
                self.assertEqual(payload["error"]["messageKey"], "error.plugin.daemonUnreachable")
                self.assertEqual(payload["tresors"], [])
                self.assertIs(payload["daemonProcess"], True)
                self.assertEqual(self.fake.calls(), [["-p", "status"]])

    def test_hung_daemon_is_unavailable(self) -> None:
        self.fake.update(reachable=False)  # process there, status says unreachable
        payload, code = self.run_status()
        self.assertEqual(code, 1)
        self.assertEqual(payload["phase"], "unavailable")
        self.assertIs(payload["daemonProcess"], True)
        self.assertEqual(payload["error"]["code"], "plugin.daemonUnreachable")

    def test_paused_real_wording_is_stopped(self) -> None:
        # T50 live run: while paused there is no tresorit process and status
        # prints `unreachable` with `-` everywhere else.
        payload = self.phase_of("stopped")
        self.assertEqual(
            self.fake.run("-p", "status").stdout,
            "Tresorit daemon:\tunreachable\nDrive mount path:\t-\nLogged in as:\t-\nRestriction state:\t-\n",
        )
        self.assertEqual(payload["phase"], "stopped")
        self.assertTrue(payload["ok"])
        self.assertTrue(payload["snapshotValid"])
        self.assertIsNone(payload["error"])
        self.assertIs(payload["daemonProcess"], False)
        self.assertEqual(payload["account"], "")

    def test_unreachable_with_unknown_process_list_is_unavailable(self) -> None:
        self.fake.set_state(FakeCli(Path(self.tmp.name) / "s", "stopped").state())
        env = dict(self.fake.env, TRESORIT_PROC_ROOT=str(Path(self.tmp.name) / "no-proc"))
        payload, _code = self.run_status(env=env)
        self.assertEqual(payload["phase"], "unavailable")
        self.assertIsNone(payload["daemonProcess"])

    def test_failed_status_still_reports_daemon_process(self) -> None:
        self.fake.set_state(FakeCli(Path(self.tmp.name) / "s", "stopped").state())
        self.fake.fail("status", "CLIVersionMismatch")
        payload, _code = self.run_status()
        self.assertFalse(payload["snapshotValid"])
        self.assertIs(payload["daemonProcess"], False)

    def test_resume_from_paused(self) -> None:
        self.phase_of("stopped")
        start = subprocess.run(
            [sys.executable, "-I", "-B", str(HELPER), "start"],
            env=self.fake.env, capture_output=True, text=True, timeout=60,
        )
        self.assertEqual(json.loads(start.stdout)["result"], "done", start.stderr)
        payload = self.status()
        self.assertTrue(payload["running"])
        self.assertIs(payload["daemonProcess"], True)
        self.assertNotIn(payload["phase"], ("stopped", "unavailable"))

    def test_stopped_lists_nothing(self) -> None:
        payload = self.phase_of("stopped")
        self.assertEqual(payload["phase"], "stopped")
        self.assertFalse(payload["running"])
        self.assertFalse(payload["authenticated"])
        self.assertTrue(payload["ok"])
        self.assertEqual(payload["tresors"], [])
        self.assertEqual(self.fake.calls(), [["-p", "status"]])

    def test_signed_out_lists_nothing(self) -> None:
        payload = self.phase_of("signed-out")
        self.assertEqual(payload["phase"], "signedOut")
        self.assertTrue(payload["running"])
        self.assertFalse(payload["authenticated"])
        self.assertEqual(payload["account"], "")
        self.assertEqual(payload["accountKey"], "")
        self.assertEqual(payload["tresors"], [])
        self.assertEqual(self.fake.calls(), [["-p", "status"]])

    def test_restricted(self) -> None:
        payload = self.phase_of("restricted")
        self.assertEqual(payload["phase"], "restricted")
        self.assertEqual(payload["restrictionState"], "Restricted")
        self.assertEqual(len(payload["tresors"]), 3)

    def test_error(self) -> None:
        payload = self.phase_of("errors")
        self.assertEqual(payload["phase"], "error")
        self.assertEqual(payload["totals"], {"filesLeft": 2, "errors": 4, "syncedCount": 2, "tresorCount": 3})
        self.assertTrue(payload["ok"])

    def test_syncing(self) -> None:
        payload = self.phase_of("syncing")
        self.assertEqual(payload["phase"], "syncing")
        self.assertEqual(payload["totals"]["filesLeft"], 7)
        self.assertEqual(self.row(payload, "Photos")["transfer"], {"status": "indexing", "filesLeft": 2, "errors": 0})

    def test_idle(self) -> None:
        payload, code = self.run_status()
        self.assertEqual(code, 0)
        self.assertEqual(payload["phase"], "idle")
        self.assertTrue(payload["ok"])
        self.assertIsNone(payload["error"])
        self.assertEqual(payload["account"], "user@example.com")
        self.assertEqual(payload["accountKey"], state.account_key("user@example.com"))
        self.assertEqual(payload["totals"], {"filesLeft": 0, "errors": 0, "syncedCount": 4, "tresorCount": 13})

    def test_busy_status_without_files_left_is_syncing(self) -> None:
        self.fake.respond(["transfers"], "Tresor 3\tindexing\t0\t0\n")
        self.assertEqual(self.status()["phase"], "syncing")

    def test_three_cli_calls_at_most(self) -> None:
        self.status()
        calls = self.fake.calls()
        self.assertEqual(calls[0], ["-p", "status"])
        self.assertEqual(sorted(calls[1:]), [["-p", "transfers"], ["-p", "tresors"]])

    def test_mount_path_line_is_read_but_not_published(self) -> None:
        self.fake.update(drive="/home/u/TresoritDrive")
        payload = self.status()
        self.assertTrue(payload["running"])
        self.assertNotIn("drive", payload)
        self.assertNotIn("TresoritDrive", json.dumps(payload))

    def test_sync_root_and_app_path(self) -> None:
        payload = self.status("--sync-root", "~/Sync")
        self.assertEqual(payload["syncRoot"], str(self.fake.home / "Sync"))
        self.assertEqual(self.row(payload, "Tresor 1")["defaultPath"], str(self.fake.home / "Sync" / "Tresor 1"))
        self.assertEqual(payload["appPath"], "")  # no GUI binary beside the fake

    def test_relative_sync_root_gives_no_defaults(self) -> None:
        payload = self.status("--sync-root", "relative/dir")
        self.assertTrue(payload["snapshotValid"])
        self.assertEqual(self.row(payload, "Tresor 1")["defaultPath"], "")


class Tresors(StatusCase):
    scenario = "syncing"

    def test_rows(self) -> None:
        self.fake.materialize_sync_paths()
        payload = self.status_in_process()
        documents = self.row(payload, "Documents")
        folder = str(self.fake.home / "Tresorit" / "Documents")
        self.assertEqual(documents["syncPath"], folder)
        self.assertEqual(documents["linkedPath"], folder)
        self.assertTrue(documents["linkedPathUsable"])
        self.assertEqual(documents["defaultPath"], folder)
        self.assertTrue(documents["usesDefaultPath"])
        self.assertEqual(
            {key: documents[key] for key in ("canEnable", "canDisable", "canMove", "canForget")},
            {"canEnable": False, "canDisable": True, "canMove": True, "canForget": False},
        )
        shared = self.row(payload, "Shared Projects")
        self.assertEqual(shared["owner"], "owner1@example.com")
        self.assertFalse(shared["synced"])
        self.assertEqual(shared["linkedPath"], "")
        self.assertFalse(shared["linkedPathUsable"])
        self.assertTrue(shared["usesDefaultPath"])
        self.assertEqual(shared["defaultPath"], str(self.fake.home / "Tresorit" / "Shared Projects"))
        self.assertEqual(shared["transfer"], {"status": "", "filesLeft": 0, "errors": 0})
        self.assertEqual(
            {key: shared[key] for key in ("canEnable", "canDisable", "canMove", "canForget")},
            {"canEnable": True, "canDisable": False, "canMove": False, "canForget": False},
        )

    def test_custom_location(self) -> None:
        custom = self.fake.root / "custom" / "Docs"
        custom.mkdir(parents=True)
        with self.fake.edit() as data:
            data["tresors"][0]["syncPath"] = str(custom)
        documents = self.row(self.status_in_process(), "Documents")
        self.assertFalse(documents["usesDefaultPath"])
        self.assertTrue(documents["linkedPathUsable"])

    def test_missing_folder_is_not_usable(self) -> None:
        documents = self.row(self.status(), "Documents")  # /home/u/... doesn't exist
        self.assertFalse(documents["linkedPathUsable"])

    def test_synced_folder_under_tmp_is_usable(self) -> None:
        # Subprocess, real policy: /tmp is a system location, but Tresorit
        # already syncs this folder, so Open must work.
        self.fake.materialize_sync_paths()
        documents = self.row(self.status(), "Documents")
        self.assertTrue(Path(documents["syncPath"]).is_relative_to("/tmp"))
        self.assertTrue(documents["linkedPathUsable"])
        self.assertTrue(documents["canDisable"])

    def test_synced_path_that_is_a_file_is_not_usable(self) -> None:
        target = self.fake.root / "a-file"
        target.write_text("x")
        with self.fake.edit() as data:
            data["tresors"][0]["syncPath"] = str(target)
        self.assertFalse(self.row(self.status(), "Documents")["linkedPathUsable"])

    def test_transfers_failure_keeps_snapshot(self) -> None:
        self.fake.fail(["transfers"], "CLIDaemonNotRunning")
        payload, code = self.run_status()
        self.assertEqual(code, 1)
        self.assertTrue(payload["snapshotValid"])
        self.assertFalse(payload["ok"])
        self.assertEqual(payload["error"]["code"], "CLIDaemonNotRunning")
        self.assertEqual(payload["phase"], "idle")
        self.assertEqual(self.row(payload, "Documents")["transfer"], {"status": "unknown", "filesLeft": 0, "errors": 0})
        self.assertEqual(payload["totals"]["filesLeft"], 0)
        self.assertEqual(len(payload["tresors"]), 3)

    def test_transfers_error_block_with_exit_zero(self) -> None:
        self.fake.respond(["transfers"], "Error code:\tCLIUserRestricted\nDescription:\tx\nTrace:\t-\n")
        payload = self.status()
        self.assertTrue(payload["snapshotValid"])
        self.assertEqual(payload["error"]["code"], "plugin.parseFailed")

    def test_tresors_failure_is_unavailable(self) -> None:
        self.fake.fail(["tresors"], "CLINotLoggedIn")
        payload = self.status()
        self.assertEqual(payload["phase"], "unavailable")
        self.assertFalse(payload["snapshotValid"])
        self.assertEqual(payload["error"]["code"], "CLINotLoggedIn")

    def test_unreadable_tresors_is_unavailable(self) -> None:
        self.fake.respond(["tresors"], "one column only\n")
        payload = self.status()
        self.assertEqual(payload["phase"], "unavailable")
        self.assertEqual(payload["error"]["code"], "plugin.parseFailed")

    def test_unmatched_transfer_is_unknown_and_not_syncing(self) -> None:
        self.fake.respond(["transfers"], "Documents\tidle\t0\t0\n")
        payload = self.status()
        self.assertEqual(self.row(payload, "Photos")["transfer"]["status"], "unknown")
        self.assertEqual(self.row(payload, "Documents")["transfer"]["status"], "idle")
        self.assertEqual(payload["phase"], "idle")
        self.assertTrue(payload["ok"])

    def test_transfer_of_unsynced_tresor_is_ignored(self) -> None:
        self.fake.respond(["transfers"], "Documents\tidle\t0\t0\nPhotos\tidle\t0\t0\nShared Projects\tsyncing\t9\t1\n")
        payload = self.status()
        self.assertEqual(payload["phase"], "idle")
        self.assertEqual(self.row(payload, "Shared Projects")["transfer"]["filesLeft"], 0)


class Names(StatusCase):
    scenario = "duplicates"

    def test_duplicates(self) -> None:
        payload = self.status()
        first, second = self.row(payload, "id1"), self.row(payload, "id2")
        self.assertEqual((first["name"], first["rawName"]), ("Projects", "Projects (id1)"))
        self.assertEqual((second["name"], second["rawName"]), ("Projects", "Projects (id2)"))
        self.assertEqual(first["transfer"]["status"], "idle")  # matched by raw name
        self.assertEqual(second["transfer"]["status"], "")
        self.assertNotEqual(first["defaultPath"], second["defaultPath"])
        self.assertTrue(second["canEnable"])
        notes = self.row(payload, "Notes (draft)")
        self.assertEqual(notes["name"], "Notes (draft)")
        self.assertEqual(notes["transfer"]["status"], "idle")

    def test_identical_raw_names_are_left_alone(self) -> None:
        self.fake.respond(["tresors"], "Same\t/home/u/a\tuser@example.com\nSame\t/home/u/b\tuser@example.com\n")
        self.fake.respond(["transfers"], "Same\tsyncing\t3\t0\n")
        payload = self.status()
        for row in payload["tresors"]:
            self.assertEqual(row["transfer"]["status"], "unknown")
            self.assertFalse(row["canDisable"] or row["canMove"] or row["canEnable"] or row["canForget"])
        self.assertEqual(self.bucket().get("syncPaths", {}), {})

    def test_markup_passes_through_verbatim(self) -> None:
        markup = FakeCli(Path(self.tmp.name) / "m", "markup-names").state()
        self.fake.set_state(markup)
        payload = self.status()
        names = {row["name"] for row in payload["tresors"]}
        self.assertEqual(
            names,
            {"<img src=x>", "<b>Bold</b>", "Tom & Jerry's \"Files\"", "<a href=\"https://example.com\">link</a>"},
        )
        image = self.row(payload, "<img src=x>")
        self.assertEqual(image["syncPath"], "/home/u/Tresorit/<img src=x>")
        self.assertEqual(image["transfer"], {"status": "syncing", "filesLeft": 1, "errors": 0})
        self.assertEqual(payload["phase"], "syncing")


class RootTresor(StatusCase):
    """An unsynced "Root Tresor" is hidden, by name only; a synced one never is."""

    def listed(self, *lines: str) -> tuple[list[str], int]:
        self.fake.respond("tresors", "".join(line + "\n" for line in lines))
        payload = self.status()
        ids = [row["id"] for row in payload["tresors"]]
        self.assertEqual(payload["totals"]["tresorCount"], len(ids))
        self.assertEqual(payload["totals"]["syncedCount"], sum(row["synced"] for row in payload["tresors"]))
        return ids, payload["hiddenCount"]

    def test_unsynced_is_left_out(self) -> None:
        self.assertEqual(
            self.listed("Documents\t/home/u/a\tuser@example.com", "Root Tresor\t-\tuser@example.com"),
            (["Documents"], 1),
        )

    def test_padded_name_is_trimmed(self) -> None:
        self.assertEqual(self.listed(" Root Tresor \t-\tuser@example.com"), ([], 1))

    def test_synced_is_shown(self) -> None:
        self.assertEqual(self.listed("Root Tresor\t/home/u/r\tuser@example.com"), (["Root Tresor"], 0))

    def test_other_names_are_shown(self) -> None:
        names = ["root tresor", "Root Tresor 2", "My Root Tresor", "Root  Tresor", "Root Tresor (old)"]
        self.assertEqual(self.listed(*(f"{name}\t-\tuser@example.com" for name in names)), (names, 0))

    def test_two_with_that_name(self) -> None:
        self.assertEqual(
            self.listed("Root Tresor (id1)\t-\tuser@example.com", "Root Tresor (id2)\t-\tuser@example.com"),
            ([], 2),
        )
        self.assertEqual(
            self.listed("Root Tresor (id1)\t/home/u/r\tuser@example.com", "Root Tresor (id2)\t-\tuser@example.com"),
            (["id1"], 1),
        )
        self.assertEqual(
            self.listed("Root Tresor\t/home/u/r\tuser@example.com", "Root Tresor\t-\tuser@example.com"),
            (["Root Tresor"], 1),
        )

    def test_preview_fixture_is_what_the_helper_makes_of_its_cli_list(self) -> None:
        file = ROOT / "tools" / "preview" / "fixtures" / "hidden-root-tresor.json"
        fixture = json.loads(file.read_text(encoding="utf-8"))
        self.assertIn("Root Tresor\t-\tuser@example.com", fixture["_cliTresors"])
        self.fake.respond("tresors", "".join(line + "\n" for line in fixture["_cliTresors"]))
        payload = self.status()
        keys = ("id", "name", "rawName", "owner", "synced", "syncPath")
        self.assertEqual(
            [{key: row[key] for key in keys} for row in payload["tresors"]],
            [{key: row[key] for key in keys} for row in fixture["tresors"]],
        )
        self.assertEqual(payload["totals"], fixture["totals"])
        self.assertEqual(payload["hiddenCount"], 1)


class LinkedFolders(StatusCase):
    """`linkedPathUsable` uses the T15 sync-folder policy, not just "is a writable folder"."""

    scenario = "syncing"

    def setUp(self) -> None:
        super().setUp()
        self.fake.update(drive="/home/u/TresoritDrive")
        self.fake.materialize_sync_paths()  # once: it would move sandbox paths again

    def remember_for_shared(self, folder: Path | str) -> dict[str, Any]:
        self.seed_state({"Shared Projects": str(folder)})
        return self.row(self.status_in_process(), "Shared Projects")

    def test_plain_folder_is_usable(self) -> None:
        folder = self.fake.root / "elsewhere" / "Shared"
        folder.mkdir(parents=True)
        shared = self.remember_for_shared(folder)
        self.assertTrue(shared["linkedPathUsable"])
        self.assertFalse(shared["usesDefaultPath"])

    def test_tmp_folder_is_not_usable(self) -> None:
        # Subprocess, real policy: the sandbox folder is under /tmp, a system location.
        folder = self.fake.root / "in-tmp"
        folder.mkdir()
        self.assertTrue(os.access(folder, os.W_OK))  # the old check would have said usable
        self.seed_state({"Shared Projects": str(folder)})
        shared = self.row(self.status(), "Shared Projects")
        self.assertEqual(shared["linkedPath"], str(folder))
        self.assertFalse(shared["linkedPathUsable"])
        self.assertTrue(shared["usesDefaultPath"])  # enabling would use the default
        self.assertTrue(shared["canForget"])

    def test_home_folder_is_not_usable(self) -> None:
        shared = self.remember_for_shared(self.fake.home)
        self.assertFalse(shared["linkedPathUsable"])
        self.assertTrue(shared["usesDefaultPath"])

    def test_folder_overlapping_another_tresor_is_not_usable(self) -> None:
        inside = self.fake.home / "Tresorit" / "Documents" / "sub"
        inside.mkdir()
        self.assertFalse(self.remember_for_shared(inside)["linkedPathUsable"])
        parent = self.remember_for_shared(self.fake.home / "Tresorit")
        self.assertFalse(parent["linkedPathUsable"])

    def test_folder_overlapping_drive_is_not_usable(self) -> None:
        drive = Path(self.fake.state()["drive"])
        self.assertEqual(drive, self.fake.home / "TresoritDrive")
        inside = drive / "Shared"
        inside.mkdir()
        shared = self.remember_for_shared(inside)
        self.assertFalse(shared["linkedPathUsable"])

    def test_missing_remembered_folder_is_not_usable(self) -> None:
        shared = self.remember_for_shared(self.fake.root / "gone")
        self.assertFalse(shared["linkedPathUsable"])
        self.assertTrue(shared["canForget"])


class State(StatusCase):
    scenario = "syncing"

    def test_remembers_synced_folders_and_caches_rows(self) -> None:
        self.status()
        bucket = self.bucket()
        self.assertEqual(
            bucket["syncPaths"],
            {"Documents": "/home/u/Tresorit/Documents", "Photos": "/home/u/Tresorit/Photos"},
        )
        self.assertEqual(
            bucket["tresorCache"]["rows"],
            [
                {"id": "Documents", "name": "Documents", "rawName": "Documents", "syncPath": "/home/u/Tresorit/Documents"},
                {"id": "Photos", "name": "Photos", "rawName": "Photos", "syncPath": "/home/u/Tresorit/Photos"},
                {"id": "Shared Projects", "name": "Shared Projects", "rawName": "Shared Projects", "syncPath": ""},
            ],
        )
        mode = stat.S_IMODE((self.state_dir / state.STATE_NAME).stat().st_mode)
        self.assertEqual(mode, 0o600)

    def test_prunes_gone_tresors_and_offers_forget(self) -> None:
        old = self.fake.root / "old-shared"
        old.mkdir()
        self.seed_state({"Gone": "/home/u/Gone", "Shared Projects": str(old)})
        payload = self.status_in_process()
        self.assertEqual(
            self.bucket()["syncPaths"],
            {
                "Documents": "/home/u/Tresorit/Documents",
                "Photos": "/home/u/Tresorit/Photos",
                "Shared Projects": str(old),
            },
        )
        shared = self.row(payload, "Shared Projects")
        self.assertEqual(shared["linkedPath"], str(old))
        self.assertTrue(shared["linkedPathUsable"])
        self.assertFalse(shared["usesDefaultPath"])
        self.assertTrue(shared["canForget"])
        self.assertTrue(shared["canEnable"])

    def test_partly_unreadable_list_prunes_nothing(self) -> None:
        self.seed_state({"Gone": "/home/u/Gone"})
        self.fake.respond(
            ["tresors"],
            "Documents\t/home/u/Tresorit/Documents\tuser@example.com\nbroken line\n",
        )
        self.status()
        self.assertIn("Gone", self.bucket()["syncPaths"])

    def test_empty_tresor_list_prunes_nothing(self) -> None:
        # A daemon that is up but hasn't loaded its tresors yet prints no rows.
        remembered = {
            "Documents": "/home/u/Tresorit/Documents",
            "Photos": "/home/u/Tresorit/Photos",
            "Shared Projects": "/home/u/Old/Shared",
            "Archive": "/home/u/Tresorit/Archive",
        }
        self.seed_state(remembered)
        self.status()  # a full list first: the cache exists
        self.seed_state(remembered)
        cache_before = self.bucket().get("tresorCache")
        self.fake.respond(["tresors"], "")
        self.fake.respond(["transfers"], "")
        payload = self.status()
        self.assertTrue(payload["snapshotValid"])
        self.assertEqual(payload["tresors"], [])
        self.assertEqual(self.bucket()["syncPaths"], remembered)
        self.assertEqual(self.bucket().get("tresorCache"), cache_before)

    def _start_young(self, loaded: int) -> None:
        """A daemon that started just now and has loaded only `loaded` tresors."""
        self.fake.update(daemonStartedAt=time.time(), tresorsLoaded=loaded)

    def test_short_list_from_a_young_daemon_is_loading(self) -> None:
        # T50: right after a start the CLI listed 6 of 15 tresors.
        old = self.fake.root / "old-shared"
        old.mkdir()
        self.seed_state({"Shared Projects": str(old)})
        full = self.status()
        self.assertFalse(full["tresorsLoading"])
        cache_before = self.bucket()["tresorCache"]
        self._start_young(1)
        payload = self.status()
        self.assertTrue(payload["snapshotValid"])
        self.assertTrue(payload["tresorsLoading"])
        self.assertEqual([row["id"] for row in payload["tresors"]], ["Documents"])
        self.assertEqual(self.bucket()["syncPaths"].get("Shared Projects"), str(old))  # not pruned
        self.assertEqual(self.bucket()["tresorCache"], cache_before)  # not shrunk
        self.fake.update(tresorsLoaded=None)
        done = self.status()
        self.assertFalse(done["tresorsLoading"])
        self.assertEqual(len(done["tresors"]), 3)

    def test_short_list_from_an_old_daemon_is_complete(self) -> None:
        self.seed_state({"Shared Projects": "/home/u/Old/Shared"})
        self.status()
        self.fake.update(tresorsLoaded=1)  # daemon started an hour ago
        payload = self.status()
        self.assertFalse(payload["tresorsLoading"])
        self.assertNotIn("Shared Projects", self.bucket()["syncPaths"])
        self.assertEqual(len(self.bucket()["tresorCache"]["rows"]), 1)

    def seed_cache(self, rows: list[str], sync_paths: dict[str, str]) -> None:
        self.state_dir.mkdir(parents=True, exist_ok=True)
        bucket = {
            "syncPaths": sync_paths,
            "tresorCache": {
                "rows": [{"id": name, "name": name, "rawName": name, "syncPath": ""} for name in rows],
                "savedAt": "2026-12-20T10:00:00Z",
            },
        }
        data = {"version": 3, "accounts": {state.account_key("user@example.com"): bucket}}
        (self.state_dir / state.STATE_NAME).write_text(json.dumps(data), encoding="utf-8")

    def test_remembered_folder_not_listed_by_a_young_daemon_is_kept(self) -> None:
        # Coordinator repro: `activity` already cached a short list during the
        # loading window, so the cache alone says nothing is missing.
        self.seed_cache(["Documents"], {"Shared Projects": "/home/u/Old/Shared"})
        self.fake.update(daemonStartedAt=time.time() - 60, tresorsLoaded=1)
        payload = self.status()
        self.assertTrue(payload["tresorsLoading"])
        self.assertEqual(self.bucket()["syncPaths"].get("Shared Projects"), "/home/u/Old/Shared")
        self.assertEqual([row["id"] for row in self.bucket()["tresorCache"]["rows"]], ["Documents"])

    def fetch_rows_in_process(self) -> None:
        """`activity`'s `tresors` fetch (`_fetch_rows`), which refreshes the cache."""
        from tresorit_helper import activity

        ctx = main.Context(
            cli_path=self.fake.env["TRESORIT_CLI"],
            settings=main.Settings(sync_root=Path(self.fake.env["HOME"]) / "Tresorit"),
            env=self.fake.env,
        )
        environ = {key: self.fake.env[key] for key in ("HOME", "XDG_STATE_HOME")}
        with mock.patch.dict(os.environ, environ):
            rows, error = activity._fetch_rows(ctx, "user@example.com", "activity")
        self.assertIsNone(error)
        self.assertIsNotNone(rows)

    def test_short_list_from_a_young_daemon_never_shrinks_the_activity_cache(self) -> None:
        self.status()  # full cache: three tresors
        self.fake.update(daemonStartedAt=time.time() - 60, tresorsLoaded=1)
        self.fetch_rows_in_process()
        self.assertEqual(len(self.bucket()["tresorCache"]["rows"]), 3)
        self.fake.update(daemonStartedAt=time.time() - 3600)  # an old daemon's short list is the truth
        self.fetch_rows_in_process()
        self.assertEqual(len(self.bucket()["tresorCache"]["rows"]), 1)

    def test_young_daemon_without_cache_is_not_loading(self) -> None:
        self._start_young(1)
        payload = self.status()
        self.assertFalse(payload["tresorsLoading"])  # nothing tells it's short

    def test_other_accounts_untouched(self) -> None:
        self.seed_state({"Documents": "/elsewhere"}, account="other@example.com")
        self.status()
        other = self.saved_state()["accounts"][state.account_key("other@example.com")]
        self.assertEqual(other["syncPaths"], {"Documents": "/elsewhere"})

    def test_remembered_path_differs_from_sync_path_is_updated(self) -> None:
        self.seed_state({"Documents": "/home/u/Old"})
        documents = self.row(self.status(), "Documents")
        self.assertTrue(documents["canDisable"])
        self.assertEqual(self.bucket()["syncPaths"]["Documents"], "/home/u/Tresorit/Documents")

    def test_unchanged_state_is_not_rewritten(self) -> None:
        self.status()
        path = self.state_dir / state.STATE_NAME
        before = path.stat().st_mtime_ns, path.read_bytes()
        time.sleep(0.02)
        self.status()
        self.assertEqual((path.stat().st_mtime_ns, path.read_bytes()), before)

    @unittest.skipIf(os.geteuid() == 0, "root ignores file permissions")
    def test_write_failure_blocks_stopping_unremembered_folders(self) -> None:
        self.status()  # remembers Documents and Photos, creates the lock
        with self.fake.edit() as data:
            data["tresors"][2]["syncPath"] = "/home/u/Tresorit/Shared Projects"
            data["tresors"][2]["transfer"] = {"status": "idle", "filesLeft": 0, "errors": 0}
        os.chmod(self.state_dir, 0o500)
        self.addCleanup(os.chmod, self.state_dir, 0o700)
        payload, code = self.run_status()
        self.assertEqual(code, 1)
        self.assertTrue(payload["snapshotValid"])
        self.assertFalse(payload["ok"])
        self.assertEqual(payload["error"]["code"], "plugin.stateWriteFailed")
        self.assertEqual(payload["error"]["messageKey"], "error.plugin.stateWriteFailed")
        shared = self.row(payload, "Shared Projects")
        self.assertTrue(shared["synced"])
        self.assertFalse(shared["canDisable"])
        self.assertFalse(shared["canMove"])
        documents = self.row(payload, "Documents")
        self.assertTrue(documents["canDisable"])  # its folder is already on disk
        self.assertEqual(payload["phase"], "syncing")

    @unittest.skipIf(os.geteuid() == 0, "root ignores file permissions")
    def test_unopenable_state_keeps_snapshot_valid(self) -> None:
        parent = self.state_dir.parent
        parent.mkdir(parents=True, exist_ok=True)
        os.chmod(parent, 0o500)
        self.addCleanup(os.chmod, parent, 0o700)
        payload = self.status()
        self.assertTrue(payload["snapshotValid"])
        self.assertFalse(payload["ok"])
        self.assertEqual(payload["error"]["code"], "plugin.stateUnavailable")
        for row in payload["tresors"]:
            self.assertFalse(row["canDisable"] or row["canMove"] or row["canForget"])
        self.assertTrue(self.row(payload, "Shared Projects")["canEnable"])


# --- unit tests ------------------------------------------------------------------


def _row(raw: str, name: str | None = None, ident: str | None = None, path: str = "/p") -> TresorRow:
    return TresorRow(ident or raw, name or raw, raw, path, "", bool(path))


class MatchTransfers(unittest.TestCase):
    def test_raw_name_first(self) -> None:
        rows = [_row("A (1)", "A", "1"), _row("A (2)", "A", "2")]
        info = TransferInfo("syncing", 1, 0)
        self.assertEqual(snapshot.match_transfers(rows, {"A (1)": info}), [info, None])

    def test_name_fallback_only_when_unique(self) -> None:
        info = TransferInfo("idle", 0, 0)
        self.assertEqual(snapshot.match_transfers([_row("X (y)", "X", "y")], {"X": info}), [info])
        rows = [_row("X (y)", "X", "y"), _row("X (z)", "X", "z")]
        self.assertEqual(snapshot.match_transfers(rows, {"X": info}), [None, None])

    def test_name_claimed_by_raw_match_is_not_reused(self) -> None:
        info = TransferInfo("idle", 0, 0)
        rows = [_row("X"), _row("X (y)", "X", "y")]
        # "X" names both the first row (raw) and the second (display): only raw wins.
        self.assertEqual(snapshot.match_transfers(rows, {"X": info}), [info, None])


class PhaseFor(unittest.TestCase):
    def base(self, **changes: Any) -> dict[str, Any]:
        data: dict[str, Any] = {
            "installed": True, "snapshotValid": True, "running": True, "authenticated": True,
            "restrictionState": "Normal", "totals": {"filesLeft": 0, "errors": 0},
            "tresors": [{"synced": True, "transfer": {"status": "unknown"}}],
        }
        data.update(changes)
        return data

    def test_precedence(self) -> None:
        self.assertEqual(snapshot.phase_for(self.base(installed=False, snapshotValid=False)), "notInstalled")
        self.assertEqual(snapshot.phase_for(self.base(snapshotValid=False, running=False)), "unavailable")
        self.assertEqual(snapshot.phase_for(self.base(running=False, authenticated=False)), "stopped")
        self.assertEqual(
            snapshot.phase_for(self.base(running=False, authenticated=False), reachable=False),
            "unavailable",
        )
        self.assertEqual(snapshot.phase_for(self.base(authenticated=False, restrictionState="X")), "signedOut")
        self.assertEqual(
            snapshot.phase_for(self.base(restrictionState="Restricted", totals={"filesLeft": 1, "errors": 1})),
            "restricted",
        )
        self.assertEqual(snapshot.phase_for(self.base(totals={"filesLeft": 1, "errors": 1})), "error")
        self.assertEqual(snapshot.phase_for(self.base(totals={"filesLeft": 1, "errors": 0})), "syncing")
        self.assertEqual(snapshot.phase_for(self.base()), "idle")
        self.assertEqual(snapshot.phase_for(self.base(restrictionState="")), "idle")
        self.assertEqual(snapshot.phase_for(self.base(restrictionState="normal")), "idle")

    def test_unknown_and_unsynced_statuses_never_sync(self) -> None:
        busy = [{"synced": False, "transfer": {"status": "syncing"}}, {"synced": True, "transfer": {"status": ""}}]
        self.assertEqual(snapshot.phase_for(self.base(tresors=busy)), "idle")
        busy.append({"synced": True, "transfer": {"status": "indexing"}})
        self.assertEqual(snapshot.phase_for(self.base(tresors=busy)), "syncing")


if __name__ == "__main__":
    unittest.main()
