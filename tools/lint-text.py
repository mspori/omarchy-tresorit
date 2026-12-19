#!/usr/bin/env python3
"""Fail when plugin QML could render untrusted text as rich text.

    python3 tools/lint-text.py [--omarchy-ui DIR | --no-omarchy] [FILE ...]
    python3 tools/lint-text.py --audit [--omarchy-ui DIR]

With no FILE it lints the plugin's own QML: the repo root *.qml and ui/**/*.qml,
without tests/ and the legacy v1 files in LEGACY_V1_FILES. Findings print as
file:line: [rule] message, and the exit status is 1 when there are any.

Rules
  text-format   A Text, Label or TextEdit element must set
                `textFormat: Text.PlainText`, or be the plugin's PlainText.
                QML's default, Text.AutoText, renders markup-shaped strings
                such as <img src="https://..."> as rich text. A raw
                QtQuick.Controls ToolTip must replace its contentItem (or use
                Omarchy's PanelToolTip), since its default one is AutoText.
  rich-format   textFormat set to anything other than PlainText, in any of
                these forms: a binding (`textFormat:`, `label.textFormat:`,
                `label { textFormat: ... }`, also inside PropertyChanges or a
                State's changes, and object-literal keys such as
                createObject's initial properties); an assignment
                (`x.textFormat =`, `x["textFormat"] =`); `setProperty(
                "textFormat", ...)`; a value source or interceptor
                `Type on textFormat { ... }` (Binding, an animation, Behavior)
                whose value:/from:/to: isn't plain, or that has none of them
                (Behavior); a Binding, PropertyAction or animation with
                `property: "textFormat"` or `properties: "..., textFormat"`
                whose value:/from:/to: isn't plain; and any
                `property alias x: label.textFormat`. Qt.binding(...) counts
                as plain only when its function just returns Text.PlainText.
                A change after creation makes Qt lay the text out, and load its
                images, in the new format before PlainText's guard snaps it
                back, so plugin code must never set a rich format.
  autotext-sink A binding of untrusted text to a component property that ends
                up in an AutoText Text (see "AutoText sinks" below), to the
                attached `ToolTip.text`, or as the first argument of
                `ToolTip.show(...)`. The value must be a string literal,
                Safe.plain(...), or strings.t("key"[, "fallback"]) /
                strings.tn("key", n[, "fallback"]) with literal key and
                fallback and no .arg(), or a ternary / || of those. (An unknown
                key comes back unchanged, so a computed key or fallback isn't
                safe.) Wrap whole expressions:
                Safe.plain(strings.t("k").arg(name)), not .arg(Safe.plain(n)),
                since a bare "&" from the catalog would be dropped.
  double-escape Safe.plain(...) bound to a plain-text sink (PlainText, a
                PlainText Text, or an Omarchy property that renders plain).
                Those show the entities: "&lt;b&gt;".

A `// lint-text: trusted` comment waives one text-format finding: the one
reported on the comment's own line, and only when that element's `text:` is a
string literal (a glyph the plugin owns) and no other element is reported on
that line. The marker counts only inside a real comment, not in a string.
Other rules can't be waived: write the value safely instead.

AutoText sinks
  Omarchy components carry their own Text items, whose format the plugin
  can't set. The lint reads $OMARCHY_PATH/shell/Ui (or ~/.local/share/omarchy,
  /usr/share/omarchy) and works out, for each component property, whether it
  reaches an AutoText or a PlainText Text, following properties passed on to
  other Ui components, `property alias x: id.text`, and one intermediate
  property (`property string shown: label`). A property counts as AutoText
  if any path is. The
  result is merged with AUDITED_SINKS below, which also stands in when Omarchy
  isn't installed. `--audit` prints the table.

Limits (it is a regex lint, not a QML parser)
  - In plugin code, values are followed only through direct bindings.
    Imperative text assignments (`label.text = name`), a plugin component
    passing its own property on to an Omarchy component, models and delegates
    (Dropdown, MultiSelect, Repeater items) are not tracked. In Omarchy's Ui/,
    only one intermediate property is followed.
  - Literals and strings.t() keys are trusted. The i18n catalog is the i18n
    lint's concern.
  - Regex literals that contain quotes or braces can confuse the scanner
    (it reads a quote in one as the start of a string). Everything, including
    rich-format's search for a literal "textFormat", uses that one scanner's
    view, so a confused scan stays consistent rather than shifting pairings.
  - rich-format needs the literal name textFormat. A computed name
    (`x[name] = ...`, `setProperty(name, ...)`, `property: name`) and
    Object.assign() are not seen. An animation or PropertyAction named by
    `property:`/`properties:` without value:/from:/to: is not reported: it
    applies a state's value, which the PropertyChanges check covers.
  - rich-format is strict about values: only a literal Text.PlainText (or
    TextEdit./Label.PlainText), or a Qt.binding that just returns one, counts
    as plain. A variable or a ternary of two PlainTexts is reported, and so may
    a ternary that names a variable textFormat (`a ? textFormat : b`).
  - Element types match by last name segment: `Ui.Button` is `Button`.
"""

