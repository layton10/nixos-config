import os
import re
import shutil
import signal
import stat
import fcntl
import subprocess as sp
import sys
import tempfile
import time
from datetime import datetime
from pathlib import Path

import json
import traceback

PICTURES = Path.home() / "pictures/screenshots"
VIDEOS = Path.home() / "videos/screen-recordings"


def notify(title, body):
    try:
        sp.Popen(["notify-send", "-a", "Quickcapture", title, str(body)],
                 stdin=sp.DEVNULL, stdout=sp.DEVNULL, stderr=sp.DEVNULL)
    except OSError:
        pass


def stamp():
    return datetime.now().strftime("%Y-%m-%d_%H-%M-%S-%f")


def run(*cmd):
    log(f"Starting {cmd[0]}")
    result = sp.run(cmd, capture_output=True, text=True, timeout=12 if cmd[0] in ("grim","pactl") else None)
    log(f"{cmd[0]} exited {result.returncode}")
    if result.returncode:
        raise RuntimeError(result.stderr.strip()[-450:] or cmd[0] + " failed")
    return result.stdout.strip()


def geometry(rect):
    x, y, w, h = rect
    return f"{x},{y} {w}x{h}"


def selection(video):
    log("Waiting for slurp selection")
    proc = sp.run(["slurp", "-f", "%x,%y %wx%h"], capture_output=True, text=True)
    log(f"slurp exited {proc.returncode}")
    if proc.returncode:
        if proc.stderr.strip() and "cancel" not in proc.stderr.lower():
            raise RuntimeError(proc.stderr.strip())
        return None
    match = re.fullmatch(r"(-?\d+),(-?\d+) (\d+)x(\d+)", proc.stdout.strip())
    if not match:
        raise ValueError("Invalid region")
    x, y, w, h = map(int, match.groups())
    if video:
        w, h = w - w % 2, h - h % 2
        if min(w, h) < 2:
            raise ValueError("Select a larger area")
    return x, y, w, h


def screenshot(args):
    PICTURES.mkdir(parents=True, exist_ok=True)
    target = PICTURES / ("Screenshot_" + stamp() + ".png")
    temp = target.with_suffix(".part")
    try:
        run("grim", "-t", "png", *args, str(temp))
        if temp.stat().st_size == 0:
            raise RuntimeError("grim returned an empty screenshot")
        temp.replace(target)
    finally:
        temp.unlink(missing_ok=True)
    try:
        log(f"PNG written to {target}")
        with target.open("rb") as image:
            copied = sp.run(["wl-copy", "--type", "image/png"], stdin=image,
                            stdout=sp.DEVNULL, stderr=sp.DEVNULL, timeout=3).returncode == 0
    except (OSError, sp.TimeoutExpired):
        copied = False
    notify("Screenshot saved" + (" and copied" if copied else ""), target)
    return target


def ffmpeg(*args):
    return ["ffmpeg", "-hide_banner", "-loglevel", "error", "-nostdin", "-y", *args]


