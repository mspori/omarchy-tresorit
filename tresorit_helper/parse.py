"""Pure parsers for `tresorit-cli -p status` and `tresorit-cli -p tresors`.

The parsers take the CLI's stdout as text and touch nothing else: no file
system, no subprocesses. Checking whether a sync folder is usable is the
snapshot's job (T18).

Porcelain output is tab-separated. Every value is stripped of surrounding
whitespace (internal whitespace in names is kept) and the CLI's "unknown"
marker `-` becomes "".
"""

from __future__ import annotations

import re
from collections import Counter
from dataclasses import dataclass

__all__ = [
    "DAEMON_STATES",
    "ERROR_MISSING_ACCOUNT",
    "ERROR_MISSING_DAEMON_STATE",
    "ERROR_UNKNOWN_DAEMON_STATE",
    "WARNING_COLUMN_COUNT",
    "WARNING_EMPTY_NAME",
    "ParseError",
    "ParseWarning",
    "StatusInfo",
    "TresorRow",
    "parse_status",
    "parse_tresors",
]

DAEMON_STATES = frozenset({"running", "stopped", "not running", "unreachable"})

LABEL_DAEMON = "tresorit daemon"
LABEL_ACCOUNT = "logged in as"
LABEL_RESTRICTION = "restriction state"
LABEL_DRIVE = "drive mount path"

TRESOR_COLUMNS = 3

# "<base> (<suffix>)": the form the CLI uses for tresors that share a name.
# The suffix has no parentheses and doesn't start or end with whitespace.
DISAMBIGUATED_NAME = re.compile(
    r"^(?P<base>.+) \((?P<suffix>[^()\s](?:[^()]*[^()\s])?)\)$"
)

# ParseError codes.
ERROR_MISSING_DAEMON_STATE = "missing-daemon-state"
ERROR_UNKNOWN_DAEMON_STATE = "unknown-daemon-state"
ERROR_MISSING_ACCOUNT = "missing-account"

# ParseWarning reasons.
WARNING_COLUMN_COUNT = "column-count"
WARNING_EMPTY_NAME = "empty-name"


class ParseError(ValueError):
    """The output can't be read as the expected command's output.

    Shared by every porcelain parser in the package. `code` is a short
    machine-readable reason (for example "unknown-daemon-state"); the message
    is English for logs and never contains values from the output.
    """

    def __init__(self, message: str, code: str = "") -> None:
        super().__init__(message)
        self.code = code


@dataclass(frozen=True)
class ParseWarning:
    """A line that was skipped. Shared by every porcelain parser.

    `line` counts from 1 and `reason` is a machine code (such as
    "column-count"). No content from the output is kept, so warnings are safe
    to log and to pass to the UI.
    """

    line: int
    reason: str


def _lines(text: str) -> list[str]:
    """Split on "\\n" only, dropping a trailing "\\r" per line.

    str.splitlines() also splits on \\v, \\f, \\x1c-\\x1e, \\x85, U+2028 and
    U+2029, which may appear inside a tresor name and would invent rows.
    """
    return [line.rstrip("\r") for line in text.split("\n")]


@dataclass(frozen=True)
class StatusInfo:
    running: bool
    daemon_state: str
    account: str
    authenticated: bool
    restriction: str
    drive_mount_path: str


@dataclass(frozen=True)
class TresorRow:
    id: str
    """The CLI target for this tresor: the suffix when disambiguated, else raw_name."""
    name: str
    """Display name: the base name when disambiguated, else raw_name."""
    raw_name: str
    """The first column exactly as the CLI printed it (stripped)."""
    sync_path: str
    owner: str
    synced: bool


def _value(text: str) -> str:
    value = text.strip()
    return "" if value == "-" else value


def parse_status(text: str) -> StatusInfo:
    """Parse `tresorit-cli -p status`.

    Lines are `Label:<TAB>value`. Labels match case-insensitively, with or
    without the trailing colon. Unknown labels and lines without a tab are
    ignored; for a repeated label the first one wins.

    Required: `Tresorit daemon` (one of DAEMON_STATES, any case) and, while
    the daemon is running, `Logged in as`. A stopped daemon may omit the
    account; it is reported as "" (not authenticated).

    Raises ParseError on a missing required field or an unknown daemon state.
    """
    fields: dict[str, str] = {}
    for line in _lines(text):
        label, separator, value = line.partition("\t")
        if not separator:
            continue
        key = label.strip().rstrip(":").strip().casefold()
        if key and key not in fields:
            fields[key] = value.strip()

    if LABEL_DAEMON not in fields:
        raise ParseError("status output has no daemon state", ERROR_MISSING_DAEMON_STATE)
    daemon_state = fields[LABEL_DAEMON].casefold()
    if daemon_state not in DAEMON_STATES:
        raise ParseError(
            "status output has an unknown daemon state", ERROR_UNKNOWN_DAEMON_STATE
        )
    running = daemon_state == "running"

    if running and LABEL_ACCOUNT not in fields:
        raise ParseError("status output has no account field", ERROR_MISSING_ACCOUNT)
    account = _value(fields.get(LABEL_ACCOUNT, ""))

    return StatusInfo(
        running=running,
        daemon_state=daemon_state,
        account=account,
        authenticated=bool(account),
        restriction=_value(fields.get(LABEL_RESTRICTION, "")),
        drive_mount_path=_value(fields.get(LABEL_DRIVE, "")),
    )


