"""Write the made-up issues of one case of tests/factory/standing_contract_cases.yaml.

  standing_contract_world.py <cases.yaml> --names <pass|stop>
  standing_contract_world.py <cases.yaml> <case> <out dir> <N> <M> <approver> <product>

The second form writes into <out dir>, for the dependency contract N and the standing contract M:
  issue.N.json, events.N.json, edited.N.json    N: no 'approved' label, no event of it
  issue.M.json, events.M.json, edited.M.json    M (no issue.M.json when the case says it is missing)
Each gate test lets its own fake 'gh' serve these files.
"""
import copy
import json
import os
import sys

import yaml

APPROVED_AT = "2026-01-01T00:00:10Z"
EDITED = {"before": "2026-01-01T00:00:05Z", "same_second": APPROVED_AT, "after": "2026-01-01T00:00:11Z"}
CRITERIA = [
    {"id": "C1", "rule": "Only the lock files change", "verify": "command",
     "run": "set -eu\ngit diff --name-only \"$BASE\" \"$HEAD\"\n"},
    {"id": "C2", "rule": "The tests pass on the head commit", "verify": "command", "rerun": False,
     "rerun_reason": "The check ci runs them"},
]


def body_of(doc):
    return "## Standing case\n\n```yaml\n%s```\n" % yaml.safe_dump(doc, allow_unicode=True, sort_keys=False)


def changed(doc, change, number):
    doc.update({k: (number if v == "self" else v) for k, v in change.get("set", {}).items()})
    for key in change.get("drop", []):
        del doc[key]
    how = change.get("criteria")
    if how == "one_letter":
        doc["criteria"][0]["rule"] = doc["criteria"][0]["rule"].replace("lock", "lack", 1)
    elif how == "reordered":
        doc["criteria"].reverse()
    elif how == "added":
        doc["criteria"].append({"id": "C3", "rule": "Nothing else", "verify": "command", "run": "true\n"})
    elif how is not None:
        raise SystemExit("unknown change of the criteria: %s" % how)
    return doc


def issue_of(number, labels, doc):
    return {"number": number, "state": "open", "body": body_of(doc),
            "repository_url": "https://api.github.com/repos/example-owner/demo-app",
            "labels": [{"name": name} for name in labels]}


def event(number, kind, at, login, user_type="User", app=None):
    return {"id": number, "event": kind, "created_at": at, "label": {"name": "approved"},
            "actor": {"login": login, "type": user_type}, "performed_via_github_app": app}


def events_of(approval, approver):
    labeled = event(1, "labeled", APPROVED_AT, approver)
    if approval is None:
        return [labeled]
    if approval == "removed":
        return [labeled, event(2, "unlabeled", "2026-01-01T00:00:11Z", approver)]
    if approval == "bot":
        return [event(1, "labeled", APPROVED_AT, "example-bot[bot]", "Bot")]
    if approval == "app":
        return [event(1, "labeled", APPROVED_AT, approver, app={"slug": "some-app"})]
    if approval == "other_user":
        return [event(1, "labeled", APPROVED_AT, "someone-else")]
    raise SystemExit("unknown approval: %s" % approval)


def main(argv):
    with open(argv[0], encoding="utf-8") as handle:
        cases = yaml.safe_load(handle)["cases"]
    if argv[1] == "--names":
        print("\n".join(case["name"] for case in cases if case["expect"] == argv[2]))
        return
    name, out, number, standing, approver, product = argv[1:7]
    number, standing = int(number), int(standing)
    case = next(case for case in cases if case["name"] == name)
    m_change, n_change = case.get("standing", {}), case.get("dependency", {})

    scope = {"allow": ["composer.lock"], "deny": [".github/**"]}
    m_doc = {"id": "ctr_%d" % standing, "product": product, "standing_for": "deps_only",
             "criteria": copy.deepcopy(CRITERIA), "scope": copy.deepcopy(scope)}
    n_doc = {"id": "ctr_%d" % number, "product": product, "standing_approval": standing,
             "criteria": copy.deepcopy(CRITERIA), "scope": copy.deepcopy(scope)}
    m_issue = issue_of(standing, m_change.get("labels", ["contract", "approved"]), changed(m_doc, m_change, standing))
    if m_change.get("issue") == "closed":
        m_issue["state"] = "closed"
    elif m_change.get("issue") == "pull_request":
        m_issue["pull_request"] = {}

    files = {
        "issue.%d.json" % number: issue_of(number, ["contract"], changed(n_doc, n_change, number)),
        "events.%d.json" % number: [],
        "edited.%d.json" % number: None,
        "events.%d.json" % standing: events_of(m_change.get("approval"), approver),
        "edited.%d.json" % standing: EDITED.get(m_change.get("edited")),
    }
    if m_change.get("issue") != "missing":
        files["issue.%d.json" % standing] = m_issue
    elif os.path.exists(os.path.join(out, "issue.%d.json" % standing)):
        os.remove(os.path.join(out, "issue.%d.json" % standing))
    for file_name, value in files.items():
        with open(os.path.join(out, file_name), "w", encoding="utf-8") as handle:
            json.dump(value, handle)


if __name__ == "__main__":
    main(sys.argv[1:])
