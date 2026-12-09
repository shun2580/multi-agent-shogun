"""summary_gate: the lead section of a contract body and of a pull request body.

A body that is written to GitHub by scripts/factory/pr-write (open, edit-body,
edit-issue-body) or scripts/factory/file-contract must begin with a summary
for the person who decides whether to approve or merge. It is written in
plain Japanese. The format (docs/factory-design.md, the section on the contract
format; templates/factory-product/repo/.github/pull_request_template.md):

    ## 判断のための要約

    - **何を変えるか**: what changes, in 1 or 2 lines
    - **なぜ**: why
    - **気にすべき点**: what to look at (production, protection, personal data, cost)
    - **直す対象**: the pull requests this contract fixes (contract only): 'なし' or '#12' or '#12・#15'
    - **AI レビューと確認の結果**: the fixed pointer sentence below (pull request only)

    ## (the detail: criteria, commands, sha256 ... as before)

Rules (nothing else is judged; whether an item is true is the review's job):

  - the first section of the body is this one: its heading line is the first
    line that is not blank (HTML comments are not read, as GitHub does not show them)
  - the heading is written once
  - the items are exactly the ones above, in this order, each written once.
    A contract has the first 3 and 直す対象, a pull request the first 3 and
    AI レビューと確認の結果 (4 each). An item is a line
    '- **<label>**: <text>' and runs to the next blank line, the next item,
    a heading or a code fence
  - no item is empty: each one holds at least one letter or digit
  - the item 直す対象 of a contract is 'なし' (the contract fixes no pull request) or
    one or more pull request numbers written '#<number>' (a positive integer,
    each once) joined by '・'. The same numbers are in the list 'fixes_pr' of the
    yaml block of the contract (scripts/factory/file-contract compares the two)
  - the fourth item of a pull request is one fixed sentence, written word for
    word (FIXED_SENTENCE): it points to the ai-review and ci-attest checks above
    the merge button. The result of the review and of the checks is never written
    in the body: a body that is changed after the review no longer matches the
    sha256 the review judged. A sentence that differs by one character, a
    result written in it, or lines added to it are refused

The section ends at the next heading or code fence.
A reason is a short fixed text: the text of the body is never shown.
"""
import re

FIXES_KEY = "fixes_pr"
HEADING = "## 判断のための要約"
BASE_ITEMS = ("何を変えるか", "なぜ", "気にすべき点")
FIXES_ITEM = "直す対象"
FIXES_NONE = "なし"
CONTRACT_ITEMS = BASE_ITEMS + (FIXES_ITEM,)
PULL_ITEMS = BASE_ITEMS + ("AI レビューと確認の結果",)
FIXED_SENTENCE = "マージのボタンの上の ai-review と ci-attest の欄を見てください(結果はこの本文に書きません)。"
FIXED_ITEMS = {PULL_ITEMS[3]: FIXED_SENTENCE}

COMMENT_RE = re.compile(r"<!--.*?(?:-->|\Z)", re.DOTALL)
ITEM_RE = re.compile(r"^-[ \t]+\*\*([^*\n]+?)\*\*[ \t]*[:：][ \t]*(.*)$")
HEADING_LINE_RE = re.compile(r"^#{1,6}[ \t]")
FENCE_RE = re.compile(r"^(```|~~~)")
FIXES_NUMBER_RE = re.compile(r"#([1-9][0-9]*)")
FIXES_SEPARATOR = "・"


def _lines(body):
    text = body.replace("\r\n", "\n").replace("\r", "\n")
    return COMMENT_RE.sub("", text).split("\n")


def _wanted(items):
    return ", ".join(items)


def _collect(lines, start):
    """Return the items after the heading line `start` as [(label, [text lines])]."""
    found = []
    current = None
    for line in lines[start + 1:]:
        if HEADING_LINE_RE.match(line) or FENCE_RE.match(line):
            break
        if not line.strip():
            current = None
            continue
        match = ITEM_RE.match(line)
        if match:
            current = [match.group(2)]
            found.append((match.group(1).strip(), current))
        elif current is not None:
            current.append(line)
    return found


def parse_fixes(text):
    """Return the sorted list of pull request numbers written in the item 直す対象, or None.

    'なし' is the empty list. Otherwise each number is '#<positive integer>',
    joined by '・' (spaces around it are allowed), each number once.
    """
    text = " ".join(text.split())
    if text == FIXES_NONE:
        return []
    numbers = []
    for part in text.split(FIXES_SEPARATOR):
        match = FIXES_NUMBER_RE.fullmatch(part.strip())
        if match is None:
            return None
        numbers.append(int(match.group(1)))
    if len(set(numbers)) != len(numbers):
        return None
    return sorted(numbers)


