"""Tests for `sync-enable` and `sync-disable` (tresorit_helper/actions_sync.py).

The helper runs in this process with the fake CLI as tresorit-cli. The
sandbox lives under /tmp, which the path policy (T15) treats as a system
folder, so like test_snapshot's `status_in_process` these tests lift only
that one rule.
"""

from __future__ import annotations

import io
import json
import os
import stat
import subprocess
import sys
import tempfile
import unittest
from contextlib import redirect_stdout
from pathlib import Path
from typing import Any
from unittest import mock

from tests.fake_cli.fake import FakeCli
from tresorit_helper import actions_sync, cli, locations, main, paths, protocol, state
from tresorit_helper.errors import PluginError
from tresorit_helper.parse import TresorRow

ROOT = Path(__file__).resolve().parents[2]
HELPER = ROOT / "helper.py"
ACCOUNT = "user@example.com"
KEY = state.account_key(ACCOUNT)
ENVELOPE_KEYS = {"schema", "ok", "result", "error", "confirmation", "data"}


class SyncCase(unittest.TestCase):
    scenario = "syncing"

    def setUp(self) -> None:
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.fake = FakeCli(self.tmp.name, self.scenario)
        self.moved = self.fake.materialize_sync_paths()
        self.fake.clear_calls()
        self.home = Path(self.fake.env["HOME"])
        self.root = self.home / "Tresorit"
        self.state_dir = Path(self.fake.env["XDG_STATE_HOME"]) / "omarchy" / state.PLUGIN_ID

    # running

    @staticmethod
    def pin(argv: tuple[str, ...]) -> list[str]:
        """Add `--confirmed-id` for the folder as it is now, like a panel
        whose dialog saw no change. Tests of a changed folder pass their own."""
        args = list(argv)
        named = [a.split("=", 1)[1] for a in args if a.startswith("--confirmed-path=")]
        if (
            {"sync-enable", "sync-move"} & set(args)
            and "--confirmed" in args
            and named
            and not any(a.startswith("--confirmed-id") for a in args)
        ):
            args.insert(args.index("--"), f"--confirmed-id={actions_sync.folder_identity(named[0])}")
        return args

    def helper(self, *argv: str) -> tuple[dict[str, Any], int]:
        argv = tuple(self.pin(argv))
        system = tuple(entry for entry in paths.SYSTEM_DIRS if entry != "/tmp")
        environ = {key: self.fake.env[key] for key in ("HOME", "XDG_STATE_HOME")}
        out = io.StringIO()
        with mock.patch.object(paths, "SYSTEM_DIRS", system), \
                mock.patch.dict(os.environ, environ), redirect_stdout(out):
            code = main.main(list(argv), env=self.fake.env)
        payload = json.loads(out.getvalue())
        self.assertEqual(set(payload), ENVELOPE_KEYS)
        self.assertEqual(payload["schema"], 3)
        self.assertEqual(payload["ok"], payload["result"] == "done")
        return payload, code

    def enable(
        self, tresor_id: str, *options: str, key: str = KEY, root: str | None = None
    ) -> tuple[dict[str, Any], int]:
        head = [f"--sync-root={root}"] if root is not None else []
        return self.helper(*head, "sync-enable", f"--account-key={key}", *options, "--", tresor_id)

    def disable(self, tresor_id: str) -> tuple[dict[str, Any], int]:
        return self.helper("sync-disable", "--", tresor_id)

    def assert_failed(self, payload: dict[str, Any], code: int, error_code: str) -> None:
        self.assertEqual((payload["result"], code), ("failed", 1), payload)
        self.assertEqual(payload["error"]["code"], error_code, payload)

    # observing

    def status(self) -> tuple[dict[str, Any], int]:
        proc = subprocess.run(
            [sys.executable, "-I", "-B", str(HELPER), "status"],
            env=self.fake.env, capture_output=True, text=True, timeout=60,
        )
        return json.loads(proc.stdout), proc.returncode

    def mutations(self) -> list[list[str]]:
        reads = {"status", "tresors", "transfers"}
        return [
            [arg for arg in call if arg != "-p"]
            for call in self.fake.calls()
            if not reads & set(call)
        ]

    def remembered(self) -> dict[str, str]:
        file = self.state_dir / state.STATE_NAME
        if not file.exists():
            return {}
        data = json.loads(file.read_text(encoding="utf-8"))
        return data["accounts"].get(KEY, {}).get("syncPaths", {})

    def seed(self, sync_paths: dict[str, str]) -> None:
        self.state_dir.mkdir(parents=True, exist_ok=True)
        data = {"version": 3, "accounts": {KEY: {"syncPaths": sync_paths}}}
        (self.state_dir / state.STATE_NAME).write_text(json.dumps(data), encoding="utf-8")

    def folder(self, *parts: str, files: int = 0) -> Path:
        path = self.home.joinpath(*parts)
        path.mkdir(parents=True, exist_ok=True)
        for index in range(files):
            (path / f"file{index}.txt").write_text("x", encoding="utf-8")
        return path

    def synced_path(self, tresor_id: str) -> str | None:
        return self.fake.tresor(tresor_id)["syncPath"]


