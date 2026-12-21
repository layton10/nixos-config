import QtQuick
import Quickshell
import Quickshell.Wayland
import Quickshell.Io

PanelWindow {
    id: panel
    property string stage: "main"
    property string output: ""
    property var paletteData: ({})
    property bool themed: false
    property var rect: null
    property string failure: ""
    property bool confirmAfterPause: false
    property int countdown: 3
    property double started: 0
    property int elapsed: 0
    property var controlScreen: null
    property bool atBottom: false
    readonly property bool live: stage === "recording"
    readonly property bool interactive: ["main","ready","countdown","paused","confirm","error"].includes(stage)
    readonly property var target: findOutput(output)
    readonly property int barY: atBottom ? height - bar.height : 0

    function findOutput(name) {
        for (const s of Quickshell.screens) if (s.name===name) return s
        return Quickshell.screens[0] || null
    }
    Component.onCompleted: {
        output = Quickshell.env("QUICKCAPTURE_OUTPUT") || ""
        if (!output) {
            const active = ToplevelManager.activeToplevel
            if (active && active.screens.length) output = active.screens[0].name
        }
    }
    screen: live && controlScreen ? controlScreen : target
    // Keep the layer surface alive while the helper owns the capture.
    visible: true
    readonly property bool shown: themed && (interactive || (live && controlScreen !== null))
    mask: Region {
        width: panel.shown ? panel.width : 0
        height: panel.shown ? panel.height : 0
    }
    color: "transparent"
    exclusionMode: ExclusionMode.Ignore
    anchors.top: !atBottom
    anchors.bottom: atBottom
    margins.top: 18
    margins.bottom: 18
    implicitWidth: stage==="error" ? 420 : Math.max(234,bar.implicitWidth)
    implicitHeight: stage==="error" ? 138 : 78

    WlrLayershell.namespace: "quickcapture"
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.keyboardFocus: shown && interactive ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None

    function fail(message) {
        atBottom=false
        controlScreen=null
        failure=message
        stage="error"
        console.error("Quickcapture:",message)
    }
    function launch(op,video,region) {
        if (worker.running) return
        const args={op:op, output:target ? target.name : output, region:region,
                    video:video, rect:rect, mic:bar.mic, system:bar.systemAudio}
        worker.command=["@python@", Quickshell.shellPath("capture.py"), JSON.stringify(args)]
        console.log("Quickcapture launching",op,args.output)
        worker.running=true
        stage=op==="pick" ? "select" : "starting"
        watchdog.restart()
    }
    function pick(video,region) {
        rect=null
        if (video && !region) { stage="ready"; return }
        launch("pick",video,region)
    }
    function command(number,next) {
        if (!worker.running) { fail("The recorder is no longer running."); return }
        stage=next
        worker.signal(number)
    }
    function positionControls() {
        controlScreen=null
        atBottom=false
        if (rect && target) {
            if (rect[1]-target.y >= 104) { controlScreen=target; return }
            if (target.y+target.height-rect[1]-rect[3] >= 104) {
                atBottom=true
                controlScreen=target
                return
            }
        }
        for (const s of Quickshell.screens) {
            if (s.name!==target.name) { controlScreen=s; break }
        }
    }
    function receive(line) {
        let data
        try { data=JSON.parse(line) }
        catch (error) { fail("Invalid capture response: "+line); return }
        console.log("Quickcapture received",data.event)
        if (data.event==="error") { fail(data.message); return }
        if (data.event==="cancelled" || data.event==="saved") {
            stage="done"
            Qt.quit()
            return
        }
        if (data.event==="ready") {
            rect=data.rect
            if (rect) {
                const [x,y,w,h]=rect
                let found=false
                for (const s of Quickshell.screens) {
                    if (x>=s.x && y>=s.y && x+w<=s.x+s.width && y+h<=s.y+s.height) {
                        output=s.name; found=true; break
                    }
                }
                if (!found) { fail("Select a recording area within one monitor."); return }
            }
            stage="ready"
        } else if (data.event==="recording") {
            elapsed=Math.floor(data.seconds)
            started=Date.now()-data.seconds*1000
            positionControls()
            stage="recording"
        } else if (data.event==="paused") {
            elapsed=Math.floor(data.seconds)
            atBottom=false
            controlScreen=null
            stage=confirmAfterPause ? "confirm" : "paused"
            confirmAfterPause=false
        }
    }
    function act(name) {
        switch (name) {
        case "screen": pick(false,false); break
        case "region": pick(false,true); break
        case "movie": pick(true,false); break
        case "clip": case "reselect": pick(true,true); break
        case "mic": bar.mic=!bar.mic; break
        case "audio": bar.systemAudio=!bar.systemAudio; break
        case "start": countdown=3; stage="countdown"; break
        case "resume":
            if (stage==="paused") command(10,"starting")
            else launch("start",true,!!rect)
            break
        case "pause": command(10,"pausing"); break
        case "stop": command(12,"saving"); break
        case "discard":
            if (live) { confirmAfterPause=true; act("pause") }
            else stage="confirm"
            break
        case "keep": stage="paused"; break
        case "delete": command(1,"ending"); break
        case "close": Qt.quit(); break
        case "retry": failure=""; rect=null; stage="main"; break
        }
    }
    function shortcut() {
        if (live) act("pause")
        else if (stage==="paused") act("stop")
        else if (stage==="confirm") act("keep")
        else if (interactive) act("close")
    }
    function clockText() {
        return Math.floor(elapsed/60).toString().padStart(2,"0")+":"+(elapsed%60).toString().padStart(2,"0")
    }
    IpcHandler {
        target: "quickcapture"
        function activate(): void { panel.shortcut() }
        function ping(): void {}
    }
    Process {
        id: worker
        stdout: SplitParser { onRead: line => { if (line.trim()) panel.receive(line) } }
        stderr: SplitParser { onRead: line => console.warn("Quickcapture backend:",line) }
        onExited: (code,status) => {
            if (code!==0) console.error("Quickcapture exit",code,status)
            watchdog.restart()
        }
    }
    Timer {
        id: watchdog
        interval: 450
        onTriggered: {
            if (!worker.running && ["select","starting","recording","paused","pausing","saving","ending"].includes(panel.stage))
                panel.fail("Capture process stopped. Run quickcapture --log for details.")
        }
    }
    Process {
        id: watcher
        command: ["@watcher@"]
        running: true
        stdout: SplitParser {
            onRead: line => {
                if (!line.trim()) return
                const value=JSON.parse(line)
                if (value.window && value.fg && value.accent) {
                    panel.paletteData=value
                    panel.themed=true
                }
            }
        }
        onExited: retry.restart()
    }
    Timer { id: retry; interval: 5000; onTriggered: watcher.running=true }
    Timer { interval: 1800; running: !panel.themed; onTriggered: panel.themed=true }
    Timer {
        running: panel.stage==="countdown"
        repeat: true; interval: 1000
        onTriggered: if (--panel.countdown===0) panel.act("resume")
    }
    Timer {
        running: panel.live; repeat: true; interval: 200
        onTriggered: panel.elapsed=Math.floor((Date.now()-panel.started)/1000)
    }
    Shortcut {
        sequence: "Escape"
        enabled: panel.shown && panel.interactive
        onActivated: panel.act(panel.stage==="paused" ? "discard" : panel.stage==="confirm" ? "keep" : "close")
    }
    Toolbar {
        id: bar
        visible: panel.shown
        anchors.horizontalCenter: parent.horizontalCenter
        y: panel.barY
        theme: panel.paletteData
        stage: panel.stage
        caption: {
            switch(stage) {
            case "error": return "Capture failed"
            case "ready": return panel.rect ? panel.rect[2]+" × "+panel.rect[3] : panel.target ? panel.target.name : "Screen"
            case "countdown": return panel.countdown+"   ·   Print Screen to pause"
            case "recording": case "paused": return panel.clockText()
            case "confirm": return "Discard recording?"
            default: return ""
            }
        }
        onAction: name => panel.act(name)
    }
    Rectangle {
        visible: panel.shown && panel.stage==="error"
        anchors.horizontalCenter: parent.horizontalCenter
        y: 48; width: parent.width; height: 88
        color: bar.color; radius: 8; border.color: bar.tint(.2)
        Text {
            anchors.fill: parent; anchors.margins: 9
            text: panel.failure; textFormat: Text.PlainText
            font.family: bar.family; font.pixelSize: 12; color: bar.fg
            wrapMode: Text.Wrap; maximumLineCount: 4; elide: Text.ElideRight
        }
    }
    Timer { id: delay; interval: 340; running: bar.hint!=="" && panel.shown }
    Rectangle {
        anchors.horizontalCenter: parent.horizontalCenter
        y: panel.atBottom ? 1 : 50
        visible: panel.shown && bar.hint!=="" && !delay.running
        color: bar.color; radius: 7; border.color: bar.tint(.2)
        width: Math.min(panel.width,tip.implicitWidth+18); height: 27
        Text {
            id: tip
            anchors.centerIn: parent
            width: parent.width-14
            text: bar.hint; textFormat: Text.PlainText; horizontalAlignment: Text.AlignHCenter
            font.family: bar.family; font.pixelSize: 12; color: bar.fg; elide: Text.ElideRight
        }
    }
}
