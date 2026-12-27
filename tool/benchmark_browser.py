"""Run the compiled benchmark in isolated headless Chrome on localhost."""

import argparse
import json
import pathlib
import subprocess
import tempfile
import time
from http.server import BaseHTTPRequestHandler, HTTPServer

PAGE = b"""<!DOCTYPE html><meta charset="utf-8"><title>Scene Locomotion</title>
<pre id="report">Profiling 24 playback cases...</pre>
<script>
function receiveProfile(text) {
  document.getElementById("report").textContent = text;
  fetch('/result', {method:'POST', body:text});
}
window.onerror = (error) => receiveProfile(JSON.stringify({error:String(error)}));
</script>
<script defer src="/benchmark.js"></script>"""


def run(args):
    result = []

    class Handler(BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def do_GET(self):
            if self.path not in ("/", "/benchmark.js"):
                self.send_error(404)
                return
            js = self.path == "/benchmark.js"
            data = args.js.read_bytes() if js else PAGE
            self.send_response(200)
            self.send_header("Cross-Origin-Opener-Policy", "same-origin")
            self.send_header("Cross-Origin-Embedder-Policy", "require-corp")
            self.send_header("Content-Type", "text/javascript" if js else "text/html")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)

        def do_POST(self):
            size = int(self.headers.get("Content-Length", 0))
            if (self.path != "/result" or self.headers.get("Origin") != origin
                    or not 1 <= size <= 16000000):
                self.send_error(400)
                return
            result.append(json.loads(self.rfile.read(size)))
            self.send_response(204)
            self.end_headers()

    with tempfile.TemporaryDirectory() as profile, HTTPServer(("127.0.0.1", 0), Handler) as host:
        host.timeout = 1
        origin = f"http://127.0.0.1:{host.server_port}"
        deadline = time.monotonic() + 480
        with subprocess.Popen([
            args.chrome, "--headless", f"--user-data-dir={profile}",
            "--disable-background-networking", "--no-first-run",
            "--disable-background-timer-throttling", "--window-size=1280,720", origin,
        ], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL) as browser:
            try:
                while not result and browser.poll() is None and time.monotonic() < deadline:
                    host.handle_request()
            finally:
                browser.terminate()
                try:
                    browser.wait(timeout=10)
                except subprocess.TimeoutExpired:
                    browser.kill()
        if not result:
            raise SystemExit("Chrome exited or did not finish in 8 minutes")
        data = result[0]
        if "error" in data:
            raise SystemExit(data["error"])
        data["browser"] = subprocess.check_output(
            [args.chrome, "--version"], text=True
        ).strip()
        args.output.write_text(json.dumps(data, separators=(",", ":")) + "\n")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("js", type=pathlib.Path)
    parser.add_argument("output", type=pathlib.Path)
    parser.add_argument("--chrome", default="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome")
    run(parser.parse_args())
