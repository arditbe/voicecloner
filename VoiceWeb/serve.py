#!/usr/bin/env python3
"""ALTER in the browser.

Serves the web app on http://127.0.0.1:7870, forwards /api/* to the local voice engine
(cloner_server.py on 127.0.0.1:7863, started here if it isn't running), and lists the clips
the engine has saved. Standard library only, so any python3 on macOS can run it.
"""
import http.client
import http.server
import json
import mimetypes
import os
import re
import shutil
import subprocess
import sys
import tempfile
import threading
import urllib.parse
from pathlib import Path

HERE = Path(__file__).resolve().parent
PUBLIC = HERE / "public"
ENGINE_DIR = Path(os.environ.get("VOICE_CLONER_ENGINE", str(HERE.parent / "VoiceEngine" / "indextts2"))).resolve()
CLIPS = ENGINE_DIR / "outputs" / "cloner"
ENGINE = ("127.0.0.1", 7863)
PORT = int(os.environ.get("ALTER_WEB_PORT", "7870"))
LOG = Path.home() / "Library" / "Logs" / "VoiceCloner" / "engine.log"
CLIP_NAME = re.compile(r"^[\w.-]+\.wav$")
MAX_IMPORT = 700 * 1024 * 1024
FFMPEG = shutil.which("ffmpeg") or next((p for p in ("/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg") if os.path.exists(p)), None)

mimetypes.add_type("text/javascript", ".js")
mimetypes.add_type("font/ttf", ".ttf")

engine_process = None


def engine_running() -> bool:
    try:
        conn = http.client.HTTPConnection(*ENGINE, timeout=2)
        conn.request("GET", "/health")
        response = conn.getresponse()
        response.read()
        return response.status == 200
    except OSError:
        return False


def start_engine() -> None:
    """Start the voice engine unless the app, ALTER or a previous run already did."""
    global engine_process
    if engine_running() or not (ENGINE_DIR / "cloner.sh").exists():
        return
    LOG.parent.mkdir(parents=True, exist_ok=True)
    env = dict(os.environ)
    env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:" + env.get("PATH", "/usr/bin:/bin")
    engine_process = subprocess.Popen(["/bin/zsh", str(ENGINE_DIR / "cloner.sh")], cwd=str(ENGINE_DIR),
                                      stdout=open(LOG, "ab"), stderr=subprocess.STDOUT, env=env)


