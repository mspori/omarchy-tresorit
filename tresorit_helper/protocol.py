"""The action result envelope every helper command prints (contracts §3).

Each builder returns `(payload, exit_code)`; `emit` prints the payload as one
line of compact JSON and returns the exit code for `sys.exit`.

Output can't fail to encode: text is written as UTF-8, and characters UTF-8
can't hold (lone surrogates from `surrogateescape`-decoded argv or file
names) become backslash escapes, which inside a JSON string are valid `\\uXXXX`
escapes. When the reader has gone away (broken pipe), stdout is pointed at
/dev/null so the flush at exit can't fail too and the exit code stays.
"""

from __future__ import annotations

import json
import os
import sys
import traceback
from typing import Any, TextIO

from .errors import PluginError

__all__ = [
    "EXIT_DONE",
    "EXIT_FAILED",
    "EXIT_INDETERMINATE",
    "EXIT_NEEDS_CONFIRMATION",
    "EXIT_USAGE",
    "RESULT_DONE",
    "RESULT_FAILED",
    "RESULT_INDETERMINATE",
    "RESULT_NEEDS_CONFIRMATION",
    "SCHEMA",
    "Envelope",
    "done",
    "emit",
    "failed",
    "indeterminate",
    "needs_confirmation",
    "usage_error",
    "write",
]

SCHEMA = 3

EXIT_DONE = 0
EXIT_FAILED = 1
EXIT_USAGE = 2
EXIT_NEEDS_CONFIRMATION = 3
EXIT_INDETERMINATE = 4

RESULT_DONE = "done"
RESULT_NEEDS_CONFIRMATION = "needs-confirmation"
RESULT_INDETERMINATE = "indeterminate"
RESULT_FAILED = "failed"

Envelope = tuple[dict[str, Any], int]


def _envelope(
    result: str,
    *,
    error: dict[str, Any] | None = None,
    confirmation: dict[str, Any] | None = None,
    data: dict[str, Any] | None = None,
) -> dict[str, Any]:
    return {
        "schema": SCHEMA,
        "ok": result == RESULT_DONE,
        "result": result,
        "error": error,
        "confirmation": confirmation,
        "data": {} if data is None else data,
    }


def done(data: dict[str, Any] | None = None) -> Envelope:
    return _envelope(RESULT_DONE, data=data), EXIT_DONE


def needs_confirmation(
    kind: str,
    *,
    tresor_id: str = "",
    tresor_name: str = "",
    path: str = "",
    entry_count: int = 0,
    folder_id: str = "",
) -> Envelope:
    confirmation = {
        "kind": kind,
        "tresorId": tresor_id,
        "tresorName": tresor_name,
        "path": path,
        "entryCount": entry_count,
        "folderId": folder_id,
    }
    return _envelope(RESULT_NEEDS_CONFIRMATION, confirmation=confirmation), EXIT_NEEDS_CONFIRMATION


def failed(error: PluginError) -> Envelope:
    return _envelope(RESULT_FAILED, error=error.to_json()), EXIT_FAILED


def indeterminate(error: PluginError) -> Envelope:
    return _envelope(RESULT_INDETERMINATE, error=error.to_json()), EXIT_INDETERMINATE


def usage_error(detail: str) -> Envelope:
    """A `failed` envelope (`plugin.usage`) for a bad command line, exit code 2."""
    payload, _ = failed(PluginError("plugin.usage", detail))
    return payload, EXIT_USAGE


def _silence(out: TextIO) -> None:
    """After a broken pipe: send the stream's fd to /dev/null (Python docs' recipe)."""
    try:
        devnull = os.open(os.devnull, os.O_WRONLY)
    except OSError:
        return
    try:
        os.dup2(devnull, out.fileno())
    except (OSError, ValueError, AttributeError):
        pass  # not a real file (tests' StringIO), or already closed
    finally:
        os.close(devnull)


def write(text: str, stream: TextIO | None = None) -> bool:
    """Write `text` to stdout (or `stream`) so encoding can't fail.

    Returns False when the reader has gone away (the stream is then
    silenced). Other OS errors propagate.
    """
    out = sys.stdout if stream is None else stream
    data = text.encode("utf-8", "backslashreplace")
    try:
        buffer = getattr(out, "buffer", None)
        if buffer is not None:
            out.flush()
            buffer.write(data)
            buffer.flush()
        else:
            out.write(data.decode("utf-8"))
            out.flush()
    except BrokenPipeError:
        _silence(out)
        return False
    return True


def _dumps(payload: Any, ensure_ascii: bool = False) -> str:
    return json.dumps(payload, ensure_ascii=ensure_ascii, separators=(",", ":"))


def emit(payload: Any, code: int, stream: TextIO | None = None) -> int:
    """Print `payload` as one line of compact JSON and return the exit code.

    Never raises: a payload that isn't JSON (or a write that fails for a
    reason other than a closed pipe) prints a `plugin.unknown` envelope and
    returns `EXIT_FAILED` instead, with the traceback on stderr.
    """
    try:
        write(_dumps(payload) + "\n", stream)  # False (reader gone) still keeps `code`
        return code
    except Exception as exc:  # noqa: BLE001 - stdout must still get one JSON object
        traceback.print_exception(exc, file=sys.stderr)
        fallback, fallback_code = failed(PluginError("plugin.unknown", type(exc).__name__))
        try:
            write(_dumps(fallback, ensure_ascii=True) + "\n", stream)
        except Exception as again:  # noqa: BLE001 - nothing left to report to
            traceback.print_exception(again, file=sys.stderr)
        return fallback_code
