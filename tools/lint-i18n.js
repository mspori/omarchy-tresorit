#!/usr/bin/env node
// Keep the translation catalogs in i18n/ in step with the code.
//
//   node tools/lint-i18n.js
//
// Checks, and exits 1 with a list of problems if any fail:
//   1. Every i18n/*.json is valid JSON: one flat object without duplicate
//      keys, whose values are non-empty strings or plural objects keyed by
//      CLDR category with at least "other" ("one" too in en.json).
//   2. Every key the code looks up exists in en.json, and every en.json key
//      is used somewhere or listed in i18n/.dynamic-keys (keys built at
//      runtime; `prefix.*` wildcards allowed). Lookups are t/tn/tr/trn/qsTr
//      calls on any receiver but Omarchy's I18n, and plural(fn, "key", n);
//      every literal that is a value of the key argument counts (ternary
//      branches, ||). As a safety net, any string literal shaped like a key
//      of our namespaces (contracts §13) must exist too, wildcards or not.
//   3. Once helper.py exists, every key `helper.py --list-message-keys`
//      prints exists in en.json.
//   4. Placeholders %1…%n agree across the plural forms of an entry, have no
//      gaps, and a translation uses the same ones as en.json.
// Warnings (stale allowlist lines) are printed but don't fail the run.
//
// No dependencies; the functions are exported for tests/js/test_lint_i18n.js.

"use strict";

var fs = require("fs");
var path = require("path");
var childProcess = require("child_process");

var PLURAL_CATEGORIES = ["zero", "one", "two", "few", "many", "other"];
var BASE_LANGUAGE = "en";

// ---------------------------------------------------------------------------
// Catalogs

// Top-level keys of a JSON object in source order, duplicates included.
// Assumes the text already parsed as JSON.
function topLevelKeys(text) {
  var keys = [];
  var depth = 0;
  var i = 0;
  while (i < text.length) {
    var c = text[i];
    if (c === '"') {
      var end = i + 1;
      while (end < text.length && text[end] !== '"') end += text[end] === "\\" ? 2 : 1;
      var raw = text.slice(i, end + 1);
      i = end + 1;
      if (depth === 1) {
        var j = i;
        while (j < text.length && /\s/.test(text[j])) j++;
        if (text[j] === ":") keys.push(JSON.parse(raw));
      }
      continue;
    }
    if (c === "{" || c === "[") depth++;
    else if (c === "}" || c === "]") depth--;
    i++;
  }
  return keys;
}

function placeholders(value) {
  var found = {};
  var re = /%L?(\d+)/g; // %L1 is Qt's locale-aware form of %1
  var m;
  while ((m = re.exec(value)) !== null) found[Number(m[1])] = true;
  return Object.keys(found).map(Number).sort(function (a, b) { return a - b; });
}

function sameList(a, b) {
  return a.length === b.length && a.every(function (v, i) { return v === b[i]; });
}

function formatPlaceholders(list) {
  return list.length ? list.map(function (n) { return "%" + n; }).join(" ") : "none";
}

// Placeholder set of a catalog value (the union over plural forms).
function valuePlaceholders(value) {
  if (typeof value === "string") return placeholders(value);
  var all = {};
  Object.keys(value).forEach(function (form) {
    placeholders(value[form]).forEach(function (n) { all[n] = true; });
  });
  return Object.keys(all).map(Number).sort(function (a, b) { return a - b; });
}

