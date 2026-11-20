import QtQuick
import qs.Ui
import qs.Commons
import qs.Commons as Commons

// Single-line plain-text input built on TextEdit rather than TextInput /
// TextField. On Qt 6.12 / Wayland, QQuickTextInput's canPaste refresh calls
// QMimeData::text(), which triggers an unbounded synchronous clipboard read
// without any paste action. QQuickTextEdit only checks QMimeData::hasText()
// (the offer's MIME type list) and never reads clipboard data on its own.
// Both explicit paste paths (keyboard paste and middle-click primary paste)
// are intercepted and ignored so clipboard data never enters this field.
FocusScope {
  id: root

  property alias text: edit.text
  property string placeholderText: ""
  property int maximumLength: 64
  property color foreground: Commons.Color.foreground
  property color accent: Commons.Color.accent
  property color selectionTint: Style.selectionFillFor(foreground, accent)
  property string fontFamily: Style.font.family
  property real fontPixelSize: Style.font.body
  property real horizontalPadding: Style.spacing.controlPaddingX
  property real verticalPadding: Style.spacing.inputPaddingY
  property bool hasCursor: false

  signal accepted()
  signal escapePressed()

  readonly property bool _focused: edit.activeFocus
  readonly property bool _hot: hover.hovered || hasCursor
  readonly property var _borderSpec: Border.controlSpec(
    _focused ? "focus" : (_hot ? "hover-cursor" : "normal"),
    root.foreground,
    root.accent
  )
  readonly property real _leftPad: horizontalPadding + Border.left(_borderSpec)
  readonly property real _rightPad: horizontalPadding + Border.right(_borderSpec)
  readonly property real _topPad: verticalPadding + Border.top(_borderSpec)
  readonly property real _bottomPad: verticalPadding + Border.bottom(_borderSpec)

  property bool _fixing: false

  implicitWidth: 160
  implicitHeight: Math.ceil(metrics.height) + _topPad + _bottomPad

  function sanitizeText() {
    if (_fixing) return
    var raw = edit.text
    var cleaned = raw.replace(/[\r\n\t]+/g, " ")
    if (root.maximumLength > 0 && cleaned.length > root.maximumLength) {
      cleaned = cleaned.slice(0, root.maximumLength)
    }
    if (cleaned === raw) return
    _fixing = true
    var pos = Math.min(edit.cursorPosition, cleaned.length)
    edit.text = cleaned
    edit.cursorPosition = pos
    _fixing = false
  }

  function ensureCursorVisible() {
    var rect = edit.cursorRectangle
    if (flick.contentX > rect.x) {
      flick.contentX = rect.x
    } else if (flick.contentX + flick.width < rect.x + rect.width) {
      flick.contentX = Math.max(0, rect.x + rect.width - flick.width)
    }
  }

  FontMetrics {
    id: metrics
    font.family: root.fontFamily
    font.pixelSize: root.fontPixelSize
  }

  HoverHandler {
    id: hover
  }

  BorderSurface {
    anchors.fill: parent
    color: Style.controlFill(root._focused, root._hot, root.foreground, root.accent)
    borderSpec: root._borderSpec
    radius: Style.cornerRadius
  }

  // Clicking in the padded area outside the Flickable focuses the editor.
  MouseArea {
    anchors.fill: parent
    acceptedButtons: Qt.LeftButton
    onPressed: function(mouse) {
      edit.forceActiveFocus()
      mouse.accepted = false
    }
  }

  Flickable {
    id: flick
    anchors.fill: parent
    anchors.leftMargin: root._leftPad
    anchors.rightMargin: root._rightPad
    anchors.topMargin: root._topPad
    anchors.bottomMargin: root._bottomPad
    clip: true
    flickableDirection: Flickable.HorizontalFlick
    interactive: false
    contentWidth: Math.max(width, edit.paintedWidth + 2)
    contentHeight: height

    Text {
      visible: edit.text.length === 0 && edit.preeditText.length === 0 && root.placeholderText !== ""
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      text: root.placeholderText
      font.family: root.fontFamily
      font.pixelSize: root.fontPixelSize
      color: Qt.darker(root.foreground, 1.6)
      elide: Text.ElideRight
    }

    TextEdit {
      id: edit
      focus: true
      width: Math.max(flick.width, paintedWidth + 2)
      height: flick.height
      verticalAlignment: TextEdit.AlignVCenter
      textFormat: TextEdit.PlainText
      wrapMode: TextEdit.NoWrap
      selectByMouse: true
      persistentSelection: false
      font.family: root.fontFamily
      font.pixelSize: root.fontPixelSize
      color: root.foreground
      selectionColor: root.selectionTint
      selectedTextColor: root.foreground

      Keys.priority: Keys.BeforeItem
      Keys.onPressed: function(event) {
        // Block all keyboard paste shortcuts before QQuickTextControl sees them.
        if (event.matches(StandardKey.Paste)
            || event.key === Qt.Key_Paste
            || ((event.modifiers & Qt.ControlModifier) && event.key === Qt.Key_V)
            || ((event.modifiers & Qt.ShiftModifier) && event.key === Qt.Key_Insert)) {
          event.accepted = true
          return
        }

        if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
          event.accepted = true
          root.accepted()
          return
        }

        if (event.key === Qt.Key_Escape) {
          event.accepted = true
          root.escapePressed()
          return
        }

        if (event.key === Qt.Key_Tab || event.key === Qt.Key_Backtab) {
          event.accepted = true
          return
        }

        // Refuse printable typing past maximumLength before insertion so undo
        // history is not polluted.
        if (root.maximumLength > 0
            && event.text.length > 0
            && event.text.charCodeAt(0) >= 32
            && event.text.charCodeAt(0) !== 127
            && !(event.modifiers & (Qt.ControlModifier | Qt.AltModifier | Qt.MetaModifier))) {
          var remaining = edit.text.length - (edit.selectionEnd - edit.selectionStart)
          if (remaining + event.text.length > root.maximumLength) {
            event.accepted = true
            return
          }
        }
      }

      onTextChanged: root.sanitizeText()
      onCursorRectangleChanged: root.ensureCursorVisible()
    }
  }

  // Block middle-click primary-selection paste before QQuickTextControl sees
  // the mouse release.
  MouseArea {
    anchors.fill: parent
    acceptedButtons: Qt.MiddleButton
    onPressed: function(mouse) { mouse.accepted = true }
    onReleased: function(mouse) { mouse.accepted = true }
    onClicked: function(mouse) { mouse.accepted = true }
  }
}
