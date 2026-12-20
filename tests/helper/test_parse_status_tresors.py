"""Tests for tresorit_helper.parse (status and tresors porcelain parsers)."""

from __future__ import annotations

import unittest
from pathlib import Path

from tresorit_helper.parse import (
    ParseError,
    ParseWarning,
    StatusInfo,
    TresorRow,
    parse_status,
    parse_tresors,
)

FIXTURES = Path(__file__).resolve().parents[1] / "fixtures" / "cli"


def fixture(scenario: str, slug: str) -> tuple[str, int]:
    folder = FIXTURES / scenario
    return (folder / f"{slug}.stdout").read_text(), int((folder / f"{slug}.exit").read_text())


def scenarios_with(slug: str) -> list[str]:
    return sorted(p.parent.name for p in FIXTURES.glob(f"*/{slug}.stdout"))


def row(name: str, path: str = "-", owner: str = "user@example.com") -> str:
    return f"{name}\t{path}\t{owner}"


class StatusFixtureTests(unittest.TestCase):
    def test_every_scenario_parses(self) -> None:
        scenarios = scenarios_with("status")
        self.assertGreaterEqual(len(scenarios), 10)
        for scenario in scenarios:
            with self.subTest(scenario=scenario):
                text, code = fixture(scenario, "status")
                self.assertEqual(code, 0)
                self.assertIsInstance(parse_status(text), StatusInfo)

    def test_running_signed_in(self) -> None:
        info = parse_status(fixture("live", "status")[0])
        self.assertEqual(
            info,
            StatusInfo(
                running=True,
                daemon_state="running",
                account="user@example.com",
                authenticated=True,
                restriction="Normal",
                drive_mount_path="",
            ),
        )

    def test_stopped(self) -> None:
        info = parse_status(fixture("stopped", "status")[0])
        self.assertFalse(info.running)
        # The real CLI's word while paused (T50); the snapshot tells paused
        # from hung by the process list (daemon_process.refine_status).
        self.assertEqual(info.daemon_state, "unreachable")
        self.assertFalse(info.authenticated)
        self.assertEqual((info.account, info.restriction, info.drive_mount_path), ("", "", ""))

    def test_signed_out(self) -> None:
        info = parse_status(fixture("signed-out", "status")[0])
        self.assertTrue(info.running)
        self.assertFalse(info.authenticated)
        self.assertEqual(info.account, "")
        self.assertEqual(info.restriction, "")

    def test_restricted(self) -> None:
        info = parse_status(fixture("restricted", "status")[0])
        self.assertTrue(info.authenticated)
        self.assertEqual(info.restriction, "Restricted")

    def test_drive_mounted(self) -> None:
        info = parse_status(fixture("drive-mounted", "status")[0])
        self.assertEqual(info.drive_mount_path, "/home/u/TresoritDrive")


class StatusTextTests(unittest.TestCase):
    BASE = "Tresorit daemon:\trunning\nLogged in as:\tuser@example.com\n"

    def test_all_daemon_states(self) -> None:
        for state in ("running", "stopped", "not running", "unreachable"):
            with self.subTest(state=state):
                info = parse_status(f"Tresorit daemon:\t{state}\nLogged in as:\t-\n")
                self.assertEqual(info.daemon_state, state)
                self.assertEqual(info.running, state == "running")

    def test_unknown_daemon_state_raises(self) -> None:
        with self.assertRaises(ParseError):
            parse_status("Tresorit daemon:\tsleeping\nLogged in as:\t-\n")

    def test_missing_daemon_raises(self) -> None:
        for text in ("", "Logged in as:\tuser@example.com\n", "garbage\n"):
            with self.subTest(text=text), self.assertRaises(ParseError):
                parse_status(text)

    def test_running_without_account_raises(self) -> None:
        with self.assertRaises(ParseError):
            parse_status("Tresorit daemon:\trunning\n")

    def test_stopped_without_account_is_signed_out(self) -> None:
        info = parse_status("Tresorit daemon:\tstopped\n")
        self.assertFalse(info.running)
        self.assertFalse(info.authenticated)

    def test_parse_error_is_value_error(self) -> None:
        self.assertTrue(issubclass(ParseError, ValueError))

    def test_labels_case_insensitive_and_colon_optional(self) -> None:
        info = parse_status(
            "TRESORIT DAEMON\tRunning\nlogged in as:\tuser@example.com\n"
            "Drive Mount Path:\t/home/u/TresoritDrive\nRESTRICTION STATE:\tNormal\n"
        )
        self.assertTrue(info.running)
        self.assertEqual(info.daemon_state, "running")
        self.assertEqual(info.account, "user@example.com")
        self.assertEqual(info.drive_mount_path, "/home/u/TresoritDrive")
        self.assertEqual(info.restriction, "Normal")

    def test_unknown_and_malformed_lines_ignored(self) -> None:
        info = parse_status(
            "Domain name:\texample\nno tab here\n\n" + self.BASE + "Something new:\tx\ty\n"
        )
        self.assertTrue(info.authenticated)
        self.assertEqual(info.restriction, "")

    def test_values_stripped_and_dash_empty(self) -> None:
        info = parse_status(
            "  Tresorit daemon:  \t  running  \nLogged in as:\t user@example.com \r\n"
            "Drive mount path:\t - \n"
        )
        self.assertEqual(info.account, "user@example.com")
        self.assertEqual(info.drive_mount_path, "")

    def test_first_label_wins(self) -> None:
        info = parse_status(self.BASE + "Logged in as:\tother@example.com\n")
        self.assertEqual(info.account, "user@example.com")