// Parse and validate one catalog. Returns { entries, problems }; entries is
// null when the file isn't usable at all.
function checkCatalog(name, text, language) {
  var problems = [];
  var parsed;
  try {
    parsed = JSON.parse(text);
  } catch (e) {
    return { entries: null, problems: [name + ": invalid JSON: " + e.message] };
  }
  if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) {
    return { entries: null, problems: [name + ": must be a JSON object"] };
  }

  var seen = {};
  topLevelKeys(text).forEach(function (key) {
    if (seen[key] === 1) problems.push(name + ": duplicate key " + JSON.stringify(key));
    seen[key] = (seen[key] || 0) + 1;
  });

  var entries = {};
  Object.keys(parsed).forEach(function (key) {
    var value = parsed[key];
    var where = name + ": " + key;
    if (key.trim() === "" || /\s/.test(key)) {
      problems.push(name + ": bad key " + JSON.stringify(key) + " (empty or contains whitespace)");
      return;
    }
    if (typeof value === "string") {
      if (value.trim() === "") problems.push(where + ": empty string");
    } else if (value && typeof value === "object" && !Array.isArray(value)) {
      var forms = Object.keys(value);
      var ok = true;
      forms.forEach(function (form) {
        if (PLURAL_CATEGORIES.indexOf(form) < 0) {
          problems.push(where + ": unknown plural form " + JSON.stringify(form) +
            " (use " + PLURAL_CATEGORIES.join(", ") + "); nested objects aren't allowed, keys are flat");
          ok = false;
        } else if (typeof value[form] !== "string" || value[form].trim() === "") {
          problems.push(where + "." + form + ": must be a non-empty string");
          ok = false;
        }
      });
      if (forms.indexOf("other") < 0) {
        problems.push(where + ": plural entry needs an \"other\" form");
        ok = false;
      }
      if (language === BASE_LANGUAGE && forms.indexOf("one") < 0) {
        problems.push(where + ": plural entry in en.json needs a \"one\" form");
        ok = false;
      }
      if (ok) {
        var ref = placeholders(value.other);
        forms.forEach(function (form) {
          var got = placeholders(value[form]);
          if (!sameList(got, ref)) {
            problems.push(where + ": placeholders differ between plural forms (" +
              form + ": " + formatPlaceholders(got) + ", other: " + formatPlaceholders(ref) + ")");
          }
        });
      }
    } else {
      problems.push(where + ": value must be a string or a plural object");
      return;
    }
    var list = valuePlaceholders(value);
    if (list.length && !sameList(list, list.map(function (_, i) { return i + 1; }))) {
      problems.push(where + ": placeholders must run %1…%" + list.length +
        " without gaps (found " + formatPlaceholders(list) + ")");
    }
    entries[key] = value;
  });
  return { entries: entries, problems: problems };
}

// A translation against en.json: no orphan keys, same placeholders, same kind.
function compareToBase(name, entries, base) {
  var problems = [];
  Object.keys(entries).forEach(function (key) {
    if (!Object.prototype.hasOwnProperty.call(base, key)) {
      problems.push(name + ": " + key + ": not in en.json");
      return;
    }
    var plural = typeof entries[key] === "object";
    if (plural !== (typeof base[key] === "object")) {
      problems.push(name + ": " + key + ": is " + (plural ? "a plural" : "a plain string") +
        " but en.json has " + (plural ? "a plain string" : "a plural"));
      return;
    }
    var got = valuePlaceholders(entries[key]);
    var want = valuePlaceholders(base[key]);
    if (!sameList(got, want)) {
      problems.push(name + ": " + key + ": placeholders " + formatPlaceholders(got) +
        " don't match en.json (" + formatPlaceholders(want) + ")");
    }
  });
  return problems;
}

// ---------------------------------------------------------------------------
// Dynamic-keys allowlist

