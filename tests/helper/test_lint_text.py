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

    def test_repo_tree_passes(self):
        self.assertEqual(lint.main(["--no-omarchy"]), 0)


if __name__ == "__main__":
    unittest.main()