class Enable(SyncCase):
    def test_default_folder_is_created_private_and_synced(self) -> None:
        payload, code = self.enable("Shared Projects", root="~/Sync")
        root = self.home / "Sync"
        folder = root / "Shared Projects"
        self.assertEqual((payload["result"], code), ("done", 0), payload)
        self.assertEqual(
            payload["data"],
            {"tresorId": "Shared Projects", "path": str(folder), "usedDefault": True},
        )
        for created in (root, folder):
            self.assertEqual(stat.S_IMODE(created.stat().st_mode), 0o700, created)
        self.assertEqual(self.synced_path("Shared Projects"), str(folder))
        self.assertEqual(self.remembered()["Shared Projects"], str(folder))
        self.assertEqual(
            self.mutations(), [["sync", "--start", "Shared Projects", "--path", str(folder)]]
        )

    def test_default_folder_in_existing_root(self) -> None:
        payload, code = self.enable("Shared Projects")
        self.assertEqual(code, 0, payload)
        self.assertEqual(payload["data"]["path"], str(self.root / "Shared Projects"))
        self.assertTrue(payload["data"]["usedDefault"])

    def test_empty_existing_default_folder_needs_no_confirmation(self) -> None:
        self.folder("Tresorit", "Shared Projects")
        payload, code = self.enable("Shared Projects")
        self.assertEqual(code, 0, payload)

    def test_remembered_folder_is_preferred(self) -> None:
        custom = self.folder("Work", "Shared", files=3)  # non-empty: it's this tresor's own
        self.seed({"Shared Projects": str(custom)})
        payload, code = self.enable("Shared Projects")
        self.assertEqual((payload["result"], code), ("done", 0), payload)
        self.assertEqual(
            payload["data"],
            {"tresorId": "Shared Projects", "path": str(custom), "usedDefault": False},
        )
        self.assertEqual(self.synced_path("Shared Projects"), str(custom))
        self.assertFalse((self.root / "Shared Projects").exists())

    def test_unusable_remembered_folder_falls_back_to_default(self) -> None:
        self.seed({"Shared Projects": str(self.home / "Gone")})
        payload, code = self.enable("Shared Projects")
        self.assertEqual(code, 0, payload)
        self.assertEqual(payload["data"]["path"], str(self.root / "Shared Projects"))
        self.assertTrue(payload["data"]["usedDefault"])
        self.assertEqual(self.remembered()["Shared Projects"], str(self.root / "Shared Projects"))

    def test_custom_path(self) -> None:
        custom = self.folder("Elsewhere")
        self.seed({"Shared Projects": str(self.folder("Old"))})
        payload, code = self.enable("Shared Projects", f"--path={custom}")
        self.assertEqual(code, 0, payload)
        self.assertEqual(
            payload["data"],
            {"tresorId": "Shared Projects", "path": str(custom), "usedDefault": False},
        )
        self.assertEqual(self.remembered()["Shared Projects"], str(custom))
        self.assertEqual(self.synced_path("Shared Projects"), str(custom))

    def test_custom_path_with_tilde(self) -> None:
        custom = self.folder("Elsewhere")
        payload, code = self.enable("Shared Projects", "--path=~/Elsewhere")
        self.assertEqual(code, 0, payload)
        self.assertEqual(payload["data"]["path"], str(custom))

    def test_non_empty_folder_needs_confirmation(self) -> None:
        custom = self.folder("Full", files=2)
        payload, code = self.enable("Shared Projects", f"--path={custom}")
        self.assertEqual((payload["result"], code), ("needs-confirmation", 3), payload)
        self.assertIsNone(payload["error"])
        self.assertEqual(
            payload["confirmation"],
            {
                "kind": "merge-folder",
                "tresorId": "Shared Projects",
                "tresorName": "Shared Projects",
                "path": str(custom),
                "entryCount": 2,
                "folderId": actions_sync.folder_identity(custom),
            },
        )
        self.assertEqual(self.mutations(), [])
        self.assertEqual(self.remembered(), {})
        self.assertIsNone(self.synced_path("Shared Projects"))

        confirmed = payload["confirmation"]["path"]
        payload, code = self.enable(
            "Shared Projects", f"--path={custom}", "--confirmed", f"--confirmed-path={confirmed}"
        )
        self.assertEqual((payload["result"], code), ("done", 0), payload)
        self.assertEqual(self.synced_path("Shared Projects"), str(custom))

    def test_non_empty_default_folder_needs_confirmation(self) -> None:
        self.folder("Tresorit", "Shared Projects", files=1)
        payload, code = self.enable("Shared Projects")
        self.assertEqual(code, 3, payload)
        self.assertEqual(payload["confirmation"]["entryCount"], 1)
        self.assertEqual(self.mutations(), [])
        confirmed = payload["confirmation"]["path"]
        payload, code = self.enable("Shared Projects", "--confirmed", f"--confirmed-path={confirmed}")
        self.assertEqual(code, 0, payload)

    # --- the confirmed folder is one directory, not one name ---------------

    def ask_merge(self, custom: Path) -> dict[str, Any]:
        payload, code = self.enable("Shared Projects", f"--path={custom}")
        self.assertEqual((payload["result"], code), ("needs-confirmation", 3), payload)
        return payload["confirmation"]

    def rerun(self, custom: Path, asked: dict[str, Any]) -> tuple[dict[str, Any], int]:
        return self.enable(
            "Shared Projects", f"--path={custom}", "--confirmed",
            f"--confirmed-path={asked['path']}", f"--confirmed-id={asked['folderId']}",
        )

    def assert_asked_again(self, payload: dict[str, Any], code: int, asked: dict[str, Any]) -> None:
        self.assertEqual((payload["result"], code), ("needs-confirmation", 3), payload)
        self.assertNotEqual(payload["confirmation"]["folderId"], asked["folderId"])
        self.assertEqual(self.mutations(), [])
        self.assertEqual(self.remembered(), {})
        self.assertIsNone(self.synced_path("Shared Projects"))

    def test_confirmation_names_the_directory(self) -> None:
        custom = self.folder("Full", files=2)
        asked = self.ask_merge(custom)
        self.assertEqual(asked["folderId"], actions_sync.folder_identity(custom))
        self.assertRegex(asked["folderId"], r"^\d+:\d+:\d+$")
        payload, code = self.rerun(custom, asked)
        self.assertEqual((payload["result"], code), ("done", 0), payload)

    def test_folder_replaced_while_the_dialog_was_open(self) -> None:
        custom = self.folder("Full", files=2)
        asked = self.ask_merge(custom)
        custom.rename(self.home / "Full-moved-away")
        other = self.folder("Full", files=7)  # same name, another directory
        (other / "private.txt").write_text("not for Tresorit", encoding="utf-8")
        payload, code = self.rerun(custom, asked)
        self.assert_asked_again(payload, code, asked)
        self.assertEqual(payload["confirmation"]["entryCount"], 8)
        self.assertEqual(payload["confirmation"]["path"], str(custom))

    def test_name_now_leads_to_another_folder_through_a_link(self) -> None:
        custom = self.folder("Full", files=2)
        asked = self.ask_merge(custom)
        custom.rename(self.home / "Full-moved-away")
        secret = self.folder("Secret", files=3)
        custom.symlink_to(secret)
        payload, code = self.rerun(custom, asked)
        self.assertNotEqual(payload["result"], "done", payload)
        self.assertEqual(self.mutations(), [])
        self.assertIsNone(self.synced_path("Shared Projects"))

    def test_folder_contents_changed_while_the_dialog_was_open(self) -> None:
        custom = self.folder("Full", files=2)
        asked = self.ask_merge(custom)
        os.utime(custom, ns=(1, 1))  # make sure the change time moves on any filesystem
        (custom / "added-later.txt").write_text("x", encoding="utf-8")
        payload, code = self.rerun(custom, asked)
        self.assert_asked_again(payload, code, asked)
        self.assertEqual(payload["confirmation"]["entryCount"], 3)

    def test_confirmed_without_id_is_asked_again(self) -> None:
        custom = self.folder("Full", files=2)
        asked = self.ask_merge(custom)
        payload, code = self.enable(
            "Shared Projects", f"--path={custom}", "--confirmed",
            f"--confirmed-path={asked['path']}", "--confirmed-id=",
        )
        self.assertEqual((payload["result"], code), ("needs-confirmation", 3), payload)
        self.assertEqual(self.mutations(), [])

    def test_wrong_id_is_asked_again(self) -> None:
        custom = self.folder("Full", files=2)
        asked = self.ask_merge(custom)
        for wrong in ("1:2:3", "absent", "x"):
            payload, code = self.enable(
                "Shared Projects", f"--path={custom}", "--confirmed",
                f"--confirmed-path={asked['path']}", f"--confirmed-id={wrong}",
            )
            self.assertEqual((payload["result"], code), ("needs-confirmation", 3), payload)
        self.assertEqual(self.mutations(), [])

    def test_folder_replaced_right_before_the_start(self) -> None:
        custom = self.folder("Full", files=2)
        asked = self.ask_merge(custom)
        remember = actions_sync._remember

        def swap_then_remember(*args: Any) -> Any:
            if custom.is_dir() and not (custom / "private.txt").exists():
                custom.rename(self.home / "Full-moved-away")
                custom.mkdir()
                (custom / "private.txt").write_text("not for Tresorit", encoding="utf-8")
            return remember(*args)

        with mock.patch.object(actions_sync, "_remember", swap_then_remember):
            payload, code = self.rerun(custom, asked)
        self.assert_asked_again(payload, code, asked)
        self.assertEqual(payload["confirmation"]["entryCount"], 1)

    def test_empty_folder_gets_files_right_before_the_start(self) -> None:
        # No dialog was needed for an empty folder. Files that turn up in it
        # before Tresorit gets it are not uploaded without asking.
        custom = self.folder("Empty")
        remember = actions_sync._remember

        def fill_then_remember(*args: Any) -> Any:
            if not any(custom.iterdir()):
                (custom / "private.txt").write_text("not for Tresorit", encoding="utf-8")
            return remember(*args)

        with mock.patch.object(actions_sync, "_remember", fill_then_remember):
            payload, code = self.enable("Shared Projects", f"--path={custom}")
        self.assertEqual((payload["result"], code), ("needs-confirmation", 3), payload)
        self.assertEqual(payload["confirmation"]["entryCount"], 1)
        self.assertEqual(self.mutations(), [])
        self.assertEqual(self.remembered(), {})

    def test_empty_folder_untouched_starts_without_asking(self) -> None:
        custom = self.folder("Empty")
        payload, code = self.enable("Shared Projects", f"--path={custom}")
        self.assertEqual((payload["result"], code), ("done", 0), payload)

    def test_confirmed_default_folder_replaced(self) -> None:
        default = self.folder("Tresorit", "Shared Projects", files=1)
        payload, code = self.enable("Shared Projects")
        asked = payload["confirmation"]
        self.assertEqual(code, 3, payload)
        default.rename(self.home / "moved-away")
        self.folder("Tresorit", "Shared Projects", files=4)
        payload, code = self.enable(
            "Shared Projects", "--confirmed",
            f"--confirmed-path={asked['path']}", f"--confirmed-id={asked['folderId']}",
        )
        self.assert_asked_again(payload, code, asked)
        self.assertEqual(payload["confirmation"]["entryCount"], 4)

    def test_already_synced(self) -> None:
        payload, code = self.enable("Documents")
        self.assert_failed(payload, code, "plugin.alreadySynced")
        self.assertEqual(self.mutations(), [])

    def test_account_mismatch(self) -> None:
        payload, code = self.enable("Shared Projects", key=state.account_key("other@example.com"))
        self.assert_failed(payload, code, "plugin.accountChanged")
        self.assertEqual(payload["error"]["messageKey"], "error.plugin.accountChanged")
        self.assertEqual(self.mutations(), [])
        self.assertFalse((self.root / "Shared Projects").exists())

    def test_account_key_is_required(self) -> None:
        payload, code = self.helper("sync-enable", "--", "Shared Projects")
        self.assertEqual((payload["result"], code), ("failed", 2))
        self.assertEqual(self.fake.calls(), [])

    def test_unknown_tresor(self) -> None:
        payload, code = self.enable("Nope")
        self.assert_failed(payload, code, "plugin.tresorNotFound")

    def test_id_differing_only_in_case_is_refused(self) -> None:
        payload, code = self.enable("shared projects")
        self.assert_failed(payload, code, "plugin.tresorNotFound")
        self.assertEqual(self.mutations(), [])