function parseDynamicKeys(text) {
  var patterns = [];
  String(text || "").split(/\r?\n/).forEach(function (line, i) {
    var entry = line.replace(/#.*/, "").trim();
    if (entry) patterns.push({ pattern: entry, line: i + 1 });
  });
  return patterns;
}

function matchesPattern(key, pattern) {
  if (pattern.slice(-1) === "*") return key.indexOf(pattern.slice(0, -1)) === 0;
  return key === pattern;
}

function isDynamic(key, patterns) {
  return patterns.some(function (p) { return matchesPattern(key, p.pattern); });
}

// ---------------------------------------------------------------------------
// Source scanning

var REGEX_KEYWORDS = ["return", "typeof", "instanceof", "in", "of", "new", "delete", "void",
  "throw", "case", "do", "else", "yield", "await"];

// Can a "/" at source[i] start a regex literal? Decided by the previous
// significant character or keyword, the usual heuristic: after an operand
// (identifier, number, ")" or "]") it's a division.
function regexAllowed(source, i) {
  var j = i - 1;
  while (j >= 0 && /\s/.test(source[j])) j--;
  if (j < 0) return true;
  var c = source[j];
  if ("(,=:[!&|?{};+-*%<>~^".indexOf(c) >= 0) return true;
  if (/[\w$]/.test(c)) {
    var k = j;
    while (k >= 0 && /[\w$]/.test(source[k])) k--;
    return REGEX_KEYWORDS.indexOf(source.slice(k + 1, j + 1)) >= 0;
  }
  return false;
}

// End index (exclusive, flags included) of the regex literal starting at
// source[start], or -1 if it isn't one (no closing "/" on the line).
function regexEnd(source, start) {
  var inClass = false;
  for (var i = start + 1; i < source.length; i++) {
    var c = source[i];
    if (c === "\n") return -1;
    if (c === "\\") { i++; continue; }
    if (c === "[") inClass = true;
    else if (c === "]") inClass = false;
    else if (c === "/" && !inClass) {
      i++;
      while (i < source.length && /[a-z]/i.test(source[i])) i++;
      return i;
    }
  }
  return -1;
}

// Replace comments with spaces and regex literals with "0"s (newlines kept,
// so offsets and line numbers stay valid). String and template literals are
// kept as they are. Regex detection is the usual previous-token heuristic;
// a regex right after "}" or ")" is read as division, which only matters if
// that regex holds a quote or "//".
function blankComments(source) {
  var out = source.split("");
  var i = 0;
  var n = source.length;
  while (i < n) {
    var c = source[i];
    var next = source[i + 1];
    if (c === '"' || c === "'" || c === "`") {
      i++;
      while (i < n && source[i] !== c) {
        if (source[i] === "\\") i++;
        else if (c !== "`" && source[i] === "\n") break;
        i++;
      }
      i++;
    } else if (c === "/" && next === "/") {
      while (i < n && source[i] !== "\n") out[i++] = " ";
    } else if (c === "/" && next === "*") {
      var end = source.indexOf("*/", i + 2);
      end = end < 0 ? n : end + 2;
      for (; i < end; i++) if (out[i] !== "\n") out[i] = " ";
    } else if (c === "/" && regexAllowed(source, i)) {
      var stop = regexEnd(source, i);
      if (stop < 0) { i++; continue; }
      for (; i < stop; i++) out[i] = "0";
    } else {
      i++;
    }
  }
  return out.join("");
}

function lineAt(source, index) {
  return source.slice(0, index).split("\n").length;
}

// Decode the escape sequence whose backslash is at source[i].
// Returns { text, next }.
function decodeEscape(source, i) {
  var e = source[i + 1];
  var simple = { n: "\n", t: "\t", r: "\r", b: "\b", f: "\f", v: "\v" };
  if (Object.prototype.hasOwnProperty.call(simple, e)) return { text: simple[e], next: i + 2 };
  if (e === "0" && !/[0-9]/.test(source[i + 2] || "")) return { text: "\0", next: i + 2 };
  if (e === "x" && /^[0-9a-fA-F]{2}$/.test(source.slice(i + 2, i + 4))) {
    return { text: String.fromCharCode(parseInt(source.slice(i + 2, i + 4), 16)), next: i + 4 };
  }
  if (e === "u") {
    if (source[i + 2] === "{") {
      var close = source.indexOf("}", i + 3);
      var hex = close < 0 ? "" : source.slice(i + 3, close);
      if (/^[0-9a-fA-F]{1,6}$/.test(hex) && parseInt(hex, 16) <= 0x10ffff) {
        return { text: String.fromCodePoint(parseInt(hex, 16)), next: close + 1 };
      }
    } else if (/^[0-9a-fA-F]{4}$/.test(source.slice(i + 2, i + 6))) {
      return { text: String.fromCharCode(parseInt(source.slice(i + 2, i + 6), 16)), next: i + 6 };
    }
  }
  if (e === "\r" && source[i + 2] === "\n") return { text: "", next: i + 3 }; // line continuation
  if (e === "\n" || e === "\r") return { text: "", next: i + 2 };
  return { text: e === undefined ? "" : e, next: i + 2 };
}

// Read the string literal starting at source[start]. Returns
// { value, end, dynamicPrefix } or null; a template literal with ${…}
// yields value null and its leading text as dynamicPrefix.
function readStringLiteral(source, start) {
  var quote = source[start];
  if (quote !== '"' && quote !== "'" && quote !== "`") return null;
  var value = "";
  var i = start + 1;
  var dynamic = false;
  var prefix = null;
  while (i < source.length && source[i] !== quote) {
    if (source[i] === "\\") {
      var esc = decodeEscape(source, i);
      if (!dynamic) value += esc.text;
      i = esc.next;
      continue;
    }
    if (quote === "`" && source[i] === "$" && source[i + 1] === "{") {
      if (!dynamic) prefix = value;
      dynamic = true;
      // Skip the ${…} expression, including nested braces and strings.
      var depth = 0;
      i += 1;
      while (i < source.length) {
        var c = source[i];
        if (c === '"' || c === "'" || c === "`") {
          var inner = readStringLiteral(source, i);
          i = inner ? inner.end : i + 1;
          continue;
        }
        if (c === "{") depth++;
        else if (c === "}" && --depth === 0) { i++; break; }
        i++;
      }
      continue;
    }
    if (quote !== "`" && source[i] === "\n") return null;
    if (!dynamic) value += source[i];
    i++;
  }
  if (i >= source.length) return null;
  return { value: dynamic ? null : value, end: i + 1, dynamicPrefix: prefix };
}

// Every string literal in comment-blanked code, in order:
// [{ value, dynamicPrefix, start, end }].
function stringLiterals(code) {
  var out = [];
  var i = 0;
  while (i < code.length) {
    var c = code[i];
    if (c === '"' || c === "'" || c === "`") {
      var lit = readStringLiteral(code, i);
      if (!lit) { i++; continue; }
      out.push({ value: lit.value, dynamicPrefix: lit.dynamicPrefix, start: i, end: lit.end });
      i = lit.end;
    } else {
      i++;
    }
  }
  return out;
}

function prevSignificant(code, index, floor) {
  var j = index - 1;
  while (j >= floor && /\s/.test(code[j])) j--;
  return j >= floor ? j : -1;
}

function nextSignificant(code, index) {
  var j = index;
  while (j < code.length && /\s/.test(code[j])) j++;
  return j;
}

// The literals in one call argument that are read as keys. The argument
// starts at code[start] and ends at the first "," or ")" outside brackets.
// A literal counts when it is a value of the argument itself: alone, or a
// branch of ?:, ||, && and plain grouping parentheses. Literals inside a
// nested call or object, compared with ==/</>, or glued to text with "+" on
// their left are not keys. One with "+" on its right is the prefix of a key
// built at runtime, as is the text before ${ in a template.
// Returns { uses: [{ value, start }], prefixes: [{ value, start }], end }.
function argumentKeys(code, start) {
  var uses = [];
  var prefixes = [];
  var stack = []; // "group" or "other" for each open bracket
  var i = start;
  while (i < code.length) {
    var c = code[i];
    if (c === '"' || c === "'" || c === "`") {
      var lit = readStringLiteral(code, i);
      if (!lit) { i++; continue; }
      var inValuePosition = stack.every(function (s) { return s === "group"; });
      var p = prevSignificant(code, i, start);
      var before = p < 0 ? "" : code[p];
      var n = nextSignificant(code, lit.end);
      var after = code[n] || "";
      var after2 = code.slice(n, n + 2);
      var compared = (before !== "" && "=<>".indexOf(before) >= 0) ||
        after2 === "==" || after2 === "!=" || after === "<" || after === ">" ||
        /^in[^\w$]/.test(code.slice(n, n + 3));
      if (inValuePosition && before !== "+" && !compared && after !== "." && after !== "[") {
        if (lit.dynamicPrefix !== null) prefixes.push({ value: lit.dynamicPrefix, start: i });
        else if (after === "+") prefixes.push({ value: lit.value, start: i });
        else uses.push({ value: lit.value, start: i });
      }
      i = lit.end;
      continue;
    }
    if (c === "(" || c === "[" || c === "{") {
      var q = prevSignificant(code, i, 0);
      var grouping = c === "(" && (q < 0 || !/[\w$)\]]/.test(code[q]));
      stack.push(grouping ? "group" : "other");
    } else if (c === ")" || c === "]" || c === "}") {
      if (!stack.length) break;
      stack.pop();
    } else if (c === "," && !stack.length) {
      break;
    }
    i++;
  }
  return { uses: uses, prefixes: prefixes, end: i };
}

