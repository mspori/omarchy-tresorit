"""Tresors Tresorit can't sync on this device (T63).

The real `tresorit-cli sync --start` refuses some tresors with
`CLICantSyncTresor` whatever the folder, and the `tresors` list gives no way
to tell them apart beforehand. `sync-enable` therefore marks such a tresor in
the state file after the first refusal, and the snapshot leaves it out until
the mark is no longer true or useful. Only a refusal of a fresh (empty or
just created) default folder counts: the same code also covers folder
problems. `unhide` is the way back by hand.
"""

from __future__ import annotations

import io
import json
import os
import stat
import tempfile
import time
import unittest
from contextlib import redirect_stdout
from pathlib import Path
from typing import Any
from unittest import mock

from tests.fake_cli.fake import FakeCli
from tests.helper.test_snapshot import schema_problems
from tests.helper.test_sync_enable_disable import KEY, SyncCase
from tresorit_helper import main, paths, state

ACCOUNT = "user@example.com"
TRESOR = "Shared Projects"
DAY = 24 * 3600
FOLDER_MESSAGE = "Tresorit can't sync this tresor to that folder. Choose a different folder."
HIDDEN_MESSAGE = "Tresorit can't sync this tresor on this device. It is hidden from the list."


class Store(unittest.TestCase):
    def setUp(self) -> None:
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        patcher = mock.patch.dict(os.environ, {"XDG_STATE_HOME": tmp.name})
        patcher.start()
        self.addCleanup(patcher.stop)

    def test_mark_is_saved_private_per_account(self) -> None:
        with state.StateStore() as store:
            store.mark_unsyncable(ACCOUNT, TRESOR, now=1_766_150_000)
            store.save()
        with state.StateStore(shared=True) as store:
            self.assertEqual(store.unsyncable(ACCOUNT, now=1_766_150_001), {TRESOR: 1_766_150_000})
            self.assertEqual(store.unsyncable("other@example.com"), {})
        self.assertEqual(stat.S_IMODE(state.state_file().stat().st_mode), 0o600)
        data = json.loads(state.state_file().read_text(encoding="utf-8"))
        self.assertEqual(data["accounts"][state.account_key(ACCOUNT)]["unsyncable"], {TRESOR: 1_766_150_000})

    def test_marks_expire_after_30_days(self) -> None:
        now = 1_766_150_000
        with state.StateStore() as store:
            store.mark_unsyncable(ACCOUNT, "Old", now=now - 31 * DAY)
            store.mark_unsyncable(ACCOUNT, "New", now=now - 29 * DAY)
            self.assertEqual(set(store.unsyncable(ACCOUNT, now=now)), {"New"})
            store.keep_unsyncable(ACCOUNT, lambda _: True, now=now)
            store.save()
        data = json.loads(state.state_file().read_text(encoding="utf-8"))
        self.assertEqual(set(data["accounts"][state.account_key(ACCOUNT)]["unsyncable"]), {"New"})

    def test_cap_keeps_the_newest(self) -> None:
        now = int(time.time())
        with state.StateStore() as store:
            for index in range(state.UNSYNCABLE_CAP + 5):
                store.mark_unsyncable(ACCOUNT, f"T{index}", now=now + index)
            marks = store.unsyncable(ACCOUNT, now=now)
        self.assertEqual(len(marks), state.UNSYNCABLE_CAP)
        self.assertNotIn("T0", marks)
        self.assertIn(f"T{state.UNSYNCABLE_CAP + 4}", marks)

    def test_clear_and_other_accounts(self) -> None:
        with state.StateStore() as store:
            store.mark_unsyncable(ACCOUNT, "A")
            store.mark_unsyncable(ACCOUNT, "B")
            store.mark_unsyncable("other@example.com", "C")
            store.clear_unsyncable(ACCOUNT, "A")
            self.assertEqual(set(store.unsyncable(ACCOUNT)), {"B"})
            store.keep_unsyncable_only_for(ACCOUNT)
            self.assertEqual(store.unsyncable("other@example.com"), {})
            self.assertEqual(set(store.unsyncable(ACCOUNT)), {"B"})

    def test_junk_is_dropped_on_read(self) -> None:
        state.state_dir().mkdir(parents=True)
        raw = {"version": 3, "accounts": {state.account_key(ACCOUNT): {
            "unsyncable": {"Good": int(time.time()), "": 5, "Bool": True, "Str": "x", "Neg": -1},
        }}}
        state.state_file().write_text(json.dumps(raw), encoding="utf-8")
        with state.StateStore(shared=True) as store:
            self.assertEqual(set(store.unsyncable(ACCOUNT)), {"Good"})

    def test_future_marks_are_dropped(self) -> None:
        now = int(time.time())
        state.state_dir().mkdir(parents=True)
        raw = {"version": 3, "accounts": {state.account_key(ACCOUNT): {
            "unsyncable": {"Soon": now + 60, "Far": now + 10 * 365 * DAY},
        }}}
        state.state_file().write_text(json.dumps(raw), encoding="utf-8")
        with state.StateStore() as store:
            self.assertEqual(set(store.unsyncable(ACCOUNT, now=now)), {"Soon"})
            store.keep_unsyncable(ACCOUNT, lambda _: True, now=now)
            store.save()
        data = json.loads(state.state_file().read_text(encoding="utf-8"))
        self.assertEqual(set(data["accounts"][state.account_key(ACCOUNT)]["unsyncable"]), {"Soon"})

    def test_bad_id_is_refused(self) -> None:
        with state.StateStore() as store, self.assertRaises(ValueError):
            store.mark_unsyncable(ACCOUNT, "")


