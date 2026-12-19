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
# CLI wording for its column (the labels each command is known to print,
# status words, numbers and dates only in numeric/date columns, known error
# codes and sentences, the CLI's own help lines). It happens in memory; the
# mapping is never stored. Before writing, every output is validated again:
# each cell must be CLI wording allowed in its column or a redacted form, and
# no known real value may appear. On any failure the script exits 1, writes
# nothing and never prints the value.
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
# Status words: kept in any value column (never in a name, path or owner).
SAFE_VOCAB = {
    "-", "yes", "no", "true", "false",
    "running", "stopped", "not running", "unreachable",
    "Normal", "Restricted", "Read only",
    "idle", "indexing", "syncing", "uploading", "downloading", "waiting",
    "queued", "pending", "paused", "scanning", "error", "offline",
    "none", "http", "https", "socks4", "socks5",
}
# re.ASCII: \d must not match other scripts' digits.
NUMBER_RE = re.compile(r"^-?\d+(?:\.\d+)?%?$", re.ASCII)
DATE_RE = re.compile(r"^\d{4}-\d{2}-\d{2}(?:[ T]\d{2}:\d{2}(?::\d{2})?)?$", re.ASCII)

# First-column labels each `Label:\tvalue` command is known to print
# (v3.5.1303): the live capture plus the label strings found next to them in
# the binary. Any other label becomes `label<n>:` and its value is redacted.
KNOWN_LABELS = {
    "status": {
        "Tresorit daemon:", "Logged in as:", "Restriction state:", "Drive mount path:",
        "Is admin mode active:", "Domain name:", "Domain role:", "Domain owner:",
        "Domain inviter:", "Membership status:",
    },
    "logging-status": {"Send logs to server:", "Collect usage metrics:"},
    "proxy-status": {
        "Use system proxy:", "Type:", "Host:", "Port:", "Username:", "Is password set:",
    },
}
NUMERIC_LABELS = {"Port:"}
EMAIL_LABELS = {"Logged in as:", "Domain owner:", "Domain inviter:"}
PATH_LABELS = {"Drive mount path:"}
FIXED_LABELS = {"Host:": "proxy.example.com", "Username:": "proxyuser"}
LABEL_PLACEHOLDER_RE = re.compile(r"^label\d+:$", re.ASCII)

# Column kinds of the fixed-layout tables. A cell keeps real text only if it
# is allowed for its kind:
#   word    status words only (names, paths, owners, statuses)
#   number  status words, numbers and percentages (counts, progress, port)
#   dated   status words and dates (file-request cells, layout unknown)
#   redacted nothing (values of unknown labels)
#   extra   nothing; columns beyond a command's expected count
COUNTS = ["word", "word", "number", "number"]           # name, status, files left, errors
FILES = ["word", "word", "word", "number"]              # name, file, status, progress
TABLE_KINDS = {
    "tresors": ["word", "word", "word"],                # name, path, owner
    "transfers": COUNTS, "transfers-tresor": COUNTS, "transfers-tresor-missing": COUNTS,
    "transfers-files": FILES, "transfers-files-tresor": FILES,
}

