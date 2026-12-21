"""Tests for `sync-move` and `forget` (tresorit_helper/actions_sync.py).

Ported from v1's move, rollback and forget tests, now against the fake CLI.
Like test_sync_enable_disable, the helper runs in this process and only the
policy's /tmp rule is lifted.
"""

from __future__ import annotations

import json
import os
import stat
import unittest
from pathlib import Path
from typing import Any
from unittest import mock

from tests.helper.test_sync_enable_disable import ACCOUNT, KEY, SyncCase
from tresorit_helper import actions_sync, cli, main, state
from tresorit_helper.errors import PluginError


class MoveCase(SyncCase):
    def setUp(self) -> None:
        super().setUp()
        self.old = Path(self.moved["Documents"])
        (self.old / "keep.txt").write_text("keep", encoding="utf-8")
        self.seed({"Documents": str(self.old)})

    def move(
        self, tresor_id: str, *options: str, key: str = KEY, root: str | None = None
    ) -> tuple[dict[str, Any], int]:
        head = [f"--sync-root={root}"] if root is not None else []
        return self.helper(*head, "sync-move", f"--account-key={key}", *options, "--", tresor_id)

    def confirmed_move(self, tresor_id: str, *options: str, **kwargs: Any) -> tuple[dict[str, Any], int]:
        """Ask, check nothing changed, then rerun confirmed for the folder shown."""
        payload, code = self.move(tresor_id, *options, **kwargs)
        self.assertEqual((payload["result"], code), ("needs-confirmation", 3), payload)
        self.assertEqual(self.mutations(), [])
        return self.move(
            tresor_id, *options, "--confirmed", f"--confirmed-path={payload['confirmation']['path']}", **kwargs
        )

    def assert_unmoved(self) -> None:
        self.assertEqual(self.mutations(), [])
        self.assertEqual(self.remembered(), {"Documents": str(self.old)})
        self.assertEqual(self.synced_path("Documents"), str(self.old))

    def assert_old_files_kept(self) -> None:
        self.assertEqual((self.old / "keep.txt").read_text(encoding="utf-8"), "keep")

    def relocate_documents(self) -> Path:
        """Make Documents sync to a custom folder, so its default folder is free."""
        custom = self.folder("Custom") / "Docs"
        self.old.rename(custom)
        with self.fake.edit() as data:
            for row in data["tresors"]:
                if row["name"] == "Documents":
                    row["syncPath"] = str(custom)
        self.seed({"Documents": str(custom)})
        self.fake.clear_calls()
        self.old = custom
        return custom


class Move(MoveCase):
    def test_confirmation_then_stop_remember_start(self) -> None:
        new = self.folder("New", files=2)
        payload, code = self.move("Documents", f"--path={new}")
        self.assertEqual((payload["result"], code), ("needs-confirmation", 3), payload)
        self.assertEqual(
            payload["confirmation"],
            {
                "kind": "move-folder",
                "tresorId": "Documents",
                "tresorName": "Documents",
                "path": str(new),
                "entryCount": 2,
                "folderId": actions_sync.folder_identity(new),
            },
        )
        self.assert_unmoved()

        payload, code = self.move(
            "Documents", f"--path={new}", "--confirmed", f"--confirmed-path={new}"
        )
        self.assertEqual((payload["result"], code), ("done", 0), payload)
        self.assertEqual(
            payload["data"],
            {"tresorId": "Documents", "path": str(new), "previousPath": str(self.old), "usedDefault": False},
        )
        self.assertEqual(
            self.mutations(),
            [["sync", "--stop", "Documents"], ["sync", "--start", "Documents", "--path", str(new)]],
        )
        self.assertEqual(self.remembered(), {"Documents": str(new)})
        self.assertEqual(self.synced_path("Documents"), str(new))
        self.assert_old_files_kept()  # never moved or deleted
        self.assertEqual(len(list(new.iterdir())), 2)

    def test_default_location_is_created_after_confirmation(self) -> None:
        self.relocate_documents()
        default = self.root / "Documents"
        self.assertFalse(default.exists())
        payload, code = self.move("Documents", "--default")
        self.assertEqual((payload["result"], code), ("needs-confirmation", 3), payload)
        self.assertEqual(payload["confirmation"]["path"], str(default))
        self.assertEqual(payload["confirmation"]["entryCount"], 0)
        self.assertFalse(default.exists())  # not created before confirmation
        self.assert_unmoved()

        payload, code = self.move("Documents", "--default", "--confirmed", f"--confirmed-path={default}")
        self.assertEqual((payload["result"], code), ("done", 0), payload)
        self.assertTrue(payload["data"]["usedDefault"])
        self.assertEqual(stat.S_IMODE(default.stat().st_mode), 0o700)
        self.assertEqual(self.remembered(), {"Documents": str(default)})
        self.assertEqual(self.synced_path("Documents"), str(default))
        self.assert_old_files_kept()

    def test_default_location_under_new_root(self) -> None:
        payload, code = self.confirmed_move("Documents", "--default", root="~/Sync")
        self.assertEqual(code, 0, payload)
        root = self.home / "Sync"
        self.assertEqual(payload["data"]["path"], str(root / "Documents"))
        self.assertEqual(stat.S_IMODE(root.stat().st_mode), 0o700)

    def test_existing_default_folder_reports_its_entries(self) -> None:
        self.relocate_documents()
        self.folder("Tresorit", "Documents", files=3)
        payload, code = self.move("Documents", "--default")
        self.assertEqual(code, 3, payload)
        self.assertEqual(payload["confirmation"]["entryCount"], 3)

    def test_path_with_tilde(self) -> None:
        new = self.folder("New")
        payload, code = self.confirmed_move("Documents", "--path=~/New")
        self.assertEqual(code, 0, payload)
        self.assertEqual(payload["data"]["path"], str(new))