class TresorsFixtureTests(unittest.TestCase):
    def test_every_successful_scenario_parses_cleanly(self) -> None:
        scenarios = [s for s in scenarios_with("tresors") if fixture(s, "tresors")[1] == 0]
        self.assertIn("live", scenarios)
        for scenario in scenarios:
            with self.subTest(scenario=scenario):
                text, _ = fixture(scenario, "tresors")
                warnings: list[ParseWarning] = []
                rows = parse_tresors(text, warnings)
                self.assertEqual(warnings, [])
                self.assertEqual(len(rows), len([l for l in text.splitlines() if l.strip()]))
                for tresor in rows:
                    self.assertEqual(tresor.synced, bool(tresor.sync_path))
                    self.assertNotEqual(tresor.sync_path, "-")
                    self.assertNotEqual(tresor.owner, "-")

    def test_error_outputs_only_warn(self) -> None:
        for scenario in ("stopped", "signed-out"):
            with self.subTest(scenario=scenario):
                text, code = fixture(scenario, "tresors")
                self.assertEqual(code, 1)
                warnings: list[ParseWarning] = []
                self.assertEqual(parse_tresors(text, warnings), [])
                self.assertEqual(len(warnings), 3)

    def test_drive_mounted_rows(self) -> None:
        rows = parse_tresors(fixture("drive-mounted", "tresors")[0])
        self.assertEqual(
            rows[0],
            TresorRow(
                id="Documents",
                name="Documents",
                raw_name="Documents",
                sync_path="/home/u/Tresorit/Documents",
                owner="user@example.com",
                synced=True,
            ),
        )
        shared = rows[2]
        self.assertEqual((shared.name, shared.id), ("Shared Projects", "Shared Projects"))
        self.assertFalse(shared.synced)
        self.assertEqual(shared.sync_path, "")
        self.assertEqual(shared.owner, "owner1@example.com")

    def test_duplicates(self) -> None:
        rows = {r.raw_name: r for r in parse_tresors(fixture("duplicates", "tresors")[0])}
        first, second = rows["Projects (id1)"], rows["Projects (id2)"]
        self.assertEqual((first.name, first.id), ("Projects", "id1"))
        self.assertEqual((second.name, second.id), ("Projects", "id2"))
        self.assertTrue(first.synced)
        self.assertEqual(first.sync_path, "/home/u/Tresorit/Projects (id1)")
        self.assertFalse(second.synced)
        notes = rows["Notes (draft)"]
        self.assertEqual((notes.name, notes.id), ("Notes (draft)", "Notes (draft)"))
        self.assertEqual(rows["Documents"].id, "Documents")

    def test_markup_names_verbatim(self) -> None:
        text = fixture("markup-names", "tresors")[0]
        rows = parse_tresors(text)
        expected = [line.split("\t")[0] for line in text.splitlines()]
        self.assertEqual([r.name for r in rows], expected)
        self.assertEqual([r.id for r in rows], expected)
        self.assertIn('Tom & Jerry\'s "Files"', expected)
        self.assertEqual(rows[0].sync_path, "/home/u/Tresorit/<img src=x>")

    def test_many_tresors(self) -> None:
        rows = parse_tresors(fixture("many-tresors", "tresors")[0])
        self.assertEqual(len(rows), 40)
        self.assertEqual(sum(r.synced for r in rows), 10)


