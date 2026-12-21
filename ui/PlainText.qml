import QtQuick
import qs.Commons
import qs.Commons as Commons

// The plugin's text element. It always renders plain text: tresor names,
// owners, file names and CLI messages come from other people or from the CLI,
// and Text's default AutoText would let markup-shaped input such as
// <img src="https://..."> render as rich text and load resources.
//
// Bind untrusted strings to `text` directly. Don't pass them through
// Safe.plain() first: this sink is already plain, so the entities would show.
Text {
  id: root

  textFormat: Text.PlainText
  // Keep it plain even if an instance assigns another format. Qualify with
  // root: the textFormatChanged signal has a parameter named textFormat, which
  // an unqualified name would hit instead of the property.
  //
  // This guard is defence in depth. A format declared, bound or passed to
  // createObject() is caught before anything renders, but a change after
  // creation (an assignment, a state's PropertyChanges, a Binding) makes Qt
  // lay the text out in the new format, and try to load its images once,
  // before this handler snaps it back. tools/lint-text.py forbids setting a
  // non-plain textFormat anywhere in plugin code (rule rich-format).
  onTextFormatChanged: if (root.textFormat !== Text.PlainText) root.textFormat = Text.PlainText

  color: Commons.Color.foreground
  font.family: Style.font.family
  font.pixelSize: Style.font.body
  elide: Text.ElideRight
}