class EnableRefusals(SyncCase):
    """Validation failures create, remember and start nothing."""

    def assert_untouched(self, *folders: Path) -> None:
        self.assertEqual(self.mutations(), [])
        self.assertEqual(self.remembered(), {})
        self.assertIsNone(self.synced_path("Shared Projects"))
        for folder in folders:
            self.assertFalse(folder.exists(), folder)

    def test_path_inside_synced_folder(self) -> None:
        inside = Path(self.moved["Documents"]) / "sub"
        inside.mkdir()
        payload, code = self.enable("Shared Projects", f"--path={inside}")
        self.assert_failed(payload, code, "plugin.pathOverlapsSynced")
        self.assert_untouched()

    def test_path_overlapping_remembered_folder(self) -> None:
        other = self.folder("Kept")
        self.seed({"Old Tresor": str(other / "inner")})
        payload, code = self.enable("Shared Projects", f"--path={other}")
        self.assert_failed(payload, code, "plugin.pathOverlapsRemembered")
        self.assertEqual(self.mutations(), [])

    def test_missing_custom_path(self) -> None:
        missing = self.home / "Missing"
        payload, code = self.enable("Shared Projects", f"--path={missing}")
        self.assert_failed(payload, code, "plugin.pathMissing")
        self.assert_untouched(missing)

    def test_home_folder(self) -> None:
        payload, code = self.enable("Shared Projects", f"--path={self.home}")
        self.assert_failed(payload, code, "plugin.pathRootOrHome")
        self.assert_untouched()

    def test_custom_path_containing_sync_root(self) -> None:
        payload, code = self.enable("Shared Projects", f"--path={self.folder('Box')}", root="~/Box/Tresorit")
        self.assert_failed(payload, code, "plugin.pathOverlapsSyncRoot")
        self.assert_untouched()

    def test_sync_root_inside_synced_folder(self) -> None:
        root = Path(self.moved["Documents"]) / "deep" / "Root"
        payload, code = self.enable("Shared Projects", root=str(root))
        self.assert_failed(payload, code, "plugin.syncRootInvalid")
        self.assert_untouched(root.parent)

    def test_default_folder_in_drive(self) -> None:
        drive = self.home / "Tresorit"
        self.fake.update(drive=str(drive))
        payload, code = self.enable("Shared Projects")
        self.assert_failed(payload, code, "plugin.syncRootInvalid")
        self.assert_untouched(drive / "Shared Projects")

    def test_daemon_stopped(self) -> None:
        self.fake.update(running=False)
        payload, code = self.enable("Shared Projects")
        self.assert_failed(payload, code, "plugin.daemonStopped")
        self.assert_untouched(self.root / "Shared Projects")

    def test_signed_out(self) -> None:
        self.fake.update(account=None)
        payload, code = self.enable("Shared Projects")
        self.assert_failed(payload, code, "plugin.signedOut")
        self.assert_untouched(self.root / "Shared Projects")

    def test_unreadable_tresor_list(self) -> None:
        self.fake.fail("tresors", "CLIDaemonNotRunning")
        payload, code = self.enable("Shared Projects")
        self.assert_failed(payload, code, "CLIDaemonNotRunning")
        self.assert_untouched(self.root / "Shared Projects")

    @unittest.skipIf(os.geteuid() == 0, "root ignores file permissions")
    def test_state_write_failure_starts_nothing(self) -> None:
        self.seed({})
        (self.state_dir / state.LOCK_NAME).touch(mode=0o600)  # so only the write fails
        os.chmod(self.state_dir, 0o500)
        self.addCleanup(os.chmod, self.state_dir, 0o700)
        payload, code = self.enable("Shared Projects", root="~/Sync")
        self.assert_failed(payload, code, "plugin.stateWriteFailed")
        self.assertEqual(self.mutations(), [])
        self.assertIsNone(self.synced_path("Shared Projects"))
        # The default folder this run created is gone again.
        self.assertFalse((self.home / "Sync").exists())


