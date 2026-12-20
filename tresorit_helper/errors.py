"""Error catalog: every CLI and plugin error as a stable message key.

Each error the helper reports carries a `code` (the CLI's `CLI…` code or a
`plugin.<name>` code), a `message_key` the UI translates through
`i18n/en.json`, an English `message` fallback and a `detail` for logs (the
trimmed raw description, a path, an unknown code, the first name of a CLI
trace). See contracts §6. A raw trace is never the message.

Keys follow contracts §6: `CLIInvalidTresorId` -> `error.cli.invalidTresorId`,
`plugin.timeout` -> `error.plugin.timeout`. Unknown CLI codes map to
`error.cli.unknown` and unknown plugin codes to `error.plugin.unknown`; the code
itself always stays in `code`.
"""

from __future__ import annotations

import re
from typing import Any

from .cli import CliError

__all__ = [
    "CLI_ERRORS",
    "CLI_UNKNOWN",
    "DETAIL_MAX",
    "PLUGIN_ERRORS",
    "PLUGIN_UNKNOWN",
    "PluginError",
    "all_message_keys",
    "cli_error_detail",
    "cli_message_key",
    "from_cli_error",
    "lookup",
    "trace_name",
    "trim_detail",
]

DETAIL_MAX = 300

CLI_UNKNOWN = ("error.cli.unknown", "Something went wrong in Tresorit. Try again.")
PLUGIN_UNKNOWN = ("error.plugin.unknown", "Something went wrong. Try again.")


def cli_message_key(code: str) -> str:
    """`CLIInvalidTresorId` -> `error.cli.invalidTresorId`."""
    name = code[3:] if code.startswith("CLI") else code
    return "error.cli." + name[:1].lower() + name[1:]


def _cli(code: str, english: str) -> tuple[str, tuple[str, str]]:
    return code, (cli_message_key(code), english)


def _plugin(name: str, english: str) -> tuple[str, tuple[str, str]]:
    return "plugin." + name, ("error.plugin." + name, english)


# CLI code -> (message key, English). Every code in contracts §6; the names
# were checked against the binary (`CLINotLoggedIn` is stored split, as
# `CLINotLo` + `ggedIn`, so `strings` shows it truncated).
CLI_ERRORS: dict[str, tuple[str, str]] = dict([
    _cli(
        "CLIAdminModeNotAllowed",
        "Your account can't use admin features. Ask your Tresorit administrator for access.",
    ),
    _cli("CLIAlreadyLoggedIn", "You're already signed in to Tresorit."),
    _cli("CLIAlreadySynced", "This tresor is already syncing."),
    _cli(
        "CLIAmbiguousTresorId",
        "More than one tresor has this name. Refresh the list and try again.",
    ),
    _cli("CLIBadPasswordOrEmail", "Wrong email address or password. Check them and try again."),
    _cli(
        "CLICantSyncTresor",
        "Tresorit can't sync this tresor to that folder. Choose a different folder.",
    ),
    _cli("CLIDaemonNotRunning", "Tresorit is paused. Resume it and try again."),
    _cli(
        "CLIFileAlreadyExists",
        "Something with this name is already there. Choose a different folder.",
    ),
    _cli(
        "CLIForbiddenByPolicy",
        "Your company's Tresorit settings don't allow this. Ask your administrator if you need it.",
    ),
    _cli(
        "CLIInvalidDriveMountPath",
        "Tresorit Drive can't use this folder. Choose a different folder.",
    ),
    _cli("CLIInvalidSyncPath", "Tresorit can't sync to this folder. Choose a different folder."),
    _cli("CLIInvalidTresorId", "This tresor no longer exists."),
    _cli("CLIInvalidTwoFactor", "The verification code is wrong or has expired. Enter a new code."),
    _cli(
        "CLIModalNotification",
        "Tresorit needs your attention. Open the Tresorit app to continue.",
    ),
    _cli("CLINotInAdminMode", "Only a Tresorit administrator can do this."),
    _cli("CLINotLoggedIn", "You're signed out of Tresorit. Sign in and try again."),
    _cli("CLIRegistrationRequired", "Finish setting up your Tresorit account, then sign in again."),
    _cli(
        "CLISsoEmailChanged",
        "The email address for your company sign-in has changed. Sign in again with the new address.",
    ),
    _cli("CLISsoUnavailable", "Company sign-in isn't available right now. Try again later."),
    _cli("CLITargetUserIsAlreadyTresorMember", "This person is already a member of this tresor."),
    _cli(
        "CLITargetUserIsAlreadyTresorMemberInWrongState",
        "This person is already invited to this tresor but hasn't accepted yet.",
    ),
    _cli(
        "CLITooManyDevices",
        "Your account has reached its device limit. Remove a device in Tresorit and try again.",
    ),
    _cli("CLITresorNotSynced", "This tresor isn't syncing. Sync it first, then try again."),
    _cli(
        "CLIUserRestricted",
        "Your Tresorit account is restricted. Open the Tresorit app to see why.",
    ),
    _cli("CLIVersionMismatch", "Tresorit needs an update. Update it and try again."),
])