from __future__ import annotations

import argparse
import os
import re
import sys
from dataclasses import dataclass, field
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent

# v1 files that set textFormat nowhere. T47 replaces Panel.qml (drop it from
# here then); T48 deletes the rest and this constant.
LEGACY_V1_FILES = frozenset({"Panel.qml", "TresoritIcon.qml"})

SUPPRESS = "lint-text: trusted"

TEXT_TYPES = frozenset({"Text", "Label", "TextEdit"})
# Plugin components that always render plain.
PLUGIN_PLAIN_TYPES = frozenset({"PlainText"})

# Audit of $OMARCHY_PATH/shell/Ui on 2026-12-19 (`--audit`): every caller-set
# string property reaches a Text with textFormat: Text.PlainText. No Omarchy
# property is an AutoText sink today. The only AutoText Text items in Ui/ show
# literal glyphs (Dropdown, MultiSelect, SearchableDropdown chevrons and
# checkmark), and the ToolTips in Button and PanelToolTip replace their
# contentItem with a PlainText Text.
AUDITED_SINKS: dict[str, dict[str, str]] = {
    "Button": {"text": "plain", "iconText": "plain", "tooltipText": "plain"},
    "ConfirmDialog": {"message": "plain", "cancelText": "plain", "confirmText": "plain"},
    "PanelHero": {"title": "plain", "meta": "plain", "detail": "plain"},
    "PanelSectionHeader": {"text": "plain"},
    "PanelToolTip": {"text": "plain"},
}

# Attached properties rendered by Qt's default (AutoText) tooltip.
ATTACHED_AUTOTEXT = frozenset({"ToolTip.text"})

# `Type {`, or a value source / interceptor `Type on prop {` (Binding,
# Behavior, NumberAnimation, ...): group 2 is then the target property.
ELEMENT_RE = re.compile(r"(?<![\w.])((?:[A-Za-z_]\w*\.)*[A-Z]\w*)(?:\s+on\s+([A-Za-z_][\w.]*))?\s*\{")
DECL_RE = re.compile(
    r"^\s*(?:(?:readonly|required|default)\s+)*property\s+([\w<>.]+)\s+(\w+)\s*(?::\s*(.*))?$",
    re.S,
)
BINDING_RE = re.compile(r"^\s*([A-Za-z_][\w.]*)\s*:\s*(.*)$", re.S)
CHILD_ELEMENT_RE = re.compile(r"^(?:[A-Za-z_]\w*\.)*[A-Z]\w*\s*\{")
PLAIN_FORMAT_RE = re.compile(r"^(?:Text|TextEdit|Label)\.PlainText$")
_PLAIN = r"(?:Text|TextEdit|Label)\.PlainText"
# Qt.binding(function () { return Text.PlainText }) or () => Text.PlainText.
QT_BINDING_PLAIN_RE = re.compile(
    rf"^Qt\.binding\s*\(\s*(?:function\s*\(\s*\)\s*\{{\s*return\s+{_PLAIN}\s*;?\s*\}}"
    rf"|\(\s*\)\s*=>\s*(?:{_PLAIN}|\{{\s*return\s+{_PLAIN}\s*;?\s*\}}))\s*\)$"
)


def is_plain_format(value: str) -> bool:
    value = _strip_parens(strip_comments(value)) if value else value
    return bool(PLAIN_FORMAT_RE.match(value) or QT_BINDING_PLAIN_RE.match(value))


# --- scanning ---------------------------------------------------------------


def scan(src: str) -> tuple[str, list[tuple[int, int]]]:
    """Blank out string contents and comments, keeping offsets and newlines.

    Quotes stay, so a masked string literal reads as "   ". Also returns the
    (start, end) offsets of every real comment (not "//" inside a string).
    """
    masked, comments, _ = scan_tokens(src)
    return masked, comments