class DashIds(SyncCase):
    """Ids starting with `-` never reach the CLI, which has no `--` (§2)."""

    def assert_refused(self, payload: dict[str, Any], code: int) -> None:
        self.assert_failed(payload, code, "plugin.tresorNameDash")
        self.assertEqual(payload["error"]["messageKey"], "error.plugin.tresorNameDash")
        self.assertEqual(self.fake.calls(), [])  # not even a read
        self.assertFalse((self.state_dir / state.STATE_NAME).exists())

    def test_enable(self) -> None:
        for tresor_id in ("-h", "--stop", "--", "-Docs"):
            with self.subTest(tresor_id):
                with self.fake.edit() as data:
                    data["tresors"].append({"name": tresor_id, "syncPath": None, "owner": ACCOUNT})
                self.fake.clear_calls()
                payload, code = self.enable(tresor_id, root="~/Sync")
                self.assert_refused(payload, code)
                self.assertFalse((self.home / "Sync").exists())

    def test_disable(self) -> None:
        for tresor_id in ("-h", "--stop", "--"):
            with self.subTest(tresor_id):
                payload, code = self.disable(tresor_id)
                self.assert_refused(payload, code)

    def test_dash_inside_name_is_fine(self) -> None:
        with self.fake.edit() as data:
            data["tresors"].append({"name": "a-b", "syncPath": None, "owner": ACCOUNT})
        payload, code = self.enable("a-b")
        self.assertEqual(code, 0, payload)


