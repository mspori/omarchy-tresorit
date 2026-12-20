"""Test helper around the fake `tresorit-cli`.

    fake = FakeCli(tmpdir, "syncing")
    subprocess.run([...helper...], env=fake.env)
    fake.calls()   # [["-p", "status"], ["-p", "tresors"], ...]
    fake.state()   # the scenario state as the fake left it

`fake.env` is sandboxed: HOME and the XDG base folders point inside `tmpdir`,
PATH has no folder that could hold a real tresorit-cli, and the fake refuses
any path outside `tmpdir`.
"""

from __future__ import annotations

import contextlib
import copy
import fcntl
import functools
import importlib.machinery
import importlib.util
import json
import os
import pwd
import shlex
import subprocess
import sys
from pathlib import Path
from typing import Any, Iterator, Mapping, Sequence

FAKE_DIR = Path(__file__).resolve().parent
CLI_PATH = FAKE_DIR / "tresorit-cli"
SCENARIO_DIR = FAKE_DIR / "scenarios"

# Scenario paths under this prefix map to the sandbox HOME.
SCENARIO_HOME = "/home/u"

RuleKey = str | Sequence[str]

# Session variables that could let a child reach the real desktop session.
DROPPED_ENV = ("XDG_RUNTIME_DIR", "WAYLAND_DISPLAY", "HYPRLAND_INSTANCE_SIGNATURE", "DISPLAY")


@functools.cache
def _cli_module() -> Any:
    """The fake script as a module (for `write_proc`); it has no .py suffix."""
    loader = importlib.machinery.SourceFileLoader("fake_tresorit_cli", str(CLI_PATH))
    spec = importlib.util.spec_from_loader(loader.name, loader)
    assert spec is not None
    module = importlib.util.module_from_spec(spec)
    loader.exec_module(module)
    return module


def scenario_names() -> list[str]:
    return sorted(path.stem for path in SCENARIO_DIR.glob("*.json"))


def load_scenario(name: str) -> dict[str, Any]:
    with open(SCENARIO_DIR / f"{name}.json", encoding="utf-8") as handle:
        return json.load(handle)


def _glob_escape(token: str) -> str:
    return "".join(f"[{char}]" if char in "*?[" else char for char in token)


def rule_key(key: RuleKey) -> str:
    """A failure/delay key as stored in the state.

    A string is used as written (shell-split, `*` matches one argument). A
    list of arguments is matched literally: it is quoted and glob-escaped for
    you. Raises ValueError on a string that doesn't split.
    """
    if isinstance(key, str):
        tokens = shlex.split(key)  # raises ValueError on unbalanced quotes
        if not [token for token in tokens if token not in ("-p", "--porcelain")]:
            raise ValueError(f"empty rule key: {key!r}")
        return key
    tokens = [str(token) for token in key]
    if not tokens:
        raise ValueError("empty rule key")
    return shlex.join(_glob_escape(token) for token in tokens)


def check_sandbox_root(root: Path) -> None:
    """Raise ValueError unless `root` (resolved) is a safe sandbox folder."""
    real_home = Path(os.path.realpath(pwd.getpwuid(os.getuid()).pw_dir))
    if root == Path(root.anchor) or root == real_home or root in real_home.parents:
        raise ValueError(f"unsafe sandbox folder (/, the real home or a parent of it): {root}")


def _inside(path: Path, root: Path) -> bool:
    return path != root and root in path.parents


def safe_path(path: str) -> str:
    """PATH without folders that hold a real tresorit-cli or are named tresorit."""
    kept = []
    for entry in path.split(os.pathsep):
        if not entry:
            continue
        if any("tresorit" in part.lower() for part in Path(entry).parts):
            continue
        if os.path.lexists(os.path.join(entry, "tresorit-cli")):
            continue
        kept.append(entry)
    return os.pathsep.join(kept)


