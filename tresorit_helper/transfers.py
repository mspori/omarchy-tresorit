"""Porcelain parsers for ``tresorit-cli -p transfers`` and ``transfers --files``.

Both commands print tab-separated rows without headings:

    transfers          <tresor name> TAB <status> TAB <files left> TAB <errors>
    transfers --files  <tresor name> TAB <file name> TAB <status> TAB <progress>

The progress column was never seen filled in from the real CLI (every live
capture was idle). The fixtures assume ``42%`` or ``-``; this parser also
accepts a bare percentage, a fraction and a ``done/total`` size pair, so a
different real format degrades to ``None`` with a warning instead of failing.

Parsers never raise on bad rows: they skip or repair the row and append a
``ParseWarning`` (line number + machine reason, no output content) to the
optional ``warnings`` list. The one exception is an error block
(``Error code:<TAB>...``) given in place of a table, which raises
``ParseError`` with code ``ERROR_CLI_ERROR``: the command failed, so there is
nothing to parse (reading the CLI error code is the runner's job).
"""

from __future__ import annotations

import re
from dataclasses import dataclass

from tresorit_helper.parse import (
    WARNING_COLUMN_COUNT,
    WARNING_EMPTY_NAME,
    ParseError,
    ParseWarning,
)

__all__ = [
    "ERROR_CLI_ERROR",
    "WARNING_COLUMN_COUNT",
    "WARNING_DUPLICATE_NAME",
    "WARNING_EMPTY_NAME",
    "WARNING_INVALID_COUNT",
    "WARNING_INVALID_PROGRESS",
    "FileTransfer",
    "TransferInfo",
    "parse_file_transfers",
    "parse_progress",
    "parse_transfers",
]

TRANSFER_COLUMNS = 4
FILE_TRANSFER_COLUMNS = 4
MAX_COUNT_DIGITS = 18

# ParseError code.
ERROR_CLI_ERROR = "cli-error"

# ParseWarning reasons (besides WARNING_COLUMN_COUNT and WARNING_EMPTY_NAME from parse.py).
WARNING_INVALID_COUNT = "invalid-count"
WARNING_DUPLICATE_NAME = "duplicate-name"
WARNING_INVALID_PROGRESS = "invalid-progress"


@dataclass(frozen=True)
class TransferInfo:
    status: str
    files_left: int
    errors: int

    def to_json(self) -> dict[str, object]:
        """The snapshot's ``transfer`` object (contracts §4)."""
        return {"status": self.status, "filesLeft": self.files_left, "errors": self.errors}


@dataclass(frozen=True)
class FileTransfer:
    tresor_name: str
    file_name: str
    status: str
    progress: float | None


def _warn(warnings: list[ParseWarning] | None, line: int, reason: str) -> None:
    if warnings is not None:
        warnings.append(ParseWarning(line, reason))


def _rows(text: str) -> list[tuple[int, list[str]]]:
    """Non-blank lines as (line number, stripped cells). Raises on an error block.

    Splits on "\\n" only (dropping a trailing "\\r"): str.splitlines() would
    also split on characters such as U+2028 that may appear inside a name.
    """
    rows: list[tuple[int, list[str]]] = []
    for number, line in enumerate(text.split("\n"), start=1):
        line = line.rstrip("\r")
        if not line.strip():
            continue
        cells = [cell.strip() for cell in line.split("\t")]
        if not rows and cells[0] == "Error code:" and len(cells) == 2:
            raise ParseError("tresorit-cli printed an error instead of a table", ERROR_CLI_ERROR)
        rows.append((number, cells))
    return rows


def _status(value: str) -> str:
    status = value.strip().lower()
    return "" if status == "-" else status


def _count(value: str, line: int, warnings: list[ParseWarning] | None) -> int:
    if value == "-":
        return 0
    if value.isascii() and value.isdigit() and len(value) <= MAX_COUNT_DIGITS:
        return int(value)
    _warn(warnings, line, WARNING_INVALID_COUNT)
    return 0


def parse_transfers(
    text: str, warnings: list[ParseWarning] | None = None
) -> dict[str, TransferInfo]:
    """Parse ``-p transfers`` into ``{tresor name column: TransferInfo}``.

    The key is the CLI's name column as printed (duplicates show as
    ``Name (id)``); mapping it to a tresor id is the snapshot's job. When a name
    repeats, the first row wins. Counts: ``-`` is 0; anything that is not a
    plain non-negative integer of at most 18 digits is 0 with a warning.
    """
    transfers: dict[str, TransferInfo] = {}
    for line, cells in _rows(text):
        if len(cells) != TRANSFER_COLUMNS:
            _warn(warnings, line, WARNING_COLUMN_COUNT)
            continue
        name, status, files_left, errors = cells
        if not name:
            _warn(warnings, line, WARNING_EMPTY_NAME)
            continue
        if name in transfers:
            _warn(warnings, line, WARNING_DUPLICATE_NAME)
            continue
        transfers[name] = TransferInfo(
            status=_status(status),
            files_left=_count(files_left, line, warnings),
            errors=_count(errors, line, warnings),
        )
    return transfers


