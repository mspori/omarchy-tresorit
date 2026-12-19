#!/usr/bin/env bash
# Capture redacted porcelain output of the real tresorit-cli as test fixtures.
#
# Usage: tools/capture-fixtures.sh [outdir]   (default: tests/fixtures/cli/live)
#
# Runs ONLY read-only commands (status, tresors, transfers, logging --status,
# proxy --status, file-request --list, --help). For each command it writes
# <slug>.stdout, <slug>.stderr and <slug>.exit into outdir.
#
# Redaction is DEFAULT-DENY: every value is replaced unless it is known-safe
# CLI vocabulary (labels, status words, numbers, known error codes and
# sentences, the CLI's own help lines). It happens in memory; the mapping is
# never stored. Before writing, every output is validated again: each cell
# must be CLI vocabulary or a redacted form, and no known real value may
# appear. On any failure the script exits 1, writes nothing and never prints
# the value.
#
# Override the CLI with TRESORIT_CLI=/path/to/tresorit-cli.
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
outdir="${1:-$repo_root/tests/fixtures/cli/live}"
cli="${TRESORIT_CLI:-$HOME/.local/share/tresorit/tresorit-cli}"

if [[ ! -x "$cli" ]]; then
  echo "capture-fixtures: tresorit-cli not found at $cli" >&2
  exit 1
fi

exec python3 -I - "$cli" "$outdir" <<'PY'
import os
import re
import subprocess
import sys
from pathlib import Path

CLI, OUTDIR = sys.argv[1], Path(sys.argv[2])
HOME = os.path.expanduser("~").rstrip("/")
USER = os.path.basename(HOME)
TIMEOUT = 30
NO_SUCH = "__no_such_tresor__"
DEFAULT_CLI = os.path.join(HOME, ".local/share/tresorit/tresorit-cli")
DEFAULT_CLI_REDACTED = "/home/u/.local/share/tresorit/tresorit-cli"

# --- allowlists: the only real text that may pass through -----------------
SAFE_VOCAB = {
    "-", "yes", "no", "true", "false",
    "running", "stopped", "not running", "unreachable",
    "Normal", "Restricted", "Read only",
    "idle", "indexing", "syncing", "uploading", "downloading", "waiting",
    "queued", "pending", "paused", "scanning", "error", "offline",
    "none", "http", "https", "socks4", "socks5",
}
NUMBER_RE = re.compile(r"^-?\d+(?:\.\d+)?%?$")
DATE_RE = re.compile(r"^\d{4}-\d{2}-\d{2}(?:[ T]\d{2}:\d{2}(?::\d{2})?)?$")
LABEL_RE = re.compile(r"^[A-Z][A-Za-z ]{0,40}:$")
CODE_RE = re.compile(r"^CLI[A-Za-z]+$")
ERROR_LABELS = ("Error code:", "Description:", "Trace:")
# Error descriptions seen from the CLI or found verbatim in its binary.
SAFE_DESCRIPTIONS = {
    "The specified Tresor doesn't exist",
    "Invalid two factor authentication code",
    "A tresor is already synced to the given path, the path is invalid or you do not have access to it",
}
SAFE_STDERR = {"capture-fixtures: timed out"}
SAFE_EXTENSIONS = {
    "pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "odt", "ods", "odp", "rtf",
    "txt", "md", "csv", "tsv", "log", "json", "xml", "yaml", "yml", "html", "htm",
    "css", "js", "jpg", "jpeg", "png", "gif", "bmp", "svg", "webp", "heic", "heif",
    "tif", "tiff", "mp4", "mov", "avi", "mkv", "webm", "mp3", "wav", "flac", "ogg",
    "m4a", "aac", "zip", "tar", "gz", "tgz", "bz2", "xz", "7z", "rar", "iso",
    "epub", "ics", "vcf", "eml",
}
REDACTED_RE = re.compile(
    r"^(?:Tresor \d+(?: \(id\d+\))?"
    r"|/home/u/(?:Tresorit/Tresor \d+(?: \(id\d+\))?|path\d+|\.local/share/tresorit/tresorit-cli)"
    r"|user@example\.com|owner\d+@example\.com"
    r"|file\d+(?:\.(?P<ext>[A-Za-z0-9]+))?"
    r"|value\d+|proxy\.example\.com|proxyuser|https://example\.com/link"
    r"|<redacted (?:column|code|description|trace|line|label)>)$")
ALLOWED_HOME_U = re.compile(
    r"/home/u/(?:Tresorit/Tresor \d+(?: \(id\d+\))?|path\d+|\.local/share/tresorit/tresorit-cli)(?=\s|$)")
