#!/usr/bin/env bash
# shogun-common-hook install (cmd_280): 共通 hook を <dest> へ写す。殿が手元で打つ(エージェントは ~/.config/git/hooks へ書かない)。
#   使い方:  bash scripts/githooks/common/install.sh [<dest>]      (既定 <dest> = ~/.config/git/hooks)
#   写すもの: pre-push(照合の実体)と、hook_names.txt の各名の写し(forward)。いずれも単体で動く(本陣の repo に依存しない)。
#            加えて内部語の関門 leak_gate.py(pre-push が隣から呼ぶ)と leak_gate.root(登録簿 config/projects.yaml のある本陣の根の路)。
#   既にある別物のファイルは上書きせず、一覧を出して終了コード1(= 殿の既存の global hook を黙って消さない)。
#   写し直し(再実行)は、先頭に目印 shogun-common-hook がある自分の写しだけ上書きする。
# push-to-checkout は写さない: 無い時は git が既定の更新(receive.denyCurrentBranch=updateInstead)をするが、
#   写しを置くと「何もしない hook」が既定を上書きして壊すため。global hooksPath 下ではそのリポジトリ自身の
#   push-to-checkout は呼ばれなくなる(開示済みの限界)。
set -uo pipefail
here="$(cd "$(dirname "$(realpath "${BASH_SOURCE[0]}")")" && pwd)" || exit 1
dest="${1:-$HOME/.config/git/hooks}"
mark='shogun-common-hook'

names=(pre-push)
while IFS= read -r n; do [[ -n "$n" ]] && names+=("$n"); done < "$here/hook_names.txt"

mkdir -p "$dest" || { echo "install: $dest を作れません" >&2; exit 1; }

conflict=0
# 内部語の関門(cmd_339): leak_gate.py(目印つき・上書き前に同じ確認)と、登録簿の在り処を指す leak_gate.root も写す。
gate_files=(leak_gate.py)
for n in "${names[@]}" "${gate_files[@]}"; do
    f="$dest/$n"
    if [[ -e "$f" || -L "$f" ]] && ! { [[ -f "$f" && ! -L "$f" ]] && head -n 3 "$f" | grep -q -F "$mark"; }; then
        echo "install: $f は共通 hook の写しではない既存のファイルです(上書きしません)。" >&2
        conflict=1
    fi
done
(( conflict == 0 )) || { echo "install: 何も写さず終了します。既存を退かしてから再実行してください。" >&2; exit 1; }

for n in "${names[@]}"; do
    if [[ "$n" == pre-push ]]; then src="$here/pre-push"; else src="$here/forward"; fi
    cp -f -- "$src" "$dest/$n" && chmod 755 "$dest/$n" || { echo "install: $n の書き込みに失敗" >&2; exit 1; }
done
cp -f -- "$here/leak_gate.py" "$dest/leak_gate.py" && chmod 644 "$dest/leak_gate.py" || { echo "install: leak_gate.py の書き込みに失敗" >&2; exit 1; }
root="$(cd "$here/../../.." && pwd -P)" || exit 1
printf '%s\n' "$root" > "$dest/leak_gate.root" || { echo "install: leak_gate.root の書き込みに失敗" >&2; exit 1; }
echo "install: ${#names[@]} 個の hook と内部語の関門(leak_gate.py・leak_gate.root)を $dest へ写しました。"