class ConfirmedFolder(SyncCase):
    """A confirmation is tied to the folder the user saw (§3)."""

    def test_rerun_whose_folder_changed_is_refused(self) -> None:
        first = self.folder("Tresorit", "Shared Projects", files=1)
        payload, code = self.enable("Shared Projects")
        self.assertEqual(code, 3, payload)
        self.assertEqual(payload["confirmation"]["path"], str(first))
        # Another tresor now remembers that folder, so the default becomes "… 2".
        second = self.folder("Tresorit", "Shared Projects 2", files=5)
        self.seed({"Other": str(first)})
        payload, code = self.enable("Shared Projects", "--confirmed", f"--confirmed-path={first}")
        self.assert_failed(payload, code, "plugin.folderChanged")
        self.assertEqual(payload["error"]["messageKey"], "error.plugin.folderChanged")
        self.assertEqual(self.mutations(), [])
        self.assertEqual(self.remembered(), {"Other": str(first)})
        self.assertEqual(len(list(second.iterdir())), 5)

    def test_confirmed_path_is_compared_resolved(self) -> None:
        custom = self.folder("Full", files=2)
        link = self.home / "link-to-full"
        link.symlink_to(custom)
        payload, code = self.enable(
            "Shared Projects", f"--path={custom}", "--confirmed", f"--confirmed-path={link}"
        )
        self.assertEqual(code, 0, payload)

    def test_confirmed_path_differs_from_custom_path(self) -> None:
        custom = self.folder("Full", files=2)
        other = self.folder("Other")
        payload, code = self.enable(
            "Shared Projects", f"--path={custom}", "--confirmed", f"--confirmed-path={other}"
        )
        self.assert_failed(payload, code, "plugin.folderChanged")
        self.assertEqual(self.mutations(), [])

    def test_confirmed_without_path_is_refused_for_non_empty_folder(self) -> None:
        custom = self.folder("Full", files=2)
        payload, code = self.enable("Shared Projects", f"--path={custom}", "--confirmed")
        self.assert_failed(payload, code, "plugin.folderChanged")
        self.assertEqual(self.mutations(), [])
        self.assertEqual(self.remembered(), {})

    def test_confirmed_without_path_is_fine_when_nothing_to_confirm(self) -> None:
        payload, code = self.enable("Shared Projects", "--confirmed")
        self.assertEqual(code, 0, payload)

    def test_folder_filled_after_creation_still_asks(self) -> None:
        original = locations.prepare_default_folder

        def fill(*args: Any, **kwargs: Any) -> Path:
            folder = original(*args, **kwargs)
            (folder / "arrived.txt").write_text("x", encoding="utf-8")
            return folder

        with mock.patch.object(locations, "prepare_default_folder", side_effect=fill):
            payload, code = self.enable("Shared Projects", root="~/Sync")
        self.assertEqual((payload["result"], code), ("needs-confirmation", 3), payload)
        self.assertEqual(payload["confirmation"]["entryCount"], 1)
        self.assertEqual(self.mutations(), [])
        self.assertEqual(self.remembered(), {})