class MoveRefusals(MoveCase):
    """Refusals stop, remember and start nothing."""

    def test_same_folder(self) -> None:
        payload, code = self.move("Documents", f"--path={self.old}")
        self.assert_failed(payload, code, "plugin.pathSameAsCurrent")
        self.assertEqual(payload["error"]["messageKey"], "error.plugin.pathSameAsCurrent")
        self.assert_unmoved()

    def test_same_folder_through_symlink(self) -> None:
        link = self.home / "link"
        link.symlink_to(self.old)
        payload, code = self.move("Documents", f"--path={link}")
        self.assert_failed(payload, code, "plugin.pathSameAsCurrent")
        self.assert_unmoved()

    def test_default_that_is_already_current(self) -> None:
        payload, code = self.move("Documents", "--default")
        self.assert_failed(payload, code, "plugin.pathSameAsCurrent")
        self.assert_unmoved()

    def test_inside_current_folder(self) -> None:
        inside = self.old / "sub"
        inside.mkdir()
        payload, code = self.move("Documents", f"--path={inside}")
        self.assert_failed(payload, code, "plugin.pathOverlapsCurrent")
        self.assert_unmoved()

    def test_containing_current_folder(self) -> None:
        old = self.relocate_documents()
        payload, code = self.move("Documents", f"--path={old.parent}")
        self.assert_failed(payload, code, "plugin.pathOverlapsCurrent")
        self.assert_unmoved()

    def test_other_tresors_folder(self) -> None:
        payload, code = self.move("Documents", f"--path={self.moved['Photos']}")
        self.assert_failed(payload, code, "plugin.pathOverlapsSynced")
        self.assert_unmoved()

    def test_missing_path(self) -> None:
        missing = self.home / "Missing"
        payload, code = self.move("Documents", f"--path={missing}")
        self.assert_failed(payload, code, "plugin.pathMissing")
        self.assert_unmoved()
        self.assertFalse(missing.exists())

    def test_not_synced(self) -> None:
        payload, code = self.move("Shared Projects", f"--path={self.folder('New')}")
        self.assert_failed(payload, code, "plugin.notSynced")
        self.assertEqual(self.mutations(), [])

    def test_unremembered_folder(self) -> None:
        self.seed({})
        payload, code = self.move("Documents", f"--path={self.folder('New')}")
        self.assert_failed(payload, code, "plugin.stateUnavailable")
        self.assertEqual(self.mutations(), [])

    def test_remembered_differs_from_live(self) -> None:
        self.seed({"Documents": str(self.folder("Elsewhere"))})
        payload, code = self.move("Documents", f"--path={self.folder('New')}")
        self.assert_failed(payload, code, "plugin.stateUnavailable")
        self.assertEqual(self.mutations(), [])

    def test_account_changed(self) -> None:
        payload, code = self.move(
            "Documents", f"--path={self.folder('New')}", key=state.account_key("other@example.com")
        )
        self.assert_failed(payload, code, "plugin.accountChanged")
        self.assert_unmoved()

    def test_confirmed_without_path(self) -> None:
        new = self.folder("New")
        payload, code = self.move("Documents", f"--path={new}", "--confirmed")
        self.assert_failed(payload, code, "plugin.folderChanged")
        self.assert_unmoved()

    def test_confirmed_path_differs(self) -> None:
        new = self.folder("New")
        other = self.folder("Other")
        payload, code = self.move("Documents", f"--path={new}", "--confirmed", f"--confirmed-path={other}")
        self.assert_failed(payload, code, "plugin.folderChanged")
        self.assert_unmoved()

    def test_default_changed_since_confirmation(self) -> None:
        self.relocate_documents()
        payload, code = self.move("Documents", "--default")
        shown = payload["confirmation"]["path"]
        # Another tresor now remembers that folder, so the default becomes "Documents 2".
        self.seed({"Documents": str(self.old), "Other": shown})
        payload, code = self.move("Documents", "--default", "--confirmed", f"--confirmed-path={shown}")
        self.assert_failed(payload, code, "plugin.folderChanged")
        self.assertEqual(self.mutations(), [])
        self.assertFalse((self.root / "Documents 2").exists())

    def test_dash_id(self) -> None:
        payload, code = self.move("-h", f"--path={self.folder('New')}")
        self.assert_failed(payload, code, "plugin.tresorNameDash")
        self.assertEqual(self.fake.calls(), [])

    def test_ambiguous_id(self) -> None:
        with self.fake.edit() as data:
            data["tresors"].append({"name": "DOCUMENTS", "syncPath": None, "owner": ACCOUNT})
        self.fake.clear_calls()
        payload, code = self.move("Documents", f"--path={self.folder('New')}")
        self.assert_failed(payload, code, "plugin.tresorNotFound")
        self.assertEqual(self.mutations(), [])

    def test_path_and_default_are_exclusive(self) -> None:
        for options in ((f"--path={self.folder('New')}", "--default"), ()):
            with self.subTest(options):
                payload, code = self.move("Documents", *options)
                self.assertEqual((payload["result"], code), ("failed", 2), payload)
        self.assertEqual(self.fake.calls(), [])