def scan_tokens(src: str) -> tuple[str, list[tuple[int, int]], list[tuple[int, int]]]:
    """scan(), plus the (open quote, close quote) offsets of every closed
    string literal, as the scanner itself paired them."""
    out = list(src)
    comments: list[tuple[int, int]] = []
    strings: list[tuple[int, int]] = []
    i, n = 0, len(src)

    def blank(a: int, b: int) -> None:
        for k in range(a, b):
            if out[k] != "\n":
                out[k] = " "

    while i < n:
        c = src[i]
        if c == "/" and src.startswith("//", i):
            j = src.find("\n", i)
            j = n if j == -1 else j
            blank(i, j)
            comments.append((i, j))
            i = j
        elif c == "/" and src.startswith("/*", i):
            j = src.find("*/", i + 2)
            j = n if j == -1 else j + 2
            blank(i, j)
            comments.append((i, j))
            i = j
        elif c in "\"'`":
            j = i + 1
            while j < n and src[j] != c:
                if src[j] == "\\":
                    j += 1
                elif src[j] == "\n" and c != "`":
                    break
                j += 1
            blank(i + 1, min(j, n))
            if j < n and src[j] == c:
                strings.append((i, j))
            i = j + 1
        else:
            i += 1
    return "".join(out), comments, strings


def mask(src: str) -> str:
    return scan(src)[0]


def strip_comments(value: str) -> str:
    """Remove comments (not "//" inside strings) and surrounding whitespace."""
    _, comments = scan(value)
    out, last = [], 0
    for a, b in comments:
        out.append(value[last:a])
        last = b
    out.append(value[last:])
    return "".join(out).strip()


def match_brace(masked: str, open_idx: int) -> int:
    depth = 0
    for k in range(open_idx, len(masked)):
        ch = masked[k]
        if ch == "{":
            depth += 1
        elif ch == "}":
            depth -= 1
            if depth == 0:
                return k
    return len(masked) - 1


@dataclass
class Binding:
    name: str
    value: str  # original text, comments stripped
    line: int
    declared: bool = False
    type: str = ""  # declared property type
    offset: int = -1  # offset of the binding's name in the source


@dataclass
class Element:
    type: str
    line: int
    start: int  # offset of the opening brace
    end: int  # offset of the closing brace
    bindings: list[Binding] = field(default_factory=list)
    on: str = ""  # target property of `Type on prop { ... }`

    @property
    def short_type(self) -> str:
        return self.type.rsplit(".", 1)[-1]

    def get(self, name: str) -> Binding | None:
        for b in self.bindings:
            if b.name == name:
                return b
        return None


CONTINUES_AFTER = ("?", ":", "+", "-", "*", "/", "||", "&&", "??", ",", "(", "=", "!", "<", ">")
CONTINUES_BEFORE = ("?", ":", "+", "-", "*", "/", "||", "&&", "??", ".", ")")


def direct_statements(src: str, masked: str, body_start: int, body_end: int) -> list[tuple[int, int]]:
    """Split an element body into depth-0 statements: (start, end) offsets."""
    stmts: list[tuple[int, int]] = []
    depth = 0
    start = body_start
    k = body_start
    while k < body_end:
        ch = masked[k]
        if ch in "{([":
            depth += 1
        elif ch in "})]":
            depth -= 1
        elif depth == 0 and (ch == ";" or ch == "\n"):
            seg_masked = masked[start:k].strip()
            rest = masked[k + 1 : body_end].lstrip()
            joins = ch == "\n" and seg_masked and (
                seg_masked.endswith(CONTINUES_AFTER)
                and not seg_masked.endswith(("++", "--"))
                or rest.startswith(CONTINUES_BEFORE)
                and not rest.startswith(("//", "/*"))
            )
            if not joins:
                if seg_masked:
                    stmts.append((start, k))
                start = k + 1
        k += 1
    if masked[start:body_end].strip():
        stmts.append((start, body_end))
    return stmts


