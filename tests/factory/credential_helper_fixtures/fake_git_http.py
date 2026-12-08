#!/usr/bin/env python3
"""偽の git の宛先(試験用)。127.0.0.1 だけで待ち受け、git http-backend を CGI で呼ぶ。

GitHub へは繋がぬ。全ての要求に Basic 認証を求め、credential helper が働いた時だけ通す。

  fake_git_http.py --root DIR --port-file FILE --log FILE [--lifetime SEC]

- DIR/<owner>/<repo>.git の bare repo を配る(git http-backend の GIT_PROJECT_ROOT)
- 認証: username が x-access-token で、password が正規表現 FAKE_TOKEN_RE に合えば通す
  (環境変数。既定 ^ghs_FAKE_[0-9]+_[0-9a-f]+$)。token の値はログに書かぬ。
- ログ: 1 行 "METHOD path auth=none|ok|bad"
- 止め方: GET /__quit(認証なし)で終わる。--lifetime 秒たつと自分で終わる(試験が落ちても居残らぬ)
- 起動したら --port-file に待ち受けのポート番号を書く
"""
import argparse
import base64
import os
import re
import subprocess
import sys
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

ARGS = None
TOKEN_RE = re.compile(os.environ.get("FAKE_TOKEN_RE", r"^ghs_FAKE_[0-9]+_[0-9a-f]+$"))
LOCK = threading.Lock()
LAST = {"t": 0.0}


def log(line):
    with LOCK:
        with open(ARGS.log, "a", encoding="utf-8") as f:
            f.write(line + "\n")


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt, *a):  # 標準の出力は黙らせる(token は載らぬが静かにしておく)
        pass

    def _auth_state(self):
        h = self.headers.get("Authorization")
        if not h:
            return "none"
        try:
            kind, b64 = h.split(" ", 1)
            user, _, pw = base64.b64decode(b64).decode().partition(":")
        except Exception:
            return "bad"
        if kind.lower() == "basic" and user == "x-access-token" and TOKEN_RE.match(pw):
            return "ok"
        return "bad"

    def _read_body(self):
        te = self.headers.get("Transfer-Encoding", "").lower()
        if "chunked" in te:
            out = b""
            while True:
                size = int(self.rfile.readline().strip().split(b";")[0] or b"0", 16)
                if size == 0:
                    self.rfile.readline()
                    break
                out += self.rfile.read(size)
                self.rfile.readline()
            return out
        n = int(self.headers.get("Content-Length") or 0)
        return self.rfile.read(n) if n else b""

    def _handle(self):
        if self.command == "GET" and self.path == "/__quit":
            log("GET /__quit auth=none")
            self.send_response(200)
            self.send_header("Content-Length", "0")
            self.send_header("Connection", "close")
            self.end_headers()
            threading.Thread(target=self.server.shutdown, daemon=True).start()
            return

        state = self._auth_state()
        log("%s %s auth=%s" % (self.command, self.path.split("?")[0] + ("?" + self.path.split("?", 1)[1] if "?" in self.path else ""), state))
        body = self._read_body()
        if state != "ok":
            self.send_response(401)
            self.send_header("WWW-Authenticate", 'Basic realm="fake-git"')
            self.send_header("Content-Length", "0")
            self.end_headers()
            return

        path, _, query = self.path.partition("?")
        env = {
            "PATH": os.environ.get("PATH", "/usr/bin:/bin"),
            "GIT_HTTP_EXPORT_ALL": "1",
            "GIT_PROJECT_ROOT": ARGS.root,
            "REQUEST_METHOD": self.command,
            "PATH_INFO": path,
            "QUERY_STRING": query,
            "CONTENT_TYPE": self.headers.get("Content-Type", ""),
            "CONTENT_LENGTH": str(len(body)),
            "REMOTE_USER": "x-access-token",
            "REMOTE_ADDR": "127.0.0.1",
            "SERVER_PROTOCOL": "HTTP/1.1",
            "GIT_CONFIG_NOSYSTEM": "1",
            "GIT_CONFIG_GLOBAL": os.devnull,
            "HOME": ARGS.root,
        }
        if self.headers.get("Content-Encoding"):
            env["HTTP_CONTENT_ENCODING"] = self.headers["Content-Encoding"]
        if self.headers.get("Git-Protocol"):
            env["GIT_PROTOCOL"] = self.headers["Git-Protocol"]
        p = subprocess.run(
            ["git", "http-backend"], input=body, env=env, capture_output=True
        )
        head, _, payload = p.stdout.partition(b"\r\n\r\n")
        if not _:
            head, _, payload = p.stdout.partition(b"\n\n")
        status = 200
        headers = []
        for ln in head.decode("latin-1").splitlines():
            if ":" not in ln:
                continue
            k, v = ln.split(":", 1)
            v = v.strip()
            if k.lower() == "status":
                status = int(v.split()[0])
            else:
                headers.append((k, v))
        self.send_response(status)
        for k, v in headers:
            if k.lower() not in ("content-length", "transfer-encoding"):
                self.send_header(k, v)
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)

    do_GET = _handle
    do_POST = _handle


def main():
    global ARGS
    ap = argparse.ArgumentParser()
    ap.add_argument("--root", required=True)
    ap.add_argument("--port-file", required=True)
    ap.add_argument("--log", required=True)
    ap.add_argument("--lifetime", type=float, default=120.0)
    ARGS = ap.parse_args()
    ARGS.root = os.path.abspath(ARGS.root)

    srv = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    srv.daemon_threads = True
    with open(ARGS.port_file + ".tmp", "w", encoding="utf-8") as f:
        f.write(str(srv.server_address[1]))
    os.replace(ARGS.port_file + ".tmp", ARGS.port_file)

    # 寿命での自己終了(試験が落ちても居残らぬように)
    timer = threading.Timer(ARGS.lifetime, srv.shutdown)
    timer.daemon = True
    timer.start()
    try:
        srv.serve_forever()
    finally:
        timer.cancel()
        srv.server_close()


if __name__ == "__main__":
    sys.exit(main())
