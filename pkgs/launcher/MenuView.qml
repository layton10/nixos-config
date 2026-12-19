pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Layouts
import QtQuick.Controls.Basic

Control {
    id: root
    background: Rectangle { color: "#60000000" }
    SystemPalette { id: fallback }
    property var theme: ({})
    palette.window: theme.window || fallback.window
    palette.windowText: theme.fg || fallback.windowText
    palette.base: theme.base || fallback.base
    palette.text: theme.text || fallback.text
    palette.highlight: theme.accent || fallback.highlight
    palette.highlightedText: theme.ink || fallback.highlightedText
    palette.buttonText: theme.fg || fallback.windowText
    palette.button: theme.window || fallback.window
    palette.light: tint(theme.fg || fallback.windowText, 0.10)
    palette.mid: tint(theme.fg || fallback.windowText, 0.23)
    palette.dark: tint(theme.fg || fallback.windowText, 0.65)
    palette.brightText: theme.danger || theme.fg || fallback.windowText
    font.family: theme.family || "Sans Serif"
    readonly property real fontScale: Math.min(1.22, Math.max(0.8,
        (theme.size || 10.5) / (theme.pixels ? 14 : 10.5)))
    font.pixelSize: Math.round(14 * fontScale)
    function tint(c: color, amount: real): color {
        return Qt.tint(theme.window || fallback.window, Qt.rgba(c.r,c.g,c.b,amount))
    }
    onThemeChanged: {
        if (page === "Theme" && !busy) load("Theme")
    }
    signal request(var args)
    signal start(var args)
    signal dismiss()
    signal folderSaved(string kind)
    property var iconLookup: app => ""
    property bool busy: false
    property var apps: []
    property var rows: []
    property var folders: ({})
    property string page: "Apps"
    property int tab: 0
    property string error: ""
    property bool power: false
    property string confirm: ""
    readonly property bool settings: page !== "Apps"
    readonly property var managers: ({"Network":["Edit profiles","nm-connection-editor"],
        "Bluetooth":["Pair devices","blueman-manager"], "Audio":["Mixer","pavucontrol"]})
    readonly property var results: {
        const term = search.text.trim().toLowerCase()
        return apps.filter(a => (tab === 2 || a.game === (tab === 1))
            && (a.title + " " + a.keywords + " " + a.id).toLowerCase().includes(term))
    }
    function load(name, action = []) {
        if (busy) return
        if (name !== page) { rows = []; list.positionViewAtBeginning() }
        page = name
        error = ""
        power = false
        confirm = ""
        request([page].concat(action))
    }
    function receive(data) {
        try {
            const response = JSON.parse(data)
            if (response.page === "Apps") {
                if (response.items) apps = response.items
                if (response.error && !settings) error = response.error
                return
            }
            if (response.page !== page && response.page !== "Session") return
            if (response.folders && response.items) {
                folders = response.folders
                if (response.saved) folderSaved(response.saved)
            }
            error = response.error
            if (response.items) {
                if (response.page === page) rows = response.items
            }
        } catch (e) { error = "Could not read settings. Check Python and the system utilities." }
    }
    function back() {
        if (power) { power = false; confirm = "" }
        else if (settings) { page = "Apps"; error = ""; search.forceActiveFocus() }
        else if (search.text) search.clear()
        else dismiss()
    }
    function focusSearch() { search.forceActiveFocus() }
    function resetLauncher() {
        page = "Apps"
        power = false
        confirm = ""
        error = ""
        tab = 0
        search.clear()
        grid.currentIndex = grid.count ? 0 : -1
        grid.positionViewAtBeginning()
    }
    Component.onCompleted: focusSearch()
    Shortcut { sequence: "Escape"; onActivated: root.back() }
    Shortcut { sequence: "Ctrl+Tab"; enabled: !root.settings; onActivated: root.tab = (root.tab+1)%3 }
    MouseArea { anchors.fill: parent; onClicked: root.dismiss() }
    Rectangle {
        id: panel
        anchors.centerIn: parent
        width: Math.min(760, root.width-24)
        height: Math.min(564, root.height-24)
        radius: 19
        color: root.palette.window
        border.color: root.palette.mid
        MouseArea { anchors.fill: parent }
        ColumnLayout {
            anchors.fill: parent
            anchors.margins: 20
            spacing: 14
            RowLayout {
                Layout.fillWidth: true
                visible: !root.settings
                spacing: 5
                Repeater {
                    model: ["Apps","Games","All"]
                    Pill {
                        required property int index
                        required property string modelData
                        text: modelData
                        selected: root.tab === index
                        onClicked: { root.tab = index; search.forceActiveFocus() }
                    }
                }
                Item { Layout.fillWidth: true }
                TextField {
                    id: search
                    Layout.preferredWidth: Math.min(300, panel.width * 0.43)
                    implicitHeight: 38
                    leftPadding: 14
                    rightPadding: 14
                    placeholderText: "Search"
                    placeholderTextColor: Qt.alpha(root.palette.text, 0.62)
                    selectedTextColor: root.palette.highlightedText
                    font.family: root.font.family; font.pixelSize: Math.round(14 * root.fontScale)
                    color: root.palette.text
                    selectionColor: root.palette.highlight
                    background: Rectangle {
                        radius: 10; color: root.palette.base
                        border.color: search.activeFocus ? root.palette.highlight : root.palette.mid
                    }
                    onAccepted: if (grid.currentItem && !root.power) root.start(["launch",root.results[grid.currentIndex].id])
                    Keys.onDownPressed: grid.moveCurrentIndexDown()
                    Keys.onUpPressed: grid.moveCurrentIndexUp()
                    Keys.onRightPressed: event => {
                        if (cursorPosition === length) grid.moveCurrentIndexRight()
                        else event.accepted = false
                    }
                    Keys.onLeftPressed: event => {
                        if (!cursorPosition) grid.moveCurrentIndexLeft()
                        else event.accepted = false
                    }
                }
            }
            GridView {
                id: grid
                visible: !root.settings
                Layout.fillWidth: true
                Layout.fillHeight: true
                clip: true
                boundsBehavior: Flickable.StopAtBounds
                cellWidth: width / Math.max(1, Math.floor(width / 116))
                cellHeight: Math.max(102, 69 + Math.ceil(33 * root.fontScale))
                model: root.results
                onModelChanged: { currentIndex = count ? 0 : -1; positionViewAtBeginning() }
                ScrollBar.vertical: ScrollBar { width: 5 }
                delegate: Rectangle {
                    id: tile
                    required property var modelData
                    required property int index
                    width: grid.cellWidth-6
                    height: grid.cellHeight-5
                    radius: 12
                    readonly property bool picked: GridView.isCurrentItem
                    readonly property color ink: picked ? root.palette.highlightedText : root.palette.windowText
                    color: picked ? root.palette.highlight : hover.containsMouse ? root.palette.light : "transparent"
                    Image {
                        anchors.horizontalCenter: parent.horizontalCenter
                        y: 11; width: 44; height: 44
                        sourceSize: Qt.size(64,64)
                        fillMode: Image.PreserveAspectFit
                        asynchronous: true
                        source: root.iconLookup(tile.modelData)
                        Text {
                            anchors.centerIn: parent
                            visible: parent.status === Image.Error || parent.status === Image.Null
                            color: tile.ink; font.family: root.font.family; font.pixelSize: Math.round(26 * root.fontScale); text: tile.modelData.title.charAt(0)
                        }
                    }
                    Text {
                        y: 60; width: parent.width-8; x: 4
                        text: tile.modelData.title; textFormat: Text.PlainText; color: tile.ink; font.family: root.font.family; font.pixelSize: Math.round(13 * root.fontScale)
                        horizontalAlignment: Text.AlignHCenter
                        maximumLineCount: 2; wrapMode: Text.Wrap; elide: Text.ElideRight
                    }
                    MouseArea {
                        id: hover
                        anchors.fill: parent; hoverEnabled: true
                        onClicked: root.start(["launch",tile.modelData.id])
                    }
                    ToolTip.visible: hover.containsMouse
                    ToolTip.text: tile.modelData.title
                    ToolTip.delay: 800
                }
                Text {
                    anchors.centerIn: parent; color: root.palette.dark; visible: !grid.count
                    text: root.busy ? "Loading…" : "No matches"
                }
            }
            RowLayout {
                visible: root.settings
                Layout.fillWidth: true; Layout.fillHeight: true
                spacing: 16
                ColumnLayout {
                    Layout.minimumWidth: 142; Layout.preferredWidth: 142; Layout.maximumWidth: 142
                    Layout.alignment: Qt.AlignTop
                    spacing: 6
                    Text { text: "Settings"; font.family: root.font.family; font.pixelSize: Math.round(20 * root.fontScale); font.bold: true; color: root.palette.windowText; Layout.bottomMargin: 12 }
                    Repeater {
                        model: ["Network","Bluetooth","Audio","Theme","Wallpaper"]
                        Pill {
                            required property string modelData
                            text: modelData; selected: root.page === text
                            Layout.fillWidth: true; leftAligned: true; enabled: !root.busy
                            onClicked: root.load(text)
                        }
                    }
                }
                Rectangle { Layout.minimumWidth: 1; Layout.maximumWidth: 1; Layout.fillHeight: true; color: root.palette.mid }
                ColumnLayout {
                    Layout.fillWidth: true; Layout.fillHeight: true
                    RowLayout {
                        Layout.fillWidth: true
                        Text { text: root.page; font.family: root.font.family; font.pixelSize: Math.round(19 * root.fontScale); font.bold: true; color: root.palette.windowText; Layout.fillWidth: true }
                        Pill { visible: root.page === "Network"; text: "Join Wi-Fi"; onClicked: root.start(["foot","nmtui","connect"]) }
                        Pill {

                            visible: !!root.managers[root.page]
                            text: (root.managers[root.page] || [""])[0]
                            onClicked: root.start([root.managers[root.page][1]])
                        }
                        Pill { text: "Refresh"; enabled: !root.busy; onClicked: root.load(root.page) }
                    }
                    Repeater {
                        model: root.page === "Wallpaper" ? ["Images", "Live"] : []
                        RowLayout {
                            required property string modelData
                            id: folderRow
                            Layout.fillWidth: true
                            function save() { root.load("Wallpaper", ["folder", modelData, pathField.text]) }
                            Connections {
                                target: root
                                function onFolderSaved(kind) {
                                    if (kind === folderRow.modelData) pathField.text = root.folders[kind]
                                }
                            }
                            Text {
                                text: folderRow.modelData
                                Layout.preferredWidth: 62
                                font: root.font
                                color: root.palette.windowText
                            }
                            TextField {
                                id: pathField
                                Layout.fillWidth: true
                                Layout.minimumWidth: 0
                                selectByMouse: true
                                readonly property string savedPath: root.folders[folderRow.modelData] || ""
                                text: savedPath
                                onSavedPathChanged: text = savedPath
                                placeholderText: "Clear to restore default"
                                onAccepted: folderRow.save()
                                color: root.palette.text
                                background: Rectangle {
                                    radius: 7
                                    color: root.palette.base
                                    border.color: pathField.activeFocus ? root.palette.highlight : root.palette.mid
                                }
                            }
                            Pill {
                                text: "Save"
                                enabled: !root.busy && pathField.text !== root.folders[folderRow.modelData]
                                onClicked: folderRow.save()
                            }
                        }
                    }
                    ListView {
                        id: list
                        Text {
                            anchors.centerIn: parent
                            visible: root.page === "Wallpaper" && !root.busy && !list.count
                            text: "No wallpapers found in these folders"
                            color: root.palette.dark
                            font: root.font
                        }
                        Layout.fillWidth: true; Layout.fillHeight: true
                        clip: true; spacing: 6; model: root.rows
                        boundsBehavior: Flickable.StopAtBounds
                        ScrollBar.vertical: ScrollBar {}
                        delegate: Rectangle {
                            id: row
                            required property var modelData
                            readonly property var d: modelData
                            width: list.width-10; height: d.volume !== undefined ? 98 : 60
                            radius: 10; color: root.palette.light
                            ColumnLayout {
                                anchors.fill: parent; anchors.margins: 9; spacing: 2
                                RowLayout {
                                    Layout.fillWidth: true
                                    Rectangle { width: 7; height: 7; radius: 4; color: row.d.active ? root.palette.highlight : root.palette.mid }
                                    Image {
                                        visible: !!row.d.preview
                                        source: row.d.preview || ""
                                        sourceSize: Qt.size(128, 80)
                                        asynchronous: true
                                        Layout.preferredWidth: 64
                                        Layout.preferredHeight: 40
                                        fillMode: Image.PreserveAspectCrop
                                        clip: true
                                    }
                                    ColumnLayout {
                                        spacing: 2; Layout.fillWidth: true
                                        Text { text: row.d.title; textFormat: Text.PlainText; color: root.palette.windowText; font.family: root.font.family; font.pixelSize: Math.round(14 * root.fontScale); Layout.fillWidth: true; elide: Text.ElideRight }
                                        Text { text: row.d.detail || ""; visible: text !== ""; font.family: root.font.family; font.pixelSize: Math.round(12 * root.fontScale); color: root.palette.dark }
                                    }
                                    Pill {
                                        text: row.d.button || (row.d.active ? "Active" : root.page === "Theme" ? "Apply" : "Set default")
                                        selected: !!row.d.active
                                        enabled: !root.busy && (!!row.d.button || !row.d.active || root.page === "Theme")
                                        onClicked: root.load(root.page,row.d.action)
                                    }
                                }
                                RowLayout {
                                    visible: row.d.volume !== undefined
                                    Slider {
                                        id: level
                                        background: Rectangle {
                                            x: level.leftPadding; y: (level.height - height)/2
                                            implicitWidth: 120; implicitHeight: 5; radius: 3
                                            width: level.availableWidth; color: root.palette.mid
                                            Rectangle {
                                                height: parent.height; width: parent.width * level.visualPosition
                                                color: root.palette.highlight; radius: 3
                                            }
                                        }
                                        handle: Rectangle {
                                            implicitWidth: 16; implicitHeight: 16; radius: 8
                                            x: level.leftPadding + level.visualPosition * (level.availableWidth-width)
                                            y: (level.height-height)/2
                                            color: root.palette.highlight; border.color: root.palette.window
                                        }
                                        Layout.fillWidth: true; to: 100; stepSize: 1; value: row.d.volume || 0
                                        enabled: !root.busy
                                        onPressedChanged: if (!pressed && enabled && visible)
                                            root.load("Audio",["volume",row.d.action[1],row.d.action[2],Math.round(value)+"%"])
                                    }
                                    Text { text: Math.round(level.value)+"%"; color: root.palette.windowText }
                                    Pill {
                                        text: row.d.muted ? "Unmute" : "Mute"; enabled: !root.busy
                                        onClicked: root.load("Audio",["mute",row.d.action[1],row.d.action[2],"toggle"])
                                    }
                                }
                            }
                        }
                    }
                }
            }
            Text {
                Layout.fillWidth: true; visible: root.error !== ""
                text: root.error; textFormat: Text.PlainText; color: root.palette.brightText
                wrapMode: Text.Wrap; maximumLineCount: 3; elide: Text.ElideRight
            }
            Rectangle { Layout.fillWidth: true; implicitHeight: 1; color: root.palette.mid }
            RowLayout {
                Layout.fillWidth: true
                Pill {
                    glyph: "gear.svg"; selected: root.settings; text: root.settings ? "Launcher" : "Settings"
                    enabled: !root.busy
                    onClicked: root.settings ? root.back() : root.load("Network")
                }
                Item { Layout.fillWidth: true }
                Pill { glyph: "power.svg"; text: "Power"; enabled: !root.busy; onClicked: root.power = true }
            }
        }
        MouseArea { anchors.fill: parent; visible: root.power; onClicked: root.back() }
        Rectangle {
            visible: root.power
            anchors.right: parent.right; anchors.bottom: parent.bottom
            anchors.rightMargin: 20; anchors.bottomMargin: 66
            width: 190; height: choices.implicitHeight + 16
            radius: 12; color: root.palette.window; border.color: root.palette.mid
            Column {
                id: choices
                x: 8; y: 8; width: parent.width-16
                Repeater {
                    model: ["Shut down","Reboot","Log out"]
                    Pill {
                        required property string modelData
                        width: choices.width; leftAligned: true
                        danger: root.confirm === modelData
                        text: danger ? "Confirm " + modelData.toLowerCase() : modelData
                        onClicked: {
                            if (!danger) root.confirm = modelData
                            else { root.power = false; root.confirm = ""; root.request(["Session",modelData]) }
                        }
                    }
                }
            }
        }
    }
}