def parse_elements(src: str) -> list[Element]:
    masked = mask(src)
    elements: list[Element] = []
    for m in ELEMENT_RE.finditer(masked):
        open_idx = m.end() - 1
        close_idx = match_brace(masked, open_idx)
        el = Element(
            type=m.group(1),
            line=masked.count("\n", 0, m.start()) + 1,
            start=open_idx,
            end=close_idx,
            on=m.group(2) or "",
        )
        for a, b in direct_statements(src, masked, open_idx + 1, close_idx):
            seg_masked = masked[a:b]
            lead = len(seg_masked) - len(seg_masked.lstrip())
            line = masked.count("\n", 0, a + lead) + 1
            raw = src[a:b]
            decl = DECL_RE.match(seg_masked)
            if decl:
                value = raw[decl.start(3) :] if decl.group(3) is not None else ""
                el.bindings.append(Binding(decl.group(2), strip_comments(value), line, True, decl.group(1),
                                           a + decl.start(2)))
                continue
            bind = BINDING_RE.match(seg_masked)
            if not bind:
                continue
            value_masked = bind.group(2).strip()
            if CHILD_ELEMENT_RE.match(value_masked):
                # `contentItem: Text { ... }`: the child is parsed on its own;
                # record that the property is set.
                el.bindings.append(Binding(bind.group(1), "<element>", line, offset=a + bind.start(1)))
                continue
            el.bindings.append(Binding(bind.group(1), strip_comments(raw[bind.start(2) :]), line,
                                       offset=a + bind.start(1)))
        elements.append(el)
    return elements


# --- value checks -------------------------------------------------------------


def _balanced_call_end(expr: str, open_paren: int) -> int:
    """Index just past the ')' matching expr[open_paren] == '(' (or -1)."""
    masked = mask(expr)
    depth = 0
    for k in range(open_paren, len(masked)):
        if masked[k] == "(":
            depth += 1
        elif masked[k] == ")":
            depth -= 1
            if depth == 0:
                return k + 1
    return -1


def _strip_parens(expr: str) -> str:
    expr = expr.strip()
    while expr.startswith("(") and _balanced_call_end(expr, 0) == len(expr):
        expr = expr[1:-1].strip()
    return expr


def _split_top(expr: str, op: str) -> list[str] | None:
    masked = mask(expr)
    depth = 0
    parts, start = [], 0
    k = 0
    while k < len(masked):
        ch = masked[k]
        if ch in "([{":
            depth += 1
        elif ch in ")]}":
            depth -= 1
        elif depth == 0 and masked.startswith(op, k):
            parts.append(expr[start:k])
            start = k + len(op)
            k += len(op)
            continue
        k += 1
    if not parts:
        return None
    parts.append(expr[start:])
    return parts


def _split_ternary(expr: str) -> tuple[str, str, str] | None:
    masked = mask(expr)
    depth = 0
    q = -1
    nested = 0
    for k, ch in enumerate(masked):
        if ch in "([{":
            depth += 1
        elif ch in ")]}":
            depth -= 1
        elif depth == 0 and ch == "?" and not masked.startswith("??", k) and masked[k - 1 : k] != "?":
            if q == -1:
                q = k
            else:
                nested += 1
        elif depth == 0 and ch == ":" and q != -1:
            if nested:
                nested -= 1
            else:
                return expr[:q], expr[q + 1 : k], expr[k + 1 :]
    return None


STRING_LITERAL_RE = re.compile(r"""^(?:"(?:[^"\\\n]|\\.)*"|'(?:[^'\\\n]|\\.)*')$""")
I18N_CALL_RE = re.compile(r"^(?:strings|Commons\.I18n|I18n)\.(tn?)\s*\(")
SAFE_CALL_RE = re.compile(r"^Safe\.plain\s*\(")


def _i18n_args_safe(fn: str, args: str) -> bool:
    """t(key, fallback) / tn(key, count, fallback) with a literal key and
    fallback. Omarchy's Translations returns the fallback, or else the key
    itself, unchanged when the catalog has no entry, so a computed key
    (strings.t(cliMessage), strings.t("error.cli." + code)) or fallback could
    carry untrusted text. tn's count may be any expression."""
    parts = [strip_comments(a) for a in (_split_top(args, ",") or [args])]
    if parts and parts[-1] == "":
        parts.pop()  # trailing comma
    text_args = [parts[0]] if parts else []
    max_args = 3 if fn == "tn" else 2
    if len(parts) > max_args or not text_args:
        return False
    fallback_at = 2 if fn == "tn" else 1
    if len(parts) > fallback_at:
        text_args.append(parts[fallback_at])
    return all(STRING_LITERAL_RE.match(_strip_parens(a)) for a in text_args)


