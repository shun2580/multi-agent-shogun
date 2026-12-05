#!/usr/bin/python3
"""A tiny fake of the GitHub API for the tests of scripts/factory/review-gh.

  review_gh_fake_api.py <state_dir> <public_key.pem> <app_id> <installation_id>

Listens on 127.0.0.1 (random port, written to <state_dir>/port).

  - POST /app/installations/<id>/access_tokens verifies the RS256 JWT against
    the fake public key and answers with FAKE_TOKEN.
  - /repos/<owner>/<repo>/... answers from <state_dir>/world.json, which the
    tests rewrite. A request with a wrong Authorization header gets 401.
    The lists attest reads (pulls, actions/runs, jobs, check-suites, check-runs,
    statuses) have a name each: the modes <name>500, <name>403, <name>_token403,
    <name>_not_json, <name>_slow, <name>_endless_full, <name>_endless_link and
    <name>_miscount switch failures on.
  - world["next_pull"][<number>] replaces a pull request after it was read once.
  - The words in <state_dir>/mode switch failures on.
  - Every request adds one line to <state_dir>/requests.jsonl (never the JWT or
    the token). While a request that carries a credential is waiting for its
    answer, the command lines of all processes (and the environment of the
    client) are searched for it: that is what `ps` would show.
  - The last raw JWT is kept in <state_dir>/last_jwt.txt (fake key, test only).

Stops by itself when <state_dir>/stop exists (or after 600 s), so the test
never has to kill anything.
"""

import base64
import glob
import json
import os
import re
import subprocess
import sys
import time
import urllib.parse
from http.server import BaseHTTPRequestHandler, HTTPServer

state_dir, pubkey, app_id, inst_id = sys.argv[1:5]
# deliberately not shaped like a real token
FAKE_TOKEN = "fake-installation-token-7c1d0e9a4b"
MARKER = "RESPONSE_BODY_MARKER_5b2e"


def path_in_state(name):
    return os.path.join(state_dir, name)


def modes():
    try:
        with open(path_in_state("mode")) as f:
            return set(f.read().split())
    except OSError:
        return set()


def load_world():
    with open(path_in_state("world.json")) as f:
        return json.load(f)


def save_world(world):
    with open(path_in_state("world.tmp"), "w") as f:
        json.dump(world, f)
    os.replace(path_in_state("world.tmp"), path_in_state("world.json"))


def b64u_dec(s):
    return base64.urlsafe_b64decode(s + "=" * (-len(s) % 4))


def verify_jwt(jwt):
    parts = jwt.split(".")
    if len(parts) != 3:
        return None, False
    try:
        claims = {"header": json.loads(b64u_dec(parts[0])), "payload": json.loads(b64u_dec(parts[1]))}
        sig = b64u_dec(parts[2])
    except ValueError:
        return None, False
    with open(path_in_state("sig.bin"), "wb") as f:
        f.write(sig)
    r = subprocess.run(
        ["/usr/bin/openssl", "dgst", "-sha256", "-verify", pubkey, "-signature", path_in_state("sig.bin")],
        input=(parts[0] + "." + parts[1]).encode(),
        capture_output=True,
    )
    return claims, r.returncode == 0


def look_at_processes(secret):
    """(is the secret visible to other processes, did we see the client at all)"""
    visible = saw_client = False
    needle = secret.encode()
    for proc in glob.glob("/proc/[0-9]*"):
        try:
            with open(proc + "/cmdline", "rb") as f:
                cmdline = f.read()
        except OSError:
            continue
        if needle in cmdline:
            visible = True
        if any(arg.endswith(b"/review-gh") for arg in cmdline.split(b"\0")):
            try:
                with open(proc + "/environ", "rb") as f:
                    environ = f.read()
            except OSError:
                continue
            saw_client = True
            if needle in environ:
                visible = True
    return visible, saw_client