class Unsyncable(SyncCase):
    """End to end: the fake CLI refuses one tresor like the real one does."""

    def setUp(self) -> None:
        super().setUp()
        self.fake.cant_sync(TRESOR)

    def status(self) -> dict[str, Any]:
        system = tuple(entry for entry in paths.SYSTEM_DIRS if entry != "/tmp")
        environ = {key: self.fake.env[key] for key in ("HOME", "XDG_STATE_HOME")}
        out = io.StringIO()
        with mock.patch.object(paths, "SYSTEM_DIRS", system), \
                mock.patch.dict(os.environ, environ), redirect_stdout(out):
            main.main(["status"], env=self.fake.env)
        payload = json.loads(out.getvalue())
        self.assertEqual(schema_problems(payload), [])
        return payload

    def marks(self, account: str = ACCOUNT) -> dict[str, int]:
        file = self.state_dir / state.STATE_NAME
        if not file.exists():
            return {}
        data = json.loads(file.read_text(encoding="utf-8"))
        return data["accounts"].get(state.account_key(account), {}).get("unsyncable", {})

    def age_marks(self, seconds: int) -> None:
        file = self.state_dir / state.STATE_NAME
        data = json.loads(file.read_text(encoding="utf-8"))
        bucket = data["accounts"][KEY]
        bucket["unsyncable"] = {key: ts - seconds for key, ts in bucket["unsyncable"].items()}
        file.write_text(json.dumps(data), encoding="utf-8")

    def refuse(self) -> dict[str, Any]:
        payload, code = self.enable(TRESOR)
        self.assert_failed(payload, code, "plugin.tresorHidden")
        return payload

    @staticmethod
    def ids(payload: dict[str, Any]) -> list[str]:
        return [row["id"] for row in payload["tresors"]]

    # sync-enable: when a refusal hides the tresor

    def test_refusal_of_fresh_default_folder_hides_and_leaves_nothing_behind(self) -> None:
        payload = self.refuse()
        self.assertEqual(payload["error"]["messageKey"], "error.plugin.tresorHidden")
        self.assertEqual(payload["error"]["message"], HIDDEN_MESSAGE)
        self.assertTrue(payload["error"]["detail"].startswith("CLICantSyncTresor"))
        self.assertNotIn(TRESOR, self.remembered())
        self.assertFalse((self.root / TRESOR).exists(), "the default folder it created is gone")
        self.assertIn(TRESOR, self.marks())
        self.assertIsNone(self.synced_path(TRESOR))

    def test_refusal_of_existing_empty_default_folder_hides_and_keeps_it(self) -> None:
        folder = self.folder("Tresorit", TRESOR)  # empty, not created by this call
        self.refuse()
        self.assertTrue(folder.is_dir(), "rmdir only touches what this call created")
        self.assertIn(TRESOR, self.marks())

    def test_stale_remembered_folder_falls_back_to_default_and_hides(self) -> None:
        self.seed({TRESOR: str(self.home / "Gone")})  # no longer exists: not used
        self.refuse()
        self.assertNotIn(TRESOR, self.remembered())
        self.assertIn(TRESOR, self.marks())

    # sync-enable: when a refusal is about the folder

    def assert_plain(self, payload: dict[str, Any], code: int) -> None:
        self.assert_failed(payload, code, "CLICantSyncTresor")
        self.assertEqual(payload["error"]["messageKey"], "error.cli.cantSyncTresor")
        self.assertEqual(payload["error"]["message"], FOLDER_MESSAGE)
        self.assertEqual(self.marks(), {})

    def test_picked_folder_refusal_is_plain_and_restores_remembered(self) -> None:
        old = self.folder("Old")
        self.seed({TRESOR: str(self.home / "Gone"), "Other": str(old)})
        custom = self.folder("Picked")
        payload, code = self.enable(TRESOR, f"--path={custom}")
        self.assert_plain(payload, code)
        self.assertTrue(custom.is_dir(), "a folder the user picked is never removed")
        self.assertEqual(self.remembered()[TRESOR], str(self.home / "Gone"), "restored exactly")
        self.assertIn(TRESOR, self.ids(self.status()))

    def test_remembered_folder_refusal_is_plain_and_keeps_it(self) -> None:
        old = self.folder("Old")
        self.seed({TRESOR: str(old)})
        payload, code = self.enable(TRESOR)
        self.assert_plain(payload, code)
        self.assertEqual(self.remembered(), {TRESOR: str(old)})
        self.assertTrue(old.is_dir())

    def test_non_empty_default_folder_refusal_is_plain(self) -> None:
        folder = self.folder("Tresorit", TRESOR, files=2)
        payload, code = self.enable(TRESOR, "--confirmed", f"--confirmed-path={folder}")
        self.assert_plain(payload, code)
        self.assertEqual(len(list(folder.iterdir())), 2)
        self.assertNotIn(TRESOR, self.remembered())

    def test_state_failure_is_plain_and_keeps_remembered(self) -> None:
        stale = str(self.home / "Gone")
        self.seed({TRESOR: stale})
        with mock.patch.object(state.StateStore, "mark_unsyncable", side_effect=ValueError("no")):
            payload, code = self.enable(TRESOR)
        self.assert_plain(payload, code)
        self.assertEqual(self.remembered(), {TRESOR: stale}, "not dropped either")
        self.assertFalse((self.root / TRESOR).exists())

    def test_other_cli_errors_do_not_mark(self) -> None:
        self.fake.cant_sync(TRESOR, refused=False)
        self.fake.fail("sync --start *", "CLIInvalidSyncPath")
        payload, code = self.enable(TRESOR)
        self.assert_failed(payload, code, "CLIInvalidSyncPath")
        self.assertEqual(self.marks(), {})

    # snapshot

    def test_snapshot_hides_the_refused_tresor(self) -> None:
        before = self.status()
        self.assertIn(TRESOR, self.ids(before))
        self.assertEqual((before["hiddenCount"], before["hiddenTresorIds"]), (0, []))
        self.refuse()
        after = self.status()
        self.assertEqual(self.ids(after), ["Documents", "Photos"])
        self.assertEqual(after["totals"]["tresorCount"], 2)
        self.assertEqual((after["hiddenCount"], after["hiddenTresorIds"]), (1, [TRESOR]))
        self.assertTrue(after["ok"])

    def test_offered_again_after_30_days(self) -> None:
        self.refuse()
        self.age_marks(29 * DAY)
        self.assertNotIn(TRESOR, self.ids(self.status()))
        self.age_marks(2 * DAY)
        payload = self.status()
        self.assertIn(TRESOR, self.ids(payload))
        self.assertEqual(payload["hiddenCount"], 0)
        self.assertEqual(self.marks(), {})

    def test_successful_enable_clears_the_mark(self) -> None:
        self.refuse()
        self.fake.cant_sync(TRESOR, refused=False)  # say, a Tresorit update lifted the limit
        payload, code = self.enable(TRESOR)
        self.assertEqual((payload["result"], code), ("done", 0), payload)
        self.assertEqual(self.marks(), {})
        self.assertIn(TRESOR, self.ids(self.status()))

    def test_synced_elsewhere_clears_the_mark(self) -> None:
        self.refuse()
        folder = self.folder("Elsewhere")
        with self.fake.edit() as data:
            for row in data["tresors"]:
                if row["name"] == TRESOR:
                    row["syncPath"] = str(folder)
        payload = self.status()
        self.assertTrue(self.row_of(payload)["synced"])
        self.assertEqual(self.marks(), {})

    def row_of(self, payload: dict[str, Any]) -> dict[str, Any]:
        return [row for row in payload["tresors"] if row["id"] == TRESOR][0]

    def test_gone_from_a_complete_list_clears_the_mark(self) -> None:
        self.refuse()
        with self.fake.edit() as data:
            data["tresors"] = [row for row in data["tresors"] if row["name"] != TRESOR]
        self.status()
        self.assertEqual(self.marks(), {})

    def test_empty_failed_or_partial_list_keeps_the_mark(self) -> None:
        self.refuse()
        self.fake.respond(["tresors"], "")
        self.fake.respond(["transfers"], "")
        self.status()
        self.assertIn(TRESOR, self.marks())
        self.fake.fail(["tresors"], "CLIDaemonNotRunning")
        self.assertFalse(self.status()["snapshotValid"])
        self.assertIn(TRESOR, self.marks())
        self.fake.respond(["tresors"], "Documents\t/home/u/Tresorit/Documents\tuser@example.com\nbroken\n")
        self.status()
        self.assertIn(TRESOR, self.marks())

    def test_young_daemon_still_loading_keeps_the_mark(self) -> None:
        self.refuse()
        self.status()  # the cache holds all three tresors
        self.fake.update(daemonStartedAt=time.time(), tresorsLoaded=1)
        payload = self.status()
        self.assertTrue(payload["tresorsLoading"])
        self.assertIn(TRESOR, self.marks())

    def test_ids_compare_casefolded(self) -> None:
        self.state_dir.mkdir(parents=True, exist_ok=True)
        data = {"version": 3, "accounts": {KEY: {"unsyncable": {TRESOR.upper(): int(time.time())}}}}
        (self.state_dir / state.STATE_NAME).write_text(json.dumps(data), encoding="utf-8")
        payload = self.status()
        self.assertNotIn(TRESOR, self.ids(payload))
        self.assertEqual(payload["hiddenTresorIds"], [TRESOR])
        self.assertIn(TRESOR.upper(), self.marks(), "a listed tresor keeps its mark")

    # unhide

    def unhide(self, *argv: str) -> tuple[dict[str, Any], int]:
        return self.helper("unhide", *argv)

    def test_unhide_all(self) -> None:
        self.refuse()
        with self.fake.edit() as data:
            data["tresors"].append({"name": "Root Tresor", "syncPath": None, "owner": ACCOUNT, "cantSync": True})
        payload, code = self.enable("Root Tresor")
        self.assert_failed(payload, code, "plugin.tresorHidden")
        self.assertEqual(self.status()["hiddenCount"], 2)
        payload, code = self.unhide(f"--account-key={KEY}")
        self.assertEqual((payload["result"], code), ("done", 0), payload)
        self.assertEqual(payload["data"], {"count": 2, "tresorIds": ["Root Tresor", TRESOR]})
        self.assertEqual(self.marks(), {})
        after = self.status()
        self.assertEqual(after["hiddenCount"], 0)
        self.assertIn(TRESOR, self.ids(after))

    def test_unhide_one_id_casefolded(self) -> None:
        self.refuse()
        # A second mark, same account.
        environ = {"XDG_STATE_HOME": self.fake.env["XDG_STATE_HOME"]}
        with mock.patch.dict(os.environ, environ), state.StateStore() as store:
            store.mark_unsyncable(ACCOUNT, "Photos2")
            store.save()
        payload, code = self.unhide("--", TRESOR.lower())
        self.assertEqual((payload["result"], code), ("done", 0), payload)
        self.assertEqual(payload["data"], {"count": 1, "tresorIds": [TRESOR]})
        self.assertEqual(set(self.marks()), {"Photos2"})
        payload, _ = self.unhide("--", "Nope")
        self.assertEqual(payload["data"], {"count": 0, "tresorIds": []})

    def test_unhide_needs_the_same_signed_in_account(self) -> None:
        self.refuse()
        payload, code = self.unhide("--account-key=" + state.account_key("other@example.com"))
        self.assert_failed(payload, code, "plugin.accountChanged")
        self.fake.update(account=None)
        payload, code = self.unhide()
        self.assert_failed(payload, code, "plugin.signedOut")
        self.assertIn(TRESOR, self.marks())
        self.assertEqual(self.mutations(), [["sync", "--start", TRESOR, "--path", str(self.root / TRESOR)]])

    def test_another_account_signing_in_clears_the_mark(self) -> None:
        self.refuse()
        self.fake.update(account="other@example.com")
        payload = self.status()
        self.assertIn(TRESOR, self.ids(payload))  # the other account's own list
        self.assertEqual(self.marks(ACCOUNT), {})


if __name__ == "__main__":
    unittest.main()