def is_safe_value(expr: str) -> bool:
    """True when the expression can't carry untrusted markup to an AutoText sink."""
    expr = _strip_parens(expr)
    if not expr:
        return True
    if STRING_LITERAL_RE.match(expr):
        return True
    m = SAFE_CALL_RE.match(expr)
    if m:
        # The whole expression must be the call: no .arg(), no + "...".
        return _balanced_call_end(expr, m.end() - 1) == len(expr)
    m = I18N_CALL_RE.match(expr)
    if m:
        end = _balanced_call_end(expr, m.end() - 1)
        if end != len(expr):
            return False
        return _i18n_args_safe(m.group(1), expr[m.end() : end - 1])
    tern = _split_ternary(expr)
    if tern:
        return is_safe_value(tern[1]) and is_safe_value(tern[2])
    for op in ("||", "??"):
        parts = _split_top(expr, op)
        if parts:
            return all(is_safe_value(p) for p in parts)
    return False


def uses_safe_plain(expr: str) -> bool:
    return re.search(r"(?<![\w.])Safe\.plain\s*\(", mask(expr)) is not None


# --- Omarchy sink derivation --------------------------------------------------


class UsageError(Exception):
    pass


def find_omarchy_ui(explicit: str | None) -> Path | None:
    if explicit:
        path = Path(explicit)
        if not (path / "qmldir").is_file():
            raise UsageError(f"--omarchy-ui {explicit}: no qmldir there (expected .../shell/Ui)")
        return path
    candidates = []
    if os.environ.get("OMARCHY_PATH"):
        candidates.append(Path(os.environ["OMARCHY_PATH"]) / "shell" / "Ui")
    candidates += [
        Path.home() / ".local/share/omarchy/shell/Ui",
        Path("/usr/share/omarchy/shell/Ui"),
    ]
    for c in candidates:
        if (c / "qmldir").is_file():
            return c
    return None


def _merge(table: dict[str, dict[str, str]], comp: str, prop: str, kind: str) -> bool:
    props = table.setdefault(comp, {})
    old = props.get(prop)
    if old == "autotext" or old == kind:
        return False
    props[prop] = kind  # autotext wins over plain
    return True


def derive_sinks(ui_dir: Path) -> dict[str, dict[str, str]]:
    """Map component -> {property: 'autotext' | 'plain'} for Omarchy's Ui/."""
    files = {}
    for path in sorted(ui_dir.glob("*.qml")):
        src = path.read_text(encoding="utf-8")
        elements = parse_elements(src)
        if elements:
            files[path.stem] = elements

    table: dict[str, dict[str, str]] = {}
    changed = True
    while changed:
        changed = False
        for comp, elements in files.items():
            root = elements[0]
            root_id = root.get("id")
            root_name = root_id.value if root_id else "root"
            declared = {b.name: b.type for b in root.bindings if b.declared}
            # Only text can carry markup: skip bool/int/color/... properties.
            # Undeclared names are inherited (Text.text, ToolTip.text).
            textual = {n for n, ty in declared.items() if ty in ("string", "var", "alias")}
            by_id = {b.value: el for el in elements for b in el.bindings if b.name == "id"}
            # Intermediate text properties declared below the root
            # (`Item { property string shown: root.label; Text { text: shown } }`).
            inner = {
                b.name: b.value
                for el in elements[1:]
                for b in el.bindings
                if b.declared and b.type in ("string", "var") and b.value
            }

            def direct_refs(value: str) -> tuple[set[str], set[str]]:
                """(root properties, intermediate properties) the value reads."""
                masked = mask(value)
                no_call = r"\b(?!\s*\()"
                refs = set(re.findall(rf"(?<![\w.]){re.escape(root_name)}\.(\w+){no_call}", masked))
                refs = {r for r in refs if r in textual or r not in declared}
                mids: set[str] = set()
                for name in textual:
                    if re.search(rf"(?<![\w.]){re.escape(name)}{no_call}", masked):
                        refs.add(name)
                for name in inner:
                    if re.search(rf"(?<![\w])(?:\w+\.)?{re.escape(name)}{no_call}", masked):
                        mids.add(name)
                return refs, mids

            def referenced(value: str) -> set[str]:
                refs, mids = direct_refs(value)
                # Follow one level: a root property bound to another
                # (`property string shown: label`), or an intermediate one.
                for name in list(refs):
                    b = root.get(name)
                    if b and b.declared and b.type != "alias" and b.value:
                        refs |= direct_refs(b.value)[0]
                for name in mids:
                    refs |= direct_refs(inner[name])[0]
                return refs

            def sink_kind(el: Element, prop: str) -> str | None:
                t = el.short_type
                if t in TEXT_TYPES and prop == "text":
                    fmt = el.get("textFormat")
                    return "plain" if fmt and PLAIN_FORMAT_RE.match(fmt.value) else "autotext"
                if t == "ToolTip" and prop == "text" and not el.get("contentItem"):
                    return "autotext"
                if t in table and t != comp:
                    return table[t].get(prop)
                return None

            # `property alias label: inner.text` hands the caller the sink.
            for b in root.bindings:
                if b.declared and b.type == "alias":
                    target = re.fullmatch(r"(\w+)\.(\w+)", b.value.strip())
                    if target and target.group(1) in by_id:
                        kind = sink_kind(by_id[target.group(1)], target.group(2))
                        if kind:
                            changed |= _merge(table, comp, b.name, kind)

            for el in elements:
                sinks: list[tuple[str, str]] = []  # (kind, value)
                if el is root:
                    kind = sink_kind(el, "text")
                    if kind and el.short_type in TEXT_TYPES | {"ToolTip"}:
                        changed |= _merge(table, comp, "text", kind)
                for b in el.bindings:
                    if b.declared or b.value == "<element>":
                        continue
                    kind = sink_kind(el, b.name)
                    if kind:
                        sinks.append((kind, b.value))
                for kind, value in sinks:
                    for prop in referenced(value):
                        changed |= _merge(table, comp, prop, kind)
    return table


