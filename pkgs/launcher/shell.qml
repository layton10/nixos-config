pragma ComponentBehavior: Bound
import QtQuick
import Quickshell
import Quickshell.Wayland
import Quickshell.Io

ShellRoot {
    id: panel
    property bool opened: false
    property string outputName: ""
    property var theme: ({})
    property var apps: []
    property bool catalogReady: false
    property bool gtkReady: false
    property bool startupTimedOut: false
    readonly property bool initialized: (gtkReady && catalogReady) || startupTimedOut
    readonly property bool showing: initialized && opened && outputName !== ""
    property int openCount: 0
    property double requestTime: 0
    property int frameDelay: -1
    signal refocus()

    Timer {
        interval: 3000
        running: !panel.initialized
        onTriggered: {
            if (!panel.gtkReady)
                panel.theme = {window: "#252525", base: "#303030", fg: "#eeeeee",
                               text: "#eeeeee", accent: "#dddddd", ink: "#202020"}
            panel.startupTimedOut = true
        }
    }

    function chooseOutput(name) {
        const screens = Quickshell.screens
        for (const output of screens)
            if (output.name === name) return name
        const active = ToplevelManager.activeToplevel
        if (active && active.screens.length) {
            for (const output of screens)
                if (output === active.screens[0]) return output.name
        }
        for (const output of screens)
            if (output.name === outputName) return outputName
        return screens.length ? screens[0].name : ""
    }
    Component.onCompleted: {
        if (Quickshell.env("QUICKLAUNCHER_PRELOAD") !== "1")
            showLauncher(Quickshell.env("QUICKLAUNCHER_OUTPUT") || "")
    }
    Connections {
        target: Quickshell
        function onScreensChanged() {
            if (panel.opened) panel.outputName = panel.chooseOutput(panel.outputName)
        }
    }
    function showLauncher(name = "") {
        const target = chooseOutput(name)
        if (opened && outputName === target) {
            refocus()
            return
        }
        requestTime = Date.now()
        frameDelay = -1
        openCount++
        outputName = target
        opened = true
    }
    function toggleLauncher() {
        if (opened) opened = false
        else showLauncher()
    }

    SocketServer {
        path: Quickshell.env("QUICKLAUNCHER_SOCKET") || ""
        active: path.length > 0
        handler: Socket {
            id: peer
            parser: SplitParser {
                onRead: command => {
                    if (command === "openLauncher") panel.showLauncher()
                    else if (command.startsWith("openOn ")) panel.showLauncher(command.slice(7))
                    else if (command === "toggle") panel.toggleLauncher()
                    else if (command !== "ping") return
                    peer.write("1")
                    peer.flush()
                }
            }
        }
    }

    IpcHandler {
        target: "quicklauncher"
        function toggle(): void { panel.toggleLauncher() }
        function openLauncher(): void { panel.showLauncher() }
        function openOn(name: string): void { panel.showLauncher(name) }
        function ping(): void {}
        function status(): string {
            return "pid=" + Quickshell.processId + " opens=" + panel.openCount
                + " output=" + (panel.outputName || "none")
                + " showing=" + panel.showing + " gtk=" + panel.gtkReady
                + " apps=" + panel.apps.length + " lastFrameMs=" + panel.frameDelay
        }
        function stop(): void { Qt.quit() }
    }

    function readCatalog(line) {
        try {
            const response = JSON.parse(line)
            if (!response.items) {
                console.warn("Quicklauncher catalog:", response.error)
                return
            }
            for (const app of response.items)
                app.searchText = (app.title + " " + app.keywords + " " + app.id).toLowerCase()
            apps = response.items
            catalogReady = true
        } catch (error) {
            console.warn("Quicklauncher catalog:", error)
        }
    }

    function resolveIcon(app: var): string {
        for (const name of app.iconNames) {
            const url = Quickshell.iconPath(name, true)
            if (url) return url
        }
        if (app.iconFile) return app.iconFile
        return Quickshell.iconPath("application-x-executable", true) || ""
    }

    Process {
        id: catalog
        command: panel.helper.concat(["watch"])
        running: true
        stdout: SplitParser {
            onRead: line => { if (line.trim()) panel.readCatalog(line) }
        }
        onExited: retryCatalog.start()
    }
    Timer {
        id: retryCatalog
        interval: 5000
        onTriggered: catalog.running = true
    }

    function applyTheme(line: string) {
        if (!line.trim()) return
        try {
            const colors = JSON.parse(line)
            if (!colors.window || !colors.fg || !colors.accent) return
            theme = colors
            gtkReady = true
        } catch (error) {
            console.warn("Quicklauncher GTK palette:", error)
        }
    }

    readonly property var helper: ["python3", Quickshell.shellPath("backend.py")]
    Timer {
        id: retryTheme
        interval: 5000
        onTriggered: themeWatcher.running = true
    }
    Process {
        id: themeWatcher
        onExited: retryTheme.start()
        command: ["python3", Quickshell.shellPath("theme.py")]
        running: true
        stdout: SplitParser {
            onRead: line => panel.applyTheme(line)
        }
    }
    Variants {
        model: Quickshell.screens
        delegate: PanelWindow {
            id: surface
            required property var modelData
            screen: modelData
            visible: panel.initialized
            readonly property bool selected: panel.showing && panel.outputName === modelData.name
            property bool waitingForFrame: false
            mask: Region {
                width: surface.selected ? surface.width : 0
                height: surface.selected ? surface.height : 0
            }
            function focusIfSelected() {
                if (selected) menu.focusSearch()
            }
            function resetIfHidden() {
                if (!selected) menu.resetLauncher()
            }
            onSelectedChanged: {
                waitingForFrame = selected
                if (selected) Qt.callLater(focusIfSelected)
                else Qt.callLater(resetIfHidden)
            }
            Connections {
                target: panel
                function onRefocus() {
                    if (!surface.selected) return
                    if (menu.settings || menu.power) menu.resetLauncher()
                    Qt.callLater(surface.focusIfSelected)
                }
            }
            Connections {
                target: menu.Window.window
                enabled: surface.waitingForFrame
                function onFrameSwapped() {
                    if (!surface.selected || !surface.waitingForFrame) return
                    panel.frameDelay = Date.now() - panel.requestTime
                    surface.waitingForFrame = false
                }
            }
            anchors { left: true; right: true; top: true; bottom: true }
            exclusionMode: ExclusionMode.Ignore
            color: "transparent"
            WlrLayershell.layer: WlrLayer.Overlay
            WlrLayershell.keyboardFocus: surface.selected ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None
            WlrLayershell.namespace: "quicklauncher"
            Process {
                id: job
                stdout: StdioCollector {
                    onStreamFinished: menu.receive(text)
                }
            }
            MenuView {
                id: menu
                visible: surface.selected
                enabled: surface.selected
                anchors.fill: parent
                theme: panel.theme
                apps: panel.apps
                catalogReady: panel.catalogReady
                busy: job.running
                iconLookup: app => panel.resolveIcon(app)
                onRequest: args => {
                    job.command = panel.helper.concat(args)
                    job.running = true
                }
                onStart: args => {
                    Quickshell.execDetached(args[0] === "launch" ? panel.helper.concat(args) : args)
                    if (surface.selected) panel.opened = false
                }
                onDismiss: { if (surface.selected) panel.opened = false }
            }
        }
    }
}
