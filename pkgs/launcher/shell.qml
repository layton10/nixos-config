import QtQuick
import Quickshell
import Quickshell.Wayland
import Quickshell.Io

PanelWindow {
    id: panel
    property bool readyToShow: false
    property bool opened: Quickshell.env("QUICKLAUNCHER_PRELOAD") !== "1"
    visible: readyToShow && opened

    function showLauncher() {
        if (!opened || menu.settings || menu.power) menu.resetLauncher()
        if (catalog.running) {
            catalog.write("refresh\n")
        } else {
            retryCatalog.stop()
            catalog.running = true
        }
        opened = true
        Qt.callLater(menu.focusSearch)
    }

    IpcHandler {
        target: "quicklauncher"
        function toggle(): void {
            if (panel.opened) panel.opened = false
            else panel.showLauncher()
        }
        function openLauncher(): void { panel.showLauncher() }
        function ping(): void {}
        function stop(): void { Qt.quit() }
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
        stdinEnabled: true
        command: panel.helper.concat(["watch"])
        running: true
        stdout: SplitParser {
            onRead: line => { if (line.trim()) menu.receive(line) }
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
            menu.theme = colors
            readyToShow = true
        } catch (error) {
            console.warn("Quicklauncher GTK palette:", error)
        }
    }

    // A missing or stalled GTK helper must not leave the launcher invisible.
    Timer {
        interval: 1500
        running: !panel.readyToShow
        onTriggered: panel.readyToShow = true
    }

    anchors { left: true; right: true; top: true; bottom: true }
    exclusionMode: ExclusionMode.Ignore
    color: "transparent"
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.Exclusive
    WlrLayershell.namespace: "quicklauncher"
    readonly property var helper: ["python3", Quickshell.shellPath("backend.py")]
    Process {
        id: job
        stdout: StdioCollector {
            onStreamFinished: menu.receive(text)
        }
    }
    Process {
        command: ["python3", Quickshell.shellPath("theme.py")]
        running: true
        onExited: panel.readyToShow = true
        stdout: SplitParser {
            onRead: line => panel.applyTheme(line)
        }
    }
    MenuView {
        id: menu
        anchors.fill: parent
        busy: job.running
        iconLookup: app => panel.resolveIcon(app)
        onRequest: args => {
            job.command = helper.concat(args)
            job.running = true
        }
        onStart: args => {
            Quickshell.execDetached(args[0] === "launch" ? helper.concat(args) : args)
            panel.opened = false
        }
        onDismiss: panel.opened = false
    }
}
