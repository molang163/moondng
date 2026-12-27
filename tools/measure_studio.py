#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Serve a local phone benchmark for a standalone build. No device commands.

    python3 studio/build.py _build/studio.html
    python3 tools/measure_studio.py --html _build/studio.html examples/7280.dng

Open the printed loopback URL in Chrome. When testing a phone, arrange USB
port forwarding separately. Results are printed as JSON lines on the host.
The page requests a screen wake lock during each run. Keep it in the foreground.
Use --output to append them to a file. Stop the server with Ctrl+C.
"""
import argparse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import secrets
import shutil
import sys


def serve(html, files, port, output=None):
    prefix = "/" + secrets.token_urlsafe(18) + "/"
    resources = {
        prefix: (Path(__file__).with_suffix(".html"), "text/html; charset=utf-8"),
        prefix + "studio": (html, "text/html; charset=utf-8"),
        **{f"{prefix}input/{i}": (path, "image/x-adobe-dng") for i, path in enumerate(files)},
    }

    class Handler(BaseHTTPRequestHandler):
        def log_message(self, *args):
            pass  # Keep stdout machine-readable.

        def start(self, kind, size):
            self.send_response(200)
            self.send_header("Content-Type", kind)
            self.send_header("Content-Length", str(size))
            self.send_header("Cache-Control", "no-store")
            self.send_header("Cross-Origin-Opener-Policy", "same-origin")
            self.send_header("Cross-Origin-Embedder-Policy", "require-corp")
            self.send_header("Cross-Origin-Resource-Policy", "same-origin")
            self.send_header("X-Frame-Options", "SAMEORIGIN")
            self.send_header("X-Content-Type-Options", "nosniff")
            self.send_header("Referrer-Policy", "no-referrer")
            self.end_headers()

        def do_GET(self):
            if self.headers.get("Host") != host:
                return self.send_error(403)
            if self.path == prefix + "count":
                body = str(len(files)).encode()
                self.start("application/json", len(body))
                self.wfile.write(body)
                return
            if self.path not in resources:
                return self.send_error(404)
            path, kind = resources[self.path]
            with path.open("rb") as stream:
                self.start(kind, path.stat().st_size)
                shutil.copyfileobj(stream, self.wfile)

        def do_POST(self):
            if (self.headers.get("Host") != host or self.path != prefix + "result"
                    or self.headers.get("Origin") != "http://" + host
                    or self.headers.get_content_type() != "application/json"):
                return self.send_error(403)
            try:
                size = int(self.headers.get("Content-Length", 0))
                if not 0 < size <= 16384:
                    raise ValueError()
                result = json.loads(self.rfile.read(size))
                index = result["index"]
                if type(index) is not int or not 0 <= index < len(files):
                    raise ValueError()
            except (ValueError, TypeError, KeyError):
                return self.send_error(400)
            result["sample"] = files[index].name
            line = json.dumps(result, ensure_ascii=False)
            print(line, flush=True)
            if output:
                with output.open("a", encoding="utf-8") as stream:
                    print(line, file=stream)
            self.start("application/json", 2)
            self.wfile.write(b"{}")

    with ThreadingHTTPServer(("127.0.0.1", port), Handler) as server:
        host = f"127.0.0.1:{server.server_port}"
        print("http://" + host + prefix, file=sys.stderr, flush=True)
        server.serve_forever()


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--html", required=True, type=Path, help="standalone studio build")
    parser.add_argument("--port", default=8765, type=int, help="loopback port, or 0 for an available one")
    parser.add_argument("--output", type=Path, help="append reports in JSON Lines format")
    parser.add_argument("files", type=Path, nargs="+", help="DNG files to test, in order")
    args = parser.parse_args()
    for path in [args.html, *args.files]:
        if not path.is_file():
            parser.error(f"missing input: {path}")
        if args.output and args.output.exists() and args.output.samefile(path):
            parser.error("the results file cannot be a benchmark input")
    try:
        serve(args.html, args.files, args.port, args.output)
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