class DisambiguationTests(unittest.TestCase):
    def parse(self, *names: str) -> list[tuple[str, str]]:
        return [(r.name, r.id) for r in parse_tresors("\n".join(row(n) for n in names))]

    def test_single_suffixed_name_is_kept(self) -> None:
        self.assertEqual(self.parse("Notes (draft)"), [("Notes (draft)", "Notes (draft)")])

    def test_shared_base_with_distinct_suffixes_is_disambiguated(self) -> None:
        self.assertEqual(
            self.parse("Foo (1)", "Foo (2)", "Foo (3)"),
            [("Foo", "1"), ("Foo", "2"), ("Foo", "3")],
        )

    def test_regression_genuine_names_with_plain_base(self) -> None:
        # v1 read these as two copies of "Foo"; the plain "Foo" row proves the
        # suffixes are part of the names (the CLI would have suffixed it too).
        self.assertEqual(
            self.parse("Foo", "Foo (a)", "Foo (b)"),
            [("Foo", "Foo"), ("Foo (a)", "Foo (a)"), ("Foo (b)", "Foo (b)")],
        )

    def test_regression_same_suffix_twice_is_not_disambiguated(self) -> None:
        self.assertEqual(
            self.parse("Foo (a)", "Foo (a)"),
            [("Foo (a)", "Foo (a)"), ("Foo (a)", "Foo (a)")],
        )

    def test_documented_ambiguity_pair_without_base(self) -> None:
        # Indistinguishable from two tresors named "Foo" (see parse_tresors docstring).
        self.assertEqual(self.parse("Foo (a)", "Foo (b)"), [("Foo", "a"), ("Foo", "b")])

    def test_different_bases_are_independent(self) -> None:
        self.assertEqual(
            self.parse("Foo (a)", "Bar (a)"),
            [("Foo (a)", "Foo (a)"), ("Bar (a)", "Bar (a)")],
        )

    def test_nested_suffix_uses_last_parentheses(self) -> None:
        self.assertEqual(
            self.parse("Notes (draft) (x1)", "Notes (draft) (x2)", "Notes (draft)"),
            [("Notes (draft) (x1)", "Notes (draft) (x1)"),
             ("Notes (draft) (x2)", "Notes (draft) (x2)"),
             ("Notes (draft)", "Notes (draft)")],
        )
        self.assertEqual(
            self.parse("Notes (draft) (x1)", "Notes (draft) (x2)"),
            [("Notes (draft)", "x1"), ("Notes (draft)", "x2")],
        )

    def test_suffix_needs_space_and_no_inner_parentheses(self) -> None:
        self.assertEqual(
            self.parse("Foo(a)", "Foo(b)", "Foo ((a))", "Foo ((b))"),
            [("Foo(a)", "Foo(a)"), ("Foo(b)", "Foo(b)"),
             ("Foo ((a))", "Foo ((a))"), ("Foo ((b))", "Foo ((b))")],
        )

    def test_malformed_rows_do_not_count_towards_duplicates(self) -> None:
        text = row("Foo (a)") + "\nFoo (b)\tonly two\n"
        self.assertEqual([(r.name, r.id) for r in parse_tresors(text)], [("Foo (a)", "Foo (a)")])