# `plugin.<name>` code -> (message key, English). Helper-side failures.
PLUGIN_ERRORS: dict[str, tuple[str, str]] = dict([
    # Running tresorit-cli (cli.py).
    _plugin("notInstalled", "Tresorit isn't installed. Install Tresorit and try again."),
    _plugin("cliNotRunnable", "Tresorit couldn't be opened. Reinstall Tresorit and try again."),
    _plugin("timeout", "Tresorit didn't answer in time. Try again."),
    _plugin(
        "indeterminate",
        "Tresorit didn't answer in time. Check whether the change went through before you try again.",
    ),
    _plugin(
        "parseFailed",
        "This plugin didn't understand Tresorit's answer. Update Tresorit and the plugin, then try again.",
    ),
    # Account and daemon state.
    _plugin("daemonStopped", "Tresorit is paused. Resume it and try again."),
    _plugin(
        "daemonUnreachable",
        "Tresorit isn't responding. Open the Tresorit app, or try again in a moment.",
    ),
    _plugin("signedOut", "You're signed out of Tresorit. Sign in and try again."),
    _plugin(
        "accountChanged",
        "You're now signed in to a different Tresorit account. Check the list and try again.",
    ),
    # Tresors.
    _plugin("tresorNotFound", "This tresor no longer exists."),
    _plugin(
        "tresorNameDash",
        "This tresor's name starts with a dash, which Tresorit's command line can't handle. "
        "Rename it in the Tresorit app.",
    ),
    _plugin("alreadySynced", "This tresor is already syncing."),
    _plugin("notSynced", "This tresor isn't syncing. Sync it first, then try again."),
    _plugin("notRemembered", "This tresor has no saved folder to forget."),
    # Plugin state file.
    _plugin("stateUnavailable", "This plugin couldn't read its saved data. Try again."),
    _plugin(
        "stateWriteFailed",
        "This plugin couldn't save its data. Check that your disk isn't full, then try again.",
    ),
    # Sync folders (paths.py).
    _plugin("pathInvalid", "This folder path isn't valid. Choose a different folder."),
    _plugin("pathNotAbsolute", "Enter the full folder path, starting with / or ~."),
    _plugin("pathMissing", "This folder doesn't exist. Choose a different folder."),
    _plugin("pathNotDirectory", "This isn't a folder. Choose a folder instead."),
    _plugin(
        "pathNotWritable",
        "You don't have permission to use this folder. Choose a different folder.",
    ),
    _plugin(
        "pathRootOrHome",
        "You can't sync your whole home folder or disk. Choose a folder inside your home folder.",
    ),
    _plugin(
        "pathSystem",
        "This is a system folder or a whole drive, so it can't be used for syncing. Choose a different folder.",
    ),
    _plugin(
        "pathInDrive",
        "Sync folders can't be inside Tresorit Drive or contain it. Choose a different folder.",
    ),
    _plugin(
        "pathOverlapsSynced",
        "This folder is inside, or contains, a folder another tresor syncs to. Choose a different folder.",
    ),
    _plugin(
        "pathOverlapsRemembered",
        "This folder is inside, or contains, a folder another tresor used before. Choose a different folder.",
    ),
    _plugin(
        "pathOverlapsSyncRoot",
        "This folder contains your Tresorit folder. Choose a different folder.",
    ),
    _plugin(
        "pathOverlapsCurrent",
        "This folder is inside, or contains, the folder this tresor syncs to now. Choose a different folder.",
    ),
    _plugin(
        "pathSameAsCurrent",
        "This tresor already syncs to this folder. Choose a different folder to move it to.",
    ),
    # Tresorit Drive folder (paths.validate_drive_folder).
    _plugin(
        "driveFolderNotEmpty",
        "Tresorit Drive needs an empty folder. Choose an empty folder or a new one.",
    ),
    _plugin(
        "driveOverlapsTresor",
        "Tresorit Drive can't be inside your Tresorit folders or contain them. Choose a different folder.",
    ),
    _plugin(
        "driveNeedsFuse",
        "Tresorit Drive needs FUSE 2 on this computer. Install the fuse2 package, then try again.",
    ),
    _plugin("folderChanged", "The folder changed since you confirmed. Try again."),
    _plugin(
        "syncRootInvalid",
        "Your Tresorit folder can't be used. Choose a different one in the plugin settings.",
    ),
    _plugin(
        "rollbackFailed",
        "The change failed and couldn't be fully undone. Check the tresor's folder before you try again.",
    ),
    _plugin(
        "usage",
        "The plugin sent Tresorit a command it didn't understand. Update the plugin and try again.",
    ),
    _plugin("unknown", PLUGIN_UNKNOWN[1]),
])

