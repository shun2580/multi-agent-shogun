#!/usr/bin/env bats
# README_ja.md・README.md の「役ごとのモデル」の表を config/settings.yaml.example の cli.agents と照らす(cmd_549)。
# 追われない config/settings.yaml は CI に無いので読まない。
#
# 表の約束(書く人が従う):
#   - 見出しの行は README_ja.md が「| 役割 | 席の数 | モデル | effort |」、README.md が「| Role | Seats | Model | Effort |」。表は各 1 つ。
#   - 1 列目に役の名を括弧と逆引用符で書く(例: 指示役(`shogun`)・Commander (`shogun`))。役は shogun / karo / ashigaru / gunshi。
#   - 同じ役でモデルか effort が分かれる時は、組ごとに 1 行。

setup() {
    ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd)"
    PY="$ROOT/.venv/bin/python3"
    [ -x "$PY" ] || PY=python3
}

check_table() {  # $1=README の名  $2=見出しの行
    "$PY" - "$ROOT/$1" "$ROOT/config/settings.yaml.example" "$1" "$2" <<'PY'
import re
import sys
from collections import Counter

import yaml

readme_path, example_path, name, header = sys.argv[1:]
COLUMNS = ("席の数", "モデル", "effort")


def fail(msg):
    print(f"{name}: {msg}")
    sys.exit(1)


def cells(line):
    return [c.strip() for c in line.strip().strip("|").split("|")]


# 見本の側: (役, モデル, effort) ごとの席の数
with open(example_path, encoding="utf-8") as f:
    agents = ((yaml.safe_load(f) or {}).get("cli") or {}).get("agents") or {}
if not agents:
    fail("見本に cli.agents が無い")
want = Counter()
for agent, conf in agents.items():
    role = re.sub(r"\d+$", "", agent)
    missing = [k for k in ("model", "effort") if not (conf or {}).get(k)]
    if missing:
        fail(f"見本の cli.agents.{agent} に {'・'.join(missing)} が無い")
    want[(role, str(conf["model"]), str(conf["effort"]))] += 1

# README の側
try:
    with open(readme_path, encoding="utf-8") as f:
        lines = f.read().splitlines()
except FileNotFoundError:
    fail("file が無い")
starts = [i for i, l in enumerate(lines) if l.startswith("|") and cells(l) == cells(header)]
if len(starts) != 1:
    fail(f"見出し「{header}」の表が {len(starts)} 個(1 個のはず)。表が無いか、見出しが変わっている")

got = {}
for line in lines[starts[0] + 2:]:
    if not line.startswith("|"):
        break
    row = cells(line)
    if len(row) != 4:
        fail(f"列の数が 4 でない行: {line}")
    m = re.search(r"`([a-z]+)`", row[0])
    if not m:
        fail(f"1 列目に役の名(`shogun` の形)が無い行: {line}")
    got.setdefault(m.group(1), []).append((row[1], row[2], row[3]))

expected = {}
for (role, model, effort), seats in want.items():
    expected.setdefault(role, []).append((str(seats), model, effort))

errors = []
for role in sorted(set(expected) | set(got)):
    w, g = sorted(expected.get(role, [])), sorted(got.get(role, []))
    if w == g:
        continue
    if not g:
        errors.append(f"役 {role}: 表に行が無い(見本は {w})")
    elif not w:
        errors.append(f"役 {role}: 見本に無い役の行が在る")
    elif len(w) == 1 and len(g) == 1:
        for column, a, b in zip(COLUMNS, g[0], w[0]):
            if a != b:
                errors.append(f"役 {role} の列「{column}」: 表は {a}・見本は {b}")
    else:
        errors.append(f"役 {role} の行の組が違う(席の数・モデル・effort): 表は {g}・見本は {w}")

if errors:
    fail("役ごとのモデルの表が config/settings.yaml.example と違う\n  " + "\n  ".join(errors))
PY
}

@test "T-RMT-1: README_ja.md の役ごとのモデルの表が settings.yaml.example と同じ" {
    check_table README_ja.md '| 役割 | 席の数 | モデル | effort |'
}

@test "T-RMT-2: README.md の役ごとのモデルの表が settings.yaml.example と同じ" {
    check_table README.md '| Role | Seats | Model | Effort |'
}