EMAIL_RE = re.compile(r"[^\s@<>()\"',;]+@[^\s@<>()\"',;]+")
SUFFIX_RE = re.compile(r"^(.*) \(([^()]+)\)$")
# Words of the redacted forms: a real value equal to one can't be told apart
# from a placeholder, so the needle check skips it.
PLACEHOLDER_WORDS = {"Tresor", "Tresorit", "home", "path", "file", "value", "owner", "user",
                     "example", "com", "redacted", "column", "code", "description", "trace",
                     "line", "label", "link", "proxy", "proxyuser", "https", "local", "share",
                     "tresorit", "tresorit-cli", ".local"}
GENERIC_COMPONENTS = {"", "home", "Tresorit", "tresorit", ".local", "share", "root", "mnt", "media",
                      "run", "tmp", "var", "srv", "opt", "data", "Users", "tresorit-cli"}

# The CLI's own --help text (v3.5.1303). Other lines are replaced.
HELP_VERSION_RE = re.compile(
    r"^Tresorit command line client, version [\d.]+\. Copyright \(C\) \d{4} Tresorit Kft\. - All rights reserved\.$")
HELP_USAGE_RE = re.compile(
    r"^Usage: (?:/home/u/\.local/share/tresorit/tresorit-cli|/home/u/path\d+) \[-h\] \[-p\] [a-z|-]+$")
KNOWN_HELP = set(line.rstrip() for line in """
GLOBAL OPTIONS:
    -h, --help              Print help and exit. This option can be used by itself to get an overview on
                            available commands, or in combination with a command to get detailed
                            information about it.
    -p, --porcelain         Use machine-friendly output format: headings for various tables are not printed
                            and columns are always separated by a single tab character.
    start                   Start the Tresorit daemon process. This command will not give an error if the
                            daemon is already running.
    stop                    Stop the Tresorit daemon process. This command will not give an error if the
                            daemon is not running.
    status                  Display basic status information.
    proxy                   Review or configure proxy settings.
    login                   Login to an existing account. If you have TOTP set up, you may supply the
                            one-time password via the --totp option; otherwise, the program will prompt you
                            for the two-factor code if necessary. Single Sign-On support is coming soon.
    logout                  Logout of the current account. Does not shut down Tresorit.
    tresors                 Print a list of your tresors and where they are synced to. If there are more
                            than one tresors with the same name, a unique id for those tresors will also be
                            listed.
    sync                    Start or stop syncing a tresor. Tresors can be specified by their name, or, if
                            there are multiple tresors with the same name, a unique id shown by the tresors
                            command.
    drive                   Manage Tresorit Drive.
    transfers               Print a summary of sync activity for all tresors, including current status,
                            number of files left and errors (if any).
    logging                 Review or configure what diagnostic information is shared with Tresorit.
    create-directory        Create a directory in a tresor.
    create-tresor           Create a tresor.
    file-request            Manage file request links.
""".splitlines()) - {""}


def run(*args: str) -> tuple[str, str, int]:
    try:
        proc = subprocess.run([CLI, *args], capture_output=True, text=True,
                              timeout=TIMEOUT, stdin=subprocess.DEVNULL)
        return proc.stdout, proc.stderr, proc.returncode
    except subprocess.TimeoutExpired:
        return "", "capture-fixtures: timed out\n", 124


def rows(text: str) -> list[list[str]]:
    return [line.split("\t") for line in text.splitlines() if line != ""]


def join(table) -> str:
    return "".join("\t".join(r) + "\n" for r in table)


def split_suffix(raw: str) -> tuple[str, str | None]:
    m = SUFFIX_RE.match(raw)
    return (m.group(1), m.group(2)) if m else (raw, None)


def is_error(r: list[str]) -> bool:
    return bool(r) and r[0] in ERROR_LABELS


def is_vocab(value: str) -> bool:
    return value == "" or value in SAFE_VOCAB or bool(NUMBER_RE.match(value) or DATE_RE.match(value))


def help_line_ok(line: str) -> bool:
    return (line == "" or line in KNOWN_HELP
            or bool(HELP_VERSION_RE.match(line) or HELP_USAGE_RE.match(line)))