def effective_sinks(ui_dir: Path | None) -> dict[str, dict[str, str]]:
    table = {c: dict(p) for c, p in AUDITED_SINKS.items()}
    if ui_dir is None:
        return table
    derived = derive_sinks(ui_dir)
    for comp, props in derived.items():
        for prop, kind in props.items():
            cur = table.setdefault(comp, {}).get(prop)
            if cur != "autotext":
                table[comp][prop] = kind
    return table


# --- linting ------------------------------------------------------------------


@dataclass
class Finding:
    path: str
    line: int
    rule: str
    message: str

    def __str__(self) -> str:
        return f"{self.path}:{self.line}: [{self.rule}] {self.message}"


# On the masked source: `textFormat =` and `textFormat:` (not `::`, `==`).
RICH_ASSIGN_RE = re.compile(r"(?<![\w$])textFormat\s*=(?![=>])")
RICH_BIND_RE = re.compile(r"(?<![\w$])textFormat\s*:(?!:)")
SET_PROPERTY_RE = re.compile(r"(?<![\w$])setProperty\s*\(\s*$")
TOOLTIP_SHOW_RE = re.compile(r"(?<![\w.])ToolTip\.show\s*\(")


def line_of(src: str, offset: int) -> int:
    return src.count("\n", 0, offset) + 1


def expr_end(masked: str, start: int) -> int:
    """End offset of the expression starting at `start`: the first depth-0
    `;` or `,`, an unmatched closing bracket, or a line break that doesn't
    continue the expression (same rule as element bodies)."""
    depth = 0
    k = start
    while k < len(masked):
        ch = masked[k]
        if ch in "([{":
            depth += 1
        elif ch in ")]}":
            if depth == 0:
                return k
            depth -= 1
        elif depth == 0 and ch in ";,":
            return k
        elif depth == 0 and ch == "\n":
            seg = masked[start:k].strip()
            rest = masked[k + 1 :].lstrip()
            joins = seg and (
                seg.endswith(CONTINUES_AFTER) and not seg.endswith(("++", "--"))
                or rest.startswith(CONTINUES_BEFORE) and not rest.startswith(("//", "/*"))
            )
            if not joins:
                return k
        k += 1
    return k


def string_literals(src: str) -> list[tuple[int, int, str]]:
    """(open quote, close quote, content) of every string literal in code,
    paired by the same scanner that masks the source."""
    return [(q, close, src[q + 1 : close]) for q, close in scan_tokens(src)[2]]


