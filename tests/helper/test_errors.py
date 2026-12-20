"""Tests for the error catalog (tresorit_helper/errors.py)."""

from __future__ import annotations

import json
import re
import unittest
from pathlib import Path

from tresorit_helper import cli, errors
from tresorit_helper.cli import CliError
from tresorit_helper.errors import (
    CLI_ERRORS,
    PLUGIN_ERRORS,
    PluginError,
    all_message_keys,
    from_cli_error,
    trim_detail,
)
from tresorit_helper.paths import PathPolicyError

ROOT = Path(__file__).resolve().parents[2]
EN = json.loads((ROOT / "i18n" / "en.json").read_text(encoding="utf-8"))
FIXTURES = ROOT / "tests" / "fixtures" / "cli" / "error-codes"

# contracts §6, "Known CLI codes".
CONTRACT_CLI_CODES = {
    "CLIAdminModeNotAllowed", "CLIAlreadyLoggedIn", "CLIAlreadySynced",
    "CLIAmbiguousTresorId", "CLIBadPasswordOrEmail", "CLICantSyncTresor",
    "CLIDaemonNotRunning", "CLIFileAlreadyExists", "CLIForbiddenByPolicy",
    "CLIInvalidDriveMountPath", "CLIInvalidSyncPath", "CLIInvalidTresorId",
    "CLIInvalidTwoFactor", "CLIModalNotification", "CLINotInAdminMode",
    "CLINotLoggedIn", "CLIRegistrationRequired", "CLISsoEmailChanged",
    "CLISsoUnavailable", "CLITargetUserIsAlreadyTresorMember",
    "CLITargetUserIsAlreadyTresorMemberInWrongState", "CLITooManyDevices",
    "CLITresorNotSynced", "CLIUserRestricted", "CLIVersionMismatch",
}

# The handoff's minimum set plus the codes paths.py raises.
REQUIRED_PLUGIN_NAMES = {
    "notInstalled", "cliNotRunnable", "timeout", "indeterminate",
    "daemonStopped", "signedOut", "accountChanged", "tresorNotFound",
    "alreadySynced", "notSynced", "stateUnavailable", "stateWriteFailed",
    "pathInvalid", "pathNotAbsolute", "pathMissing", "pathNotDirectory",
    "pathNotWritable", "pathRootOrHome", "pathInDrive", "pathOverlapsSynced",
    "pathOverlapsRemembered", "pathSameAsCurrent", "pathSystem",
    "pathOverlapsSyncRoot", "syncRootInvalid", "rollbackFailed",
    "parseFailed", "unknown", "driveNeedsFuse",
}


class CatalogTests(unittest.TestCase):
    def test_every_contract_cli_code_is_known(self):
        self.assertEqual(set(CLI_ERRORS), CONTRACT_CLI_CODES)

    def test_every_recorded_error_fixture_is_known(self):
        codes = {path.stem for path in FIXTURES.glob("*.stdout")}
        self.assertTrue(codes)
        self.assertLessEqual(codes, set(CLI_ERRORS))

    def test_cli_keys_follow_the_naming_rule(self):
        for code, (key, _english) in CLI_ERRORS.items():
            with self.subTest(code=code):
                name = code.removeprefix("CLI")
                self.assertEqual(key, "error.cli." + name[0].lower() + name[1:])
        self.assertEqual(CLI_ERRORS["CLIInvalidTresorId"][0], "error.cli.invalidTresorId")

    def test_required_plugin_codes_exist(self):
        self.assertLessEqual({"plugin." + name for name in REQUIRED_PLUGIN_NAMES}, set(PLUGIN_ERRORS))

    def test_plugin_keys_follow_the_naming_rule(self):
        for code, (key, _english) in PLUGIN_ERRORS.items():
            with self.subTest(code=code):
                self.assertRegex(code, r"^plugin\.[a-z][A-Za-z]*$")
                self.assertEqual(key, "error." + code)

    def test_cli_module_codes_are_catalogued(self):
        for code in (cli.CODE_NOT_RUNNABLE, cli.CODE_TIMEOUT, cli.CODE_INDETERMINATE):
            self.assertIn(code, PLUGIN_ERRORS)

    def test_every_key_is_in_en_json_with_the_same_text(self):
        entries = list(CLI_ERRORS.values()) + list(PLUGIN_ERRORS.values()) + [errors.CLI_UNKNOWN]
        for key, english in entries:
            with self.subTest(key=key):
                self.assertEqual(EN.get(key), english)

    def test_messages_are_plain_sentences(self):
        entries = list(CLI_ERRORS.values()) + list(PLUGIN_ERRORS.values()) + [errors.CLI_UNKNOWN]
        for key, english in entries:
            with self.subTest(key=key):
                self.assertTrue(english.endswith("."))
                self.assertNotIn("%", english)
                self.assertNotRegex(english, r"[<>&]|CLI[A-Z]")

    def test_all_message_keys_matches_en_json(self):
        keys = all_message_keys()
        self.assertEqual(keys, sorted(set(keys)))
        self.assertEqual(set(keys), {key for key in EN if key.startswith("error.")})
        self.assertIn("error.cli.unknown", keys)
        self.assertIn("error.plugin.unknown", keys)