class Redactor:
    def __init__(self) -> None:
        self.account = ""
        self.emails: dict[str, str] = {}
        self.names: dict[str, str] = {}
        self.ids: dict[str, str] = {}
        self.paths: dict[str, str] = {}
        self.files: dict[str, str] = {}
        self.values: dict[str, str] = {}
        self.full: set[str] = set()     # real values, matched as substrings
        self.tokens: set[str] = set()   # real values, matched as whole tokens
        # The CLI appends " (id)" only to duplicated names, so a suffix is an
        # id only when its base name occurs more than once.
        self.dup_bases: set[str] = set()

    def split(self, raw: str) -> tuple[str, str | None]:
        base, tid = split_suffix(raw)
        return (base, tid) if tid is not None and base in self.dup_bases else (raw, None)

    def email(self, value: str) -> str:
        """A cell that is or contains an email: the whole cell is replaced."""
        m = EMAIL_RE.search(value)
        addr = m.group(0) if m else value
        self.full.update((value, addr))
        if self.account and addr.casefold() == self.account.casefold():
            return "user@example.com"
        key = addr.casefold()
        if key not in self.emails:
            self.emails[key] = f"owner{len(self.emails) + 1}@example.com"
        return self.emails[key]

    def register_name(self, raw: str) -> None:
        base, tid = self.split(raw)
        if base not in self.names:
            self.names[base] = f"Tresor {len(self.names) + 1}"
        if tid is not None and tid not in self.ids:
            self.ids[tid] = f"id{len(self.ids) + 1}"
            self.tokens.add(tid)
        self.tokens.update((raw, base))

    def name(self, raw: str) -> str:
        if raw in ("", "-"):
            return raw
        self.register_name(raw)
        base, tid = self.split(raw)
        out = self.names[base]
        return out if tid is None else f"{out} ({self.ids[tid]})"

    def path(self, value: str, tresor: str = "") -> str:
        """Any path-like value, absolute or relative, inside $HOME or not."""
        if value in ("", "-"):
            return value
        if value not in self.paths:
            base, _ = self.split(tresor) if tresor else ("", None)
            leaf = os.path.basename(value.rstrip("/"))
            if tresor and leaf in (tresor, base):
                self.paths[value] = "/home/u/Tresorit/" + self.name(tresor)
            else:
                n = sum(1 for p in self.paths.values() if "/path" in p) + 1
                self.paths[value] = f"/home/u/path{n}"
            self.full.add(value)
            self.tokens.update(c for c in value.split("/") if c not in GENERIC_COMPONENTS)
        return self.paths[value]

    def file(self, value: str) -> str:
        if value not in self.files:
            stem, ext = os.path.splitext(os.path.basename(value))
            suffix = ext if ext[1:].lower() in SAFE_EXTENSIONS else ""
            self.files[value] = f"file{len(self.files) + 1}{suffix}"
            self.full.add(value)
            self.tokens.update(c for c in value.split("/") if c)
            self.tokens.add(stem)
        return self.files[value]

    def value(self, value: str) -> str:
        """Default deny: keep CLI vocabulary, replace everything else."""
        if is_vocab(value):
            return value
        if value not in self.values:
            self.values[value] = f"value{len(self.values) + 1}"
            self.full.add(value)
            self.tokens.add(value)
        return self.values[value]

    def label(self, value: str) -> str:
        if LABEL_RE.match(value):
            return value
        self.tokens.add(value)
        return "<redacted label>"

    def error_row(self, r: list[str]) -> list[str]:
        key, rest = r[0], r[1:]
        if not rest:
            return [key]
        v = rest[0]
        if key == "Error code:":
            v = v if CODE_RE.match(v) else "<redacted code>"
        elif key == "Description:":
            v = v if v in SAFE_DESCRIPTIONS else "<redacted description>"
        else:
            v = v if v == "-" else "<redacted trace>"
        if v.startswith("<"):
            self.tokens.add(rest[0])
        self.tokens.update(rest[1:])
        return [key, v] + ["<redacted column>"] * len(rest[1:])

    def columns(self, r: list[str], funcs: list) -> list[str]:
        """One redactor per expected column; every column beyond is redacted."""
        if is_error(r):
            return self.error_row(r)
        out = [f(c) for f, c in zip(funcs, r)]
        for extra in r[len(funcs):]:
            self.tokens.add(extra)
            self.full.add(extra)
            out.append("<redacted column>")
        return out

    # --- per-command redactors --------------------------------------------
    def status(self, text: str) -> str:
        out = []
        for r in rows(text):
            if r[0] == "Logged in as:":
                out.append(self.columns(r, [self.label, lambda v: v if v == "-" else self.email(v)]))
            elif r[0] == "Drive mount path:":
                out.append(self.columns(r, [self.label, self.path]))
            else:
                out.append(self.columns(r, [self.label, self.value]))
        return join(out)

    def labels(self, text: str) -> str:
        """`Label:\\tvalue` lines (logging, proxy)."""
        out = []
        for r in rows(text):
            if len(r) >= 2 and r[0] in ("Host:", "Username:") and r[1] != "-":
                self.full.add(r[1])
                self.tokens.add(r[1])
                fixed = "proxy.example.com" if r[0] == "Host:" else "proxyuser"
                out.append(self.columns(r, [self.label, lambda _v, f=fixed: f]))
            else:
                out.append(self.columns(r, [self.label, self.value]))
        return join(out)

    def tresors(self, text: str) -> str:
        def owner(v: str) -> str:
            return self.email(v) if "@" in v else self.value(v)
        return join(self.columns(r, [self.name, lambda v, raw=r[0]: self.path(v, raw), owner])
                    for r in rows(text))

    def transfers(self, text: str) -> str:
        return join(self.columns(r, [self.name, self.value, self.value, self.value])
                    for r in rows(text))

    def transfer_files(self, text: str) -> str:
        return join(self.columns(r, [self.name, self.file, self.value, self.value])
                    for r in rows(text))

    def generic(self, text: str) -> str:
        """Unknown table (file-request --list): each cell is judged alone."""
        out = []
        for r in rows(text):
            if is_error(r):
                out.append(self.error_row(r))
                continue
            cells = []
            for c in r:
                if is_vocab(c):
                    cells.append(c)
                elif c.startswith(("http://", "https://")):
                    self.full.add(c)
                    cells.append("https://example.com/link")
                elif EMAIL_RE.search(c):
                    cells.append(self.email(c))
                elif c.startswith(("/", "~")):
                    cells.append(self.path(c))
                elif self.split(c)[0] in self.names:
                    cells.append(self.name(c))
                else:
                    cells.append(self.value(c))
            out.append(cells)
        return join(out)

    def stderr(self, text: str) -> str:
        out = []
        for line in text.splitlines():
            if line == "" or line in SAFE_STDERR:
                out.append(line)
            else:
                self.tokens.add(line)
                out.append("<redacted line>")
        return "".join(l + "\n" for l in out)

    def help(self, text: str) -> str:
        form = DEFAULT_CLI_REDACTED if os.path.abspath(CLI) == DEFAULT_CLI else self.path(CLI)
        out = []
        for line in text.splitlines():
            line = line.replace(CLI, form).rstrip()
            out.append(line if help_line_ok(line) else "<redacted line>")
        return "".join(l + "\n" for l in out)