class FakeCli:
    """A sandbox in `tmpdir` with a private copy of a scenario.

    `scenario` is a scenario name (`tests/fake_cli/scenarios/<name>.json`),
    a path to a JSON file, or a state dict. `base_env` is the starting
    environment (default `os.environ`); `overrides` is applied last, so a
    caller can re-point HOME or an XDG folder on purpose.

    Layout: `tmpdir/home` (HOME, with `.config`, `.local/share`,
    `.local/state`, `.cache`) and `tmpdir/fake-cli` (state file, lock, log).
    """

    def __init__(
        self,
        tmpdir: str | os.PathLike[str],
        scenario: str | os.PathLike[str] | Mapping[str, Any] = "live",
        base_env: Mapping[str, str] | None = None,
        overrides: Mapping[str, str] | None = None,
    ) -> None:
        self.root = Path(tmpdir).resolve()
        check_sandbox_root(self.root)
        self.root.mkdir(parents=True, exist_ok=True)
        self.dir = self.root / "fake-cli"
        self.dir.mkdir(exist_ok=True)
        self.home = self.root / "home"
        self.state_path = self.dir / "state.json"
        self.lock_path = self.dir / "state.json.lock"
        self.log_path = self.dir / "calls.jsonl"

        if isinstance(scenario, Mapping):
            data = copy.deepcopy(dict(scenario))
        elif isinstance(scenario, str) and not scenario.endswith(".json") and os.sep not in scenario:
            data = load_scenario(scenario)
        else:
            with open(scenario, encoding="utf-8") as handle:
                data = json.load(handle)
        self.set_state(data)
        self.clear_calls()

        xdg = {
            "XDG_CONFIG_HOME": self.home / ".config",
            "XDG_DATA_HOME": self.home / ".local" / "share",
            "XDG_STATE_HOME": self.home / ".local" / "state",
            "XDG_CACHE_HOME": self.home / ".cache",
        }
        for folder in xdg.values():
            folder.mkdir(parents=True, exist_ok=True)
        env = dict(os.environ if base_env is None else base_env)
        for name in DROPPED_ENV:
            env.pop(name, None)
        env["DBUS_SESSION_BUS_ADDRESS"] = "disabled:"
        env.update({name: str(folder) for name, folder in xdg.items()})
        env.update(
            HOME=str(self.home),
            PATH=safe_path(env.get("PATH", "")),
            TRESORIT_CLI=str(CLI_PATH),
            FAKE_TRESORIT_ROOT=str(self.root),
            FAKE_TRESORIT_STATE=str(self.state_path),
            FAKE_TRESORIT_LOG=str(self.log_path),
            TRESORIT_PROC_ROOT=str(self.root / "proc"),
        )
        env.update(overrides or {})
        self.env: dict[str, str] = env

    # ---- state (all access takes the fake's lock)

    @contextlib.contextmanager
    def _locked(self) -> Iterator[None]:
        with open(self.lock_path, "a+") as handle:
            fcntl.flock(handle, fcntl.LOCK_EX)
            yield

    def _read(self) -> dict[str, Any]:
        with open(self.state_path, encoding="utf-8") as handle:
            return json.load(handle)

    def _write(self, data: Mapping[str, Any]) -> None:
        temp = self.state_path.with_suffix(".tmp")
        temp.write_text(json.dumps(data, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
        os.replace(temp, self.state_path)
        _cli_module().write_proc(str(self.root), dict(data))

    @contextlib.contextmanager
    def edit(self) -> Iterator[dict[str, Any]]:
        """Read-modify-write the state under the lock: `with fake.edit() as s: ...`."""
        with self._locked():
            data = self._read()
            yield data
            self._write(data)

    def state(self) -> dict[str, Any]:
        with self._locked():
            return self._read()

    def set_state(self, data: Mapping[str, Any]) -> None:
        with self._locked():
            self._write(data)

    def update(self, **fields: Any) -> None:
        with self.edit() as data:
            data.update(fields)

    def tresor(self, query: str) -> dict[str, Any]:
        """The state row whose id (or name, when it has no id) is `query`."""
        for row in self.state().get("tresors", []):
            if str(row.get("id") or row.get("name")) == query:
                return row
        raise KeyError(query)

    def fail(
        self,
        key: RuleKey,
        code: str,
        description: str | None = None,
        exit: int = 1,
        times: int | None = None,
        **extra: Any,
    ) -> None:
        """Make calls matching `key` fail with a CLI error.

        `key` is "sync --start Documents" (shell-split, `*` = any argument) or
        an argument list ["sync", "--start", "Foo [1]"] matched literally.
        """
        rule: dict[str, Any] = {"code": code, "exit": exit, **extra}
        if description is not None:
            rule["description"] = description
        if times is not None:
            rule["times"] = times
        self._add_rule("failures", key, rule)

    def respond(
        self, key: RuleKey, stdout: str, exit: int = 0, stderr: str = "", times: int | None = None
    ) -> None:
        """Make calls matching `key` print raw output instead of running (state unchanged)."""
        rule: dict[str, Any] = {"stdout": stdout, "stderr": stderr, "exit": exit}
        if times is not None:
            rule["times"] = times
        self._add_rule("failures", key, rule)

    def cant_sync(self, query: str, refused: bool = True) -> None:
        """Make `sync --start` of one tresor fail with `CLICantSyncTresor` (or stop that).

        Like the real CLI with a tresor it won't sync on this device (T63):
        refused for every folder, nothing changed. `query` is the id (or the
        name, when the row has no id). Stays on until switched off.
        """
        with self.edit() as data:
            for row in data.get("tresors", []):
                if str(row.get("id") or row.get("name")) == query:
                    if refused:
                        row["cantSync"] = True
                    else:
                        row.pop("cantSync", None)
                    return
        raise KeyError(query)

    def delay(
        self, key: RuleKey, seconds: float, after: bool = False, ignore_term: bool = False
    ) -> None:
        """Sleep before running matching calls (after=True: run, print, then sleep).

        ignore_term=True makes the call ignore SIGTERM, so only SIGKILL stops it.
        """
        rule: dict[str, Any] = {"seconds": seconds}
        if after:
            rule["after"] = True
        if ignore_term:
            rule["ignoreTerm"] = True
        self._add_rule("delays", key, rule)

    def _add_rule(self, table: str, key: RuleKey, rule: dict[str, Any]) -> None:
        stored = rule_key(key)
        with self.edit() as data:
            rules = data.get(table)
            if not isinstance(rules, dict):
                rules = data[table] = {}
            rules[stored] = rule

    def materialize_sync_paths(self) -> dict[str, str]:
        """Move every syncPath (and the Drive path) into the sandbox and create the folders.

        `/home/u/<rest>` becomes `<tmpdir>/home/<rest>`; any other path becomes
        `<tmpdir>/sync/<n>-<folder name>` (n counts from 1, so equal names
        stay apart). Every target must resolve strictly inside the sandbox,
        else ValueError and nothing is created or changed. Returns
        {tresor id: new path}.
        """
        counter = 0

        def relocate(path: str) -> Path:
            nonlocal counter
            if path == SCENARIO_HOME or path.startswith(SCENARIO_HOME + "/"):
                target = self.home / os.path.relpath(path, SCENARIO_HOME)
            else:
                counter += 1
                target = self.root / "sync" / f"{counter}-{Path(path).name}"
            resolved = Path(os.path.realpath(os.path.normpath(target)))
            if not _inside(resolved, self.root):
                raise ValueError(f"path escapes the sandbox: {path!r} -> {resolved}")
            return resolved

        moved: dict[str, str] = {}
        with self.edit() as data:
            targets: list[tuple[dict[str, Any], str, Path]] = []
            for row in data.get("tresors", []):
                if row.get("syncPath"):
                    targets.append((row, "syncPath", relocate(str(row["syncPath"]))))
            if data.get("drive"):
                targets.append((data, "drive", relocate(str(data["drive"]))))
            # All targets are checked before anything is created.
            for holder, field, target in targets:
                target.mkdir(parents=True, exist_ok=True)
                holder[field] = str(target)
                if field == "syncPath":
                    moved[str(holder.get("id") or holder.get("name"))] = str(target)
        return moved

    def stub_commands(self, names: Sequence[str]) -> "CommandStubs":
        """Put recording stubs for `names` (e.g. xdg-open) first on `self.env["PATH"]`.

        Each stub logs its argv and exits 0. Take `fake.env` after this call.
        """
        stubs = CommandStubs(self.root / "stubs")
        for name in names:
            stubs.add(name)
        self.env["PATH"] = os.pathsep.join(filter(None, [str(stubs.dir), self.env.get("PATH", "")]))
        return stubs

    # ---- calls

    def call_records(self) -> list[dict[str, Any]]:
        with open(self.log_path, encoding="utf-8") as handle:
            fcntl.flock(handle, fcntl.LOCK_SH)
            text = handle.read()
        return [json.loads(line) for line in text.splitlines() if line.strip()]

    def calls(self) -> list[list[str]]:
        return [record["argv"] for record in self.call_records()]

    def clear_calls(self) -> None:
        # Same lock the fake takes on the log file before appending.
        with open(self.log_path, "a", encoding="utf-8") as handle:
            fcntl.flock(handle, fcntl.LOCK_EX)
            handle.truncate(0)

    def run(
        self, *args: str, input: str | None = None, timeout: float | None = 30
    ) -> subprocess.CompletedProcess[str]:
        """Run the fake directly, e.g. fake.run("-p", "status")."""
        argv: Sequence[str] = [str(CLI_PATH), *args]
        return subprocess.run(
            argv, env=self.env, input=input, capture_output=True, text=True,
            timeout=timeout, check=False,
        )

    def popen(self, *args: str, **kwargs: Any) -> subprocess.Popen[str]:
        """Start the fake without waiting (for timeout and signal tests)."""
        kwargs.setdefault("stdout", subprocess.PIPE)
        kwargs.setdefault("stderr", subprocess.PIPE)
        return subprocess.Popen([str(CLI_PATH), *args], env=self.env, text=True, **kwargs)


_STUB_SOURCE = """#!{python} -I
import fcntl, json, os, sys
record = {{"command": {name!r}, "argv": sys.argv[1:]}}
with open({log!r}, "a", encoding="utf-8") as handle:
    fcntl.flock(handle, fcntl.LOCK_EX)
    handle.write(json.dumps(record, ensure_ascii=False) + "\\n")
"""


class CommandStubs:
    """Recording stand-ins for external commands (xdg-open, uwsm-app, ...)."""

    def __init__(self, folder: Path) -> None:
        self.dir = folder
        self.dir.mkdir(exist_ok=True)
        self.log_path = folder / "calls.jsonl"
        self.log_path.touch()

    def add(self, name: str) -> None:
        if not name or "/" in name or name in (".", ".."):
            raise ValueError(f"bad command name: {name!r}")
        script = self.dir / name
        script.write_text(
            _STUB_SOURCE.format(python=sys.executable, name=name, log=str(self.log_path)),
            encoding="utf-8",
        )
        script.chmod(0o755)

    def calls(self) -> list[dict[str, Any]]:
        """[{"command": "xdg-open", "argv": ["/path"]}, ...] in call order."""
        with open(self.log_path, encoding="utf-8") as handle:
            fcntl.flock(handle, fcntl.LOCK_SH)
            text = handle.read()
        return [json.loads(line) for line in text.splitlines() if line.strip()]
