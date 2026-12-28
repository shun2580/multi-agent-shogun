#!/usr/bin/env bats
# test_bats_bare_negation.bats
#   bash does not stop on a command that starts with "!" even under set -e, so a line "! check" in the
#   middle of a test never fails it: the guard it looks after can break and the run stays green.
#   Every such line under tests/ must say what a failure does: "! check || false".
#   Lines inside a here-document (the fake scripts a test writes) are not looked at.

ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/../.." && pwd)"

# Files another task is still rewriting. Take a name out as soon as its lines are fixed; add none.
EXEMPT=(
    tests/unit/test_work_gc_daily.bats
    tests/unit/test_usage_daily.bats
)

# bare_negations <file> ... — "file:line: text" for each "!" line with no "||" (or with "|| true").
# Quotes and here-documents are followed; a file that ends inside one is reported, not passed over.
bare_negations() {
    python3 - "$@" <<'PY'
import re, sys

HEREDOC = re.compile(r"""<<(-?)\s*\\?(['"]?)([A-Za-z_][A-Za-z0-9_]*)\2""")
QUOTED = re.compile(r"""'[^']*'|"(\\.|[^"\\])*\"""")

def scan(line, quote, stack):
    """-> (quote still open, column of the comment or None, here-documents opened)"""
    i, comment, opened = 0, None, []
    while i < len(line):
        c, prev = line[i], line[i - 1] if i else ''
        if quote in ('sq', 'ansi'):
            if c == '\\' and quote == 'ansi':
                i += 1
            elif c == "'":
                quote = None
        elif quote == 'dq':
            if c == '\\':
                i += 1
            elif c == '"':
                quote = None
            elif line.startswith('$(', i):
                stack.append(['dq', 0]); quote = None; i += 1
        elif c == '\\':
            i += 1
        elif c == "'":
            quote = 'ansi' if prev == '$' else 'sq'
        elif c == '"':
            quote = 'dq'
        elif c == '#' and (not i or prev in ' \t;(&|'):
            comment = i
            break
        elif c == '(' and stack:
            stack[-1][1] += 1
        elif c == ')' and stack:
            if stack[-1][1]:
                stack[-1][1] -= 1
            else:
                quote = stack.pop()[0]
        elif (line.startswith('<<', i) and not line.startswith('<<<', i) and prev != '<'
              and line[:i].count('((') <= line[:i].count('))')):
            m = HEREDOC.match(line, i)
            if m:
                opened.append((m.group(3), bool(m.group(1)))); i = m.end() - 1
        i += 1
    return quote, comment, opened

for path in sys.argv[1:]:
    quote, stack, heredocs, cmd = None, [], [], None
    with open(path, encoding='utf-8', errors='replace') as f:
        lines = f.read().split('\n')
    for number, line in enumerate(lines, 1):
        if heredocs:
            delim, strip = heredocs[0]
            if (line.lstrip('\t') if strip else line) == delim:
                heredocs.pop(0)
            continue
        start = quote
        quote, comment, opened = scan(line, quote, stack)
        heredocs += opened
        code = (line if comment is None else line[:comment]).rstrip()
        if cmd:
            cmd[2] += '\n' + code
        elif start is None and re.match(r'\s*!\s', line):
            cmd = [number, line.strip(), code]
        if cmd and quote is None and not re.search(r'(\\|\||&&)$', code):
            bare = QUOTED.sub('Q', cmd[2])
            if '||' not in bare or re.search(r'\|\|\s*(true|:)(\s|;|$)', bare):
                print(f'{path}:{cmd[0]}: {cmd[1]}')
            cmd = None
    if quote or heredocs or cmd:
        print(f'{path}: ends inside a quote, a here-document or a command; it was not read to the end')
PY
}

@test "bats files: no line starts with a ! that cannot fail the test" {
    cd "$ROOT"
    local f files=()
    while IFS= read -r f; do
        [[ " ${EXEMPT[*]} " == *" $f "* ]] || files+=("$f")
    done < <(find tests -path tests/test_helper -prune -o -name '*.bats' -print | LC_ALL=C sort)
    [ "${#files[@]}" -gt 100 ]
    run bare_negations "${files[@]}"
    printf '%s\n' "$output"
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}

@test "bats files: the look finds a bare ! line and leaves guarded ones and here-documents alone" {
    cat > "$BATS_TEST_TMPDIR/sample" <<'SAMPLE'
    ! mid_test_line
    ! guarded || false
    ! grep -q "a || b" file
    ! swallowed || true
    ! long_one \
        --arg || false
    cat > fake <<'EOF'
    ! inside_a_fake_script
EOF
    if ! condition; then :; fi
    ! after_the_heredoc
SAMPLE
    run bare_negations "$BATS_TEST_TMPDIR/sample"
    [ "$status" -eq 0 ]
    [ "${#lines[@]}" -eq 4 ]
    [[ "${lines[0]}" == *":1: ! mid_test_line" ]]
    [[ "${lines[1]}" == *':3: ! grep -q "a || b" file' ]]
    [[ "${lines[2]}" == *":4: ! swallowed || true" ]]
    [[ "${lines[3]}" == *":11: ! after_the_heredoc" ]]
}