class MoveConfirmedDirectory(MoveCase):
    """A confirmation pins one directory, not one name (§3)."""

    def ask(self, *options: str) -> dict[str, Any]:
        payload, code = self.move("Documents", *options)
        self.assertEqual((payload["result"], code), ("needs-confirmation", 3), payload)
        return payload["confirmation"]

    def rerun(self, asked: dict[str, Any], *options: str) -> tuple[dict[str, Any], int]:
        return self.move(
            "Documents", *options, "--confirmed",
            f"--confirmed-path={asked['path']}", f"--confirmed-id={asked['folderId']}",
        )

    def assert_asked_again(self, payload: dict[str, Any], code: int, asked: dict[str, Any]) -> None:
        self.assertEqual((payload["result"], code), ("needs-confirmation", 3), payload)
        self.assertNotEqual(payload["confirmation"]["folderId"], asked["folderId"])
        self.assert_unmoved()

    def test_confirmation_names_the_directory(self) -> None:
        new = self.folder("New", files=2)
        asked = self.ask(f"--path={new}")
        self.assertEqual(asked["folderId"], actions_sync.folder_identity(new))
        payload, code = self.rerun(asked, f"--path={new}")
        self.assertEqual((payload["result"], code), ("done", 0), payload)

    def test_folder_replaced_while_the_dialog_was_open(self) -> None:
        new = self.folder("New")
        asked = self.ask(f"--path={new}")
        new.rename(self.home / "New-moved-away")
        self.folder("New", files=6)
        payload, code = self.rerun(asked, f"--path={new}")
        self.assert_asked_again(payload, code, asked)
        self.assertEqual(payload["confirmation"]["entryCount"], 6)

    def test_confirmed_without_id_is_asked_again(self) -> None:
        new = self.folder("New")
        asked = self.ask(f"--path={new}")
        payload, code = self.move(
            "Documents", f"--path={new}", "--confirmed", f"--confirmed-path={asked['path']}", "--confirmed-id="
        )
        self.assertEqual((payload["result"], code), ("needs-confirmation", 3), payload)
        self.assert_unmoved()

    def test_missing_default_folder_is_pinned_as_absent(self) -> None:
        self.relocate_documents()
        default = self.root / "Documents"
        asked = self.ask("--default")
        self.assertEqual(asked["folderId"], "absent")
        payload, code = self.rerun(asked, "--default")
        self.assertEqual((payload["result"], code), ("done", 0), payload)
        self.assertEqual(self.synced_path("Documents"), str(default))

    def test_missing_default_folder_appeared_with_files(self) -> None:
        self.relocate_documents()
        default = self.root / "Documents"
        asked = self.ask("--default")
        default.mkdir(parents=True)
        (default / "private.txt").write_text("not for Tresorit", encoding="utf-8")
        payload, code = self.rerun(asked, "--default")
        self.assert_asked_again(payload, code, asked)
        self.assertEqual(payload["confirmation"]["entryCount"], 1)

    def test_folder_replaced_after_the_old_sync_stopped(self) -> None:
        new = self.folder("New")
        asked = self.ask(f"--path={new}")
        remember = actions_sync._remember

        def swap_then_remember(*args: Any) -> Any:
            if new.is_dir() and not (new / "private.txt").exists():
                new.rename(self.home / "New-moved-away")
                new.mkdir()
                (new / "private.txt").write_text("not for Tresorit", encoding="utf-8")
            return remember(*args)

        with mock.patch.object(actions_sync, "_remember", swap_then_remember):
            payload, code = self.rerun(asked, f"--path={new}")
        self.assert_failed(payload, code, "plugin.folderChanged")
        # The new folder never reached Tresorit; the old sync runs again.
        self.assertEqual(
            self.mutations(),
            [["sync", "--stop", "Documents"], ["sync", "--start", "Documents", "--path", str(self.old)]],
        )
        self.assertEqual(self.remembered(), {"Documents": str(self.old)})
        self.assertEqual(self.synced_path("Documents"), str(self.old))
        self.assert_old_files_kept()


