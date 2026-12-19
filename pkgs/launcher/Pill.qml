import QtQuick
import QtQuick.Controls.Basic
import QtQuick.Controls.impl

Button {
    id: b
    property bool selected: false
    property string glyph: ""
    property bool leftAligned: false
    property bool danger: false
    implicitHeight: 36
    implicitWidth: Math.max(38, label.implicitWidth + 30)
    hoverEnabled: true
    focusPolicy: Qt.TabFocus
    opacity: enabled ? 1 : 0.5
    background: Rectangle {
        radius: 9
        color: b.down ? b.palette.mid : b.selected ? b.palette.highlight : b.hovered ? b.palette.light : "transparent"
        border.width: b.visualFocus ? 1 : 0
        border.color: b.palette.highlight
    }
    contentItem: Text {
        id: label
        text: b.glyph ? "" : b.text
        leftPadding: b.leftAligned ? 9 : 0
        horizontalAlignment: b.leftAligned ? Text.AlignLeft : Text.AlignHCenter
        verticalAlignment: Text.AlignVCenter
        color: b.selected && !b.down ? b.palette.highlightedText : b.danger ? b.palette.brightText : b.palette.windowText
        font.family: b.font.family
        font.pixelSize: b.font.pixelSize
        font.weight: Font.Medium
        IconImage {
            color: label.color
            anchors.centerIn: parent
            source: b.glyph
            sourceSize: Qt.size(22,22)
        }
    }
    ToolTip.visible: hovered && glyph !== ""
    ToolTip.text: text
    ToolTip.delay: 450
}
