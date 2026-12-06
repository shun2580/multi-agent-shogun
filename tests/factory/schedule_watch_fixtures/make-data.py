#!/usr/bin/env python3
"""make-data.py <out.json> <project> <scenario> [...]: write the fake gh-factory data for one product.

Times are relative to NOW = 2026-12-06T12:00:00Z. Scenarios (the product is demo/demo-app):
  green          latest completed run success, 9 hours old
  red:<c>        latest completed run with conclusion <c>, 9 hours old (an older success exists)
  old            latest run success, 40 hours old
  none           workflow active, total_count 0
  disabled       workflow state disabled_inactivity
  stuck          newest run in_progress for 10 hours
  pending        newest run in_progress for 1 hour, no completed run
  pageend        total_count 3 but workflow_runs empty
  nofield        a run without html_url
  wf404          the workflow request fails with HTTP 404
  runsfail       the runs request fails and prints a token-like text
  noconclusion   a completed run without conclusion
  badtime        a run with a bad created_at
Every scenario also gives the workflow file (contents API, base64) with a `schedule` in its `on`; a test that wants
another file overwrites that one entry (see set_workflow_file in schedule_watch.bats).
Several scenarios for different products can be merged by running it again on the same file.
"""
import base64
import datetime
import json
import os
import sys

out, project, scenario = sys.argv[1], sys.argv[2], sys.argv[3]
NOW = datetime.datetime(2026, 12, 6, 12, 0, 0)
repo = "example-owner/%s-app" % project
base = "repos/%s/actions/workflows/security.yml" % repo


def when(hours):
    return (NOW - datetime.timedelta(hours=hours)).strftime("%Y-%m-%dT%H:%M:%SZ")


def run(rid, hours, status="completed", conclusion="success"):
    item = {"id": rid, "event": "schedule", "status": status, "created_at": when(hours),
            "html_url": "https://github.com/%s/actions/runs/%d" % (repo, rid)}
    if conclusion is not None:
        item["conclusion"] = conclusion
    return item


def runs(items):
    return {"total_count": len(items), "workflow_runs": items}


WORKFLOW_TEXT = "name: security\non:\n  push:\n  schedule:\n    - cron: '17 21 * * *'\njobs: {}\n"
contents = "repos/%s/contents/.github/workflows/security.yml" % repo
entries = {base: {"id": 1, "state": "active", "name": "security"},
           contents: {"type": "file", "encoding": "base64",
                      "content": base64.encodebytes(WORKFLOW_TEXT.encode()).decode()}}
kind, _, arg = scenario.partition(":")
if kind == "green":
    entries[base + "/runs"] = runs([run(103, 9), run(102, 33)])
elif kind == "red":
    entries[base + "/runs"] = runs([run(203, 9, conclusion=arg), run(202, 33)])
elif kind == "old":
    entries[base + "/runs"] = runs([run(303, 40), run(302, 64)])
elif kind == "none":
    entries[base + "/runs"] = runs([])
elif kind == "disabled":
    entries[base]["state"] = "disabled_inactivity"
    entries[base + "/runs"] = runs([run(403, 9)])
elif kind == "stuck":
    entries[base + "/runs"] = runs([run(503, 10, status="in_progress", conclusion=None), run(502, 33)])
elif kind == "pending":
    entries[base + "/runs"] = runs([run(603, 1, status="in_progress", conclusion=None)])
elif kind == "pageend":
    entries[base + "/runs"] = {"total_count": 3, "workflow_runs": []}
elif kind == "nofield":
    item = run(703, 9)
    del item["html_url"]
    entries[base + "/runs"] = runs([item])
elif kind == "wf404":
    entries[base] = {"__fail__": "gh: Not Found (HTTP 404)"}
elif kind == "runsfail":
    entries[base + "/runs"] = {"__fail__": "gh: server said ghs_FAKETOKEN0123456789 (HTTP 502)"}
elif kind == "noconclusion":
    entries[base + "/runs"] = runs([run(803, 9, conclusion=None)])
elif kind == "badtime":
    item = run(903, 9)
    item["created_at"] = "yesterday"
    entries[base + "/runs"] = runs([item])
else:
    sys.exit("unknown scenario %r" % scenario)

data = {}
if os.path.exists(out):
    with open(out, encoding="utf-8") as handle:
        data = json.load(handle)
data[project] = entries
with open(out, "w", encoding="utf-8") as handle:
    json.dump(data, handle)