class CreatedFolders(SyncCase):
    def test_prepare_reports_what_it_created(self) -> None:
        root = self.home / "Sync"
        created: list[Path] = []
        system = tuple(entry for entry in paths.SYSTEM_DIRS if entry != "/tmp")
        with mock.patch.object(paths, "SYSTEM_DIRS", system):
            folder = locations.prepare_default_folder(
                root / "A", root, home=self.home, created=created
            )
            self.assertEqual(created, [root, folder])
            again: list[Path] = []
            locations.prepare_default_folder(root / "A", root, home=self.home, created=again)
        self.assertEqual(again, [])
        locations.remove_created(created)
        self.assertFalse(root.exists())

    def test_remove_created_keeps_non_empty_and_symlinks(self) -> None:
        target = self.folder("Real")
        (target / "f").write_text("x", encoding="utf-8")
        link = self.home / "Link"
        link.symlink_to(target)
        locations.remove_created([target, link])
        self.assertTrue(target.is_dir())
        self.assertTrue(link.is_symlink())

    def test_unusable_home_for_custom_path_is_a_catalog_error(self) -> None:
        custom = self.folder("Elsewhere")
        with mock.patch.object(actions_sync, "validate_sync_folder", side_effect=ValueError("home")):
            payload, code = self.enable("Shared Projects", f"--path={custom}")
        self.assert_failed(payload, code, "plugin.pathInvalid")
        self.assertEqual(self.mutations(), [])