class ReviewR1Tests(unittest.TestCase):
    """Fixes from the T12 review (r1)."""

    def parse(self, *names: str) -> list[tuple[str, str]]:
        return [(r.name, r.id) for r in parse_tresors("\n".join(row(n) for n in names))]

    # 1. A guessed suffix must never target another tresor, and ids are unique.
    def test_suffix_naming_another_tresor_falls_back(self) -> None:
        self.assertEqual(
            self.parse("Clients (Acme)", "Clients (Globex)", "Acme"),
            [("Clients (Acme)", "Clients (Acme)"),
             ("Clients (Globex)", "Clients (Globex)"),
             ("Acme", "Acme")],
        )

    def test_suffix_naming_another_tresor_compares_casefolded(self) -> None:
        self.assertEqual(
            self.parse("Clients (Acme)", "Clients (Globex)", "ACME"),
            [("Clients (Acme)", "Clients (Acme)"),
             ("Clients (Globex)", "Clients (Globex)"),
             ("ACME", "ACME")],
        )

    def test_ids_colliding_across_bases_fall_back(self) -> None:
        rows = self.parse("A (x)", "A (y)", "B (x)", "B (z)")
        self.assertEqual(
            rows, [("A (x)", "A (x)"), ("A (y)", "A (y)"), ("B (x)", "B (x)"), ("B (z)", "B (z)")]
        )
        self.assertEqual(len({identifier for _, identifier in rows}), 4)

    def test_only_the_clashing_group_falls_back(self) -> None:
        self.assertEqual(
            self.parse("A (x)", "A (y)", "B (x)", "B (z)", "C (1)", "C (2)"),
            [("A (x)", "A (x)"), ("A (y)", "A (y)"), ("B (x)", "B (x)"),
             ("B (z)", "B (z)"), ("C", "1"), ("C", "2")],
        )

    def test_suffix_equal_to_another_groups_base_falls_back(self) -> None:
        # r2: "X (Acme)" must not get id "Acme" while two tresors show as "Acme".
        self.assertEqual(
            self.parse("X (Acme)", "X (B)", "Acme (1)", "Acme (2)"),
            [("X (Acme)", "X (Acme)"), ("X (B)", "X (B)"), ("Acme", "1"), ("Acme", "2")],
        )
        self.assertEqual(
            self.parse("X (acme)", "X (B)", "ACME (1)", "ACME (2)"),
            [("X (acme)", "X (acme)"), ("X (B)", "X (B)"), ("ACME", "1"), ("ACME", "2")],
        )

    def test_suffix_equal_to_a_single_rows_base_is_still_an_id(self) -> None:
        # "Acme (Corp)" alone keeps its raw name, so nothing displays as "Acme".
        self.assertEqual(
            self.parse("X (Acme)", "X (B)", "Acme (Corp)"),
            [("X", "Acme"), ("X", "B"), ("Acme (Corp)", "Acme (Corp)")],
        )

    def test_casefold_equal_raw_names_give_casefold_equal_ids(self) -> None:
        ids = [identifier for _, identifier in self.parse("Docs", "DOCS")]
        self.assertEqual(ids, ["Docs", "DOCS"])
        self.assertEqual(ids[0].casefold(), ids[1].casefold())

    def test_suffixes_differing_only_in_case_fall_back(self) -> None:
        self.assertEqual(
            self.parse("Foo (a)", "Foo (A)"), [("Foo (a)", "Foo (a)"), ("Foo (A)", "Foo (A)")]
        )

    def test_base_name_compared_casefolded(self) -> None:
        self.assertEqual(
            self.parse("foo", "Foo (a)", "Foo (b)"),
            [("foo", "foo"), ("Foo (a)", "Foo (a)"), ("Foo (b)", "Foo (b)")],
        )

    def test_ids_unique_in_every_fixture(self) -> None:
        for scenario in scenarios_with("tresors"):
            with self.subTest(scenario=scenario):
                ids = [r.id.casefold() for r in parse_tresors(fixture(scenario, "tresors")[0])]
                self.assertEqual(len(ids), len(set(ids)))

    # 2. Only "\n" separates lines.
    def test_unicode_line_separators_stay_inside_a_name(self) -> None:
        for separator in ("\r", "\x0b", "\x0c", "\x1c", "\x1d", "\x1e", "\x85", "\u2028", "\u2029"):
            with self.subTest(separator=repr(separator)):
                name = f"Foo{separator}Bar"
                warnings: list[ParseWarning] = []
                rows = parse_tresors(f"{name}\t/home/u/Tresorit/Foo\towner1@example.com\n", warnings)
                self.assertEqual(warnings, [])
                self.assertEqual([r.raw_name for r in rows], [name])
                self.assertEqual(rows[0].sync_path, "/home/u/Tresorit/Foo")

    def test_crlf_still_supported(self) -> None:
        rows = parse_tresors(row("A", "/home/u/A") + "\r\n" + row("B") + "\r\n")
        self.assertEqual([(r.raw_name, r.owner) for r in rows],
                         [("A", "user@example.com"), ("B", "user@example.com")])

    def test_status_separator_inside_value_does_not_add_a_label(self) -> None:
        info = parse_status(
            "Tresorit daemon:\trunning\nLogged in as:\tuser@example.com"
            "\u2028Restriction state:\tRestricted\n"
        )
        self.assertEqual(info.restriction, "")
        self.assertEqual(info.account, "user@example.com\u2028Restriction state:\tRestricted")

    # 3. The suffix can't be blank or padded.
    def test_blank_or_padded_suffix_is_not_an_id(self) -> None:
        for names in (("Foo ( )", "Foo (  )"), ("Foo ( a)", "Foo ( b)"), ("Foo (a )", "Foo (b )")):
            with self.subTest(names=names):
                self.assertEqual(self.parse(*names), [(n, n) for n in names])

    def test_inner_whitespace_in_suffix_is_allowed(self) -> None:
        self.assertEqual(self.parse("Foo (a b)", "Foo (c d)"), [("Foo", "a b"), ("Foo", "c d")])

    # 4. Shared types.
    def test_parse_error_codes(self) -> None:
        cases = {
            "": "missing-daemon-state",
            "Tresorit daemon:\tstarting\n": "unknown-daemon-state",
            "Tresorit daemon:\trunning\n": "missing-account",
        }
        for text, code in cases.items():
            with self.subTest(code=code):
                with self.assertRaises(ParseError) as caught:
                    parse_status(text)
                self.assertEqual(caught.exception.code, code)
                self.assertNotIn("starting", str(caught.exception))

    def test_code_constants_are_exported(self) -> None:
        from tresorit_helper import parse

        expected = {
            "ERROR_MISSING_ACCOUNT": "missing-account",
            "ERROR_MISSING_DAEMON_STATE": "missing-daemon-state",
            "ERROR_UNKNOWN_DAEMON_STATE": "unknown-daemon-state",
            "WARNING_COLUMN_COUNT": "column-count",
            "WARNING_EMPTY_NAME": "empty-name",
        }
        for name, value in expected.items():
            with self.subTest(name=name):
                self.assertIn(name, parse.__all__)
                self.assertEqual(getattr(parse, name), value)
        for name in parse.__all__:
            self.assertTrue(hasattr(parse, name), name)

    def test_parse_error_code_defaults_to_empty(self) -> None:
        error = ParseError("message")
        self.assertEqual((str(error), error.code), ("message", ""))
        self.assertEqual(ParseError("m", "c").code, "c")

    def test_warning_reasons_are_codes_without_content(self) -> None:
        warnings: list[ParseWarning] = []
        parse_tresors("secret-name\nother\tsecret\n\t/home/u/x\towner\n", warnings)
        self.assertEqual({w.reason for w in warnings}, {"column-count", "empty-name"})
        for warning in warnings:
            self.assertNotIn("secret", repr(warning))
            self.assertNotIn("/home/u", repr(warning))

    # 5. Unknown daemon states still raise (decision recorded in the r1 report).
    def test_future_daemon_state_raises(self) -> None:
        with self.assertRaises(ParseError):
            parse_status("Tresorit daemon:\tstarting\nLogged in as:\tuser@example.com\n")


