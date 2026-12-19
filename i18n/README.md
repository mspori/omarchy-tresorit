# Translations

Every string the plugin shows comes from a catalog in this folder. Only
`en.json` ships, but no user-visible text is hard-coded, so a language can be
added later as one more file (`de.json`, `pt-BR.json`, … using the codes in
`$OMARCHY_PATH/default/i18n/locales.json`) without touching the code. A key
missing from a translation falls back to the base language, then to English,
then to the key itself.

`tools/lint-i18n.js` (run by `tools/check.sh`) keeps the catalogs and the code
in step. Run it after adding or removing a string:

```bash
node tools/lint-i18n.js
```

## Reading strings in QML

From a file in `ui/` (a top-level file such as `Panel.qml` uses
`Qt.resolvedUrl("i18n")`):

```qml
import qs.Commons as Commons

Item {
  Commons.Translations { id: strings; directory: Qt.resolvedUrl("..") + "i18n" }

  PlainText { text: strings.t("tabs.tresors") }
  PlainText {
    text: strings.tn("phase.syncing", count).arg(Commons.I18n.formatNumber(count))
  }
}
```

- Use `strings.t(key)` for plain strings and `strings.tn(key, count)` for
  plurals. The lint fails if a call uses the wrong one for the entry.
- Keep the call inside a binding, so switching language re-renders it.
- Write the key as a string literal wherever you can; that is what the lint
  checks.
- Omarchy's own catalog (`Commons.I18n.t`) is not ours: it can rename keys in
  any update. Use it only for numbers and dates (below).

## Keys

Keys are flat, `namespace.lowerCamelName`. Don't nest objects: the only object
values are plural entries. Namespaces:

| Namespace | For |
|---|---|
| `hero.*` | panel header |
| `phase.*` | hero status line, one per snapshot phase |
| `tabs.*` | tab labels |
| `tresor.*` | tresor rows and their actions |
| `activity.*` | activity tab |
| `setup.*` | sign-in / install / start cards |
| `account.*`, `drive.*` | account section, Tresorit Drive row |
| `confirm.*` | confirmation dialogs |
| `notify.*` | desktop notifications |
| `tooltip.*` | bar button tooltip, one per bar status |
| `action.*` | generic buttons (Open, Cancel, Retry, …) |
| `error.cli.*` | CLI error codes: `error.cli.<lowerCamel without the CLI prefix>` |
| `error.plugin.*` | helper-side error codes (`plugin.timeout` → `error.plugin.timeout`) |
| `time.*` | relative times |

`hero.title` is "Tresorit", a brand name that isn't translated. It is still a
key so the catalog covers every visible string.

## Plurals

A string that contains a count is a plural entry: an object keyed by CLDR
category. `en.json` needs `one` and `other`; a translation needs `other` plus
whatever its language uses (`zero`, `one`, `two`, `few`, `many`). The rules
are in `$OMARCHY_PATH/shell/Commons/Plural.js`.

```json
"time.daysAgo": { "one": "%1 day ago", "other": "%1 days ago" }
```

Every form keeps the same placeholders: write `"%1 file"`, not `"One file"`,
because in many languages the `one` form covers 21, 31, … too.

## Placeholders

- Fill values with `%1`, `%2`, … and `.arg()`:
  `strings.t("tresor.syncedTo").arg(path)`. Number them from `%1` without
  gaps. A translation uses the same placeholders as English, in any order.
- Never build a sentence from translated pieces
  (`strings.t("a") + " " + name + strings.t("b")`): other languages reorder
  words. Make one string with placeholders instead.
- Format numbers with `Commons.I18n.formatNumber(n)` before `.arg()`, and
  dates with `Qt.locale(Commons.I18n.formatLocale)`.
- Names that come from the user or the CLI (tresor names, paths, emails) are
  only ever placeholder values, and are shown as plain text.

## Notes for translators

Keys whose placeholders are whole translated phrases rather than plain values:

