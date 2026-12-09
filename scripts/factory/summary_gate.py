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
    - **AI レビューと確認の結果**: the fixed pointer sentence below (pull request only)

    ## (the detail: criteria, commands, sha256 ... as before)

Rules (nothing else is judged; whether an item is true is the review's job):

  - the first section of the body is this one: its heading line is the first
    line that is not blank (HTML comments are not read, as GitHub does not show them)
  - the heading is written once
  - the items are exactly the ones above, in this order, each written once.
    A contract has the first 3, a pull request the 4. An item is a line
    '- **<label>**: <text>' and runs to the next blank line, the next item,
    a heading or a code fence
  - no item is empty: each one holds at least one letter or digit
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

HEADING = "## 判断のための要約"
CONTRACT_ITEMS = ("何を変えるか", "なぜ", "気にすべき点")
PULL_ITEMS = CONTRACT_ITEMS + ("AI レビューと確認の結果",)
FIXED_SENTENCE = "マージのボタンの上の ai-review と ci-attest の欄を見てください(結果はこの本文に書きません)。"
FIXED_ITEMS = {PULL_ITEMS[3]: FIXED_SENTENCE}

COMMENT_RE = re.compile(r"<!--.*?(?:-->|\Z)", re.DOTALL)
ITEM_RE = re.compile(r"^-[ \t]+\*\*([^*\n]+?)\*\*[ \t]*[:：][ \t]*(.*)$")
HEADING_LINE_RE = re.compile(r"^#{1,6}[ \t]")
FENCE_RE = re.compile(r"^(```|~~~)")


def _lines(body):
    text = body.replace("\r\n", "\n").replace("\r", "\n")
    return COMMENT_RE.sub("", text).split("\n")


def _wanted(items):
    return ", ".join(items)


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

    found = []  # (label, [text lines])
    current = None
    for line in lines[heads[0] + 1:]:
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
    return None