class FromCliErrorTests(unittest.TestCase):
    def test_known_cli_code(self):
        error = from_cli_error(CliError("CLIInvalidTresorId", "The specified Tresor doesn't exist"))
        self.assertIsInstance(error, PluginError)
        self.assertEqual(error.code, "CLIInvalidTresorId")
        self.assertEqual(error.message_key, "error.cli.invalidTresorId")
        self.assertEqual(error.message, "This tresor no longer exists.")
        self.assertEqual(error.detail, "The specified Tresor doesn't exist")

    def test_recorded_fixtures_round_trip(self):
        for path in sorted(FIXTURES.glob("*.stdout")):
            with self.subTest(code=path.stem):
                parsed = cli.parse_error_block(path.read_text(encoding="utf-8"))
                self.assertIsNotNone(parsed)
                error = from_cli_error(parsed)
                self.assertEqual(error.code, path.stem)
                self.assertEqual(error.message_key, CLI_ERRORS[path.stem][0])
                self.assertEqual(error.detail, parsed.description)

    def test_unknown_cli_code(self):
        error = from_cli_error(CliError("CLISomethingNew", "A new thing\nhappened"))
        self.assertEqual(error.code, "CLISomethingNew")
        self.assertEqual(error.message_key, "error.cli.unknown")
        self.assertEqual(error.message, EN["error.cli.unknown"])
        self.assertEqual(error.detail, "CLISomethingNew: A new thing happened")

    def test_unexpected_error_keeps_the_first_trace_name_only_in_detail(self):
        text = (ROOT / "tests/fixtures/cli/drive-errors/drive-mount-no-fuse.stdout").read_text()
        parsed = cli.parse_error_block(text)
        assert parsed is not None
        error = from_cli_error(parsed)
        self.assertEqual(error.code, "UnexpectedError")
        self.assertEqual(error.message_key, "error.cli.unknown")
        self.assertEqual(error.message, EN["error.cli.unknown"])
        self.assertEqual(
            error.detail, "UnexpectedError: unexpected error; trace: AsyncAPILibraryNotFound"
        )
        self.assertNotIn("[", error.message + error.detail)
        self.assertNotIn("cpp", error.message + error.detail)

    def test_trace_name(self):
        self.assertEqual(errors.trace_name('["AsyncAPILibraryNotFound","x.cpp",60]'), "AsyncAPILibraryNotFound")
        self.assertEqual(errors.trace_name('[60,"drive_commands.cpp","Next"]'), "Next")
        for trace in ("", "-", "[1,2]", '["has space"]', '["' + "a" * 200 + '"]'):
            with self.subTest(trace=trace):
                self.assertEqual(errors.trace_name(trace), "")

    def test_known_code_with_trace(self):
        error = from_cli_error(CliError("CLINotLoggedIn", "Not logged in", '["SomeName"]'))
        self.assertEqual(error.message, EN["error.cli.notLoggedIn"])
        self.assertEqual(error.detail, "Not logged in; trace: SomeName")

    def test_code_override_keeps_cli_detail(self):
        error = from_cli_error(CliError("UnexpectedError", "", '["AName"]'), "plugin.driveNeedsFuse")
        self.assertEqual(error.code, "plugin.driveNeedsFuse")
        self.assertEqual(error.message, EN["error.plugin.driveNeedsFuse"])
        self.assertEqual(error.detail, "UnexpectedError; trace: AName")

    def test_unknown_cli_code_without_description(self):
        error = from_cli_error(CliError("CLISomethingNew", ""))
        self.assertEqual(error.message_key, "error.cli.unknown")
        self.assertEqual(error.detail, "CLISomethingNew")

    def test_plugin_codes_from_cli_run_map_to_plugin_keys(self):
        for code in ("plugin.timeout", "plugin.indeterminate", "plugin.cliNotRunnable"):
            with self.subTest(code=code):
                error = from_cli_error(CliError(code, "tresorit-cli did not answer within 5 s"))
                self.assertEqual(error.code, code)
                self.assertEqual(error.message_key, "error." + code)
                self.assertEqual(error.message, EN["error." + code])
                self.assertEqual(error.detail, "tresorit-cli did not answer within 5 s")

    def test_empty_code_keeps_only_the_description(self):
        error = from_cli_error(CliError("", "Something broke"))
        self.assertEqual(error.message_key, "error.cli.unknown")
        self.assertEqual(error.detail, "Something broke")

    def test_unknown_plugin_code(self):
        error = from_cli_error(CliError("plugin.nope", "x"))
        self.assertEqual(error.code, "plugin.nope")
        self.assertEqual(error.message_key, "error.plugin.unknown")
        self.assertEqual(error.detail, "plugin.nope: x")

    def test_long_multiline_description_is_trimmed(self):
        description = "line one\r\nline\ttwo\x1b[31m " + "x" * 1000
        error = from_cli_error(CliError("CLIDaemonNotRunning", description))
        self.assertLessEqual(len(error.detail), errors.DETAIL_MAX)
        self.assertNotRegex(error.detail, r"[\x00-\x1f\x7f]")
        self.assertTrue(error.detail.startswith("line one line two"))
        self.assertTrue(error.detail.endswith("…"))

    def test_unknown_code_detail_is_trimmed_too(self):
        error = from_cli_error(CliError("CLIBrandNew", "y" * 1000))
        self.assertEqual(len(error.detail), errors.DETAIL_MAX)
        self.assertTrue(error.detail.startswith("CLIBrandNew: "))