class TresorsTextTests(unittest.TestCase):
    def test_malformed_lines_warn_and_are_skipped(self) -> None:
        text = "\n".join(
            [
                row("Documents", "/home/u/Tresorit/Documents"),
                "no tabs at all",
                "two\tcolumns",
                "four\tcolumns\there\textra",
                "",
                "   ",
                "\t/home/u/x\tuser@example.com",
                row("Photos"),
            ]
        )
        warnings: list[ParseWarning] = []
        rows = parse_tresors(text, warnings)
        self.assertEqual([r.name for r in rows], ["Documents", "Photos"])
        self.assertEqual(
            warnings,
            [
                ParseWarning(2, "column-count"),
                ParseWarning(3, "column-count"),
                ParseWarning(4, "column-count"),
                ParseWarning(7, "empty-name"),
            ],
        )

    def test_all_malformed(self) -> None:
        warnings: list[ParseWarning] = []
        self.assertEqual(parse_tresors("a\nb\tc\n", warnings), [])
        self.assertEqual(len(warnings), 2)

    def test_warnings_optional(self) -> None:
        self.assertEqual(parse_tresors("garbage\n"), [])

    def test_empty_output(self) -> None:
        warnings: list[ParseWarning] = []
        self.assertEqual(parse_tresors("", warnings), [])
        self.assertEqual(warnings, [])

    def test_values_stripped_internal_whitespace_kept(self) -> None:
        rows = parse_tresors("  My   Files  \t /home/u/My   Files \t - \r\n")
        self.assertEqual(rows[0].name, "My   Files")
        self.assertEqual(rows[0].raw_name, "My   Files")
        self.assertEqual(rows[0].sync_path, "/home/u/My   Files")
        self.assertEqual(rows[0].owner, "")

    def test_dash_and_empty_path_not_synced(self) -> None:
        rows = parse_tresors(row("A", "-") + "\n" + row("B", " ") + "\n")
        self.assertEqual([(r.synced, r.sync_path) for r in rows], [(False, ""), (False, "")])


if __name__ == "__main__":
    unittest.main()