class Recording:
    def __init__(self, args, system, mic):
        self.args = args
        self.sources = []
        if system:
            self.sources.append(run("pactl", "get-default-sink") + ".monitor")
        if mic:
            self.sources.append(run("pactl", "get-default-source"))
        VIDEOS.mkdir(parents=True, exist_ok=True)
        self.folder = Path(tempfile.mkdtemp(prefix=".capture-", dir=VIDEOS))
        self.target = VIDEOS / ("Recording_" + stamp() + ".mp4")
        self.ack = None
        self.confirmed = False
        self.parts = []
        self.children = []
        self.elapsed = 0
        self.started = None

    def start(self):
        base = self.folder / str(len(self.parts))
        commands = [["wf-recorder", *self.args, "-c", "libx264", "-p", "preset=ultrafast",
                     "-p", "crf=20", "-x", "yuv420p", "-D", "-r", "30",
                     "-f", str(base.with_suffix(".mkv"))]]
        if self.sources:
            inputs = []
            for source in self.sources:
                inputs += ["-thread_queue_size", "512", "-f", "pulse", "-i", source]
            if len(self.sources) == 2:
                inputs += ["-filter_complex", "amix=inputs=2:duration=longest"]
            commands.append(ffmpeg(*inputs, "-ar", "48000", "-ac", "2", "-c:a", "aac",
                                   "-b:a", "192k", str(base.with_suffix(".m4a"))))
        with (self.folder / "capture.log").open("ab") as recorder_log:
            for cmd in commands:
                log(f"Starting {cmd[0]}")
                token = os.environ.get("QUICKCAPTURE_LAYER_ID", "")
                tagged = cmd[0] == "wf-recorder" and re.fullmatch(r"[0-9a-f-]{36}", token)
                argv = ["quickcapture-recorder-" + token, *cmd[1:]] if tagged else cmd
                proc = sp.Popen(argv, executable=cmd[0], stdin=sp.DEVNULL,
                                stdout=recorder_log, stderr=recorder_log)
                self.children.append(proc)
                if tagged:
                    self.ack = control_path().parent / f"quickcapture-{token}-{proc.pid}.ready"
                    self.confirmed = False
        self.started = time.monotonic()

    def excluded(self):
        if self.ack and not self.confirmed and self.ack.is_file():
            self.confirmed = True
            log("Pinnacle confirmed toolbar exclusion")
        return self.confirmed

    def duration(self):
        return self.elapsed + (time.monotonic() - self.started if self.started else 0)

    def halt(self):
        self.elapsed = self.duration()
        self.started = None
        for proc in self.children:
            if proc.poll() is None:
                proc.send_signal(signal.SIGINT)
        for proc in self.children:
            try:
                proc.wait(timeout=6)
            except sp.TimeoutExpired:
                proc.kill()
                proc.wait()
        self.children.clear()
        if self.ack:
            self.ack.unlink(missing_ok=True)
            self.ack = None
        self.confirmed = False

    def pause(self):
        self.halt()
        base = self.folder / str(len(self.parts))
        video = base.with_suffix(".mkv")
        audio = base.with_suffix(".m4a")
        segment = base.with_suffix(".mp4")
        args = ["-i", str(video)]
        if self.sources:
            args += ["-i", str(audio), "-map", "0:v:0", "-map", "1:a:0"]
        run(*ffmpeg(*args, "-c", "copy", str(segment)))
        self.parts.append(segment)
        video.unlink()
        audio.unlink(missing_ok=True)

    def save(self):
        if not self.parts:
            raise RuntimeError("No video frames were recorded")
        if len(self.parts) == 1:
            self.parts[0].replace(self.target)
        else:
            listing = self.folder / "clips.txt"
            listing.write_text("".join(f"file '{part.name}'\n" for part in self.parts))
            merged = self.folder / "merged.mp4"
            run(*ffmpeg("-f", "concat", "-safe", "1", "-i", str(listing),
                        "-c", "copy", "-movflags", "+faststart", str(merged)))
            merged.replace(self.target)
        shutil.rmtree(self.folder)
        notify("Recording saved", self.target)


def send(event, **data):
    payload = json.dumps(dict(event=event, **data))
    token = request.get("session")
    if not token:
        print(payload, flush=True)
        return
    log(f"Sending {event} to toolbar")
    try:
        reply = sp.run([os.environ["QUICKCAPTURE_QS"], "-p", os.environ["QUICKCAPTURE_CONFIG"],
                        "ipc", "call", "quickcapture", "deliver", token, payload],
                       capture_output=True, text=True, timeout=4)
        if reply.returncode == 0 and reply.stdout.strip() == "accepted":
            log(f"Toolbar accepted {event}")
            return
        problem = (reply.stderr or reply.stdout or "No acknowledgement").strip()[-400:]
    except (OSError, sp.TimeoutExpired) as exc:
        problem = str(exc)
    log(f"Delivery failed for {event}: {problem}")
    if event in ("recording", "paused"):
        notify("Quickcapture " + event, "Toolbar unavailable. Run quickcapture --stop to save.")


def log(message):
    try:
        path = Path(os.environ.get("XDG_RUNTIME_DIR") or Path.home() / ".cache")
        path.mkdir(exist_ok=True, parents=True)
        with (path / "quickcapture.log").open("a") as stream:
            print(datetime.now().isoformat(timespec="seconds"), message, file=stream)
    except OSError:
        pass


def capture_args(request, rect):
    if rect:
        return ["-g", geometry(rect)]
    if not request.get("output"):
        raise RuntimeError("No active monitor detected")
    return ["-o", request["output"]]


def control_path():
    return Path(os.environ.get("XDG_RUNTIME_DIR") or Path.home() / ".cache") / "quickcapture-stop.fifo"


def stop_active():
    try:
        fd = os.open(control_path(), os.O_WRONLY | os.O_NONBLOCK | os.O_NOFOLLOW)
        try:
            if not stat.S_ISFIFO(os.fstat(fd).st_mode):
                return 1
            os.write(fd, b"S")
        finally:
            os.close(fd)
    except OSError as exc:
        log(f"No reachable recorder: {exc}")
        return 1
    log("Requested stop and save")
    return 0


def supervise():
    # Only explicit toolbar actions are forwarded to the independent recorder.
    commands = []
    for sig in (signal.SIGUSR1, signal.SIGUSR2, signal.SIGWINCH):
        signal.signal(sig, lambda number, frame: commands.append(number))
    parent = os.getppid()
    child = sp.Popen([sys.executable, __file__, "--backend", sys.argv[1]],
                     start_new_session=True, stdin=sp.DEVNULL, stdout=sp.DEVNULL,
                     stderr=sp.DEVNULL)
    while child.poll() is None:
        if commands:
            child.send_signal(commands.pop(0))
        if os.getppid() != parent:
            log("Toolbar process exited; recorder remains available via --stop")
            return 0
        time.sleep(.04)
    return child.returncode


