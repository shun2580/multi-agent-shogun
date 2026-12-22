"""standing_contract: how a dependency contract relies on a standing contract (judgement only).

Used by scripts/factory/pr-write (ready, recheck) and scripts/factory/assign-contract. Nothing
is read here (no network, no file): the caller reads the issues, the events of the label and the
last edit through GitHub and passes them in. The reading is that of scripts/factory/dark-judge.

A dependency contract has no 'approved' label of its own. Its yaml names the standing contract
of the product ('standing_approval: <issue number>'), which the approver approved once: its yaml
has 'standing_for: deps_only' and the 'criteria' that a dependency contract repeats word for word.

The route of a contract, told by the keys of its yaml block:
  - neither key: the contract is read as before (its own approval)
  - 'standing_for': a standing contract is never the contract of work (also with the other key)
  - 'standing_approval': the standing reading only; the contract's own approval is not looked at

Of the standing reading this module judges the issue of the standing contract (open, labels),
the two yaml blocks and the scope. The approval (who added 'approved', not removed since) and
that the standing contract was not edited since are read by the caller.
"""
import yaml

STANDING_KEY = "standing_approval"
MARKER_KEY = "standing_for"
DEPS_ONLY = "deps_only"
CONTRACT_LABEL = "contract"
APPROVED_LABEL = "approved"
ESCALATED_LABEL = "escalated"
# a scope entry of a standing contract names one file: none of these characters
PATTERN_CHARS = "*?[]{}!\\"


class Refused(Exception):
    """The standing reading does not hold, or cannot be judged."""


class StrictLoader(yaml.SafeLoader):
    """Duplicate keys, aliases, merge keys and loose booleans are refused (as dark-judge)."""

    def compose_node(self, parent, index):
        if self.check_event(yaml.events.AliasEvent) or self.peek_event().anchor is not None:
            raise yaml.YAMLError("anchors and aliases are not allowed")
        return super().compose_node(parent, index)


def strict_mapping(loader, node):
    out = {}
    for key_node, value_node in node.value:
        if key_node.tag != "tag:yaml.org,2002:str":
            raise yaml.YAMLError("every key must be a plain string")
        key = loader.construct_object(key_node, deep=True)
        if key in out:
            raise yaml.YAMLError("duplicate key")
        out[key] = loader.construct_object(value_node, deep=True)
    return out


def strict_bool(loader, node):
    if node.value not in ("true", "false"):
        raise yaml.YAMLError("a boolean must be written true or false")
    return node.value == "true"


StrictLoader.add_constructor("tag:yaml.org,2002:map", strict_mapping)
StrictLoader.add_constructor("tag:yaml.org,2002:bool", strict_bool)


def read_yaml(body):
    """The one yaml block of a contract body as a mapping, or None if it cannot be read strictly."""
    lines = (body or "").splitlines()
    starts = [i for i, line in enumerate(lines) if line.startswith("```yaml")]
    if len(starts) != 1 or lines[starts[0]].rstrip() != "```yaml":
        return None
    for end in range(starts[0] + 1, len(lines)):
        if lines[end].startswith("```"):
            break
    else:
        return None
    try:
        doc = yaml.load("\n".join(lines[starts[0] + 1:end]), Loader=StrictLoader)  # a second document raises
    except (yaml.YAMLError, ValueError, TypeError, RecursionError):
        return None
    return doc if type(doc) is dict else None


def dependency_doc(body):
    """The route of the contract of a change: None if it is read as before, else the yaml of a
    contract that names a standing contract. Raises Refused for a standing contract.

    A body whose yaml cannot be read is read as before (it then needs its own approval), unless
    it mentions one of the two keys: then it cannot be told apart from a standing contract."""
    doc = read_yaml(body)
    if doc is None:
        if STANDING_KEY in (body or "") or MARKER_KEY in (body or ""):
            raise Refused("the contract mentions a standing approval, but its yaml cannot be read strictly")
        return None
    if MARKER_KEY in doc:
        raise Refused("a standing contract is not the contract of a change ('%s' in its yaml)" % MARKER_KEY)
    return doc if STANDING_KEY in doc else None


def standing_number(doc, own_number):
    """The number of the standing contract that the dependency contract names."""
    number = doc.get(STANDING_KEY)
    if type(number) is not int or number < 1 or number == own_number:
        raise Refused("'%s' of contract #%d does not name another issue by its number" % (STANDING_KEY, own_number))
    return number