class TrimDetailTests(unittest.TestCase):
    def test_short_text_is_kept(self):
        self.assertEqual(trim_detail("  The daemon is not running "), "The daemon is not running")

    def test_exact_limit_is_kept(self):
        self.assertEqual(trim_detail("a" * 300), "a" * 300)

    def test_over_limit(self):
        self.assertEqual(trim_detail("a" * 301), "a" * 299 + "…")

    def test_empty(self):
        self.assertEqual(trim_detail(""), "")

    def test_unicode_line_separators(self):
        self.assertEqual(trim_detail("a\u2028b\u2029c\u0085d"), "a b c d")


class PluginErrorTests(unittest.TestCase):
    def test_fields_and_json(self):
        error = PluginError("plugin.timeout", "slow")
        self.assertEqual(str(error), error.message)
        self.assertEqual(
            error.to_json(),
            {
                "code": "plugin.timeout",
                "messageKey": "error.plugin.timeout",
                "message": EN["error.plugin.timeout"],
                "detail": "slow",
            },
        )

    def test_path_policy_error_is_a_plugin_error(self):
        error = PathPolicyError("plugin.pathSystem", "/etc")
        self.assertIsInstance(error, PluginError)
        self.assertIsInstance(error, ValueError)
        self.assertEqual(error.message_key, "error.plugin.pathSystem")
        self.assertEqual(error.message, EN["error.plugin.pathSystem"])
        self.assertEqual(error.detail, "/etc")

    def test_every_code_paths_py_raises_is_catalogued(self):
        source = (ROOT / "tresorit_helper" / "paths.py").read_text(encoding="utf-8")
        codes = set(re.findall(r'"(plugin\.path[A-Z][A-Za-z]*)"', source))
        self.assertTrue(codes)
        self.assertLessEqual(codes, set(PLUGIN_ERRORS))


if __name__ == "__main__":
    unittest.main()