class MoveRollback(MoveCase):
    def run_move(self, *options: str, **kwargs: Any) -> tuple[dict[str, Any], int]:
        return self.move("Documents", *options, "--confirmed", **kwargs)

    def test_start_failure_restores_previous_folder(self) -> None:
        new = self.folder("New")
        self.fake.fail(["sync", "--start", "Documents", "--path", str(new)], "CLICantSyncTresor")
        payload, code = self.run_move(f"--path={new}", f"--confirmed-path={new}")
        self.assert_failed(payload, code, "CLICantSyncTresor")
        self.assertEqual(
            self.mutations(),
            [
                ["sync", "--stop", "Documents"],
                ["sync", "--start", "Documents", "--path", str(new)],
                ["sync", "--start", "Documents", "--path", str(self.old)],
            ],
        )
        self.assertEqual(self.remembered(), {"Documents": str(self.old)})
        self.assertEqual(self.synced_path("Documents"), str(self.old))
        self.assertTrue(new.is_dir())  # a folder the user picked is never removed
        self.assert_old_files_kept()

    def test_start_failure_removes_created_default_folder(self) -> None:
        self.relocate_documents()
        default = self.root / "Documents"
        self.fake.fail(["sync", "--start", "Documents", "--path", str(default)], "CLIInvalidSyncPath")
        payload, code = self.run_move("--default", f"--confirmed-path={default}")
        self.assert_failed(payload, code, "CLIInvalidSyncPath")
        self.assertFalse(default.exists())
        self.assertEqual(self.synced_path("Documents"), str(self.old))

    def test_rollback_failure(self) -> None:
        new = self.folder("New")
        self.fake.fail("sync --start *", "CLICantSyncTresor")
        payload, code = self.run_move(f"--path={new}", f"--confirmed-path={new}")
        self.assert_failed(payload, code, "plugin.rollbackFailed")
        self.assertEqual(payload["error"]["messageKey"], "error.plugin.rollbackFailed")
        self.assertEqual(len(self.mutations()), 3)
        self.assertEqual(self.remembered(), {"Documents": str(self.old)})
        self.assertIsNone(self.synced_path("Documents"))
        self.assert_old_files_kept()

    def test_restoring_remembered_folder_fails(self) -> None:
        new = self.folder("New")
        self.fake.fail(["sync", "--start", "Documents", "--path", str(new)], "CLICantSyncTresor")
        real = actions_sync._remember
        calls: list[str | None] = []

        def remember(account: str, tresor_id: str, path: str | None) -> str | None:
            calls.append(path)
            if len(calls) > 1:
                raise PluginError(state.WRITE_FAILED, "disk full")
            return real(account, tresor_id, path)

        with mock.patch.object(actions_sync, "_remember", side_effect=remember):
            payload, code = self.run_move(f"--path={new}", f"--confirmed-path={new}")
        self.assert_failed(payload, code, "plugin.rollbackFailed")
        # No restart at the old folder: it would no longer match the remembered one.
        self.assertEqual(len(self.mutations()), 2)
        self.assertEqual(calls, [str(new), str(self.old)])

    def test_start_timeout_is_indeterminate_without_rollback(self) -> None:
        new = self.folder("New")
        self.fake.delay(["sync", "--start", "Documents", "--path", str(new)], 10)
        with mock.patch.object(cli, "MUTATION_TIMEOUT_SECONDS", 0.5), \
                mock.patch.object(cli, "KILL_GRACE_SECONDS", 0.5):
            payload, code = self.run_move(f"--path={new}", f"--confirmed-path={new}")
        self.assertEqual((payload["result"], code), ("indeterminate", 4), payload)
        self.assertEqual(payload["error"]["code"], "plugin.indeterminate")
        self.assertEqual(
            self.mutations(),
            [["sync", "--stop", "Documents"], ["sync", "--start", "Documents", "--path", str(new)]],
        )
        self.assertEqual(self.remembered(), {"Documents": str(new)})

    def test_stop_failure_changes_nothing(self) -> None:
        self.relocate_documents()
        default = self.root / "Documents"
        self.fake.fail("sync --stop *", "CLITresorNotSynced")
        payload, code = self.run_move("--default", f"--confirmed-path={default}")
        self.assert_failed(payload, code, "CLITresorNotSynced")
        self.assertEqual(self.mutations(), [["sync", "--stop", "Documents"]])
        self.assertEqual(self.remembered(), {"Documents": str(self.old)})
        self.assertFalse(default.exists())

    def test_stop_timeout_is_indeterminate(self) -> None:
        new = self.folder("New")
        self.fake.delay("sync --stop *", 10)
        with mock.patch.object(cli, "MUTATION_TIMEOUT_SECONDS", 0.5), \
                mock.patch.object(cli, "KILL_GRACE_SECONDS", 0.5):
            payload, code = self.run_move(f"--path={new}", f"--confirmed-path={new}")
        self.assertEqual((payload["result"], code), ("indeterminate", 4), payload)
        self.assertEqual(self.mutations(), [["sync", "--stop", "Documents"]])
        self.assertEqual(self.remembered(), {"Documents": str(self.old)})

    def test_state_write_failure_restarts_previous_folder(self) -> None:
        new = self.folder("New")
        with mock.patch.object(
            actions_sync, "_remember", side_effect=PluginError(state.WRITE_FAILED, "disk full")
        ):
            payload, code = self.run_move(f"--path={new}", f"--confirmed-path={new}")
        self.assert_failed(payload, code, "plugin.stateWriteFailed")
        self.assertEqual(
            self.mutations(),
            [["sync", "--stop", "Documents"], ["sync", "--start", "Documents", "--path", str(self.old)]],
        )
        self.assertEqual(self.synced_path("Documents"), str(self.old))
        self.assertEqual(self.remembered(), {"Documents": str(self.old)})

    def test_state_write_failure_and_restart_failure(self) -> None:
        new = self.folder("New")
        self.fake.fail("sync --start *", "CLICantSyncTresor")
        with mock.patch.object(
            actions_sync, "_remember", side_effect=PluginError(state.WRITE_FAILED, "disk full")
        ):
            payload, code = self.run_move(f"--path={new}", f"--confirmed-path={new}")
        self.assert_failed(payload, code, "plugin.rollbackFailed")