def serve(request):
    rec = control = lock = None
    bound = False
    op = request["op"]
    parent = os.getppid()
    log(f"pid={os.getpid()} video={request.get('video')} region={request.get('region')} {op} on {request.get('output', '')}")
    try:
        # Start the process first. Allow the compositor to remove the toolbar.
        time.sleep(0.16)
        if op == "pick":
            video = request["video"]
            rect = request.get("rect") if request["region"] else None
            if request["region"] and not rect:
                if request.get("session"):
                    raise ValueError("Missing area from toolbar")
                rect = selection(video)
            if request["region"] and not rect:
                send("cancelled")
                return
            if video:
                send("ready", rect=rect)
            else:
                path = screenshot(capture_args(request, rect))
                log(f"Saved {path}")
                send("saved", path=str(path))
            return
        if op != "start":
            raise ValueError("Unknown capture command")

        path = control_path()
        path.parent.mkdir(parents=True, exist_ok=True)
        lock = path.with_suffix(".lock").open("a")
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise RuntimeError("Recording already active. Run quickcapture --stop to save it.")
        path.unlink(missing_ok=True)
        os.mkfifo(path, 0o600)
        bound = True
        control = os.open(path, os.O_RDWR | os.O_NONBLOCK | os.O_NOFOLLOW)
        pending = []
        def enqueue(number, frame):
            pending.append(number)
        for number in (signal.SIGUSR1, signal.SIGUSR2, signal.SIGWINCH, signal.SIGTERM, signal.SIGINT):
            signal.signal(number, enqueue)
        args = capture_args(request, request.get("rect"))
        log(f"Recording source {args}")
        rec = Recording(args, request["system"], request["mic"])
        rec.start()
        time.sleep(.35)
        if any(proc.poll() is not None for proc in rec.children):
            detail = (rec.folder / "capture.log").read_text(errors="replace").strip()
            raise RuntimeError(detail[-450:] or "Recorder failed to start")
        send("recording", seconds=rec.duration(), excluded=rec.excluded())
        while True:
            if parent is not None and (parent == 1 or os.getppid() != parent):
                parent = None
                log("Recording session detached from toolbar")
                notify("Quickcapture still active", "Press Print Screen or run quickcapture --stop to save.")
            try:
                if b"S" in os.read(control, 32):
                    pending.insert(0, signal.SIGUSR2)
            except BlockingIOError:
                pass
            if any(p.poll() is not None for p in rec.children):
                detail = (rec.folder / "capture.log").read_text(errors="replace").strip()
                raise RuntimeError(detail[-450:] or "Recorder exited unexpectedly")
            if rec.started and not rec.confirmed and rec.excluded():
                send("excluded")
            if not pending:
                time.sleep(0.04)
                continue
            command = pending.pop(0)
            if command == signal.SIGWINCH:
                rec.halt()
                shutil.rmtree(rec.folder)
                send("cancelled")
                return
            if command == signal.SIGUSR1:
                if rec.started:
                    rec.pause()
                    send("paused", seconds=rec.elapsed)
                else:
                    time.sleep(0.16)
                    rec.start()
                    send("recording", seconds=rec.duration(), excluded=rec.excluded())
                continue
            if rec.started:
                rec.pause()
            rec.save()
            log(f"Saved {rec.target}")
            if command == signal.SIGUSR2:
                send("saved", path=str(rec.target))
            return
    except Exception as error:
        message = str(error)
        if rec:
            message += "\nRecovery folder: " + str(rec.folder)
        log(traceback.format_exc())
        notify("Quickcapture failed", message)
        send("error", message=message)
        raise SystemExit(1)
    finally:
        if control is not None:
            os.close(control)
        if bound:
            path.unlink(missing_ok=True)
        if lock:
            lock.close()
        if rec:
            rec.halt()


if __name__ == "__main__":
    os.umask(0o077)
    if sys.argv[1] == "--stop":
        raise SystemExit(stop_active())
    if sys.argv[1] == "--backend":
        request = json.loads(sys.argv[2])
    elif sys.argv[1] == "--record-region":
        selected = selection(True)
        if not selected:
            raise SystemExit(0)
        request = dict(op="start", video=True, region=True, rect=selected,
                       mic="--mic" in sys.argv, system="--system" in sys.argv)
        print("Recording area", geometry(selected), "— run quickcapture --stop to save.", flush=True)
    elif sys.argv[1] in ("--screen", "--region"):
        request = dict(op="pick", video=False, region=sys.argv[1]=="--region",
                       output=sys.argv[2] if len(sys.argv)>2 else "")
    else:
        request = json.loads(sys.argv[1])
        if request["op"] == "start":
            raise SystemExit(supervise())
    serve(request)
