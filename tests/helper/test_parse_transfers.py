"""Tests for tresorit_helper.transfers (porcelain transfers parsers)."""

from __future__ import annotations

import unittest
from pathlib import Path

from tresorit_helper.parse import ParseError, ParseWarning
from tresorit_helper.transfers import (
    ERROR_CLI_ERROR,
    WARNING_COLUMN_COUNT,
    WARNING_DUPLICATE_NAME,
    WARNING_EMPTY_NAME,
    WARNING_INVALID_COUNT,
    WARNING_INVALID_PROGRESS,
    WARNING_PROGRESS_OUT_OF_RANGE,
    FileTransfer,
    TransferInfo,
    parse_file_transfers,
    parse_progress,
    parse_transfers,
)

FIXTURES = Path(__file__).resolve().parents[1] / "fixtures" / "cli"


def fixture(scenario: str, slug: str) -> str:
    return (FIXTURES / scenario / f"{slug}.stdout").read_text(encoding="utf-8")


class TransfersFixtureTests(unittest.TestCase):
    def parse(self, scenario: str) -> dict[str, TransferInfo]:
        warnings: list[ParseWarning] = []
        result = parse_transfers(fixture(scenario, "transfers"), warnings)
        self.assertEqual(warnings, [], scenario)
        return result

    def test_live_transferring(self) -> None:
        result = self.parse("live-transferring")
        self.assertEqual(result["Tresor 15"], TransferInfo("syncing", 1, 0))
        self.assertEqual(len(result), 6)
        for name, info in result.items():
            if name != "Tresor 15":
                self.assertEqual(info, TransferInfo("idle", 0, 0))

    def test_idle_live(self) -> None:
        result = self.parse("live")
        self.assertEqual(list(result), ["Tresor 3", "Tresor 6", "Tresor 10", "Tresor 12"])
        for info in result.values():
            self.assertEqual(info, TransferInfo("idle", 0, 0))

    def test_syncing(self) -> None:
        self.assertEqual(
            self.parse("syncing"),
            {
                "Documents": TransferInfo("syncing", 5, 0),
                "Photos": TransferInfo("indexing", 2, 0),
            },
        )

    def test_errors(self) -> None:
        self.assertEqual(
            self.parse("errors"),
            {
                "Documents": TransferInfo("idle", 0, 3),
                "Photos": TransferInfo("syncing", 2, 1),
            },
        )

    def test_duplicates_keep_cli_name_column(self) -> None:
        self.assertEqual(
            list(self.parse("duplicates")), ["Projects (id1)", "Notes (draft)", "Documents"]
        )

    def test_markup_names_are_kept_verbatim(self) -> None:
        result = self.parse("markup-names")
        self.assertIn("<img src=x>", result)
        self.assertIn('Tom & Jerry\'s "Files"', result)

    def test_every_table_fixture_parses_cleanly(self) -> None:
        for path in sorted(FIXTURES.glob("*/transfers.stdout")):
            text = path.read_text(encoding="utf-8")
            if text.startswith("Error code:"):
                continue
            with self.subTest(scenario=path.parent.name):
                warnings: list[ParseWarning] = []
                parse_transfers(text, warnings)
                self.assertEqual(warnings, [])

    def test_to_json_matches_snapshot_shape(self) -> None:
        self.assertEqual(
            TransferInfo("syncing", 2, 1).to_json(),
            {"status": "syncing", "filesLeft": 2, "errors": 1},
        )

    def test_error_block_raises(self) -> None:
        for scenario in ("stopped", "signed-out"):
            for slug in ("transfers", "transfers-files"):
                parser = parse_transfers if slug == "transfers" else parse_file_transfers
                with self.subTest(scenario=scenario, slug=slug):
                    with self.assertRaises(ParseError) as caught:
                        parser(fixture(scenario, slug))
                    self.assertEqual(caught.exception.code, ERROR_CLI_ERROR)