ERROR_LABELS = ("Error code:", "Description:", "Trace:")
ERROR_KINDS = ("code", "description", "trace")
# Known CLI error codes (contracts.md §6, from the binary).
KNOWN_CODES = {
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
# Redacted forms a value cell may hold.
PLACEHOLDER_RE = re.compile(
    r"^(?:Tresor \d+(?: \(id\d+\))?"
    r"|/home/u/(?:Tresorit/Tresor \d+(?: \(id\d+\))?|path\d+|\.local/share/tresorit/tresorit-cli)"
    r"|user@example\.com|owner\d+@example\.com"
    r"|file\d+(?:\.(?P<ext>[A-Za-z0-9]+))?"
    r"|value\d+|proxy\.example\.com|proxyuser|https://example\.com/link)$", re.ASCII)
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
CLI_COMMANDS = ("start|stop|status|proxy|login|logout|tresors|sync|drive|transfers|logging"
                "|create-directory|create-tresor|file-request")
HELP_VERSION_RE = re.compile(
    r"^Tresorit command line client, version [\d.]+\. Copyright \(C\) \d{4} Tresorit Kft\. - All rights reserved\.$",
    re.ASCII)
HELP_USAGE_RE = re.compile(
    r"^Usage: (?:/home/u/\.local/share/tresorit/tresorit-cli|/home/u/path\d+) \[-h\] \[-p\] "
    + re.escape(CLI_COMMANDS) + "$", re.ASCII)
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
""".split("\n")) - {""}


def decode(data: bytes) -> str:
    # A non-UTF-8 byte (a Latin-1 file name) becomes U+FFFD instead of
    # crashing the run; a cell containing it is never kept.
    return data.decode("utf-8", errors="replace")


def run(*args: str) -> tuple[str, str, int]:
    # Bytes, not text=True: that would also turn "\r" into "\n".
    try:
        proc = subprocess.run([CLI, *args], capture_output=True,
                              timeout=TIMEOUT, stdin=subprocess.DEVNULL)
        return decode(proc.stdout), decode(proc.stderr), proc.returncode
    except subprocess.TimeoutExpired:
        return "", "capture-fixtures: timed out\n", 124


def lines(text: str) -> list[str]:
    """Split on "\\n" only (str.splitlines() also splits on \\r, \\x0b, \\x0c,
    \\x1c-\\x1e, \\x85, U+2028 and U+2029, which may sit inside a value).
    A trailing "\\r" is stripped only if every line has one (CRLF output)."""
    if text == "":
        return []
    out = text.split("\n")
    if out[-1] == "":
        out.pop()
    if out and all(l.endswith("\r") for l in out):
        out = [l[:-1] for l in out]
    return out


def rows(text: str) -> list[list[str]]:
    return [line.split("\t") for line in lines(text) if line != ""]


def join(table) -> str:
    return "".join("\t".join(r) + "\n" for r in table)


def split_suffix(raw: str) -> tuple[str, str | None]:
    m = SUFFIX_RE.match(raw)
    return (m.group(1), m.group(2)) if m else (raw, None)


def is_error(rs: list[list[str]]) -> bool:
    """A CLI error block: the output starts with exactly
    `Error code:\\t<code>` then `Description:\\t<text>`."""
    return (len(rs) >= 2 and rs[0][0] == ERROR_LABELS[0] and len(rs[0]) == 2
            and rs[1][0] == ERROR_LABELS[1] and len(rs[1]) == 2)


def keeps(kind: str, value: str) -> bool:
    """Is `value` CLI wording allowed in a column of this kind?"""
    if value == "":
        return kind in ("word", "number", "dated", "redacted")
    if "�" in value:
        return False
    if kind == "word":
        return value in SAFE_VOCAB
    if kind == "number":
        return value in SAFE_VOCAB or bool(NUMBER_RE.match(value))
    if kind == "dated":
        return value in SAFE_VOCAB or bool(DATE_RE.match(value))
    return False


def looks_like_cli(value: str) -> bool:
    """Could be CLI wording in some column: the needle check can't search for it."""
    return value in SAFE_VOCAB or bool(NUMBER_RE.match(value) or DATE_RE.match(value))


def help_line_ok(line: str) -> bool:
    return (line == "" or line in KNOWN_HELP
            or bool(HELP_VERSION_RE.match(line) or HELP_USAGE_RE.match(line)))


def column_kinds(slug: str, r: list[str]) -> list[str]:
    if slug in KNOWN_LABELS:
        label = r[0]
        if label not in KNOWN_LABELS[slug]:
            base = ["label", "redacted"]
        elif label in NUMERIC_LABELS:
            base = ["label", "number"]
        else:
            base = ["label", "word"]
    elif slug in TABLE_KINDS:
        base = TABLE_KINDS[slug]
    else:
        base = ["dated"] * len(r)
    return (base + ["extra"] * len(r))[:len(r)]


def typed_cells(slug: str, text: str) -> list[tuple[str, str]]:
    """Every cell of an output with its kind (see column_kinds and is_error)."""
    rs = rows(text)
    out = []
    if is_error(rs):
        for i, r in enumerate(rs):
            if i < len(ERROR_LABELS) and r[0] == ERROR_LABELS[i]:
                kinds = ["error-label", ERROR_KINDS[i]] + ["extra"] * len(r)
                out += list(zip(r, kinds))
            else:
                out += [(c, "error-line") for c in r]
        return out
    for r in rs:
        out += list(zip(r, column_kinds(slug, r)))
    return out


class Redactor:
    def __init__(self) -> None:
        self.account = ""
        self.emails: dict[str, str] = {}
        self.names: dict[str, str] = {}
        self.ids: dict[str, str] = {}
        self.paths: dict[str, str] = {}
        self.files: dict[str, str] = {}
        self.values: dict[str, str] = {}
        self.labels: dict[str, str] = {}
        self.full: set[str] = set()     # real values, matched as substrings
        self.tokens: set[str] = set()   # real values, matched as whole tokens
        # The CLI appends " (id)" only to duplicated names, so a suffix is an
        # id only when its base name occurs more than once.
        self.dup_bases: set[str] = set()

    def split(self, raw: str) -> tuple[str, str | None]:
        base, tid = split_suffix(raw)
        return (base, tid) if tid is not None and base in self.dup_bases else (raw, None)

    def forget(self, value: str) -> None:
        """Remember a replaced real value for the needle check."""
        self.full.add(value)
        self.tokens.add(value)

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

    def owner(self, value: str) -> str:
        return self.email(value) if "@" in value else self.value(value)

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
            # isascii: "K".lower() is "k", so a lookalike could pass.
            suffix = ext if ext.isascii() and ext[1:].lower() in SAFE_EXTENSIONS else ""
            self.files[value] = f"file{len(self.files) + 1}{suffix}"
            self.full.add(value)
            self.tokens.update(c for c in value.split("/") if c)
            self.tokens.add(stem)
        return self.files[value]

    def value(self, value: str, kind: str = "word") -> str:
        """Default deny: keep CLI wording allowed for the column, replace the rest."""
        if keeps(kind, value):
            return value
        if value not in self.values:
            self.values[value] = f"value{len(self.values) + 1}"
            self.forget(value)
        return self.values[value]

    def label(self, value: str) -> str:
        """An unknown first-column label: replaced by `label<n>:`."""
        if value not in self.labels:
            self.labels[value] = f"label{len(self.labels) + 1}:"
            self.forget(value)
        return self.labels[value]

    def extra(self, value: str) -> str:
        self.forget(value)
        return "<redacted column>"

    def error_block(self, rs: list[list[str]]) -> str:
        out = []
        for i, r in enumerate(rs):
            if i >= len(ERROR_LABELS) or r[0] != ERROR_LABELS[i]:
                for c in r:
                    self.forget(c)
                out.append(["<redacted line>"])
                continue
            cells = [r[0]]
            if len(r) >= 2:
                v = r[1]
                if i == 0:
                    nv = v if v in KNOWN_CODES else "<redacted code>"
                elif i == 1:
                    nv = v if v in SAFE_DESCRIPTIONS else "<redacted description>"
                else:
                    nv = v if v == "-" else "<redacted trace>"
                if nv != v:
                    self.forget(v)
                cells.append(nv)
            cells += [self.extra(c) for c in r[2:]]
            out.append(cells)
        return join(out)

    def columns(self, r: list[str], funcs: list) -> list[str]:
        """One redactor per expected column; every column beyond is redacted."""
        return [f(c) for f, c in zip(funcs, r)] + [self.extra(c) for c in r[len(funcs):]]

    def table(self, text: str, row_funcs) -> str:
        rs = rows(text)
        if is_error(rs):
            return self.error_block(rs)
        return join(self.columns(r, row_funcs(r)) for r in rs)

    # --- per-command redactors --------------------------------------------
    def labelled(self, slug: str):
        """`Label:\\tvalue` lines (status, logging, proxy)."""
        known = KNOWN_LABELS[slug]

        def funcs(r: list[str]) -> list:
            label = r[0]
            if label not in known:
                return [self.label, lambda v: self.value(v, "redacted")]
            keep = lambda v: v
            if label in EMAIL_LABELS:
                return [keep, lambda v: v if v in ("", "-") else self.email(v)]
            if label in PATH_LABELS:
                return [keep, self.path]
            if label in FIXED_LABELS:
                def fixed(v: str, f=FIXED_LABELS[label]) -> str:
                    if v in ("", "-"):
                        return v
                    self.forget(v)
                    return f
                return [keep, fixed]
            if label in NUMERIC_LABELS:
                return [keep, lambda v: self.value(v, "number")]
            return [keep, self.value]
        return lambda text: self.table(text, funcs)

    def tresors(self, text: str) -> str:
        return self.table(text, lambda r: [self.name, lambda v, raw=r[0]: self.path(v, raw),
                                           self.owner])

    def transfers(self, text: str) -> str:
        num = lambda v: self.value(v, "number")
        return self.table(text, lambda r: [self.name, self.value, num, num])

    def transfer_files(self, text: str) -> str:
        num = lambda v: self.value(v, "number")
        return self.table(text, lambda r: [self.name, self.file, self.value, num])

    def generic(self, text: str) -> str:
        """Unknown table (file-request --list): each cell is judged alone."""
        def cell(c: str) -> str:
            if c not in ("", "-") and self.split(c)[0] in self.names:
                return self.name(c)
            if keeps("dated", c):
                return c
            if c.startswith(("http://", "https://")):
                self.full.add(c)
                return "https://example.com/link"
            if EMAIL_RE.search(c):
                return self.email(c)
            if c.startswith(("/", "~")):
                return self.path(c)
            return self.value(c)
        return self.table(text, lambda r: [cell] * len(r))

    def stderr(self, text: str) -> str:
        out = []
        for line in lines(text):
            if line == "" or line in SAFE_STDERR:
                out.append(line)
            else:
                self.forget(line)
                out.append("<redacted line>")
        return "".join(l + "\n" for l in out)

    def help(self, text: str) -> str:
        form = DEFAULT_CLI_REDACTED if os.path.abspath(CLI) == DEFAULT_CLI else self.path(CLI)
        out = []
        for line in lines(text):
            line = line.replace(CLI, form).rstrip(" ")
            out.append(line if help_line_ok(line) else "<redacted line>")
        return "".join(l + "\n" for l in out)


def valid_cell(slug: str, kind: str, cell: str) -> bool:
    """Post-redaction: is this cell CLI wording for its kind or a redacted form?"""
    if kind == "label":
        return cell in KNOWN_LABELS[slug] or bool(LABEL_PLACEHOLDER_RE.match(cell))
    if kind == "error-label":
        return True  # matched against ERROR_LABELS by position
    if kind == "code":
        return cell in KNOWN_CODES or cell == "<redacted code>"
    if kind == "description":
        return cell in SAFE_DESCRIPTIONS or cell == "<redacted description>"
    if kind == "trace":
        return cell in ("-", "<redacted trace>")
    if kind == "error-line":
        return cell == "<redacted line>"
    if kind == "extra":
        return cell == "<redacted column>"
    if keeps(kind, cell):
        return True
    m = PLACEHOLDER_RE.match(cell)
    return bool(m) and (m.group("ext") is None or m.group("ext").lower() in SAFE_EXTENSIONS)


def is_cli_text(kind: str, cell: str) -> bool:
    """Allowlisted CLI wording (already validated): it can't carry account data."""
    if kind in ("label", "error-label"):
        return True
    if kind == "code":
        return cell in KNOWN_CODES
    if kind == "description":
        return cell in SAFE_DESCRIPTIONS
    if kind == "trace":
        return cell == "-"
    return keeps(kind, cell)


def residual(slug: str, out: str, err: str) -> str:
    """The parts of an output that are not allowlisted CLI wording."""
    if slug == "help":
        parts = [l for l in lines(out) if not help_line_ok(l)]
    else:
        parts = [c for c, k in typed_cells(slug, out) if not is_cli_text(k, c)]
    parts += [l for l in lines(err) if l not in SAFE_STDERR]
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
    full = {v for v in red.full if len(v) >= 3 and v not in PLACEHOLDER_WORDS and not looks_like_cli(v)}
    if any(n in blob for n in full):
        return True
    tokens = {t for t in red.tokens if len(t) >= 3}
    if len(USER) >= 3:
        tokens.add(USER)
    for t in tokens:
        if t in PLACEHOLDER_WORDS or looks_like_cli(t) or t.lower() in SAFE_EXTENSIONS:
            continue
        if re.search(r"(?<![A-Za-z0-9])" + re.escape(t) + r"(?![A-Za-z0-9])", blob):
            return True
    return False


def main() -> None:
    red = Redactor()
    raw: dict[str, tuple[str, str, int]] = {}

    # Order matters: status gives the account, tresors gives names and paths.
    raw["status"] = run("-p", "status")
    status_rows = rows(raw["status"][0])
    if not is_error(status_rows):
        for r in status_rows:
            if len(r) >= 2 and r[0] == "Logged in as:" and r[1] != "-":
                red.account = r[1]
    raw["tresors"] = run("-p", "tresors")
    tresor_rows = rows(raw["tresors"][0])
    name_rows = [] if is_error(tresor_rows) else [r for r in tresor_rows if r[0] != ""]
    bases = [split_suffix(r[0])[0] for r in name_rows if split_suffix(r[0])[1] is not None]
    red.dup_bases = {b for b in bases if bases.count(b) > 1}
    for r in name_rows:
        red.register_name(r[0])
    # The CLI rejects `--tresor=<name>`, so the name is a separate argument.
    # A name starting with "-" could be read as an option: never probe it.
    names = [r[0] for r in name_rows if not r[0].startswith("-")]
    synced = [r[0] for r in name_rows if len(r) >= 2 and r[1] != "-" and not r[0].startswith("-")]
    probe = synced[0] if synced else (names[0] if names else NO_SUCH)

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
        "status": red.labelled("status"), "tresors": red.tresors,
        "transfers": red.transfers, "transfers-files": red.transfer_files,
        "transfers-tresor": red.transfers, "transfers-files-tresor": red.transfer_files,
        "transfers-tresor-missing": red.transfers,
        "logging-status": red.labelled("logging-status"),
        "proxy-status": red.labelled("proxy-status"),
        "file-request-list": red.generic, "help": red.help,
    }
    result = {slug: (handlers[slug](out), red.stderr(err), code)
              for slug, (out, err, code) in raw.items()}

    def fail(slug: str, what: str) -> None:
        sys.exit(f"capture-fixtures: {what} in {slug}; nothing written")

    for slug, (out, err, _) in result.items():
        if slug == "help":
            if any(not (help_line_ok(l) or l == "<redacted line>") for l in lines(out)):
                fail(slug, "unexpected help line")
        else:
            for cell, kind in typed_cells(slug, out):
                if not valid_cell(slug, kind, cell):
                    fail(slug, f"{kind} cell neither CLI wording nor redacted")
        if any(l not in ("", "<redacted line>") and l not in SAFE_STDERR for l in lines(err)):
            fail(slug, "unexpected stderr line")
        rest = residual(slug, out, err)
        for blob in (out, err):
            if "�" in blob or "\r" in blob:
                fail(slug, "undecodable or carriage-return text")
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
        (OUTDIR / f"{slug}.stdout").write_text(out, encoding="utf-8", newline="")
        (OUTDIR / f"{slug}.stderr").write_text(err, encoding="utf-8", newline="")
        (OUTDIR / f"{slug}.exit").write_text(f"{code}\n", encoding="utf-8", newline="")
    print(f"capture-fixtures: wrote {len(result)} commands to {OUTDIR}")


main()
PY