def lint_source(src: str, path: str, sinks: dict[str, dict[str, str]]) -> list[Finding]:
    masked, comments = scan(src)
    # Lines carrying the marker in a real comment (not inside a string).
    marker_lines = {line_of(src, a) for a, b in comments if SUPPRESS in src[a:b]}
    findings: list[Finding] = []
    # text-format findings the marker may waive: (finding, element text is literal)
    waivable: list[tuple[Finding, bool]] = []

    def add(line: int, rule: str, message: str) -> None:
        findings.append(Finding(path, line, rule, message))

    # Offsets of `textFormat:` bindings the element pass already checked.
    format_offsets: set[int] = set()

    def check_values(el: Element, what: str) -> None:
        """A value source, interceptor, Binding, PropertyAction or animation
        that targets textFormat: every value it can apply must be plain."""
        values = [b for b in (el.get("value"), el.get("from"), el.get("to")) if b]
        for b in values:
            if not is_plain_format(b.value):
                add(b.line, "rich-format",
                    f"{what} sets textFormat to {b.value}, which renders markup; use Text.PlainText")
        if el.on and not values:
            # Behavior on textFormat, or an animation with no to/from: it
            # only exists to change the format after creation.
            add(el.line, "rich-format", f"{what} changes textFormat after creation; remove it")

    for el in parse_elements(src):
        t = el.short_type
        fmt = el.get("textFormat")
        fmt_plain = bool(fmt and PLAIN_FORMAT_RE.match(fmt.value))

        # `textFormat:` set on the element itself, also in a PropertyChanges.
        # (`label.textFormat:` and `label { textFormat: }` are left to the
        # source scan below.)
        if fmt:
            format_offsets.add(fmt.offset)
            if not is_plain_format(fmt.value):
                add(fmt.line, "rich-format", f"textFormat: {fmt.value} renders markup; use Text.PlainText")
        # `Binding on textFormat { value: ... }`, `Behavior on textFormat`,
        # `NumberAnimation on textFormat { to: ... }`.
        if el.on.rsplit(".", 1)[-1] == "textFormat":
            check_values(el, f"{t} on {el.on}")
        # Binding / PropertyAction / PropertyAnimation with
        # `property: "textFormat"` or `properties: "x,textFormat"`.
        elif any(
            b and STRING_LITERAL_RE.match(_strip_parens(b.value))
            and "textFormat" in (n.strip() for n in _strip_parens(b.value)[1:-1].split(","))
            for b in (el.get("property"), el.get("properties"))
        ):
            check_values(el, t)
        # `property alias fmt: label.textFormat` hands the format to callers.
        for b in el.bindings:
            if b.declared and b.type == "alias" and re.fullmatch(r"[\w.]+\.textFormat", b.value.strip()):
                add(b.line, "rich-format", f"alias {b.name} exposes {b.value.strip()}; don't alias textFormat")

        text_binding = el.get("text")
        literal = text_binding is None or bool(STRING_LITERAL_RE.match(_strip_parens(text_binding.value)))
        if t in TEXT_TYPES and not fmt:
            f = Finding(path, el.line, "text-format", f"{t} without `textFormat: Text.PlainText` (use PlainText)")
            waivable.append((f, literal))
        if t == "ToolTip" and not el.get("contentItem"):
            f = Finding(path, el.line, "text-format", "ToolTip's default contentItem is AutoText; use PanelToolTip")
            waivable.append((f, literal))

        plain_sink = t in PLUGIN_PLAIN_TYPES or (t in TEXT_TYPES and fmt_plain)
        text = el.get("text")
        if plain_sink and text and uses_safe_plain(text.value):
            add(text.line, "double-escape", f"Safe.plain() into a plain-text {t} shows entities; bind the raw value")

        comp_sinks = sinks.get(t, {}) if t not in PLUGIN_PLAIN_TYPES and t not in TEXT_TYPES else {}
        for b in el.bindings:
            if b.declared or b.value == "<element>":
                continue
            kind = comp_sinks.get(b.name)
            if b.name in ATTACHED_AUTOTEXT:
                kind = "autotext"
            if kind == "autotext" and not is_safe_value(b.value):
                add(b.line, "autotext-sink",
                    f"{t}.{b.name} renders AutoText; wrap the value in Safe.plain(...)")
            elif kind == "plain" and uses_safe_plain(b.value):
                add(b.line, "double-escape",
                    f"{t}.{b.name} already renders plain text; Safe.plain() would show entities")

    # Everything else that sets textFormat: `label.textFormat = X`,
    # `label { textFormat: X }` in a PropertyChanges, `{ textFormat: X }`
    # object literals, `x["textFormat"] = X`, `x.setProperty("textFormat", X)`.
    def check_format(at: int, value_start: int, shown: str) -> None:
        value = strip_comments(src[value_start : expr_end(masked, value_start)])
        if not is_plain_format(value):
            add(line_of(src, at), "rich-format",
                f"{shown.format(value)} renders markup; use Text.PlainText")

    for m in RICH_ASSIGN_RE.finditer(masked):
        check_format(m.start(), m.end(), "textFormat = {}")
    for m in RICH_BIND_RE.finditer(masked):
        if m.start() not in format_offsets:
            check_format(m.start(), m.end(), "textFormat: {}")
    for q, close, text in string_literals(src):
        if text != "textFormat":
            continue
        after = masked[close + 1 :]
        if re.match(r"\s*:(?!:)", after):  # { "textFormat": X }
            check_format(q, close + 1 + re.match(r"\s*:", after).end(), '"textFormat": {}')
        elif re.match(r"\s*\]\s*=(?![=>])", after) and masked[max(0, q - 64) : q].rstrip().endswith("["):
            check_format(q, close + 1 + re.match(r"\s*\]\s*=", after).end(), '["textFormat"] = {}')
        elif SET_PROPERTY_RE.search(masked[max(0, q - 64) : q]) and re.match(r"\s*,", after):
            check_format(q, close + 1 + re.match(r"\s*,", after).end(), 'setProperty("textFormat", {})')

    # `ToolTip.show(name)`.
    for m in TOOLTIP_SHOW_RE.finditer(masked):
        end = _balanced_call_end(src, m.end() - 1)
        args = src[m.end() : end - 1] if end > 0 else src[m.end() :]
        first = (_split_top(args, ",") or [args])[0]
        if not is_safe_value(strip_comments(first)):
            add(line_of(src, m.start()), "autotext-sink",
                "ToolTip.show() renders AutoText; pass a literal, strings.t(...) or Safe.plain(...)")

    # The marker waives one text-format finding: the only one anchored on its
    # line, and only when the element's text is a literal (a glyph).
    per_line: dict[int, int] = {}
    for f, _ in waivable:
        per_line[f.line] = per_line.get(f.line, 0) + 1
    for f, is_literal in waivable:
        if f.line in marker_lines:
            if per_line[f.line] == 1 and is_literal:
                continue
            reason = "its text isn't a literal" if not is_literal else "several elements share the line"
            f = Finding(f.path, f.line, f.rule, f"{f.message}; `{SUPPRESS}` ignored: {reason}")
        findings.append(f)
    findings.sort(key=lambda f: f.line)
    return findings