def valid_cell(slug: str, col: int, row: list[str]) -> bool:
    """Post-redaction: is this cell CLI vocabulary or a redacted form?"""
    cell = row[col]
    if is_error(row):
        if col == 0:
            return True
        if col == 1 and row[0] == "Error code:":
            return bool(CODE_RE.match(cell)) or cell == "<redacted code>"
        if col == 1 and row[0] == "Description:":
            return cell in SAFE_DESCRIPTIONS or cell == "<redacted description>"
        if col == 1:
            return cell in ("-", "<redacted trace>")
        return cell == "<redacted column>"
    if col == 0 and slug in ("status", "logging-status", "proxy-status"):
        return bool(LABEL_RE.match(cell)) or cell == "<redacted label>"
    if is_vocab(cell):
        return True
    m = REDACTED_RE.match(cell)
    return bool(m) and (m.group("ext") is None or m.group("ext").lower() in SAFE_EXTENSIONS)


def is_cli_text(slug: str, col: int, row: list[str]) -> bool:
    """Allowlisted CLI wording (already validated): it can't carry account data."""
    cell = row[col]
    if is_error(row):
        return col == 0 or cell == "-" or bool(CODE_RE.match(cell)) or cell in SAFE_DESCRIPTIONS
    if col == 0 and slug in ("status", "logging-status", "proxy-status"):
        return True
    return is_vocab(cell)


def residual(slug: str, out: str, err: str) -> str:
    """The parts of an output that are not allowlisted CLI wording."""
    if slug == "help":
        parts = [l for l in out.splitlines() if not help_line_ok(l)]
    else:
        parts = [r[c] for r in rows(out) for c in range(len(r)) if not is_cli_text(slug, c, r)]
    parts += [l for l in err.splitlines() if l not in SAFE_STDERR]
    return "\n".join(parts)


