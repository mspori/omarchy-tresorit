#!/usr/bin/env python3
"""Fake helper.py for QML Service tests.

    fake-helper.py [--fixture FILE] [--delay SECONDS] [--log FILE] [--exit N]
                   [--map COMMAND=FILE] [--delay-for COMMAND=SECONDS]
                   [--stderr-for COMMAND=TEXT] [helper args...]

Appends the helper arguments (everything it doesn't understand itself, e.g.
`--sync-root /x status`) to --log as one JSON line, sleeps, prints a fixture
verbatim to stdout and exits with --exit (default 0).

The helper command is the first helper argument that isn't a global option
(`--sync-root P`, `--recent-limit N`). `--map`, `--delay-for` and
`--stderr-for` (each repeatable) pick the fixture, the delay and a text for
stderr per command; --fixture and --delay apply to commands without a
mapping.
"""
import json
import sys
import time

GLOBAL_OPTIONS = ("--sync-root", "--recent-limit")
OWN_OPTIONS = ("--fixture", "--delay", "--log", "--exit", "--map", "--delay-for", "--stderr-for")


def pair(value: str) -> tuple[str, str]:
    name, _, rest = value.partition("=")
    return name, rest


def helper_command(args: list[str]) -> str:
    i = 0
    while i < len(args):
        if args[i] in GLOBAL_OPTIONS:
            i += 2
            continue
        return args[i]
    return ""


def main(argv: list[str]) -> int:
    fixture = ""
    delay = 0.0
    log = ""
    code = 0
    fixtures: dict[str, str] = {}
    delays: dict[str, float] = {}
    stderrs: dict[str, str] = {}
    rest: list[str] = []
    i = 0
    while i < len(argv):
        arg = argv[i]
        if arg in OWN_OPTIONS and i + 1 < len(argv):
            value = argv[i + 1]
            if arg == "--fixture":
                fixture = value
            elif arg == "--delay":
                delay = float(value)
            elif arg == "--log":
                log = value
            elif arg == "--exit":
                code = int(value)
            elif arg == "--map":
                name, path = pair(value)
                fixtures[name] = path
            elif arg == "--delay-for":
                name, seconds = pair(value)
                delays[name] = float(seconds)
            else:
                name, text = pair(value)
                stderrs[name] = text
            i += 2
            continue
        rest.append(arg)
        i += 1
    command = helper_command(rest)
    fixture = fixtures.get(command, fixture)
    delay = delays.get(command, delay)
    if log:
        with open(log, "a", encoding="utf-8") as handle:
            handle.write(json.dumps(rest) + "\n")
    if delay > 0:
        time.sleep(delay)
    if command in stderrs:
        sys.stderr.write(stderrs[command])
        sys.stderr.flush()
    if fixture:
        with open(fixture, encoding="utf-8") as handle:
            sys.stdout.write(handle.read())
    sys.stdout.flush()
    return code


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