def default_files(root: Path) -> list[Path]:
    files = [p for p in sorted(root.glob("*.qml")) if p.name not in LEGACY_V1_FILES]
    files += sorted((root / "ui").glob("**/*.qml"))
    return [p for p in files if "tests" not in p.relative_to(root).parts]


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("files", nargs="*", help="QML files to lint (default: the plugin's own QML)")
    ap.add_argument("--omarchy-ui", help="Omarchy shell Ui/ directory to derive sinks from")
    ap.add_argument("--no-omarchy", action="store_true", help="use only the audited sink table")
    ap.add_argument("--audit", action="store_true", help="print the component sink table and exit")
    args = ap.parse_args(argv)

    try:
        ui_dir = None if args.no_omarchy else find_omarchy_ui(args.omarchy_ui)
    except UsageError as e:
        print(f"lint-text: {e}", file=sys.stderr)
        return 2
    if not args.no_omarchy and ui_dir is None:
        print("lint-text: Omarchy shell Ui/ not found; using the audited sink table", file=sys.stderr)
    sinks = effective_sinks(ui_dir)

    if args.audit:
        print(f"source: {ui_dir or 'audited table only'}")
        for comp in sorted(sinks):
            for prop in sorted(sinks[comp]):
                print(f"  {comp}.{prop}: {sinks[comp][prop]}")
        return 0

    files = [Path(f) for f in args.files] if args.files else default_files(REPO_ROOT)
    findings: list[Finding] = []
    for path in files:
        try:
            src = path.read_text(encoding="utf-8")
        except OSError as e:
            print(f"lint-text: {path}: {e}", file=sys.stderr)
            return 2
        try:
            shown = str(path.resolve().relative_to(REPO_ROOT))
        except ValueError:
            shown = str(path)
        findings += lint_source(src, shown, sinks)

    for f in findings:
        print(f)
    if findings:
        print(f"lint-text: {len(findings)} problem(s) in {len(files)} file(s)", file=sys.stderr)
        return 1
    print(f"lint-text: {len(files)} file(s) OK")
    return 0


if __name__ == "__main__":
    sys.exit(main())