class TransfersRowTests(unittest.TestCase):
    def test_empty_output(self) -> None:
        self.assertEqual(parse_transfers(""), {})
        self.assertEqual(parse_transfers("\n\n"), {})

    def test_status_is_lowercased_and_stripped(self) -> None:
        result = parse_transfers("Docs\t  Syncing \t1\t0\nPics\t-\t0\t0\n")
        self.assertEqual(result["Docs"].status, "syncing")
        self.assertEqual(result["Pics"].status, "")

    def test_crlf_lines(self) -> None:
        self.assertEqual(parse_transfers("Docs\tidle\t0\t0\r\n"), {"Docs": TransferInfo("idle", 0, 0)})

    def test_only_newline_splits_rows(self) -> None:
        separators = ["\u2028", "\u2029", "\x0b", "\x0c", "\x1c", "\x1d", "\x1e", "\x85"]
        for separator in separators:
            with self.subTest(separator=repr(separator)):
                name = f"Line{separator}Two"
                warnings: list[ParseWarning] = []
                result = parse_transfers(f"{name}\tidle\t1\t0\n", warnings)
                self.assertEqual(result, {name: TransferInfo("idle", 1, 0)})
                self.assertEqual(warnings, [])
                files = parse_file_transfers(f"{name}\ta{separator}b.txt\tuploading\t5%\n", warnings)
                self.assertEqual(files, [FileTransfer(name, f"a{separator}b.txt", "uploading", 0.05)])
                self.assertEqual(warnings, [])

    def test_dash_counts_are_zero_without_warning(self) -> None:
        warnings: list[ParseWarning] = []
        result = parse_transfers("Docs\tidle\t-\t-\n", warnings)
        self.assertEqual(result["Docs"], TransferInfo("idle", 0, 0))
        self.assertEqual(warnings, [])

    def test_count_digit_cap(self) -> None:
        warnings: list[ParseWarning] = []
        ok = "9" * 18
        result = parse_transfers(f"Docs\tidle\t{ok}\t{'9' * 5000}\n", warnings)
        self.assertEqual(result["Docs"], TransferInfo("idle", int(ok), 0))
        self.assertEqual(warnings, [ParseWarning(1, WARNING_INVALID_COUNT)])

    def test_invalid_counts_become_zero_with_warning(self) -> None:
        cases = ["-1", "x", "", "1.5", "--", "٣", "+2", "1" * 19]
        for value in cases:
            with self.subTest(value=value):
                warnings: list[ParseWarning] = []
                result = parse_transfers(f"Docs\tidle\t{value}\t{value}\n", warnings)
                self.assertEqual(result["Docs"], TransferInfo("idle", 0, 0))
                self.assertEqual(warnings, [ParseWarning(1, WARNING_INVALID_COUNT)] * 2)

    def test_malformed_rows_are_skipped_with_warning(self) -> None:
        text = "\n".join(
            [
                "Docs\tidle\t0\t0",
                "too\tfew",
                "too\tmany\t0\t0\textra",
                "\tidle\t0\t0",
                "Docs\tsyncing\t9\t9",
                "Pics\tidle\t1\t0",
            ]
        )
        warnings: list[ParseWarning] = []
        result = parse_transfers(text, warnings)
        self.assertEqual(
            result, {"Docs": TransferInfo("idle", 0, 0), "Pics": TransferInfo("idle", 1, 0)}
        )
        self.assertEqual(
            warnings,
            [
                ParseWarning(2, WARNING_COLUMN_COUNT),
                ParseWarning(3, WARNING_COLUMN_COUNT),
                ParseWarning(4, WARNING_EMPTY_NAME),
                ParseWarning(5, WARNING_DUPLICATE_NAME),
            ],
        )

    def test_warnings_do_not_leak_cell_contents(self) -> None:
        warnings: list[ParseWarning] = []
        parse_transfers("secret-name\tidle\tsecret-count\t0\nsecret-row\n", warnings)
        self.assertTrue(warnings)
        for warning in warnings:
            self.assertNotIn("secret", warning.reason)

    def test_warnings_are_optional(self) -> None:
        self.assertEqual(parse_transfers("bad row\n"), {})

    def test_error_code_row_later_in_table_is_ordinary(self) -> None:
        warnings: list[ParseWarning] = []
        result = parse_transfers("Docs\tidle\t0\t0\nError code:\tX\n", warnings)
        self.assertEqual(list(result), ["Docs"])
        self.assertEqual(warnings, [ParseWarning(2, WARNING_COLUMN_COUNT)])