def parse_file_transfers(
    text: str, warnings: list[ParseWarning] | None = None
) -> list[FileTransfer]:
    """Parse ``-p transfers --files`` into rows, in CLI order, keeping progress.

    Lenient where the format is unverified (contracts §6): trailing empty cells
    are dropped before the columns are counted, and a row without a progress
    column has unknown progress. If any bare progress number in the table is
    above 1, every bare number in it is read as a percent (see parse_progress).
    """
    parsed: list[tuple[int, str, str, str, str]] = []
    for line, cells in _rows(text):
        while len(cells) > 1 and cells[-1] == "":
            cells.pop()
        if len(cells) == FILE_TRANSFER_COLUMNS - 1:
            cells.append("")
        if len(cells) != FILE_TRANSFER_COLUMNS:
            _warn(warnings, line, WARNING_COLUMN_COUNT)
            continue
        tresor_name, file_name, status, progress_text = cells
        if not tresor_name or not file_name:
            _warn(warnings, line, WARNING_EMPTY_NAME)
            continue
        parsed.append((line, tresor_name, file_name, status, progress_text))

    bare_percent = any(
        (number := _bare_number(progress)) is not None and number > 1
        for *_, progress in parsed
    )
    files: list[FileTransfer] = []
    for line, tresor_name, file_name, status, progress_text in parsed:
        progress = parse_progress(progress_text, bare_percent=bare_percent)
        if progress is None and not _is_unknown(progress_text):
            _warn(warnings, line, WARNING_INVALID_PROGRESS)
        files.append(FileTransfer(tresor_name, file_name, _status(status), progress))
    return files


# --- progress ---------------------------------------------------------------

_NUMBER = r"(-?(?:\d+(?:[.,]\d+)?|[.,]\d+))"
_UNIT = r"((?:[kmgtp]i?)?b|bytes?)"
_PERCENT_RE = re.compile(rf"^{_NUMBER}\s*%$")
_BARE_RE = re.compile(rf"^{_NUMBER}$")
_RATIO_RE = re.compile(
    rf"^{_NUMBER}\s*(?:{_UNIT}\s*)?(?:/|of)\s*{_NUMBER}\s*{_UNIT}?$", re.IGNORECASE
)
_UNIT_POWER = {"": 0, "k": 1, "m": 2, "g": 3, "t": 4, "p": 5}


def _is_unknown(value: str) -> bool:
    return value.strip() in ("", "-")


def _number(text: str) -> float:
    return float(text.replace(",", "."))


def _bare_number(value: str) -> float | None:
    match = _BARE_RE.match(value.strip())
    return _number(match[1]) if match else None


def _bytes(number: str, unit: str | None) -> float:
    unit = (unit or "").lower()
    if unit.startswith("byte"):
        return _number(number)
    base = 1024 if "i" in unit else 1000
    return _number(number) * base ** _UNIT_POWER[unit[:1] if unit[:1] != "b" else ""]


def _clamp(value: float) -> float:
    return min(1.0, max(0.0, value))


def parse_progress(value: str, bare_percent: bool = False) -> float | None:
    """Turn a progress cell into 0..1, or ``None`` when unknown or unreadable.

    Accepted: ``42%``; a bare ``42`` (percent); ``0.42`` (a bare number with a
    decimal point and at most 1 is a fraction, so ``1`` is 1 % but ``1.0`` is
    done; with ``bare_percent`` every bare number is a percent);
    ``1.2 MB/3.4 MB`` or ``1.2 MB of 3.4 MB`` (units B, kB … PB, KiB … PiB,
    bytes; a missing unit on one side borrows the other's); ``-`` or empty
    → ``None``. A comma works as decimal separator. Results are clamped.
    """
    text = value.strip()
    if _is_unknown(text):
        return None
    match = _PERCENT_RE.match(text)
    if match:
        return _clamp(_number(match[1]) / 100)
    match = _BARE_RE.match(text)
    if match:
        number = _number(match[1])
        is_fraction = not bare_percent and any(sep in match[1] for sep in ".,") and number <= 1
        return _clamp(number if is_fraction else number / 100)
    match = _RATIO_RE.match(text)
    if match:
        done_number, done_unit, total_number, total_unit = match.groups()
        done_unit = done_unit or total_unit
        total_unit = total_unit or done_unit
        total = _bytes(total_number, total_unit)
        if total <= 0:
            return None
        return _clamp(_bytes(done_number, done_unit) / total)
    return None
