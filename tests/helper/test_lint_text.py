import importlib.util
import sys
import tempfile
import unittest
from pathlib import Path

_spec = importlib.util.spec_from_file_location(
    "lint_text", Path(__file__).resolve().parents[2] / "tools" / "lint-text.py")
lint = importlib.util.module_from_spec(_spec)
sys.modules["lint_text"] = lint
_spec.loader.exec_module(lint)

AUTOTEXT_SINKS = {"Fancy": {"title": "autotext"}, "PanelHero": {"title": "plain"}}


def rules(src, sinks=AUTOTEXT_SINKS):
    return [f.rule for f in lint.lint_source(src, "x.qml", sinks)]


class LintTextTest(unittest.TestCase):
    def test_text_without_format_is_flagged(self):
        self.assertEqual(rules('Item {\n  Text {\n    text: name\n  }\n}\n'), ["text-format"])

    def test_plain_text_and_component_pass(self):
        self.assertEqual(rules('Item {\n  Text { textFormat: Text.PlainText; text: name }\n  PlainText { text: name }\n}\n'), [])

    def test_trusted_suppression(self):
        self.assertEqual(rules('Text { // lint-text: trusted\n  text: "\\u2713"\n}\n'), [])

    def test_rich_format_flagged(self):
        self.assertIn("rich-format", rules('PlainText {\n  textFormat: Text.RichText\n}\n'))

    def test_raw_tooltip_flagged(self):
        self.assertEqual(rules('ToolTip {\n  text: "x"\n}\n'), ["text-format"])

    def test_autotext_sink_bindings(self):
        self.assertEqual(rules('Fancy {\n  title: tresor.name\n}\n'), ["autotext-sink"])
        self.assertEqual(rules('Fancy {\n  title: strings.t("k").arg(name)\n}\n'), ["autotext-sink"])
        for ok in ('Safe.plain(tresor.name)', 'strings.t("k")', '"Literal"',
                   'busy ? strings.t("a") : Safe.plain(strings.t("b").arg(n))'):
            self.assertEqual(rules('Fancy {\n  title: %s\n}\n' % ok), [], ok)
        self.assertEqual(rules('Item {\n  ToolTip.text: name\n}\n'), ["autotext-sink"])

    def test_double_escape(self):
        self.assertEqual(rules('PlainText {\n  text: Safe.plain(name)\n}\n'), ["double-escape"])
        self.assertEqual(rules('PanelHero {\n  title: Safe.plain(name)\n}\n'), ["double-escape"])

    def test_derives_sinks_from_omarchy_ui(self):
        with tempfile.TemporaryDirectory() as d:
            ui = Path(d)
            (ui / "qmldir").write_text("module qs.Ui\n")
            (ui / "Fancy.qml").write_text(
                'Item {\n  id: root\n  property string title: ""\n  property string meta: ""\n'
                '  Text { text: root.title }\n  Text { textFormat: Text.PlainText; text: root.meta }\n}\n')
            (ui / "Wrapper.qml").write_text(
                'Item {\n  id: root\n  property string label: ""\n  Fancy { title: root.label }\n}\n')
            table = lint.derive_sinks(ui)
        self.assertEqual(table["Fancy"], {"title": "autotext", "meta": "plain"})
        self.assertEqual(table["Wrapper"], {"label": "autotext"})

    # Review r1, item 2: trailing comments must not change the value.
    def test_trailing_comments_are_stripped(self):
        self.assertEqual(lint.strip_comments('Text.PlainText // why'), "Text.PlainText")
        self.assertEqual(lint.strip_comments('"http://x" /* c */'), '"http://x"')
        self.assertEqual(rules('Text {\n  textFormat: Text.PlainText // untrusted names\n  text: name\n}\n'), [])
        self.assertEqual(rules('Fancy {\n  title: Safe.plain(name) // escaped\n}\n'), [])
        self.assertEqual(rules('Fancy {\n  title: "x" /* literal */\n}\n'), [])

    # Review r1, item 3: the marker waives only its own line's finding.
    def test_marker_needs_literal_text(self):
        self.assertEqual(rules('Text { // lint-text: trusted\n  text: tresor.name\n}\n'), ["text-format"])

    def test_marker_waives_one_element_per_line(self):
        src = 'Row { Text { text: "a" } Text { text: "b" } } // lint-text: trusted\n'
        self.assertEqual(rules(src), ["text-format", "text-format"])

    def test_marker_inside_string_does_not_count(self):
        src = 'Text { text: "// lint-text: trusted" }\n'
        self.assertEqual(rules(src), ["text-format"])

    def test_marker_is_line_scoped(self):
        src = 'Item { // lint-text: trusted\n  Text { text: "x" }\n}\n'
        self.assertEqual(rules(src), ["text-format"])

    def test_marker_does_not_waive_other_rules(self):
        self.assertEqual(rules('Fancy {\n  title: name // lint-text: trusted\n}\n'), ["autotext-sink"])

    # Review r1, item 5: imperative sinks.
    def test_tooltip_show(self):
        self.assertEqual(rules('Item {\n  function f() { ToolTip.show(tresor.name, 1000) }\n}\n'), ["autotext-sink"])
        for ok in ('"Copied"', 'strings.t("k")', 'Safe.plain(name), 500'):
            self.assertEqual(rules('Item {\n  function f() { ToolTip.show(%s) }\n}\n' % ok), [], ok)

    def test_imperative_text_format(self):
        for fmt in ("Text.RichText", "Text.StyledText", "Text.AutoText"):
            src = 'Item {\n  function f() { label.textFormat = %s }\n}\n' % fmt
            self.assertEqual(rules(src), ["rich-format"], fmt)
        self.assertEqual(rules('Item {\n  function f() { label.textFormat = Text.PlainText; x = a !== b }\n}\n'), [])

    # Review r1, item 4: aliases, intermediates, bad --omarchy-ui.
    def _derive(self, files):
        with tempfile.TemporaryDirectory() as d:
            ui = Path(d)
            (ui / "qmldir").write_text("module qs.Ui\n")
            for name, src in files.items():
                (ui / name).write_text(src)
            return lint.derive_sinks(ui)

    def test_derives_through_alias(self):
        table = self._derive({"Aliased.qml":
            'Item {\n  id: root\n  property alias label: t.text\n  property alias quiet: p.text\n'
            '  Text { id: t }\n  Text { id: p; textFormat: Text.PlainText }\n}\n'})
        self.assertEqual(table["Aliased"], {"label": "autotext", "quiet": "plain"})

    def test_derives_through_intermediate_property(self):
        table = self._derive({
            "Mid.qml": 'Item {\n  id: root\n  property string label: ""\n  property string shown: label\n'
                       '  Text { text: shown }\n}\n',
            "Inner.qml": 'Item {\n  id: root\n  property string label: ""\n'
                         '  Item { id: box; property string shown: root.label.trim()\n'
                         '    Text { text: box.shown }\n  }\n}\n',
        })
        self.assertEqual(table["Mid"].get("label"), "autotext")
        self.assertEqual(table["Inner"].get("label"), "autotext")

    def test_omarchy_ui_without_qmldir_fails(self):
        with tempfile.TemporaryDirectory() as d:
            self.assertEqual(lint.main(["--omarchy-ui", d]), 2)

    # Review r2, item 1: t()/tn() return an unknown key or the fallback as is.
    def test_i18n_needs_literal_key_and_fallback(self):
        for bad in ('strings.t(cliMessage)', 'strings.t("error.cli." + code, cliMessage)',
                    'strings.t("error.cli.unknown", cliMessage)', 'strings.tn(key, n)',
                    'strings.tn("files", n, name)', 'Commons.I18n.t(name)'):
            self.assertEqual(rules('Item {\n  ToolTip.text: %s\n}\n' % bad), ["autotext-sink"], bad)
            self.assertEqual(rules('Item {\n  function f() { ToolTip.show(%s) }\n}\n' % bad),
                             ["autotext-sink"], bad)
        for ok in ('strings.t("k")', 'strings.t("k", "Fallback")', 'strings.tn("files", count + 1)',
                   'strings.tn("files", n, "Files")', 'Commons.I18n.t("common.cancel")'):
            self.assertEqual(rules('Item {\n  ToolTip.text: %s\n}\n' % ok), [], ok)

    # Review r2, item 2: comments after an imperative assignment.
    def test_imperative_plain_format_with_comment(self):
        src = 'Item {\n  function f() {\n    label.textFormat = Text.PlainText // keep plain\n  }\n}\n'
        self.assertEqual(rules(src), [])
        src = 'Item {\n  function f() {\n    label.textFormat = Text.RichText /* no */\n  }\n}\n'
        self.assertEqual(rules(src), ["rich-format"])

    # T55: a textFormat change after creation loads resources before
    # PlainText's guard snaps it back, so every way of setting it is checked.
    def test_property_changes_text_format(self):
        for src in ('Item {\n  PropertyChanges { target: label; textFormat: Text.RichText }\n}\n',
                    'Item {\n  PropertyChanges { label.textFormat: Text.StyledText }\n}\n',
                    'Item {\n  PropertyChanges {\n    label { textFormat: Text.AutoText }\n  }\n}\n'):
            self.assertEqual(rules(src), ["rich-format"], src)

    def test_property_changes_plain_text_format_passes(self):
        for src in ('Item {\n  PropertyChanges { target: label; textFormat: Text.PlainText }\n}\n',
                    'Item {\n  PropertyChanges { label.textFormat: Text.PlainText }\n}\n',
                    'Item {\n  PropertyChanges {\n    label { textFormat: Text.PlainText }\n  }\n}\n'):
            self.assertEqual(rules(src), [], src)

    def test_state_changes_text_format(self):
        src = ('Item {\n  states: [\n    State {\n      name: "rich"\n'
               '      changes: [\n        PropertyChanges { target: label; textFormat: Text.RichText }\n'
               '      ]\n    }\n  ]\n}\n')
        self.assertEqual(rules(src), ["rich-format"])
        src = 'Item {\n  states: State {\n    PropertyChanges { label.textFormat: Text.RichText }\n  }\n}\n'
        self.assertEqual(rules(src), ["rich-format"])

    def test_binding_element_text_format(self):
        src = 'Item {\n  Binding {\n    target: label\n    property: "textFormat"\n    value: Text.RichText\n  }\n}\n'
        self.assertEqual(rules(src), ["rich-format"])
        src = 'Item {\n  Binding { label.textFormat: busy ? Text.RichText : Text.PlainText }\n}\n'
        self.assertEqual(rules(src), ["rich-format"])
        src = 'Item {\n  PropertyAction { target: label; property: \'textFormat\'; value: Text.StyledText }\n}\n'
        self.assertEqual(rules(src), ["rich-format"])
        for ok in ('Binding { target: label; property: "textFormat"; value: Text.PlainText }',
                   'Binding { target: label; property: "text"; value: Text.RichText }'):
            self.assertEqual(rules('Item {\n  %s\n}\n' % ok), [], ok)

    def test_qt_binding_text_format(self):
        for bad in ('Qt.binding(function() { return Text.RichText })',
                    'Qt.binding(function() { return busy ? Text.RichText : Text.PlainText })',
                    'Qt.binding(() => fmt)'):
            src = 'Item {\n  function f() { label.textFormat = %s }\n}\n' % bad
            self.assertEqual(rules(src), ["rich-format"], bad)
        for ok in ('Qt.binding(function () { return Text.PlainText; })',
                   'Qt.binding(() => Text.PlainText)'):
            src = 'Item {\n  function f() { label.textFormat = %s }\n}\n' % ok
            self.assertEqual(rules(src), [], ok)

    def test_set_property_text_format(self):
        src = 'Item {\n  function f() { label.setProperty("textFormat", Text.RichText) }\n}\n'
        self.assertEqual(rules(src), ["rich-format"])
        src = 'Item {\n  function f() { label.setProperty("textFormat", Text.PlainText) }\n}\n'
        self.assertEqual(rules(src), [])
        src = 'Item {\n  function f() { label.setProperty("text", "<b>x</b>") }\n}\n'
        self.assertEqual(rules(src), [])

    def test_subscript_text_format(self):
        for q in ('"', "'"):
            src = 'Item {\n  function f() { label[%stextFormat%s] = Text.RichText }\n}\n' % (q, q)
            self.assertEqual(rules(src), ["rich-format"], q)
        src = 'Item {\n  function f() { label["textFormat"] = Text.PlainText; ok = a["textFormat"] === b }\n}\n'
        self.assertEqual(rules(src), [])

    def test_object_literal_text_format(self):
        src = 'Item {\n  function f() { comp.createObject(root, { textFormat: Text.RichText, text: "x" }) }\n}\n'
        self.assertEqual(rules(src), ["rich-format"])
        src = 'Item {\n  function f() { comp.createObject(root, { "textFormat": Text.RichText }) }\n}\n'
        self.assertEqual(rules(src), ["rich-format"])
        src = 'Item {\n  function f() { comp.createObject(root, { textFormat: Text.PlainText }) }\n}\n'
        self.assertEqual(rules(src), [])

    def test_text_format_in_strings_and_comments_ignored(self):
        src = ('Item {\n  // label.textFormat = Text.RichText\n'
               '  property string hint: "textFormat: Text.RichText; x[\'textFormat\'] = 1"\n}\n')
        self.assertEqual(rules(src), [])

    # Review T55 r1, item 1: value sources and interceptors on textFormat.
    def test_value_source_on_text_format(self):
        for src in ('Text {\n  textFormat: Text.PlainText\n  Binding on textFormat { when: busy; value: Text.RichText }\n}\n',
                    'PlainText {\n  Binding on textFormat {\n    when: busy\n    value: Text.StyledText\n  }\n}\n',
                    'PlainText {\n  NumberAnimation on textFormat { to: Text.RichText }\n}\n',
                    'PlainText {\n  PropertyAnimation on textFormat { from: Text.RichText; to: Text.PlainText }\n}\n',
                    'PlainText {\n  Behavior on textFormat { NumberAnimation {} }\n}\n',
                    'PlainText {\n  Ui.Binding on textFormat { value: fmt }\n}\n'):
            self.assertEqual(rules(src), ["rich-format"], src)

    def test_plain_value_source_on_text_format_passes(self):
        src = 'PlainText {\n  Binding on textFormat { when: busy; value: Text.PlainText }\n}\n'
        self.assertEqual(rules(src), [])
        src = 'PlainText {\n  Behavior on opacity { NumberAnimation { duration: Style.duration(150) } }\n}\n'
        self.assertEqual(rules(src), [])

    # Review T55 r1, item 2: aliasing textFormat.
    def test_alias_to_text_format(self):
        src = 'Item {\n  property alias fmt: label.textFormat\n  PlainText { id: label }\n}\n'
        self.assertEqual(rules(src), ["rich-format"])
        src = 'Item {\n  property alias shown: label.text\n  PlainText { id: label }\n}\n'
        self.assertEqual(rules(src), [])

    # Review T55 r1, item 3: animations by property name.
    def test_animation_property_text_format(self):
        for src in ('Transition {\n  PropertyAnimation { target: label; property: "textFormat"; to: Text.RichText }\n}\n',
                    'Transition {\n  NumberAnimation { target: label; properties: "opacity, textFormat"; from: Text.RichText }\n}\n',
                    'Transition {\n  PropertyAction { target: label; properties: "textFormat"; value: Text.RichText }\n}\n'):
            self.assertEqual(rules(src), ["rich-format"], src)
        src = 'Transition {\n  NumberAnimation { target: label; properties: "opacity,x"; to: 1 }\n}\n'
        self.assertEqual(rules(src), [])

    # Review T55 r1, item 4: two textFormat settings on one line.
    def test_same_line_text_format_checked(self):
        src = 'Item { Text { textFormat: Text.PlainText } Binding { label.textFormat: Text.RichText } }\n'
        self.assertEqual(rules(src), ["rich-format"])
        src = 'Item { Text { textFormat: Text.PlainText; text: x } }\n'
        self.assertEqual(rules(src), [])

    # Review T55 r1, item 5: string pairing follows the scanner.
    def test_string_literals_follow_scanner(self):
        src = 'var a = "it\'s"; x["textFormat"] = Text.RichText\n'
        self.assertEqual([c for _, _, c in lint.string_literals(src)], ["it's", "textFormat"])
        src = 'Item {\n  function f() { a = "x\\"y"; b = \'"\'; label["textFormat"] = Text.RichText }\n}\n'
        self.assertEqual(rules(src), ["rich-format"])
        # An unterminated string is not a literal (the scanner stops at the line end).
        self.assertEqual([c for _, _, c in lint.string_literals('a = "open\nb = "textFormat"\n')], ["textFormat"])

    def test_repo_tree_passes(self):
        self.assertEqual(lint.main(["--no-omarchy"]), 0)


if __name__ == "__main__":
    unittest.main()
