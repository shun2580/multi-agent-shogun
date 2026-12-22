#!/usr/bin/python3
"""A tiny fake of the GitHub API for the tests of scripts/ci/contract-of-pr.sh.

  contract_of_pr_fake_api.py <state_dir>

Listens on 127.0.0.1 (random port, written to <state_dir>/port). It reads nothing else than <state_dir>/world.json, which
the tests rewrite, and the words in <state_dir>/mode.

  GET  /repos/<owner>/<repo>/pulls/<n>               world["pulls"][<n>]; world["pulls_later"][<n>], when there is one, once
                                                     requests.jsonl holds a request for the files
  GET  /repos/<owner>/<repo>/pulls/<n>/files         world["files"][<n>] (a list), in pages of per_page items
  GET  /repos/<owner>/<repo>/issues/<n>              world["issues"][<n>]
  GET  /repos/<owner>/<repo>/issues/<n>/events       world["events"][<n>] (a list), in pages of per_page items
  POST /graphql                                      world["graphql_of"][<variables.number>], else world["graphql"]

A request without the header "Authorization: Bearer <FAKE_TOKEN>" gets 401. A missing entry gets 404. Modes (words):
pull500, pull_not_json, pull_redirect, issue500, issue_not_json, events500, events_not_json, events_endless (every page
is full, for ever), files500, files_not_json, graphql500, graphql_not_json. Every request adds one line to <state_dir>/requests.jsonl: the method,
the path, the query and the kind of the credential (never the credential itself).

It stops by itself when <state_dir>/stop exists (or after 300 s), so a test never has to kill anything.
"""

import json
import os
import re
import sys
import threading
import time
import urllib.parse
from http.server import BaseHTTPRequestHandler, HTTPServer

state_dir = sys.argv[1]
# deliberately not shaped like a real token
FAKE_TOKEN = "fake-read-token-3f9a7c21d0"
MARKER = "RESPONSE_BODY_MARKER_9d41"


def in_state(name):
    return os.path.join(state_dir, name)


def modes():
    try:
        with open(in_state("mode")) as handle:
            return set(handle.read().split())
    except OSError:
        return set()


def files_were_read():
    with open(in_state("requests.jsonl")) as handle:
        return any(json.loads(line)["path"].endswith("/files") for line in handle)


def load_world():
    with open(in_state("world.json")) as handle:
        return json.load(handle)


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def send(self, status, doc=None, raw=None, location=None):
        body = raw if raw is not None else json.dumps(doc).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        if location is not None:
            self.send_header("Location", location)
        self.end_headers()
        try:
            self.wfile.write(body)
        except (BrokenPipeError, ConnectionResetError):
            pass

    def fail(self, status):
        self.send(status, {"message": MARKER})

    def record(self):
        auth = self.headers.get("Authorization")
        if auth is None:
            kind = "none"
        elif auth == "Bearer " + FAKE_TOKEN:
            kind = "token"
        else:
            kind = "other"
        split = urllib.parse.urlsplit(self.path)
        rec = {"method": self.command, "path": urllib.parse.unquote(split.path), "query": split.query, "auth": kind}
        with open(in_state("requests.jsonl"), "a") as handle:
            handle.write(json.dumps(rec) + "\n")
        return rec

    def answer(self, name, doc, m):
        if name + "500" in m:
            return self.fail(500)
        if name + "_not_json" in m:
            return self.send(200, raw=("<html>" + MARKER).encode())
        if doc is None:
            return self.fail(404)
        return self.send(200, doc)

    def page(self, items, query):
        query = urllib.parse.parse_qs(query)
        per_page = int(query.get("per_page", ["30"])[0])
        page = int(query.get("page", ["1"])[0])
        if type(items) is list:
            return items[(page - 1) * per_page: page * per_page]
        return items

    def do_POST(self):
        raw = self.rfile.read(int(self.headers.get("Content-Length", "0")))
        rec = self.record()
        if rec["auth"] != "token":
            return self.fail(401)
        if rec["path"] != "/graphql":
            return self.fail(404)
        world = load_world()
        number = str(json.loads(raw)["variables"]["number"])
        return self.answer("graphql", world.get("graphql_of", {}).get(number, world.get("graphql")), modes())

    def do_GET(self):
        rec = self.record()
        if rec["auth"] != "token":
            return self.fail(401)
        m = modes()
        world = load_world()
        path = rec["path"]
        found = re.match(r"^/repos/[^/]+/[^/]+/pulls/(\d+)$", path)
        if found:
            if "pull_redirect" in m:
                return self.send(302, {"message": "moved"}, location="http://127.0.0.1:9/elsewhere")
            pulls = world.get("pulls", {})
            if found.group(1) in world.get("pulls_later", {}) and files_were_read():
                pulls = world["pulls_later"]
            return self.answer("pull", pulls.get(found.group(1)), m)
        found = re.match(r"^/repos/[^/]+/[^/]+/pulls/(\d+)/files$", path)
        if found:
            return self.answer("files", self.page(world.get("files", {}).get(found.group(1)), rec["query"]), m)
        found = re.match(r"^/repos/[^/]+/[^/]+/issues/(\d+)$", path)
        if found:
            return self.answer("issue", world.get("issues", {}).get(found.group(1)), m)
        found = re.match(r"^/repos/[^/]+/[^/]+/issues/(\d+)/events$", path)
        if found:
            query = urllib.parse.parse_qs(rec["query"])
            per_page = int(query.get("per_page", ["30"])[0])
            page = int(query.get("page", ["1"])[0])
            if "events_endless" in m:
                return self.send(200, [{"event": "commented", "id": page * 1000 + i} for i in range(per_page)])
            return self.answer("events", self.page(world.get("events", {}).get(found.group(1)), rec["query"]), m)
        return self.fail(404)


server = HTTPServer(("127.0.0.1", 0), Handler)
with open(in_state("port.tmp"), "w") as handle:
    handle.write(str(server.server_address[1]))
os.replace(in_state("port.tmp"), in_state("port"))


def watch():
    deadline = time.time() + 300
    while time.time() < deadline and not os.path.exists(in_state("stop")):
        time.sleep(0.2)
    server.shutdown()


threading.Thread(target=watch, daemon=True).start()
server.serve_forever()