class FileTransfersFixtureTests(unittest.TestCase):
    def test_syncing_keeps_progress(self) -> None:
        warnings: list[ParseWarning] = []
        result = parse_file_transfers(fixture("syncing", "transfers-files"), warnings)
        self.assertEqual(warnings, [])
        self.assertEqual(
            result,
            [
                FileTransfer("Documents", "Reports/2026/q4-summary.pdf", "uploading", 0.42),
                FileTransfer("Documents", "Reports/2026/budget.xlsx", "uploading", 0.0),
                FileTransfer("Documents", "notes.txt", "downloading", 1.0),
                FileTransfer("Photos", "2026/12/IMG_0042.jpg", "downloading", 0.07),
                FileTransfer("Photos", "2026/12/IMG_0043.jpg", "downloading", None),
            ],
        )

    def test_live_transferring_bare_percent(self) -> None:
        # Real output (T50): the progress column is a bare whole-number percent.
        warnings: list[ParseWarning] = []
        result = parse_file_transfers(fixture("live-transferring", "transfers-files"), warnings)
        self.assertEqual(warnings, [])
        self.assertEqual(len(result), 1)
        row = result[0]
        self.assertEqual((row.tresor_name, row.file_name, row.status), ("Tresor 15", "file1.mkv", "uploading"))
        self.assertAlmostEqual(result[0].progress, 0.06)
        self.assertEqual(
            parse_file_transfers(fixture("live-transferring", "transfers-files-tresor")), []
        )

    def test_markup_names_are_kept_verbatim(self) -> None:
        self.assertEqual(
            parse_file_transfers(fixture("markup-names", "transfers-files")),
            [FileTransfer("<img src=x>", "<i>italic</i>.txt", "uploading", 0.5)],
        )

    def test_idle_scenarios_are_empty(self) -> None:
        for scenario in ("live", "errors", "duplicates", "drive-mounted", "many-tresors"):
            with self.subTest(scenario=scenario):
                warnings: list[ParseWarning] = []
                self.assertEqual(parse_file_transfers(fixture(scenario, "transfers-files"), warnings), [])
                self.assertEqual(warnings, [])


class FileTransfersRowTests(unittest.TestCase):
    def test_status_normalised(self) -> None:
        result = parse_file_transfers("Docs\ta.txt\t UPLOADING \t-\nDocs\tb.txt\t-\t-\n")
        self.assertEqual([row.status for row in result], ["uploading", ""])

    def test_malformed_rows_are_skipped_with_warning(self) -> None:
        text = "\n".join(
            [
                "Docs\ta.txt\tuploading\t10%",
                "Docs\tb.txt",
                "\tc.txt\tuploading\t10%",
                "Docs\t\tuploading\t10%",
                "Docs\td.txt\tuploading\t10%\textra",
                "Docs\te.txt\tuploading\t10%\t\t",
            ]
        )
        warnings: list[ParseWarning] = []
        result = parse_file_transfers(text, warnings)
        self.assertEqual([row.file_name for row in result], ["a.txt", "e.txt"])
        self.assertEqual(
            warnings,
            [
                ParseWarning(2, WARNING_COLUMN_COUNT),
                ParseWarning(3, WARNING_EMPTY_NAME),
                ParseWarning(4, WARNING_EMPTY_NAME),
                ParseWarning(5, WARNING_COLUMN_COUNT),
            ],
        )

    def test_trailing_empty_cells_are_lenient(self) -> None:
        warnings: list[ParseWarning] = []
        result = parse_file_transfers(
            "Docs\ta.txt\tuploading\t\nDocs\tb.txt\tuploading\nDocs\tc.txt\tuploading\t5%\t\t\n",
            warnings,
        )
        self.assertEqual(
            result,
            [
                FileTransfer("Docs", "a.txt", "uploading", None),
                FileTransfer("Docs", "b.txt", "uploading", None),
                FileTransfer("Docs", "c.txt", "uploading", 0.05),
            ],
        )
        self.assertEqual(warnings, [])

    def test_bare_numbers_are_always_percent(self) -> None:
        def progress(*cells: str) -> list[float | None]:
            text = "".join(f"Docs\tf{i}\tuploading\t{cell}\n" for i, cell in enumerate(cells))
            return [row.progress for row in parse_file_transfers(text)]

        # A lone file at 1 % is 1 %, never 100 % (the old fraction guess).
        self.assertEqual(progress("1"), [0.01])
        self.assertEqual(progress("0"), [0.0])
        self.assertEqual(progress("0", "1"), [0.0, 0.01])
        self.assertEqual(progress("1", "100"), [0.01, 1.0])
        self.assertEqual(progress("0.5", "1.0"), [0.005, 0.01])
        self.assertEqual(progress("4", "42%", "2 MB/4 MB"), [0.04, 0.42, 0.5])

    def test_out_of_range_progress_is_clamped_with_warning(self) -> None:
        warnings: list[ParseWarning] = []
        text = "Docs\ta\tuploading\t250\nDocs\tb\tuploading\t-5%\nDocs\tc\tuploading\t100\n" \
            "Docs\td\tuploading\t4 MB/2 MB\n"
        result = parse_file_transfers(text, warnings)
        self.assertEqual([row.progress for row in result], [1.0, 0.0, 1.0, 1.0])
        self.assertEqual(
            warnings,
            [
                ParseWarning(1, WARNING_PROGRESS_OUT_OF_RANGE),
                ParseWarning(2, WARNING_PROGRESS_OUT_OF_RANGE),
                ParseWarning(4, WARNING_PROGRESS_OUT_OF_RANGE),
            ],
        )

    def test_unreadable_progress_keeps_row_with_warning(self) -> None:
        warnings: list[ParseWarning] = []
        result = parse_file_transfers("Docs\ta.txt\tuploading\tsoon\n", warnings)
        self.assertEqual(result, [FileTransfer("Docs", "a.txt", "uploading", None)])
        self.assertEqual(warnings, [ParseWarning(1, WARNING_INVALID_PROGRESS)])

    def test_unknown_progress_has_no_warning(self) -> None:
        warnings: list[ParseWarning] = []
        parse_file_transfers("Docs\ta.txt\tuploading\t-\nDocs\tb.txt\tuploading\t\n", warnings)
        self.assertEqual(warnings, [])

    def test_duplicate_rows_are_kept(self) -> None:
        text = "Docs\ta.txt\tuploading\t10%\nDocs\ta.txt\tuploading\t20%\n"
        self.assertEqual(len(parse_file_transfers(text)), 2)