def same_text(a, b):
    """Two parsed yaml values are the same: same types, same keys, same order of lists."""
    if type(a) is not type(b):
        return False
    if type(a) is dict:
        return set(a) == set(b) and all(same_text(a[k], b[k]) for k in a)
    if type(a) is list:
        return len(a) == len(b) and all(same_text(x, y) for x, y in zip(a, b))
    return a == b


def open_contract_issue(issue, number, owner, repo, what):
    """Stop unless the issue is an open contract issue of the repository that is not escalated.
    Return the set of its label names (lower case: GitHub names do not differ by case alone)."""
    if type(issue) is not dict or type(issue.get("number")) is not int or issue["number"] != number:
        raise Refused("the answer is not %s #%d" % (what, number))
    repository = issue.get("repository_url")
    if type(repository) is not str or not repository.lower().endswith(("/repos/%s/%s" % (owner, repo)).lower()):
        raise Refused("%s #%d does not belong to %s/%s" % (what, number, owner, repo))
    if "pull_request" in issue:
        raise Refused("%s #%d is a pull request" % (what, number))
    if issue.get("state") != "open":
        raise Refused("%s #%d is not open" % (what, number))
    labels = issue.get("labels")
    if type(labels) is not list or not all(type(item) is dict and type(item.get("name")) is str for item in labels):
        raise Refused("%s #%d has no readable label list" % (what, number))
    names = {item["name"].lower() for item in labels}
    if CONTRACT_LABEL not in names:
        raise Refused("%s #%d does not have the '%s' label" % (what, number, CONTRACT_LABEL))
    if ESCALATED_LABEL in names:
        raise Refused("%s #%d has the '%s' label" % (what, number, ESCALATED_LABEL))
    return names


def check_dependency_issue(issue, number, owner, repo):
    open_contract_issue(issue, number, owner, repo, "contract")


def check_standing_issue(issue, number, owner, repo):
    names = open_contract_issue(issue, number, owner, repo, "the standing contract")
    if APPROVED_LABEL not in names:
        raise Refused("the standing contract #%d does not have the '%s' label" % (number, APPROVED_LABEL))


def check_pair(doc, number, standing_body, standing, product):
    """Judge the two yaml blocks: 'standing_body' is the body of the standing contract #'standing',
    'doc' the yaml of the dependency contract #'number' and 'product' the id of the project.
    Return the yaml of the standing contract."""
    base = read_yaml(standing_body)
    if base is None:
        raise Refused("the yaml of the standing contract #%d cannot be read strictly" % standing)
    if base.get("id") != "ctr_%d" % standing or base.get("product") != product \
            or base.get(MARKER_KEY) != DEPS_ONLY or STANDING_KEY in base:
        raise Refused("issue #%d is not the standing contract of this product (its id, 'product' or '%s')"
                      % (standing, MARKER_KEY))
    if doc.get("id") != "ctr_%d" % number:
        raise Refused("the contract id of #%d does not match the issue" % number)
    if doc.get("product") != base["product"]:
        raise Refused("'product' of contract #%d is not that of the standing contract" % number)
    criteria = doc.get("criteria")
    if type(criteria) is not list or not criteria or not same_text(criteria, base.get("criteria")):
        raise Refused("the criteria of contract #%d are not those of the standing contract #%d" % (number, standing))
    # the key alone decides: what it lists is read after the merge, which nobody does unattended
    if "after_merge" in doc:
        raise Refused("contract #%d has an 'after_merge' list: it cannot rely on a standing approval" % number)
    return base


def allow_list(doc, what):
    scope = doc.get("scope")
    allow = scope.get("allow") if type(scope) is dict else None
    if type(allow) is not list or not allow or not all(type(item) is str and item for item in allow):
        raise Refused("the scope.allow of %s cannot be read" % what)
    return allow


def check_scope(doc, base):
    """Every entry of scope.allow of the dependency contract is an entry of the standing contract,
    which names single files only."""
    allowed = allow_list(base, "the standing contract")
    if any(char in item for item in allowed for char in PATTERN_CHARS):
        raise Refused("the scope.allow of the standing contract has a pattern: it must name single files")
    if any(item not in allowed for item in allow_list(doc, "the contract")):
        raise Refused("the scope.allow of the contract is not inside that of the standing contract")
