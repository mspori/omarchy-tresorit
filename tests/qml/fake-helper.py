#!/usr/bin/env python3
"""Fake helper.py for QML Service tests.

    fake-helper.py --fixture FILE [--delay SECONDS] [--log FILE] [--exit N] [helper args...]

Appends the helper arguments (everything it doesn't understand itself, e.g.
`--sync-root /x status`) to --log as one JSON line, sleeps --delay seconds,
prints FILE verbatim to stdout and exits with --exit (default 0).
"""
import json
import sys
import time


def main(argv: list[str]) -> int:
    fixture = ""
    delay = 0.0
    log = ""
    code = 0
    rest: list[str] = []
    i = 0
    while i < len(argv):
        arg = argv[i]
        if arg in ("--fixture", "--delay", "--log", "--exit") and i + 1 < len(argv):
            value = argv[i + 1]
            if arg == "--fixture":
                fixture = value
            elif arg == "--delay":
                delay = float(value)
            elif arg == "--log":
                log = value
            else:
                code = int(value)
            i += 2
            continue
        rest.append(arg)
        i += 1
    if log:
        with open(log, "a", encoding="utf-8") as handle:
            handle.write(json.dumps(rest) + "\n")
    if delay > 0:
        time.sleep(delay)
    if fixture:
        with open(fixture, encoding="utf-8") as handle:
            sys.stdout.write(handle.read())
    sys.stdout.flush()
    return code


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