class ProgressTests(unittest.TestCase):
    CASES: list[tuple[str, float | None]] = [
        # unknown
        ("-", None),
        ("", None),
        ("  ", None),
        # percent
        ("42%", 0.42),
        ("42 %", 0.42),
        ("0%", 0.0),
        ("100%", 1.0),
        ("42.5%", 0.425),
        ("42,5%", 0.425),
        ("150%", 1.0),
        ("-5%", 0.0),
        # bare percent
        ("42", 0.42),
        ("0", 0.0),
        ("1", 0.01),
        ("100", 1.0),
        ("250", 1.0),
        ("42.5", 0.425),
        # bare numbers with a decimal point are percent too
        ("0.42", 0.0042),
        (".5", 0.005),
        ("0,42", 0.0042),
        ("1.0", 0.01),
        ("0.0", 0.0),
        # sizes
        ("1.2 MB/3.4 MB", 1.2 / 3.4),
        ("1.2MB / 3.4MB", 1.2 / 3.4),
        ("512 KB/1 MB", 0.512),
        ("512 KiB/1 MiB", 0.5),
        ("1 GB of 4 GB", 0.25),
        ("300/1200", 0.25),
        ("300 B/1.2 kB", 0.25),
        ("10 bytes/40 bytes", 0.25),
        ("1.5/3 MB", 0.5),
        ("1.5 /3MB", 0.5),
        ("1 MB/ 4", 0.25),
        ("4 MB/2 MB", 1.0),
        ("0 B/0 B", None),
        # unreadable
        ("abc", None),
        ("42%%", None),
        ("nan", None),
        ("inf", None),
        ("1.2 XB/3 MB", None),
        ("1/2/3", None),
    ]

    def test_formats(self) -> None:
        for text, expected in self.CASES:
            with self.subTest(text=text):
                actual = parse_progress(text)
                if expected is None:
                    self.assertIsNone(actual)
                else:
                    self.assertIsNotNone(actual)
                    self.assertAlmostEqual(actual, expected)

    def test_always_in_range(self) -> None:
        for text, _ in self.CASES:
            value = parse_progress(text)
            if value is not None:
                with self.subTest(text=text):
                    self.assertGreaterEqual(value, 0.0)
                    self.assertLessEqual(value, 1.0)


if __name__ == "__main__":
    unittest.main()