class Forget(SyncCase):
    def setUp(self) -> None:
        super().setUp()
        self.linked = self.folder("Linked", files=1)
        self.seed({"Shared Projects": str(self.linked), "Documents": self.moved["Documents"]})

    def forget(self, tresor_id: str, *options: str, key: str = KEY) -> tuple[dict[str, Any], int]:
        return self.helper("forget", f"--account-key={key}", *options, "--", tresor_id)

    def state_text(self) -> str:
        return (self.state_dir / state.STATE_NAME).read_text(encoding="utf-8")

    def test_confirmation_then_forget_only_the_remembered_path(self) -> None:
        before = self.state_text()
        payload, code = self.forget("Shared Projects")
        self.assertEqual((payload["result"], code), ("needs-confirmation", 3), payload)
        self.assertEqual(
            payload["confirmation"],
            {
                "kind": "forget-folder",
                "tresorId": "Shared Projects",
                "tresorName": "Shared Projects",
                "path": str(self.linked),
                "entryCount": 0,
                "folderId": "",
            },
        )
        self.assertEqual(self.state_text(), before)

        payload, code = self.forget("Shared Projects", "--confirmed", f"--confirmed-path={self.linked}")
        self.assertEqual((payload["result"], code), ("done", 0), payload)
        self.assertEqual(payload["data"], {"tresorId": "Shared Projects", "path": str(self.linked)})
        self.assertEqual(self.remembered(), {"Documents": self.moved["Documents"]})
        self.assertEqual(self.mutations(), [])  # the CLI is only read
        self.assertEqual(len(list(self.linked.iterdir())), 1)  # files stay

    def test_missing_folder_can_be_forgotten(self) -> None:
        gone = self.home / "Gone"
        self.seed({"Shared Projects": str(gone)})
        payload, code = self.forget("Shared Projects", "--confirmed", f"--confirmed-path={gone}")
        self.assertEqual(code, 0, payload)
        self.assertEqual(self.remembered(), {})

    def test_synced_tresor_is_refused(self) -> None:
        payload, code = self.forget("Documents", "--confirmed", f"--confirmed-path={self.moved['Documents']}")
        self.assert_failed(payload, code, "plugin.alreadySynced")
        self.assertIn("Documents", self.remembered())

    def test_nothing_remembered(self) -> None:
        self.seed({})
        payload, code = self.forget("Shared Projects")
        self.assert_failed(payload, code, "plugin.notRemembered")
        self.assertEqual(payload["error"]["messageKey"], "error.plugin.notRemembered")

    def test_account_changed(self) -> None:
        payload, code = self.forget(
            "Shared Projects", "--confirmed", f"--confirmed-path={self.linked}",
            key=state.account_key("other@example.com"),
        )
        self.assert_failed(payload, code, "plugin.accountChanged")
        self.assertIn("Shared Projects", self.remembered())

    def test_confirmed_without_path(self) -> None:
        payload, code = self.forget("Shared Projects", "--confirmed")
        self.assert_failed(payload, code, "plugin.folderChanged")
        self.assertIn("Shared Projects", self.remembered())

    def test_remembered_folder_changed_since_confirmation(self) -> None:
        payload, code = self.forget("Shared Projects", "--confirmed", f"--confirmed-path={self.home / 'Other'}")
        self.assert_failed(payload, code, "plugin.folderChanged")
        self.assertIn("Shared Projects", self.remembered())

    def test_dash_id(self) -> None:
        payload, code = self.forget("--stop", "--confirmed", "--confirmed-path=/x")
        self.assert_failed(payload, code, "plugin.tresorNameDash")
        self.assertEqual(self.fake.calls(), [])

    def test_ambiguous_id(self) -> None:
        with self.fake.edit() as data:
            data["tresors"].append({"name": "shared projects", "syncPath": None, "owner": ACCOUNT})
        payload, code = self.forget("Shared Projects", "--confirmed", f"--confirmed-path={self.linked}")
        self.assert_failed(payload, code, "plugin.tresorNotFound")
        self.assertIn("Shared Projects", self.remembered())

    @unittest.skipIf(os.geteuid() == 0, "root ignores file permissions")
    def test_state_write_failure(self) -> None:
        (self.state_dir / state.LOCK_NAME).touch(mode=0o600)
        os.chmod(self.state_dir, 0o500)
        self.addCleanup(os.chmod, self.state_dir, 0o700)
        payload, code = self.forget("Shared Projects", "--confirmed", f"--confirmed-path={self.linked}")
        self.assert_failed(payload, code, "plugin.stateWriteFailed")
        self.assertIn("Shared Projects", json.loads(self.state_text())["accounts"][KEY]["syncPaths"])


class Registered(unittest.TestCase):
    def test_listed(self) -> None:
        self.assertIn("sync-move", main.commands())
        self.assertIn("forget", main.commands())


if __name__ == "__main__":
    unittest.main()