// Lookup calls: t, tn, tr, trn, qsTr and plural, bare or on any receiver
// (strings.t, deps.tr, opts.trn, Model.plural, …) except Omarchy's own
// catalog (I18n.t, Commons.I18n.tr). For plural(fn, "key", count) the key
// is the second argument; for the others the first.
var CALL_RE = /(?:^|[^\w$.])((?:[A-Za-z_$][\w$]*\s*\.\s*)*)(qsTr|plural|trn|tr|tn|t)\s*\(/g;

// Words that make NAME( a declaration, not a call.
var DECLARATION_RE = /(?:^|[^\w$])function\s*$/;

// Returns { uses: [{ key, kind, file, line }], prefixes: [{ prefix, file, line }] }.
// kind is "t" (plain lookup) or "tn" (plural lookup).
function extractKeys(source, file) {
  var code = blankComments(source);
  var uses = [];
  var prefixes = [];
  var m;
  CALL_RE.lastIndex = 0;
  while ((m = CALL_RE.exec(code)) !== null) {
    var receiver = m[1].replace(/\s+/g, "");
    var fn = m[2];
    if (/(^|\.)I18n\.$/.test(receiver)) continue;
    var nameStart = m.index + m[0].length - m[0].replace(/^[^\w$]/, "").length;
    if (!receiver && DECLARATION_RE.test(code.slice(Math.max(0, nameStart - 20), nameStart))) continue;
    var kind = fn === "tn" || fn === "trn" || fn === "plural" ? "tn" : "t";
    var argStart = m.index + m[0].length;
    if (fn === "plural") {
      var skipped = argumentKeys(code, argStart);
      if (code[skipped.end] !== ",") continue;
      argStart = skipped.end + 1;
    }
    var found = argumentKeys(code, argStart);
    found.uses.forEach(function (u) {
      uses.push({ key: u.value, kind: kind, file: file, line: lineAt(code, u.start) });
    });
    found.prefixes.forEach(function (p) {
      prefixes.push({ prefix: p.value, file: file, line: lineAt(code, p.start) });
    });
  }
  return { uses: uses, prefixes: prefixes };
}

// String literals anywhere in the code that look like keys of our catalog
// namespaces (contracts §13). The safety net for keys that reach a lookup in
// a way extractKeys can't follow (tables in Model.js, variables, wrappers).
var NAMESPACE_RE = /^(phase|hero|tabs|tresor|activity|setup|account|drive|confirm|notify|tooltip|action|error|time)\.[A-Za-z][A-Za-z0-9.]*$/;

function keyLikeLiterals(source, file) {
  var code = blankComments(source);
  return stringLiterals(code)
    .filter(function (lit) { return lit.value !== null && NAMESPACE_RE.test(lit.value); })
    .map(function (lit) { return { key: lit.value, file: file, line: lineAt(code, lit.start) }; });
}

// ---------------------------------------------------------------------------
// The whole check

// input: {
//   catalogs: { "en.json": text, ... },
//   sources: { "path/file.qml": text, ... },
//   dynamicKeys: text of i18n/.dynamic-keys (optional),
//   helperKeys: array of keys from helper.py --list-message-keys, or null
// }
// Returns { errors: [string], warnings: [string] }.
function lint(input) {
  var errors = [];
  var warnings = [];
  var catalogs = input.catalogs || {};
  var baseName = BASE_LANGUAGE + ".json";

  if (!Object.prototype.hasOwnProperty.call(catalogs, baseName)) {
    return { errors: ["i18n/" + baseName + " is missing"], warnings: warnings };
  }

  var base = checkCatalog(baseName, catalogs[baseName], BASE_LANGUAGE);
  errors = errors.concat(base.problems);
  if (!base.entries) return { errors: errors, warnings: warnings };
  var en = base.entries;

  Object.keys(catalogs).sort().forEach(function (name) {
    if (name === baseName) return;
    var language = name.replace(/\.json$/, "");
    var result = checkCatalog(name, catalogs[name], language);
    errors = errors.concat(result.problems);
    if (result.entries) errors = errors.concat(compareToBase(name, result.entries, en));
  });

  var patterns = parseDynamicKeys(input.dynamicKeys);
  var used = {};
  var literalUse = {};
  var reported = {};

  Object.keys(input.sources || {}).sort().forEach(function (file) {
    var found = extractKeys(input.sources[file], file);
    found.uses.forEach(function (use) {
      used[use.key] = true;
      literalUse[use.key] = true;
      var where = use.file + ":" + use.line + ": ";
      if (!Object.prototype.hasOwnProperty.call(en, use.key)) {
        reported[where + use.key] = true;
        errors.push(where + "key " + JSON.stringify(use.key) + " is missing from en.json");
        return;
      }
      var plural = typeof en[use.key] === "object";
      if (use.kind === "tn" && !plural) {
        errors.push(where + "tn() on " + JSON.stringify(use.key) + ", which isn't a plural entry (use t())");
      } else if (use.kind === "t" && plural) {
        errors.push(where + "t() on plural entry " + JSON.stringify(use.key) + " (use tn() with a count)");
      }
    });
    found.prefixes.forEach(function (p) {
      var covered = patterns.some(function (entry) {
        return entry.pattern.slice(-1) === "*" && p.prefix.indexOf(entry.pattern.slice(0, -1)) === 0;
      });
      if (!covered) {
        errors.push(p.file + ":" + p.line + ": key built at runtime from " + JSON.stringify(p.prefix) +
          "…: add a matching \"" + (p.prefix || "<prefix>") + "*\" line to i18n/.dynamic-keys");
      }
    });
    keyLikeLiterals(input.sources[file], file).forEach(function (lit) {
      var where = lit.file + ":" + lit.line + ": ";
      if (Object.prototype.hasOwnProperty.call(en, lit.key)) {
        used[lit.key] = true;
        literalUse[lit.key] = true;
      } else if (!reported[where + lit.key] && !/\.$/.test(lit.key)) {
        // A complete key must exist even under an allowlist wildcard; the
        // wildcards only excuse prefixes ("phase.", which NAMESPACE_RE
        // already leaves out).
        reported[where + lit.key] = true;
        errors.push(where + "string " + JSON.stringify(lit.key) +
          " looks like a catalog key but is missing from en.json");
      }
    });
  });

  if (input.helperKeys) {
    input.helperKeys.forEach(function (key) {
      used[key] = true;
      if (!Object.prototype.hasOwnProperty.call(en, key)) {
        errors.push("helper.py --list-message-keys: key " + JSON.stringify(key) + " is missing from en.json");
      }
    });
  }

  Object.keys(en).forEach(function (key) {
    if (!used[key] && !isDynamic(key, patterns)) {
      errors.push("en.json: " + key + ": not used in the code (delete it, or list it in i18n/.dynamic-keys if it's built at runtime)");
    }
  });

  patterns.forEach(function (p) {
    var where = "i18n/.dynamic-keys:" + p.line + ": ";
    var matched = Object.keys(en).filter(function (key) { return matchesPattern(key, p.pattern); });
    if (!matched.length) {
      warnings.push(where + JSON.stringify(p.pattern) + " matches no key in en.json");
    } else if (matched.every(function (key) { return literalUse[key]; })) {
      warnings.push(where + JSON.stringify(p.pattern) + (p.pattern.slice(-1) === "*"
        ? " only matches keys the code already uses as literals"
        : " is now used as a literal key") + "; remove it from the list");
    }
  });

  return { errors: errors, warnings: warnings };
}

// ---------------------------------------------------------------------------
// File system side

function walk(dir, exts, out) {
  if (!fs.existsSync(dir)) return out;
  fs.readdirSync(dir, { withFileTypes: true }).forEach(function (entry) {
    var full = path.join(dir, entry.name);
    if (entry.isDirectory()) walk(full, exts, out);
    else if (exts.indexOf(path.extname(entry.name)) >= 0) out.push(full);
  });
  return out;
}

// *.qml at the top level, ui/**/*.qml, ui/**/*.js and Model.js.
function sourceFiles(root) {
  var files = fs.readdirSync(root)
    .filter(function (f) { return path.extname(f) === ".qml"; })
    .map(function (f) { return path.join(root, f); });
  files = files.concat(walk(path.join(root, "ui"), [".qml", ".js"], []));
  if (fs.existsSync(path.join(root, "Model.js"))) files.push(path.join(root, "Model.js"));
  return files.sort();
}

// Keys from `python3 -I -B helper.py --list-message-keys`, or null while
// helper.py doesn't exist yet. Once it exists the flag is required: a crash,
// non-zero exit or timeout throws, so helper keys are never skipped silently.
// tresorit_helper/main.py without helper.py also throws: helper.py is the
// entry point (contracts §1) and the lint can't run the package without it.
function helperMessageKeys(root, options) {
  var timeout = (options && options.timeout) || 30000;
  var helper = path.join(root, "helper.py");
  if (!fs.existsSync(helper)) {
    if (fs.existsSync(path.join(root, "tresorit_helper", "main.py"))) {
      throw new Error("tresorit_helper/main.py exists but helper.py doesn't: can't list the helper's message keys");
    }
    return null;
  }
  var run = childProcess.spawnSync("python3", ["-I", "-B", helper, "--list-message-keys"], {
    cwd: root,
    encoding: "utf8",
    timeout: timeout,
  });
  if (run.error || run.status !== 0) {
    var why = run.error && run.error.code === "ETIMEDOUT" ? "timed out after " + timeout + " ms"
      : run.error ? run.error.message
      : run.signal ? "killed by " + run.signal
      : "exit " + run.status;
    throw new Error("python3 -I -B helper.py --list-message-keys failed (" + why + ")" +
      (run.stderr && run.stderr.trim() ? ":\n" + run.stderr.trim() : ""));
  }
  return run.stdout.split(/\r?\n/).map(function (l) { return l.trim(); }).filter(Boolean);
}

function main() {
  var root = path.resolve(__dirname, "..");
  var i18nDir = path.join(root, "i18n");
  var catalogs = {};
  if (fs.existsSync(i18nDir)) {
    fs.readdirSync(i18nDir).filter(function (f) { return /\.json$/.test(f); }).forEach(function (f) {
      catalogs[f] = fs.readFileSync(path.join(i18nDir, f), "utf8");
    });
  }
  var sources = {};
  sourceFiles(root).forEach(function (f) {
    sources[path.relative(root, f)] = fs.readFileSync(f, "utf8");
  });
  var dynamicPath = path.join(i18nDir, ".dynamic-keys");
  var helperKeys = null;
  var helperError = null;
  try {
    helperKeys = helperMessageKeys(root);
  } catch (e) {
    helperError = e.message;
  }

  var result = lint({
    catalogs: catalogs,
    sources: sources,
    dynamicKeys: fs.existsSync(dynamicPath) ? fs.readFileSync(dynamicPath, "utf8") : "",
    helperKeys: helperKeys,
  });
  if (helperError) result.errors.push(helperError);

  result.warnings.forEach(function (w) { console.log("warning: " + w); });
  var summary = Object.keys(catalogs).length + " catalog(s), " + Object.keys(sources).length +
    " source file(s), helper keys: " + (helperKeys ? helperKeys.length : "not available");
  if (result.errors.length) {
    console.log("lint-i18n: " + result.errors.length + " problem(s):");
    result.errors.forEach(function (e) { console.log("  " + e); });
    console.log("(" + summary + ")");
    process.exit(1);
  }
  var keyCount = Object.keys(JSON.parse(catalogs["en.json"])).length;
  console.log("lint-i18n: ok (" + keyCount + " keys; " + summary + ")");
}

if (typeof module !== "undefined") {
  module.exports = {
    checkCatalog: checkCatalog,
    compareToBase: compareToBase,
    parseDynamicKeys: parseDynamicKeys,
    isDynamic: isDynamic,
    blankComments: blankComments,
    extractKeys: extractKeys,
    keyLikeLiterals: keyLikeLiterals,
    readStringLiteral: readStringLiteral,
    helperMessageKeys: helperMessageKeys,
    placeholders: placeholders,
    lint: lint,
  };
}

if (require.main === module) main();