def parse_tresors(
    text: str, warnings: list[ParseWarning] | None = None
) -> list[TresorRow]:
    """Parse `tresorit-cli -p tresors` (`name<TAB>sync path<TAB>owner`).

    Blank lines are skipped silently. A line with a column count other than 3,
    or an empty name, is skipped and recorded in `warnings` (when given), so
    the caller can report `parseFailed` when no line was usable.

    Duplicate names: the CLI lists tresors that share a name as
    `<name> (<id>)` and accepts that id as the target. A trailing ` (<x>)` is
    taken as such a suffix only when all of these hold for its base name:

    - at least two rows have that base name with a suffix,
    - their suffixes are all different (two rows with the same full name
      can't be two disambiguated copies of one name), and
    - no row is named exactly the base name (the CLI would have suffixed it
      too),
    - no suffix is the name of another row (it could target that tresor) or
      the base name of any group of two or more suffixed rows (it would look
      like the id of a tresor displayed under that name), and
    - no resulting id repeats another row's id (state keys and actions look
      tresors up by id).

    Names are compared casefolded in these checks. A suffix never starts or
    ends with whitespace. When a check fails, every row of that base name
    keeps its raw name as both name and id.

    Rows whose raw names are identical (which the CLI shouldn't print) still
    share an id; nothing in the output tells them apart. Likewise, two raw
    names that are equal when casefolded (`Docs`, `DOCS`) give ids that are
    equal when casefolded. Callers that look tresors up by id must refuse an
    ambiguous match rather than pick one (T20/T21 do).

    Remaining ambiguity: the porcelain output doesn't show the id format, so
    tresors genuinely named `Foo (a)` and `Foo (b)`, with no tresor named
    `Foo`, look exactly like two tresors named `Foo` with ids `a` and `b`.
    They are read as duplicates (name `Foo`, ids `a` and `b`): the display
    name loses the suffix and the CLI is targeted with `a`/`b`. `raw_name`
    keeps the full text for callers that want to show it.
    """
    entries: list[tuple[str, str, str]] = []
    for number, line in enumerate(_lines(text), start=1):
        if not line.strip():
            continue
        columns = [column.strip() for column in line.split("\t")]
        if len(columns) != TRESOR_COLUMNS:
            if warnings is not None:
                warnings.append(ParseWarning(number, WARNING_COLUMN_COUNT))
            continue
        if not columns[0]:
            if warnings is not None:
                warnings.append(ParseWarning(number, WARNING_EMPTY_NAME))
            continue
        entries.append((columns[0], columns[1], columns[2]))

    raw_names = {raw_name.casefold() for raw_name, _, _ in entries}
    matches = [DISAMBIGUATED_NAME.match(raw_name) for raw_name, _, _ in entries]
    suffixes_by_base: dict[str, list[str]] = {}
    for match in matches:
        if match:
            suffixes_by_base.setdefault(match["base"], []).append(match["suffix"])
    # Every base name that could be shown as a group's display name, and every
    # raw name: a suffix equal to one of them is never taken as an id.
    group_bases = {
        base.casefold() for base, suffixes in suffixes_by_base.items() if len(suffixes) >= 2
    }
    taken_names = raw_names | group_bases
    disambiguated_bases = {
        base
        for base, suffixes in suffixes_by_base.items()
        if len(suffixes) >= 2
        and max(Counter(suffix.casefold() for suffix in suffixes).values()) == 1
        and base.casefold() not in raw_names
        and not any(suffix.casefold() in taken_names for suffix in suffixes)
    }

    # Ids must be unique: drop any group whose ids collide with another row's
    # id, and repeat, since a dropped group's rows go back to their raw names.
    while True:
        ids = [
            (match["suffix"] if match and match["base"] in disambiguated_bases else raw_name)
            for (raw_name, _, _), match in zip(entries, matches)
        ]
        id_counts = Counter(identifier.casefold() for identifier in ids)
        clashing = {
            match["base"]
            for identifier, match in zip(ids, matches)
            if match
            and match["base"] in disambiguated_bases
            and id_counts[identifier.casefold()] > 1
        }
        if not clashing:
            break
        disambiguated_bases -= clashing

    rows: list[TresorRow] = []
    for (raw_name, sync_path, owner), match in zip(entries, matches):
        if match and match["base"] in disambiguated_bases:
            name, identifier = match["base"], match["suffix"]
        else:
            name, identifier = raw_name, raw_name
        path = _value(sync_path)
        rows.append(
            TresorRow(
                id=identifier,
                name=name,
                raw_name=raw_name,
                sync_path=path,
                owner=_value(owner),
                synced=bool(path),
            )
        )
    return rows
