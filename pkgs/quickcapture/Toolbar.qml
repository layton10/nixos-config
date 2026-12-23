pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls.Basic

Rectangle {
    id: bar
    property var theme: ({})
    property string stage: "main"
    property string caption: ""
    property bool mic: false
    property bool systemAudio: false
    property string hint: ""
    signal action(string name)
    SystemPalette { id: fallback }
    readonly property color fg: theme.fg || fallback.windowText
    readonly property color accent: theme.accent || fallback.highlight
    readonly property color ink: theme.ink || fallback.highlightedText
    readonly property color danger: theme.danger || "#e34250"
    readonly property string family: theme.family || "Sans Serif"
    readonly property int size: Math.round(Math.min(15, Math.max(12, (theme.size || 10) * (theme.pixels ? 1 : 1.3))))
    function tint(amount) { return Qt.tint(color, Qt.rgba(fg.r,fg.g,fg.b,amount)) }
    color: theme.window || fallback.window
    border.color: tint(0.22)
    radius: 12
    implicitHeight: 44
    implicitWidth: content.implicitWidth + 12
    onStageChanged: hint = ""

    component Divider: Rectangle {
        width: 1; height: 20; color: bar.tint(.23)
        anchors.verticalCenter: parent.verticalCenter
    }

    component Icon: AbstractButton {
        id: key
        required property string glyph
        property bool selected: false
        property bool primary: false
        property bool warn: false
        width: 32; height: 32
        padding: 0
        hoverEnabled: true
        focusPolicy: Qt.StrongFocus
        Accessible.name: text
        readonly property color pen: selected || primary ? bar.ink : warn ? bar.danger : bar.fg
        onClicked: bar.action(glyph)
        function updateHint() {
            if (hovered || visualFocus) bar.hint = text
            else if (bar.hint === text) bar.hint = ""
        }
        onHoveredChanged: updateHint()
        onVisualFocusChanged: updateHint()
        onTextChanged: if (hovered || visualFocus) updateHint()
        background: Rectangle {
            radius: 8
            color: key.selected || key.primary ? bar.accent : key.pressed ? bar.tint(.24) : key.hovered ? bar.tint(.12) : "transparent"
            border.color: key.visualFocus ? bar.accent : "transparent"
            border.width: 1
        }
        contentItem: Canvas {
            id: drawing
            property color stroke: key.pen
            property color red: bar.danger
            property bool active: key.selected
            onStrokeChanged: requestPaint()
            onRedChanged: requestPaint()
            onActiveChanged: requestPaint()
            onPaint: {
                const c = getContext("2d")
                c.reset()
                c.scale(width/32,height/32)
                c.translate(4,4)
                c.lineWidth=1.8; c.lineCap="round"; c.lineJoin="round"
                c.strokeStyle=stroke; c.fillStyle=stroke
                function line(...p) {
                    c.beginPath(); c.moveTo(p[0],p[1])
                    for (let i=2;i<p.length;i+=2) c.lineTo(p[i],p[i+1])
                    c.stroke()
                }
                function circle(x,y,r,solid) {
                    c.beginPath(); c.arc(x,y,r,0,Math.PI*2)
                    if (solid) c.fill(); else c.stroke()
                }
                const g=key.glyph
                if (["screen","region","movie","clip","reselect"].includes(g)) {
                    const full = g==="screen" || g==="movie"
                    if (full) {
                        c.beginPath(); c.roundedRect(2,3.5,20,14,2,2); c.stroke()
                        line(12,18,12,21); line(8,21,16,21)
                    } else {
                        line(2,8,2,4,7,4); line(17,4,22,4,22,8)
                        line(2,16,2,20,7,20); line(17,20,22,20,22,16)
                    }
                    const y=full ? 10.5 : 12
                    if (g==="movie" || g==="clip") {
                        c.fillStyle=red; circle(12,y,3.7,true)
                    } else if (g!=="reselect") {
                        c.lineWidth=1.35
                        c.beginPath(); c.roundedRect(6.5,y-3.3,11,7,1,1); c.stroke()
                        line(10,y-3.3,11,y-4.5,13,y-4.5,14,y-3.3)
                        circle(12,y,1.8,false)
                    }
                } else if (g==="mic") {
                    c.beginPath(); c.roundedRect(9,2,6,13,3,3); c.stroke()
                    c.beginPath(); c.arc(12,11,6.5,0,Math.PI); c.stroke()
                    line(12,18,12,22); line(9,22,15,22)
                } else if (g==="audio") {
                    line(3,9,7,9,12,5,12,19,7,15,3,15,3,9)
                    for (let r of [5,9]) {c.beginPath(); c.arc(12,12,r,-.75,.75); c.stroke()}
                } else if (g==="start") {
                    c.fillStyle=red; circle(12,12,7,true)
                } else if (g==="resume") {
                    c.beginPath(); c.moveTo(6,3); c.lineTo(21,12); c.lineTo(6,21); c.fill()
                } else if (g==="pause") {
                    c.fillRect(5,4,5,16); c.fillRect(14,4,5,16)
                } else if (g==="stop") {
                    c.beginPath(); c.roundedRect(5,5,14,14,2,2); c.fill()
                } else if (g==="discard" || g==="delete") {
                    line(4,6,20,6); line(9,6,9,3,15,3,15,6)
                    line(6,7,7,21,17,21,18,7); line(10,10,10,17); line(14,10,14,17)
                } else if (g==="retry") {
                    c.beginPath(); c.arc(12,12,8,-2.5,2.8); c.stroke()
                    line(5,3,5,9,11,9)
                } else if (g==="keep") {
                    line(4,12,10,18,21,6)
                } else {
                    line(6,6,18,18); line(6,18,18,6)
                }
                if ((g==="audio" || g==="mic") && !active) {
                    c.lineWidth=3.9; c.strokeStyle=bar.color; line(4,3,21,21)
                    c.lineWidth=1.8; c.strokeStyle=stroke; line(4,3,21,21)
                }
            }
        }
    }
    Row {
        id: content
        anchors.centerIn: parent
        spacing: 4
        Row {
            visible: bar.stage==="main"
            spacing: 4
            Icon { glyph: "screen"; text: "Screenshot · Entire monitor" }
            Icon { glyph: "region"; text: "Screenshot · Select area" }
            Divider {}
            Icon { glyph: "movie"; text: "Record · Entire monitor" }
            Icon { glyph: "clip"; text: "Record · Select area" }
            Divider {}
        }
        Text {
            visible: bar.caption.length>0
            text: bar.caption; textFormat: Text.PlainText
            leftPadding: 6; rightPadding: 6
            color: bar.fg; font.family: bar.family; font.pixelSize: bar.size
            font.weight: Font.Medium
            anchors.verticalCenter: parent.verticalCenter
        }
        Row {
            visible: bar.stage==="ready"
            spacing: 4
            Icon { glyph: "reselect"; text: "Select a new area" }
            Icon { glyph: "audio"; selected: bar.systemAudio; text: selected ? "Mute system audio" : "Include system audio" }
            Icon { glyph: "mic"; selected: bar.mic; text: selected ? "Mute microphone" : "Include microphone" }
            Divider {}
            Icon { glyph: "start"; text: "Start recording" }
        }
        Icon { visible: bar.stage==="recording"; glyph: "pause"; text: "Pause" }
        Icon { visible: bar.stage==="paused"; glyph: "resume"; primary: true; text: "Resume" }
        Row {
            spacing: 4
            visible: bar.stage==="recording" || bar.stage==="paused"
            Icon { glyph: "stop"; warn: true; text: "Stop and save" }
            Icon { glyph: "discard"; text: "Discard…" }
        }
        Icon { visible: bar.stage==="confirm"; glyph: "keep"; text: "Keep recording" }
        Icon { visible: bar.stage==="confirm"; glyph: "delete"; warn: true; text: "Discard permanently" }
        Icon { visible: bar.stage==="error"; glyph: "retry"; text: "Back to capture" }
        Icon { visible: ["main","ready","countdown","error"].includes(bar.stage); glyph: "close"; text: "Cancel" }
    }
}