- `hero.syncingWithErrors` (`"%1 · %2"`): the hero line while files sync and
  some fail. `%1` is the translated `phase.syncing` ("Syncing 12 files"),
  `%2` the translated `hero.errorCount` ("2 errors"); each already carries its
  own number and plural form. Reorder or change the separator as your
  language needs.
- `tresor.meta` (`"%1 · %2"`): a tresor row's second line. `%1` is the
  folder path, `%2` the translated row status ("Up to date", "3 files left").

## Keys built at runtime

Some keys come from data, such as the hero line for the snapshot's phase.
Prefer a table of whole literal keys over gluing a key together: the lint
then checks every key in the table, and counts it as used.

```js
// Model.js
var PHASE_KEYS = { idle: "phase.idle", syncing: "phase.syncing", /* … */ }
function heroMeta(snapshot) {
  // count only for the phases whose entry is a plural
  return { key: PHASE_KEYS[snapshot.phase], count: snapshot.phase === "syncing" ? filesLeft : undefined }
}
```

```qml
text: meta.count === undefined ? strings.t(meta.key)
    : strings.tn(meta.key, meta.count).arg(Commons.I18n.formatNumber(meta.count))
```

Mind the kind of entry: `phase.error` and `phase.syncing` are plurals and
need `tn(key, count).arg(…)`, while the other phases are plain strings read
with `t()`. A blanket `strings.t("phase." + phase)` would show "%1 files
can't sync" with the `%1` left in. The catalog keeps the §11 shape (one
`phase.*` entry per phase); the lookup decides `t` or `tn`.

When a key really is built at runtime (`"phase." + x`, `` `phase.${x}` ``),
the lint can't see which keys it reads, so list them in `i18n/.dynamic-keys`,
one per line: an exact key or a prefix wildcard such as `phase.*`. Lines
starting with `#` are comments.

- A call that builds a key from a literal prefix fails the lint unless a
  wildcard covers that prefix.
- Keys matched by the list don't count as unused.
- Keep the list short, and list exact keys rather than a wildcard where you
  can. The lint warns when a line matches no key, or when every key it
  matches is already used as a literal, so stale lines get removed.

Keys the helper sends back in error results (`error.cli.*`,
`error.plugin.*`) don't need listing: once `helper.py` exists the lint runs
`python3 -I -B helper.py --list-message-keys` (one key per line on stdout,
exit 0), requires each key to be in `en.json`, and counts them as used. A
helper that crashes, exits non-zero or hangs fails the lint.

## What the lint checks

1. Every `i18n/*.json` is a flat JSON object with no duplicate keys, whose
   values are non-empty strings or plural objects as above.
2. Every key looked up in `*.qml`, `ui/**/*.qml`, `ui/**/*.js` and
   `Model.js` exists in `en.json`, and every `en.json` key is used or
   allowlisted. Lookups are `t`, `tn`, `tr`, `trn` and `qsTr` calls, bare or
   on any receiver (`strings.t`, `deps.tr`, …) except Omarchy's `I18n`, and
   `plural(fn, "key", count)`. Every literal that is a value of the key
   argument counts, so both branches of `ok ? "a.x" : "a.y"` are checked.
   `tn`/`trn`/`plural` must read a plural entry and the others a plain one.
3. Safety net: any string literal in those files shaped like a key of our
   namespaces (`phase.…`, `tresor.…`, … from the table above) must exist in
   `en.json`, even when an allowlist wildcard covers its namespace
   (wildcards only excuse prefixes like `"phase." + x`). Such literals also count as
   uses, which is what makes key tables like `PHASE_KEYS` work.
4. Every key from `helper.py --list-message-keys` exists in `en.json`.
5. Placeholders (`%1`, and Qt's locale-aware `%L1`) agree across plural
   forms and with `en.json`, and have no gaps. Translations contain no keys
   that `en.json` lacks.

Limits: comments and regex literals are skipped with the usual heuristics.
A regex right after `)` or `}` is read as a division; if such a regex
contains a quote or `//`, the scan of the rest of that line can go wrong.