_TRACE_NAME = re.compile(r'"([A-Za-z_][A-Za-z0-9_]{0,99})"')
_CONTROL = re.compile(r"[\x00-\x1f\x7f-\x9f\u2028\u2029]+")
_SPACES = re.compile(r"\s+")


def trim_detail(text: str, limit: int = DETAIL_MAX) -> str:
    """One line, control characters removed, at most `limit` characters."""
    line = _SPACES.sub(" ", _CONTROL.sub(" ", text or "")).strip()
    if len(line) > limit:
        line = line[: limit - 1].rstrip() + "…"
    return line


def trace_name(trace: str) -> str:
    """The first name in a CLI trace (`["AsyncAPILibraryNotFound","x.cpp",60,…]`), else ""."""
    match = _TRACE_NAME.search(trace or "")
    return match[1] if match else ""


def lookup(code: str) -> tuple[str, str]:
    """(message key, English) for a CLI or plugin code; unknown codes fall back."""
    if code in CLI_ERRORS:
        return CLI_ERRORS[code]
    if code in PLUGIN_ERRORS:
        return PLUGIN_ERRORS[code]
    return PLUGIN_UNKNOWN if code.startswith("plugin.") else CLI_UNKNOWN


class PluginError(Exception):
    """An error the helper reports to the UI (contracts §3 `error`).

    `code` is the CLI or `plugin.*` code, `message_key` its i18n key,
    `message` the English text and `detail` a trimmed single line for logs.
    """

    def __init__(self, code: str, detail: str = "") -> None:
        self.code = code
        self.message_key, self.message = lookup(code)
        self.detail = trim_detail(detail)
        super().__init__(self.message)

    def to_json(self) -> dict[str, Any]:
        """The envelope's `error` object."""
        return {
            "code": self.code,
            "messageKey": self.message_key,
            "message": self.message,
            "detail": self.detail,
        }


def cli_error_detail(error: CliError) -> str:
    """`detail` for a CLI error: description, the code when unknown, the first trace name."""
    known = error.code in CLI_ERRORS or error.code in PLUGIN_ERRORS
    # Unknown: keep the code in `detail` too, so logs show it beside the text.
    parts = [] if known else [error.code]
    parts.append(trim_detail(error.description))
    detail = ": ".join(part for part in parts if part)
    name = trace_name(error.trace)
    if name:
        detail = f"{detail}; trace: {name}" if detail else f"trace: {name}"
    return detail


def from_cli_error(error: CliError, code: str | None = None) -> PluginError:
    """Map a parsed CLI error (or a `plugin.*` error from `cli.run`).

    `code` overrides the reported code (a caller that recognised the trace,
    say); `detail` still describes the CLI's own error.
    """
    return PluginError(code or error.code, cli_error_detail(error))


def all_message_keys() -> list[str]:
    """Every key the helper can emit, sorted (for `--list-message-keys`)."""
    keys = {key for key, _ in CLI_ERRORS.values()}
    keys.update(key for key, _ in PLUGIN_ERRORS.values())
    keys.add(CLI_UNKNOWN[0])
    keys.add(PLUGIN_UNKNOWN[0])
    return sorted(keys)