class EnableCliOutcomes(SyncCase):
    def test_cli_error_restores_previous_remembered_folder(self) -> None:
        old = self.folder("Old")
        new = self.folder("New")
        self.seed({"Shared Projects": str(old)})
        self.fake.fail("sync --start *", "CLICantSyncTresor")
        payload, code = self.enable("Shared Projects", f"--path={new}")
        self.assert_failed(payload, code, "CLICantSyncTresor")
        self.assertEqual(payload["error"]["messageKey"], "error.cli.cantSyncTresor")
        self.assertEqual(self.remembered(), {"Shared Projects": str(old)})
        self.assertIsNone(self.synced_path("Shared Projects"))
        self.assertTrue(new.is_dir())  # a folder the user picked is never removed

    def test_cli_error_forgets_new_default_and_removes_its_folder(self) -> None:
        self.fake.fail("sync --start *", "CLIInvalidSyncPath")
        payload, code = self.enable("Shared Projects", root="~/Sync")
        self.assert_failed(payload, code, "CLIInvalidSyncPath")
        self.assertEqual(self.remembered(), {})
        self.assertFalse((self.home / "Sync").exists())

    def test_refused_default_folder_is_a_plain_error_and_hides_nothing(self) -> None:
        self.fake.fail("sync --start *", "CLICantSyncTresor")
        payload, code = self.enable("Shared Projects", root="~/Sync")
        self.assert_failed(payload, code, "CLICantSyncTresor")
        self.assertEqual(payload["error"]["messageKey"], "error.cli.cantSyncTresor")
        self.assertEqual(self.remembered(), {})
        self.assertFalse((self.home / "Sync").exists())
        existing = self.folder("Tresorit", "Shared Projects")
        payload, code = self.enable("Shared Projects")
        self.assert_failed(payload, code, "CLICantSyncTresor")
        self.assertTrue(existing.is_dir())  # not created by this call
        snapshot, _ = self.status()
        self.assertIn("Shared Projects", [row["id"] for row in snapshot["tresors"]])
        self.assertEqual(snapshot["hiddenCount"], 0)

    def test_root_tresor_reports_tresorits_own_error(self) -> None:
        with self.fake.edit() as data:
            data["tresors"].append({"name": "Root Tresor", "syncPath": None, "owner": ACCOUNT})
        self.fake.fail("sync --start *", "CLICantSyncTresor")
        payload, code = self.enable("Root Tresor")
        self.assert_failed(payload, code, "CLICantSyncTresor")
        self.assertEqual(self.remembered(), {})

    def test_timeout_is_indeterminate_and_keeps_remembered_folder(self) -> None:
        self.fake.delay("sync --start *", 10)
        with mock.patch.object(cli, "MUTATION_TIMEOUT_SECONDS", 0.5), \
                mock.patch.object(cli, "KILL_GRACE_SECONDS", 0.5):
            payload, code = self.enable("Shared Projects")
        self.assertEqual((payload["result"], code), ("indeterminate", 4), payload)
        self.assertEqual(payload["error"]["code"], "plugin.indeterminate")
        folder = self.root / "Shared Projects"
        self.assertEqual(self.remembered()["Shared Projects"], str(folder))
        self.assertTrue(folder.is_dir())