def fixes_of_summary(body):
    """Return the sorted numbers in the item 直す対象 of the summary of a contract body, or None.

    None means that the body has no such item or the item is not in the form
    that parse_fixes accepts. Whether the summary as a whole is valid is judged
    by problem().
    """
    lines = _lines(body)
    heads = [i for i, line in enumerate(lines) if line.rstrip() == HEADING]
    if len(heads) != 1:
        return None
    texts = [" ".join(text) for label, text in _collect(lines, heads[0]) if label == FIXES_ITEM]
    return parse_fixes(texts[0]) if len(texts) == 1 else None


def problem(body, items):
    """Return the reason why the body has no valid summary section, or None.

    `items` is CONTRACT_ITEMS or PULL_ITEMS.
    """
    lines = _lines(body)
    heads = [i for i, line in enumerate(lines) if line.rstrip() == HEADING]
    first = next((i for i, line in enumerate(lines) if line.strip()), None)
    if not heads:
        return "the body has no summary section '%s'" % HEADING
    if first != heads[0]:
        return "the summary section '%s' is not the first section of the body" % HEADING
    if len(heads) > 1:
        return "the summary section '%s' is written more than once" % HEADING

    found = _collect(lines, heads[0])  # (label, [text lines])

    labels = [label for label, _ in found]
    for label in items:
        if label not in labels:
            return "the summary has no item '%s' (the items are: %s)" % (label, _wanted(items))
    if labels != list(items):
        return ("the items of the summary must be exactly these, in this order, once each: %s"
                % _wanted(items))
    for label, text in found:
        if not any(c.isalnum() for c in " ".join(text)):
            return "the item '%s' of the summary is empty" % label
    for label, text in found:
        if label in FIXED_ITEMS and " ".join(text).strip() != FIXED_ITEMS[label]:
            return "the item '%s' of the summary is not the fixed sentence" % label
    for label, text in found:
        if label == FIXES_ITEM and parse_fixes(" ".join(text)) is None:
            return ("the item '%s' of the summary must be '%s' or pull request numbers written "
                    "'#12' or '#12%s#15' (each number once)" % (FIXES_ITEM, FIXES_NONE, FIXES_SEPARATOR))
    return None


def _yaml_module():
    import yaml  # not needed by the checks that read the summary only
    return yaml


def _yaml_block(body):
    """Return (text of the one yaml block of the body, None), or (None, the reason)."""
    lines = body.splitlines()
    starts = [i for i, line in enumerate(lines) if line.startswith("```yaml")]
    if len(starts) != 1 or lines[starts[0]].rstrip() != "```yaml":
        return None, "the body does not have exactly one yaml block"
    for end in range(starts[0] + 1, len(lines)):
        if lines[end].startswith("```"):
            return "\n".join(lines[starts[0] + 1:end]), None
    return None, "the yaml block of the body is not closed"


def _fixes_of_yaml(body):
    """Return (the sorted list in 'fixes_pr' of the yaml block, None), or (None, the reason)."""
    yaml = _yaml_module()

    class UniqueKeyLoader(yaml.SafeLoader):
        """A loader that refuses a key written twice in a mapping."""

        def construct_mapping(self, node, deep=False):
            keys = [k.value for k, _ in node.value if isinstance(k, yaml.ScalarNode)]
            if len(keys) != len(set(keys)):
                raise yaml.YAMLError("duplicate key")
            return super().construct_mapping(node, deep)

    block, reason = _yaml_block(body)
    if block is None:
        return None, reason
    try:
        document = yaml.load(block, Loader=UniqueKeyLoader)
    except yaml.YAMLError:
        return None, "the yaml block of the body cannot be read (invalid yaml or a key written twice)"
    if not isinstance(document, dict):
        return None, "the yaml block of the body is not a mapping"
    if FIXES_KEY not in document:
        return None, ("the yaml block has no '%s' (a list of the pull request numbers this contract fixes; "
                      "[] when it fixes none)" % FIXES_KEY)
    value = document[FIXES_KEY]
    if not isinstance(value, list):
        return None, "'%s' must be a list of positive integers (or [])" % FIXES_KEY
    for number in value:
        if type(number) is not int or number < 1:
            return None, "'%s' must hold only positive integers" % FIXES_KEY
    if len(set(value)) != len(value):
        return None, "'%s' lists a number twice" % FIXES_KEY
    return sorted(value), None


def fixes_problem(body):
    """Return the reason why 'fixes_pr' of the yaml block of a contract body is not valid, or None.

    The list must be valid (the key once, a list of distinct positive
    integers, [] allowed) and equal the numbers of the item 直す対象 of the
    summary. Only fixed reasons are returned, never the text of the body.
    """
    listed, reason = _fixes_of_yaml(body)
    if reason:
        return reason
    written = fixes_of_summary(body)
    if written is None:
        return "the item '%s' of the summary cannot be read" % FIXES_ITEM
    if written != listed:
        return ("the item '%s' of the summary and '%s' of the yaml block name different "
                "pull requests" % (FIXES_ITEM, FIXES_KEY))
    return None
