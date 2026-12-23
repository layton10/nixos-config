import QtQuick
import Quickshell
import Quickshell.Wayland
import Quickshell.Io

ShellRoot {
    id: panel
    property string stage: "main"
    property string session: ""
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
    property bool micEnabled: false
    property bool systemEnabled: false
    onStageChanged: console.log("Quickcapture stage",stage,output,JSON.stringify(rect))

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
    function fail(message) {
        atBottom=false
        controlScreen=null
        failure=message
        stage="error"
        console.error("Quickcapture:",message)
    }
    function launch(op,video,region) {
        if (worker.running) return
        session="capture-"+Date.now()+"-"+Math.random().toString(36).slice(2)
        const args={op:op, session:session, output:target ? target.name : output, region:region,
                    video:video, rect:rect, mic:micEnabled, system:systemEnabled}
        worker.command=["@python@", Quickshell.shellPath("capture.py"), JSON.stringify(args)]
        console.log("Quickcapture launching",op,args.output)
        worker.running=true
        stage=op==="pick" ? "capturing" : "starting"
        watchdog.restart()
    }
    property bool selectingVideo: false
    property string returnStage: "main"

    function pick(video,region) {
        if (region) {
            selectingVideo=video
            returnStage=stage==="ready" ? "ready" : "main"
            stage="drawing"
            return
        }
        rect=null
        if (video) stage="ready"
        else launch("pick",false,false)
    }
    function cancelDrawing() {
        if (stage==="drawing") stage=returnStage
    }
    function finishDrawing(display,x0,y0,x1,y1) {
        if (stage!=="drawing") return
        const x=Math.min(x0,x1), y=Math.min(y0,y1)
        let w=Math.abs(x1-x0), h=Math.abs(y1-y0)
        if (selectingVideo) { w-=w%2; h-=h%2 }
        if (w<2 || h<2) return
        output=display.name
        rect=[display.x+x,display.y+y,w,h]
        if (selectingVideo) stage="ready"
        else launch("pick",false,true)
    }
    Variants {
        model: Quickshell.screens
        delegate: PanelWindow {
            id: overlay
            required property var modelData
            screen: modelData
            visible: true
            readonly property bool drawing: panel.stage==="drawing"
            readonly property bool primaryOutput: panel.target && panel.target.name===modelData.name
            readonly property bool showBar: panel.themed && (panel.live
                ? !!panel.controlScreen && panel.controlScreen.name===modelData.name
                : panel.interactive && primaryOutput)
            mask: Region {
                x: overlay.drawing ? 0 : Math.round(toolbarHost.x)
                y: overlay.drawing ? 0 : Math.round(toolbarHost.y)
                width: overlay.drawing ? overlay.width : overlay.showBar ? toolbarHost.width : 0
                height: overlay.drawing ? overlay.height : overlay.showBar ? toolbarHost.height : 0
            }
            color: "transparent"
            anchors { top: true; bottom: true; left: true; right: true }
            exclusionMode: ExclusionMode.Ignore
            WlrLayershell.namespace: "quickcapture-"+Quickshell.env("QUICKCAPTURE_LAYER_ID")
            WlrLayershell.layer: WlrLayer.Overlay
            WlrLayershell.keyboardFocus: primaryOutput && (drawing || (showBar && panel.interactive))
                ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None

            Item {
                anchors.fill: parent
                visible: overlay.drawing
                Rectangle {
                    anchors.fill: parent
                    color: "#44000000"
                }
                Rectangle {
                    visible: dragArea.dragging
                    x: Math.min(dragArea.sx,dragArea.ex)
                    y: Math.min(dragArea.sy,dragArea.ey)
                    width: Math.abs(dragArea.ex-dragArea.sx)
                    height: Math.abs(dragArea.ey-dragArea.sy)
                    color: "#30ffffff"
                    border.color: "white"
                    border.width: 2
                }
                Rectangle {
                    anchors.horizontalCenter: parent.horizontalCenter
                    y: 24
                    width: prompt.implicitWidth+32
                    height: 40
                    radius: 10
                    color: "#ed202124"
                    Text {
                        id: prompt
                        anchors.centerIn: parent
                        color: "white"
                        font.pixelSize: 14
                        text: {
                            if (!dragArea.dragging) return "Drag to select an area   ·   Esc or right-click to cancel"
                            const step=panel.selectingVideo ? 2 : 1
                            return Math.floor(Math.abs(dragArea.ex-dragArea.sx)/step)*step+" × "+
                                   Math.floor(Math.abs(dragArea.ey-dragArea.sy)/step)*step
                        }
                    }
                }
                MouseArea {
                    id: dragArea
                    anchors.fill: parent
                    cursorShape: Qt.CrossCursor
                    acceptedButtons: Qt.LeftButton | Qt.RightButton
                    property int sx: 0
                    property int sy: 0
                    property int ex: 0
                    property int ey: 0
                    property bool dragging: false
                    function updateEnd(px,py) {
                        ex=Math.max(0,Math.min(width,Math.round(px)))
                        ey=Math.max(0,Math.min(height,Math.round(py)))
                    }
                    onVisibleChanged: if (!visible) dragging=false
                    onCanceled: dragging=false
                    onPressed: mouse => {
                        if (mouse.button===Qt.RightButton) { panel.cancelDrawing(); return }
                        updateEnd(mouse.x,mouse.y)
                        sx=ex; sy=ey; dragging=true
                    }
                    onPositionChanged: mouse => { if (dragging) updateEnd(mouse.x,mouse.y) }
                    onReleased: mouse => {
                        if (!dragging || mouse.button!==Qt.LeftButton) return
                        updateEnd(mouse.x,mouse.y)
                        dragging=false
                        const display=overlay.modelData
                        const startX=sx, startY=sy, endX=ex, endY=ey
                        Qt.callLater(function() { panel.finishDrawing(display,startX,startY,endX,endY) })
                    }
                }
            }
            Shortcut {
                sequence: "Escape"
                enabled: overlay.primaryOutput && (overlay.drawing || (overlay.showBar && panel.interactive))
                onActivated: {
                    if (overlay.drawing) panel.cancelDrawing()
                    else panel.act(panel.stage==="paused" ? "discard" : panel.stage==="confirm" ? "keep" : "close")
                }
            }
            Item {
                id: toolbarHost
                visible: overlay.showBar
                anchors.horizontalCenter: parent.horizontalCenter
                y: panel.live && panel.atBottom ? parent.height-height-18 : 18
                width: panel.stage==="error" ? 420 : Math.max(234,bar.implicitWidth)
                height: panel.stage==="error" ? 138 : 78
                Toolbar {
                    id: bar
                    visible: toolbarHost.visible
                    anchors.horizontalCenter: parent.horizontalCenter
                    y: panel.live && panel.atBottom ? parent.height-height : 0
                    mic: panel.micEnabled
                    systemAudio: panel.systemEnabled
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
                    visible: toolbarHost.visible && panel.stage==="error"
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
                Timer { id: delay; interval: 340; running: bar.hint!=="" && toolbarHost.visible }
                Rectangle {
                    anchors.horizontalCenter: parent.horizontalCenter
                    y: panel.atBottom ? 1 : 50
                    visible: toolbarHost.visible && bar.hint!=="" && !delay.running
                    color: bar.color; radius: 7; border.color: bar.tint(.2)
                    width: Math.min(toolbarHost.width,tip.implicitWidth+18); height: 27
                    Text {
                        id: tip
                        anchors.centerIn: parent
                        width: parent.width-14
                        text: bar.hint; textFormat: Text.PlainText; horizontalAlignment: Text.AlignHCenter
                        font.family: bar.family; font.pixelSize: 12; color: bar.fg; elide: Text.ElideRight
                    }
                }
            }
        }
    }
    Timer { running: panel.stage==="drawing"; interval: 90000; onTriggered: panel.cancelDrawing() }
    function command(number,next) {
        if (!worker.running) { fail("The recorder is no longer running."); return }
        stage=next
        worker.signal(number)
    }
    function positionControls(excluded) {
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
        if (excluded && target) controlScreen=target
    }
    function receive(line) {
        let data
        try { data=JSON.parse(line) }
        catch (error) { fail("Invalid capture response: "+line); return }
        console.log("Quickcapture received",data.event)
        if (data.event==="error") { fail(data.message); return }
        if (data.event==="cancelled" || data.event==="saved") {
            stage="done"
            return
        }
        if (data.event==="recording") {
            elapsed=Math.floor(data.seconds)
            started=Date.now()-data.seconds*1000
            positionControls(data.excluded===true)
            stage="recording"
        } else if (data.event==="excluded" && live) {
            positionControls(true)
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
        case "mic": micEnabled=!micEnabled; break
        case "audio": systemEnabled=!systemEnabled; break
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
        case "delete": command(28,"ending"); break
        case "close": Qt.quit(); break
        case "retry": failure=""; rect=null; stage="main"; break
        }
    }
    function shortcut() {
        if (stage==="drawing") cancelDrawing()
        else if (live) act("pause")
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
        function deliver(token: string, payload: string): string {
            if (!panel.session || token !== panel.session) return "stale"
            panel.receive(payload)
            return "accepted"
        }
    }
    Process {
        id: worker
        onStarted: console.log("Quickcapture helper started",worker.processId)
        stderr: SplitParser { onRead: line => console.warn("Quickcapture backend:",line) }
        onExited: (code,status) => {
            panel.session=""
            if (panel.stage==="done") { Qt.quit(); return }
            if (code!==0) console.error("Quickcapture exit",code,status)
            watchdog.restart()
        }
    }
    Timer {
        id: watchdog
        interval: 450
        onTriggered: {
            if (!worker.running && ["capturing","starting","recording","paused","pausing","saving","ending"].includes(panel.stage))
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
}