def needle_hit(blob: str, rest: str, red: Redactor) -> bool:
    """Any known real value left?

    Identity values (home dir, account, its domain) are searched in the whole
    output. Other real values are searched only in `rest`, the cells that are
    not allowlisted CLI wording: full values as substrings, names, path
    components and file names as whole tokens. So a folder named "logs"
    doesn't false-match the label "Send logs to server:".
    """
    identity = {HOME, "/home/" + USER}
    if red.account:
        identity.add(red.account)
        if "@" in red.account:
            identity.add("@" + red.account.split("@", 1)[1])
    if any(n in blob for n in identity):
        return True
    blob = rest
    full = {v for v in red.full if len(v) >= 3 and v not in PLACEHOLDER_WORDS and not is_vocab(v)}
    if any(n in blob for n in full):
        return True
    tokens = {t for t in red.tokens if len(t) >= 3}
    if len(USER) >= 3:
        tokens.add(USER)
    for t in tokens:
        if t in PLACEHOLDER_WORDS or is_vocab(t) or t.lower() in SAFE_EXTENSIONS:
            continue
        if re.search(r"(?<![A-Za-z0-9])" + re.escape(t) + r"(?![A-Za-z0-9])", blob):
            return True
    return False


def main() -> None:
    red = Redactor()
    raw: dict[str, tuple[str, str, int]] = {}

    # Order matters: status gives the account, tresors gives names and paths.
    raw["status"] = run("-p", "status")
    for r in rows(raw["status"][0]):
        if len(r) >= 2 and r[0] == "Logged in as:" and r[1] != "-":
            red.account = r[1]
    raw["tresors"] = run("-p", "tresors")
    name_rows = [r for r in rows(raw["tresors"][0]) if r[0] != "" and not is_error(r)]
    bases = [split_suffix(r[0])[0] for r in name_rows if split_suffix(r[0])[1] is not None]
    red.dup_bases = {b for b in bases if bases.count(b) > 1}
    for r in name_rows:
        red.register_name(r[0])
    synced = [r[0] for r in name_rows if len(r) >= 2 and r[1] != "-"]
    probe = synced[0] if synced else (name_rows[0][0] if name_rows else NO_SUCH)

    raw["transfers"] = run("-p", "transfers")
    raw["transfers-files"] = run("-p", "transfers", "--files")
    raw["transfers-tresor"] = run("-p", "transfers", "--tresor", probe)
    raw["transfers-files-tresor"] = run("-p", "transfers", "--files", "--tresor", probe)
    raw["transfers-tresor-missing"] = run("-p", "transfers", "--tresor", NO_SUCH)
    raw["logging-status"] = run("-p", "logging", "--status")
    raw["proxy-status"] = run("-p", "proxy", "--status")
    raw["file-request-list"] = run("-p", "file-request", "--list")
    raw["help"] = run("--help")

    handlers = {
        "status": red.status, "tresors": red.tresors,
        "transfers": red.transfers, "transfers-files": red.transfer_files,
        "transfers-tresor": red.transfers, "transfers-files-tresor": red.transfer_files,
        "transfers-tresor-missing": red.transfers,
        "logging-status": red.labels, "proxy-status": red.labels,
        "file-request-list": red.generic, "help": red.help,
    }
    result = {slug: (handlers[slug](out), red.stderr(err), code)
              for slug, (out, err, code) in raw.items()}

    def fail(slug: str, what: str) -> None:
        sys.exit(f"capture-fixtures: {what} in {slug}; nothing written")

    for slug, (out, err, _) in result.items():
        if slug == "help":
            if any(not (help_line_ok(l) or l == "<redacted line>") for l in out.splitlines()):
                fail(slug, "unexpected help line")
        else:
            for r in rows(out):
                for col in range(len(r)):
                    if not valid_cell(slug, col, r):
                        fail(slug, f"cell neither CLI vocabulary nor redacted (column {col + 1})")
        if any(l not in ("", "<redacted line>") and l not in SAFE_STDERR for l in err.splitlines()):
            fail(slug, "unexpected stderr line")
        rest = residual(slug, out, err)
        for blob in (out, err):
            for m in re.finditer(r"/home/", blob):
                if not ALLOWED_HOME_U.match(blob, m.start()):
                    fail(slug, "unredacted path")
            for m in EMAIL_RE.finditer(blob):
                if not re.fullmatch(r"(?:user|owner\d+)@example\.com", m.group(0)):
                    fail(slug, "unredacted email")
            if needle_hit(blob, rest, red):
                fail(slug, "unredacted value")

    OUTDIR.mkdir(parents=True, exist_ok=True)
    for stale in OUTDIR.iterdir():  # only fixture files; anything else stays
        if stale.is_file() and stale.suffix in (".stdout", ".stderr", ".exit"):
            stale.unlink()
    for slug, (out, err, code) in result.items():
        (OUTDIR / f"{slug}.stdout").write_text(out)
        (OUTDIR / f"{slug}.stderr").write_text(err)
        (OUTDIR / f"{slug}.exit").write_text(f"{code}\n")
    print(f"capture-fixtures: wrote {len(result)} commands to {OUTDIR}")


main()
PY
