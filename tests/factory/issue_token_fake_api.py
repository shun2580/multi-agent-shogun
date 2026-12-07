#!/usr/bin/python3
"""A tiny fake of the GitHub App installation-token endpoint, for tests only.

  issue_token_fake_api.py <state_dir> <public_key.pem> <app_id> <installation_id>

Listens on 127.0.0.1 (random port, written to <state_dir>/port). For every
POST /app/installations/<installation_id>/access_tokens it
  - verifies the RS256 JWT against the fake public key (via openssl),
  - appends one JSON line to <state_dir>/requests.jsonl (claims, signature
    verdict, requested repositories/permissions - never the JWT itself),
  - keeps the last raw JWT in <state_dir>/last_jwt.txt (fake key, test only),
  - answers according to the word in <state_dir>/mode.
Stops by itself when <state_dir>/stop exists (or after 900 s), so the test
never has to kill anything.
"""

import base64
import json
import os
import subprocess
import sys
import time
from http.server import BaseHTTPRequestHandler, HTTPServer

state_dir, pubkey, app_id, inst_id = sys.argv[1:5]
FAKE_TOKEN = "ghs_FAKEfakeFAKE0123456789abcdef"
MARKER = "RESPONSE_BODY_MARKER_93f1"


def b64u_dec(s):
    return base64.urlsafe_b64decode(s + "=" * (-len(s) % 4))


def mode():
    try:
        with open(os.path.join(state_dir, "mode")) as f:
            return f.read().strip() or "ok"
    except OSError:
        return "ok"


def verify_jwt(jwt):
    parts = jwt.split(".")
    if len(parts) != 3:
        return None, False
    try:
        claims = {
            "header": json.loads(b64u_dec(parts[0])),
            "payload": json.loads(b64u_dec(parts[1])),
        }
        sig = b64u_dec(parts[2])
    except ValueError:
        return None, False
    sigfile = os.path.join(state_dir, "sig.bin")
    with open(sigfile, "wb") as f:
        f.write(sig)
    r = subprocess.run(
        ["/usr/bin/openssl", "dgst", "-sha256", "-verify", pubkey, "-signature", sigfile],
        input=(parts[0] + "." + parts[1]).encode(),
        capture_output=True,
    )
    return claims, r.returncode == 0


class H(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def send(self, status, doc, raw=None):
        body = raw if raw is not None else json.dumps(doc).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_POST(self):
        n = int(self.headers.get("Content-Length", "0"))
        raw = self.rfile.read(n)
        auth = self.headers.get("Authorization", "")
        jwt = auth[7:] if auth.startswith("Bearer ") else ""
        claims, ok = verify_jwt(jwt)
        try:
            req = json.loads(raw or b"{}")
        except ValueError:
            req = None
        rec = {
            "path": self.path,
            "method": "POST",
            "claims": claims,
            "signature_ok": ok,
            "body": req,
            "user_agent": self.headers.get("User-Agent"),
            "accept": self.headers.get("Accept"),
            "time": int(time.time()),
        }
        with open(os.path.join(state_dir, "requests.jsonl"), "a") as f:
            f.write(json.dumps(rec) + "\n")
        with open(os.path.join(state_dir, "last_jwt.txt"), "w") as f:
            f.write(jwt)

        if self.path != "/app/installations/%s/access_tokens" % inst_id:
            return self.send(404, {"message": "Not Found"})
        if not ok or (claims or {}).get("payload", {}).get("iss") != app_id:
            return self.send(401, {"message": "Bad credentials"})
        if not isinstance(req, dict):
            return self.send(422, {"message": "Invalid request"})

        repos = req.get("repositories", [])
        perms = dict(req.get("permissions", {}))
        m = mode()
        if m == "http500":
            return self.send(500, {"message": "Server Error", "detail": MARKER})
        if m == "http403":
            return self.send(403, {"message": "Resource not accessible by integration"})
        if m == "http200":
            return self.send(200, {"token": FAKE_TOKEN, "marker": MARKER})
        if m == "badjson":
            return self.send(201, None, raw=b"{not json " + MARKER.encode())
        if m == "notoken":
            return self.send(201, {"expires_at": "2099-01-01T00:00:00Z", "marker": MARKER})
        if m == "wrongtype":
            return self.send(201, {"token": {"x": MARKER}})
        if m == "widepermissions":
            perms["workflows"] = "write"
        if m == "adminpermissions":
            perms["administration"] = "write"
        if m == "statuspermissions":
            perms["statuses"] = "write"
        if m == "otherrepo":
            repos = repos + ["some-other-repo"]
        token = FAKE_TOKEN
        if m == "longtoken":
            # new-style stateless token: ghs_<id>_<header>.<payload>.<sig>, ~520 chars
            token = "ghs_12345_" + ".".join(
                ["eyJhbGciOiJSUzI1NiJ9" + "A" * 20, "B" * 336, "C" * 134]
            )
        elif m == "tokenspace":
            token = "ghs_has a space_0123456789"
        elif m == "tokennewline":
            token = "ghs_has\nnewline_0123456789"
        elif m == "tokenshort":
            token = "ghs_1"
        elif m == "tokenhuge":
            token = "ghs_" + "A" * 5000
        granted = dict(perms)
        granted["metadata"] = "read"
        return self.send(
            201,
            {
                "token": token,
                "expires_at": "2099-01-01T00:00:00Z",
                "permissions": granted,
                "repository_selection": "selected",
                "repositories": [{"name": r} for r in repos],
                "marker": MARKER,
            },
        )


srv = HTTPServer(("127.0.0.1", 0), H)
srv.timeout = 0.2
with open(os.path.join(state_dir, "port.tmp"), "w") as f:
    f.write(str(srv.server_port))
os.replace(os.path.join(state_dir, "port.tmp"), os.path.join(state_dir, "port"))
deadline = time.time() + 900
while time.time() < deadline and not os.path.exists(os.path.join(state_dir, "stop")):
    srv.handle_request()
srv.server_close()
