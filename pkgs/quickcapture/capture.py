import os
import re
import shutil
import signal
import select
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
    result = sp.run(cmd, capture_output=True, text=True)
    if result.returncode:
        raise RuntimeError(result.stderr.strip()[-450:] or cmd[0] + " failed")
    return result.stdout.strip()


def geometry(rect):
    x, y, w, h = rect
    return f"{x},{y} {w}x{h}"


def selection(video):
    proc = sp.run(["slurp", "-f", "%x,%y %wx%h"], capture_output=True, text=True)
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
        with (self.folder / "capture.log").open("ab") as log:
            for cmd in commands:
                self.children.append(sp.Popen(cmd, stdin=sp.DEVNULL, stdout=log, stderr=log))
        self.started = time.monotonic()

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
    try:
        print(json.dumps(dict(event=event, **data)), flush=True)
    except BrokenPipeError:
        # Prevent a second failed flush during interpreter shutdown.
        with open(os.devnull, "w") as sink:
            os.dup2(sink.fileno(), sys.stdout.fileno())
        log(f"Toolbar disconnected during {event}")
        if event not in ("error", "saved", "cancelled"):
            raise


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


def serve(request):
    rec = None
    op = request["op"]
    log(f"{op} on {request.get('output', '')}")
    try:
        # Start the process first. Allow the compositor to remove the toolbar.
        time.sleep(0.16)
        if op == "pick":
            video = request["video"]
            rect = selection(video) if request["region"] else None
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

        # The QML process sends Linux signals only after the recording is ready.
        pending = []
        def enqueue(number, frame):
            pending.append(number)
        for number in (signal.SIGUSR1, signal.SIGUSR2, signal.SIGHUP, signal.SIGTERM, signal.SIGINT):
            signal.signal(number, enqueue)
        args = capture_args(request, request.get("rect"))
        rec = Recording(args, request["system"], request["mic"])
        rec.start()
        send("recording", seconds=0)
        connection = select.poll()
        connection.register(sys.stdout, select.POLLERR | select.POLLHUP)
        while True:
            if connection.poll(0):
                raise BrokenPipeError("Toolbar closed during recording")
            if any(p.poll() is not None for p in rec.children):
                detail = (rec.folder / "capture.log").read_text(errors="replace").strip()
                raise RuntimeError(detail[-450:] or "Recorder exited unexpectedly")
            if not pending:
                time.sleep(0.04)
                continue
            command = pending.pop(0)
            if command == signal.SIGHUP:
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
                    send("recording", seconds=rec.elapsed)
                continue
            if rec.started:
                rec.pause()
            rec.save()
            log(f"Saved {rec.target}")
            if command == signal.SIGUSR2:
                send("saved", path=str(rec.target))
            return
    except BrokenPipeError as error:
        message = f"Toolbar connection lost ({error})"
        if rec:
            rec.halt()
            message += "\nRecovery folder: " + str(rec.folder)
        log(message)
        notify("Quickcapture stopped", message)
    except Exception as error:
        message = str(error)
        if rec:
            message += "\nRecovery folder: " + str(rec.folder)
        log(traceback.format_exc())
        notify("Quickcapture failed", message)
        send("error", message=message)
    finally:
        if rec:
            rec.halt()


if __name__ == "__main__":
    os.umask(0o077)
    serve(json.loads(sys.argv[1]))