class Disable(SyncCase):
    def test_happy_path(self) -> None:
        documents = self.moved["Documents"]
        self.seed({"Documents": documents})
        payload, code = self.disable("Documents")
        self.assertEqual((payload["result"], code), ("done", 0), payload)
        self.assertEqual(payload["data"], {"tresorId": "Documents", "path": documents})
        self.assertIsNone(self.synced_path("Documents"))
        self.assertEqual(self.mutations(), [["sync", "--stop", "Documents"]])
        self.assertEqual(self.remembered(), {"Documents": documents})  # kept for re-enable
        self.assertTrue(Path(documents).is_dir())

    def test_unremembered_folder_is_refused(self) -> None:
        payload, code = self.disable("Documents")
        self.assert_failed(payload, code, "plugin.stateUnavailable")
        self.assertEqual(self.mutations(), [])

    def test_remembered_path_mismatch_is_refused(self) -> None:
        self.seed({"Documents": str(self.home / "Somewhere else")})
        payload, code = self.disable("Documents")
        self.assert_failed(payload, code, "plugin.stateUnavailable")
        self.assertEqual(self.mutations(), [])
        self.assertIsNotNone(self.synced_path("Documents"))

    def test_not_synced(self) -> None:
        payload, code = self.disable("Shared Projects")
        self.assert_failed(payload, code, "plugin.notSynced")
        self.assertEqual(self.mutations(), [])

    def test_takes_no_account_key(self) -> None:
        payload, code = self.helper("sync-disable", f"--account-key={KEY}", "--", "Documents")
        self.assertEqual(code, 2, payload)

    def test_timeout_is_indeterminate(self) -> None:
        self.seed({"Documents": self.moved["Documents"]})
        self.fake.delay("sync --stop *", 10)
        with mock.patch.object(cli, "MUTATION_TIMEOUT_SECONDS", 0.5), \
                mock.patch.object(cli, "KILL_GRACE_SECONDS", 0.5):
            payload, code = self.disable("Documents")
        self.assertEqual((payload["result"], code), ("indeterminate", 4), payload)

    def test_cli_error(self) -> None:
        self.seed({"Documents": self.moved["Documents"]})
        self.fake.fail("sync --stop *", "CLITresorNotSynced")
        payload, code = self.disable("Documents")
        self.assert_failed(payload, code, "CLITresorNotSynced")


class Ambiguous(SyncCase):
    """Ids that match several rows (casefolded) are refused; nothing runs."""

    def setUp(self) -> None:
        super().setUp()
        with self.fake.edit() as data:
            data["tresors"].append(
                {"name": "documents", "syncPath": None, "owner": ACCOUNT}
            )
            data["tresors"].append(
                {"name": "SHARED PROJECTS", "syncPath": None, "owner": ACCOUNT}
            )
        self.fake.clear_calls()

    def test_disable_refuses(self) -> None:
        self.seed({"Documents": self.moved["Documents"]})
        payload, code = self.disable("Documents")
        self.assert_failed(payload, code, "plugin.tresorNotFound")
        self.assertEqual(self.mutations(), [])

    def test_enable_refuses(self) -> None:
        payload, code = self.enable("Shared Projects")
        self.assert_failed(payload, code, "plugin.tresorNotFound")
        self.assertEqual(self.mutations(), [])
        self.assertFalse((self.root / "Shared Projects").exists())


class Duplicates(SyncCase):
    """Tresors sharing a display name are targeted by their CLI id."""

    scenario = "duplicates"

    def test_enable_by_id(self) -> None:
        payload, code = self.enable("id2")
        self.assertEqual(code, 0, payload)
        self.assertEqual(payload["data"]["path"], str(self.root / "Projects (id2)"))
        self.assertEqual(
            self.mutations(), [["sync", "--start", "id2", "--path", str(self.root / "Projects (id2)")]]
        )


class FindTresor(unittest.TestCase):
    @staticmethod
    def row(identifier: str) -> TresorRow:
        return TresorRow(identifier, identifier, identifier, "", "", False)

    def test_exact(self) -> None:
        rows = [self.row("A"), self.row("B")]
        self.assertIs(actions_sync.find_tresor(rows, "B"), rows[1])

    def test_casefold_duplicates_refused(self) -> None:
        for wanted in ("Docs", "DOCS", "docs"):
            with self.assertRaises(PluginError) as caught:
                actions_sync.find_tresor([self.row("Docs"), self.row("DOCS")], wanted)
            self.assertEqual(caught.exception.code, "plugin.tresorNotFound")

    def test_case_mismatch_refused(self) -> None:
        with self.assertRaises(PluginError):
            actions_sync.find_tresor([self.row("Docs")], "docs")


class Subprocess(unittest.TestCase):
    """Through helper.py: the commands are registered and print one envelope."""

    def test_stopped_daemon(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            fake = FakeCli(tmp, "stopped")
            proc = subprocess.run(
                [sys.executable, "-I", "-B", str(HELPER), "sync-disable", "--", "Documents"],
                env=fake.env, capture_output=True, text=True, timeout=60, check=False,
            )
        self.assertEqual(proc.returncode, protocol.EXIT_FAILED, proc.stderr)
        lines = proc.stdout.splitlines()
        self.assertEqual(len(lines), 1)
        self.assertEqual(json.loads(lines[0])["error"]["code"], "plugin.daemonStopped")

    def test_listed(self) -> None:
        self.assertIn("sync-enable", main.commands())
        self.assertIn("sync-disable", main.commands())


if __name__ == "__main__":
    unittest.main()