class H(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def send(self, status, doc=None, raw=None, content_type="application/json", link=None):
        body = raw if raw is not None else json.dumps(doc).encode()
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        if link is not None:
            self.send_header("Link", link)
        self.end_headers()
        try:
            self.wfile.write(body)
        except (BrokenPipeError, ConnectionResetError):
            pass  # the client stops reading a diff that is too long

    def fail(self, status):
        self.send(status, {"message": MARKER, "detail": MARKER})

    def record(self, body):
        auth = self.headers.get("Authorization")
        is_token_path = self.path.startswith("/app/")
        if auth is None:
            kind = "none"
        elif auth == "Bearer " + FAKE_TOKEN:
            kind = "token"
        elif is_token_path and auth.startswith("Bearer "):
            kind = "jwt"
        else:
            kind = "other"
        rec = {
            "method": self.command,
            "path": urllib.parse.unquote(urllib.parse.urlsplit(self.path).path),
            "query": urllib.parse.urlsplit(self.path).query,
            "auth": kind,
            "accept": self.headers.get("Accept"),
            "body": body,
        }
        if auth is not None:
            rec["secret_visible"], rec["saw_client"] = look_at_processes(auth.split(" ", 1)[-1])
        with open(path_in_state("requests.jsonl"), "a") as f:
            f.write(json.dumps(rec) + "\n")
        return rec

    def do_POST(self):
        raw = self.rfile.read(int(self.headers.get("Content-Length", "0")))
        try:
            body = json.loads(raw or b"{}")
        except ValueError:
            body = None
        rec = self.record(body)
        if rec["path"] == "/app/installations/%s/access_tokens" % inst_id:
            return self.token(body)
        if rec["auth"] != "token":
            return self.fail(401)
        m = re.match(r"^/repos/[^/]+/[^/]+/issues/(\d+)/comments$", rec["path"])
        if m:
            if "comment500" in modes():
                return self.fail(500)
            if "comment_bad" in modes():
                return self.send(201, {"marker": MARKER})
            return self.send(201, {
                "id": 4242,
                "html_url": "https://github.com/fake-owner/fake-repo/pull/%s#issuecomment-4242" % m.group(1),
            })
        if re.match(r"^/repos/[^/]+/[^/]+/statuses/[0-9a-f]{40}$", rec["path"]):
            if "status500" in modes():
                return self.fail(500)
            if "status_wrong" in modes():
                return self.send(201, {"state": "pending", "context": "other"})
            return self.send(201, {"state": body["state"], "context": body["context"]})
        return self.fail(404)

    def token(self, body):
        auth = self.headers.get("Authorization", "")
        jwt = auth[7:]
        with open(path_in_state("last_jwt.txt"), "w") as f:
            f.write(jwt)
        claims, ok = verify_jwt(jwt)
        if not ok or (claims or {}).get("payload", {}).get("iss") != app_id:
            return self.fail(401)
        m = modes()
        if "token403" in m:
            return self.fail(403)
        repos = list(body.get("repositories", []))
        perms = dict(body.get("permissions", {}))
        perms["metadata"] = "read"
        if "perm_wider" in m:
            perms["contents"] = "write"
        if "perm_higher" in m:
            perms["pull_requests"] = "admin"
        if "perm_narrower" in m:
            perms.pop("statuses", None)
            perms.pop("pull_requests", None)
        if "repo_other" in m:
            repos.append("some-other-repo")
        token = FAKE_TOKEN
        if "token_unusable" in m:
            token = "has a space " + FAKE_TOKEN
        doc = {"token": token, "permissions": perms,
               "repositories": [{"name": r} for r in repos], "marker": MARKER}
        if "perm_missing" in m:
            del doc["permissions"]
        return self.send(201, doc)

    def events(self, rec, number, world, m):
        """Pages of the issue events world["events"][number], with a Link header
        as long as more is left. world["events_page_size"] makes the pages
        shorter than asked for."""
        if rec["auth"] == "token" and "events_token403" in m:
            return self.fail(403)
        if "events403" in m:
            return self.fail(403)
        if "events500" in m:
            return self.fail(500)
        if "events_not_json" in m:
            return self.send(200, raw=("<html>" + MARKER).encode())
        query = urllib.parse.parse_qs(rec["query"])
        per_page = int(query.get("per_page", ["30"])[0])
        page = int(query.get("page", ["1"])[0])
        link = '<http://127.0.0.1/next?page=%d>; rel="next", <http://127.0.0.1/last>; rel="last"' % (page + 1)
        if "events_endless_full" in m:
            return self.send(200, [{"event": "labeled"}] * per_page)
        if "events_endless_link" in m:
            return self.send(200, [{"event": "labeled"}], link=link)
        events = world["events"].get(number)
        if events is None:
            return self.fail(404)
        if not isinstance(events, list):
            return self.send(200, events)
        size = min(per_page, world.get("events_page_size", per_page))
        more = page * size < len(events)
        return self.send(200, events[(page - 1) * size:page * size], link=link if more else None)

    def listed(self, rec, name, items, m, key=None, extra=0):
        """One page of a list. `key`: an object holding the page under that name
        and the length of the whole list in "total_count"."""
        if rec["auth"] == "token" and name + "_token403" in m:
            return self.fail(403)
        if name + "403" in m:
            return self.fail(403)
        if name + "500" in m:
            return self.fail(500)
        if name + "_not_json" in m:
            return self.send(200, raw=("<html>" + MARKER).encode())
        if name + "_slow" in m:
            time.sleep(3)
        if items is None:
            return self.fail(404)
        query = urllib.parse.parse_qs(rec["query"])
        per_page = int(query.get("per_page", ["30"])[0])
        page = int(query.get("page", ["1"])[0])
        link = '<http://127.0.0.1/next?page=%d>; rel="next"' % (page + 1)
        batch = items[(page - 1) * per_page:page * per_page]
        more = page * per_page < len(items)
        if name + "_endless_full" in m:
            batch, more = (items * per_page)[:per_page], False
        if name + "_endless_link" in m:
            more = True
        total = len(items) + extra + (1 if name + "_miscount" in m else 0)
        doc = batch if key is None else {"total_count": total, key: batch}
        return self.send(200, doc, link=link if more else None)

    def attest_reads(self, rec, world, m):
        """The reads of attest. None if the path is none of them."""
        path = rec["path"]
        query = urllib.parse.parse_qs(rec["query"])
        found = re.match(r"^/repos/([^/]+/[^/]+)/pulls$", path)
        if found:
            mine = [p for p in world["pulls"].values()
                    if ((p.get("base") or {}).get("repo") or {}).get("full_name") == found.group(1)]
            mine += world.get("more_pulls", [])
            return self.listed(rec, "pulls", mine if query.get("state") == ["all"] else None, m) or True
        if re.match(r"^/repos/[^/]+/[^/]+/actions/runs$", path):
            sha = query.get("head_sha", [""])[0]
            return self.listed(rec, "runs", world["runs"].get(sha), m, "workflow_runs") or True
        found = re.match(r"^/repos/[^/]+/[^/]+/actions/runs/(\d+)/jobs$", path)
        if found:
            jobs = world["jobs"].get(found.group(1)) if query.get("filter") == ["all"] else None
            return self.listed(rec, "jobs", jobs, m, "jobs") or True
        found = re.match(r"^/repos/[^/]+/[^/]+/commits/([^/]+)/check-suites$", path)
        if found:
            checks = world["checks"].get(found.group(1))
            suites = None if checks is None else [{}] * world.get("suites", {}).get(found.group(1), 2)
            return self.listed(rec, "suites", suites, m, "check_suites") or True
        found = re.match(r"^/repos/[^/]+/[^/]+/commits/([^/]+)/check-runs$", path)
        if found:
            checks = world["checks"].get(found.group(1)) if query.get("filter") == ["all"] else None
            return self.listed(rec, "checks", checks, m, "check_runs") or True
        found = re.match(r"^/repos/[^/]+/[^/]+/commits/([^/]+)/statuses$", path)
        if found:
            return self.listed(rec, "statuses", world["statuses"].get(found.group(1)), m) or True
        return None

    def do_GET(self):
        rec = self.record(None)
        if rec["auth"] not in ("token", "none"):
            return self.fail(401)
        m = modes()
        world = load_world()
        path = rec["path"]
        found = re.match(r"^/repos/[^/]+/[^/]+/pulls/(\d+)$", path)
        if found:
            if rec["auth"] != "token":
                return self.fail(401)
            if "pull500" in m:
                return self.fail(500)
            number = found.group(1)
            pull = world["pulls"].get(number)
            if pull is None:
                return self.fail(404)
            if number in world.get("next_pull", {}):
                world["pulls"][number] = world["next_pull"].pop(number)
                save_world(world)
            elif "pull_once" in m:
                with open(path_in_state("mode"), "w") as f:
                    f.write("pull500")
            if rec["accept"] == "application/vnd.github.diff":
                # the diff of a pull request follows its branches: review-gh must not ask for it
                return self.send(200, raw=b"the diff of the pull request as it is now", content_type="text/plain")
            return self.send(200, pull)
        found = re.match(r"^/repos/[^/]+/[^/]+/compare/([0-9a-f]{40})\.\.\.([0-9a-f]{40})$", path)
        if found:
            if rec["auth"] == "token" and "compare_token403" in m:
                return self.fail(403)
            if "compare500" in m:
                return self.fail(500)
            if rec["accept"] != "application/vnd.github.diff":
                return self.fail(406)
            for pull in world["pulls"].values():
                if "move_after_diff" in m:
                    pull["head"]["sha"] = "f" * 40
                if "rebase_after_diff" in m:
                    pull["base"]["ref"] = "other-branch"
            save_world(world)
            return self.send(200, raw=world["diff"].encode(), content_type="text/plain")
        if self.attest_reads(rec, world, m):
            return None
        found = re.match(r"^/repos/[^/]+/[^/]+/issues/(\d+)/events$", path)
        if found:
            return self.events(rec, found.group(1), world, m)
        found = re.match(r"^/repos/[^/]+/[^/]+/issues/(\d+)/timeline$", path)
        if found:
            # as on GitHub: a timeline does not carry the changes of a base branch
            return self.send(200, [{"event": "committed"}, {"event": "commented"}])
        found = re.match(r"^/repos/[^/]+/[^/]+/issues/(\d+)(/comments)?$", path)
        if found:
            if rec["auth"] == "token" and "issues_token403" in m:
                return self.fail(403)
            if rec["auth"] == "token" and "issues_token404" in m:
                return self.fail(404)
            if "issues500" in m:
                return self.fail(500)
            number = found.group(1)
            if found.group(2):
                per_page = int(urllib.parse.parse_qs(rec["query"]).get("per_page", ["30"])[0])
                return self.send(200, world["comments"].get(number, [])[:per_page])
            issue = world["issues"].get(number)
            return self.send(200, issue) if issue else self.fail(404)
        found = re.match(r"^/repos/[^/]+/[^/]+/contents/(.+)$", path)
        if found:
            if rec["auth"] == "token" and "contents_token403" in m:
                return self.fail(403)
            ref = urllib.parse.parse_qs(rec["query"]).get("ref", [""])[0]
            text = world["files"].get(found.group(1), {}).get(ref)
            if text is None:
                return self.fail(404)
            return self.send(200, {"type": "file", "encoding": "base64",
                                   "content": base64.encodebytes(text.encode()).decode()})
        return self.fail(404)


srv = HTTPServer(("127.0.0.1", 0), H)
srv.timeout = 0.2
with open(path_in_state("port.tmp"), "w") as f:
    f.write(str(srv.server_port))
os.replace(path_in_state("port.tmp"), path_in_state("port"))
deadline = time.time() + 600
while time.time() < deadline and not os.path.exists(path_in_state("stop")):
    srv.handle_request()
srv.server_close()