class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    server_version = "AlterWeb"

    def log_message(self, fmt, *args):  # quiet
        pass

    def do_GET(self):
        self.route("GET")

    def do_POST(self):
        self.route("POST")

    def do_PATCH(self):
        self.route("PATCH")

    def do_DELETE(self):
        self.route("DELETE")

    def route(self, method):
        path = urllib.parse.urlsplit(self.path).path
        if path.startswith("/api/"):
            return self.proxy(method, self.path[len("/api"):])
        if path == "/clips" and method == "GET":
            return self.list_clips()
        if path.startswith("/clips/") and method == "GET":
            return self.clip_file(urllib.parse.unquote(path[len("/clips/"):]))
        if path == "/decode" and method == "POST":
            return self.decode()
        if method == "GET":
            return self.static(path)
        self.send_json(405, {"detail": "Not allowed."})

    # -- engine --------------------------------------------------------------------------------

    def proxy(self, method, target):
        length = int(self.headers.get("Content-Length") or 0)
        body = self.rfile.read(length) if length else None
        headers = {}
        if self.headers.get("Content-Type"):
            headers["Content-Type"] = self.headers["Content-Type"]
        conn = http.client.HTTPConnection(*ENGINE, timeout=1800)
        try:
            conn.request(method, target, body=body, headers=headers)
            upstream = conn.getresponse()
        except OSError:
            conn.close()
            return self.send_json(502, {"detail": "The voice engine isn't running yet."})
        self.send_response(upstream.status)
        self.send_header("Content-Type", upstream.getheader("Content-Type") or "application/octet-stream")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Transfer-Encoding", "chunked")
        self.end_headers()
        try:
            # Pass frames on as soon as they arrive, so speech starts playing while it's made.
            while True:
                chunk = upstream.read1(65536)
                if not chunk:
                    break
                self.wfile.write(b"%x\r\n%s\r\n" % (len(chunk), chunk))
                self.wfile.flush()
            self.wfile.write(b"0\r\n\r\n")
            self.wfile.flush()
        except (BrokenPipeError, ConnectionResetError):
            self.close_connection = True       # the page stopped listening; dropping upstream cancels it
        finally:
            conn.close()

    # -- clips ---------------------------------------------------------------------------------

    def list_clips(self):
        clips = []
        if CLIPS.is_dir():
            for meta in CLIPS.glob("*.json"):
                wav = meta.with_suffix(".wav")
                if not wav.exists():
                    continue
                try:
                    info = json.loads(meta.read_text())
                except (OSError, ValueError):
                    continue
                clips.append({"name": wav.name, "text": info.get("text", ""), "style": info.get("style", "natural"),
                              "voice_id": info.get("voice_id"), "voice_name": info.get("voice_name", ""),
                              "seconds": info.get("seconds", 0), "created": info.get("created", "")})
        clips.sort(key=lambda c: c["name"], reverse=True)      # names start with a timestamp
        self.send_json(200, {"clips": clips[:500]})

    def clip_file(self, name):
        path = CLIPS / name
        if not CLIP_NAME.match(name) or not path.is_file():
            return self.send_json(404, {"detail": "No such clip."})
        data = path.read_bytes()
        self.send_response(200)
        self.send_header("Content-Type", "audio/wav")
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Content-Disposition", 'inline; filename="%s"' % name)
        self.end_headers()
        self.wfile.write(data)

    # -- recordings the browser can't decode itself ----------------------------------------------

    def decode(self):
        """Any audio or video file to a mono 22.05 kHz WAV (first 30 minutes), using ffmpeg."""
        length = int(self.headers.get("Content-Length") or 0)
        if not FFMPEG:
            self.rfile.read(length)
            return self.send_json(501, {"detail": "Install ffmpeg to open this kind of file."})
        if not 0 < length <= MAX_IMPORT:
            return self.send_json(413, {"detail": "That file is empty or larger than 700 MB."})
        name = urllib.parse.unquote(self.headers.get("X-Filename") or "recording")
        suffix = os.path.splitext(name)[1][:10] if re.match(r"^[\w. -]+$", name) else ""
        with tempfile.TemporaryDirectory(prefix="alter-decode-") as work:
            source = os.path.join(work, "in" + suffix)
            target = os.path.join(work, "out.wav")
            with open(source, "wb") as f:
                remaining = length
                while remaining:
                    chunk = self.rfile.read(min(remaining, 1 << 20))
                    if not chunk:
                        break
                    f.write(chunk)
                    remaining -= len(chunk)
            result = subprocess.run([FFMPEG, "-v", "error", "-nostdin", "-y", "-i", source, "-t", "1800", "-vn",
                                     "-ac", "1", "-ar", "22050", target], capture_output=True, timeout=600)
            if result.returncode != 0 or not os.path.exists(target):
                return self.send_json(422, {"detail": "That file has no audio ffmpeg can read."})
            data = open(target, "rb").read()
        self.send_response(200)
        self.send_header("Content-Type", "audio/wav")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    # -- files ---------------------------------------------------------------------------------

    def static(self, path):
        relative = "index.html" if path in ("", "/") else path.lstrip("/")
        target = (PUBLIC / relative).resolve()
        if PUBLIC not in target.parents or not target.is_file():
            return self.send_json(404, {"detail": "Not found."})
        data = target.read_bytes()
        self.send_response(200)
        self.send_header("Content-Type", mimetypes.guess_type(target.name)[0] or "application/octet-stream")
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-cache")
        self.end_headers()
        self.wfile.write(data)

    def send_json(self, status, payload):
        data = json.dumps(payload).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)


def main():
    url = "http://127.0.0.1:%d/" % PORT
    try:
        server = http.server.ThreadingHTTPServer(("127.0.0.1", PORT), Handler)
    except OSError:
        print("ALTER is already running at " + url)
        if "--open" in sys.argv:
            subprocess.Popen(["open", url])
        return
    server.daemon_threads = True
    threading.Thread(target=start_engine, daemon=True).start()
    print("ALTER is running at " + url + "  (Ctrl+C stops it)")
    if "--open" in sys.argv:
        subprocess.Popen(["open", url])
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()
        if engine_process is not None and engine_process.poll() is None:
            engine_process.terminate()
            try:
                engine_process.wait(timeout=20)
            except subprocess.TimeoutExpired:
                engine_process.kill()


if __name__ == "__main__":
    main()
