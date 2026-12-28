# Forbidden Actions

## Common Forbidden Actions (All Agents)

| ID | Action | Instead | Reason |
|----|--------|---------|--------|
| F004 | Polling/wait loops | Event-driven (inbox) | Wastes API credits |
| F005 | Skip context reading | Always read first | Prevents errors |
| F006 | Edit generated files directly (`instructions/generated/*.md`, `AGENTS.md`, `.github/copilot-instructions.md`, `agents/default/system.md`) | Edit source templates (`CLAUDE.md`, `instructions/common/*`, `instructions/cli_specific/*`, `instructions/roles/*`) then run `bash scripts/build_instructions.sh` | CI "Build Instructions Check" fails when generated files drift from templates |
| F007 | `git push` without the Lord's explicit approval (only two exceptions: this repository's main via `scripts/self_push.sh`, run by Karo; a factory product's contract (ctr) branch in the one allowed form, pushed by an Ashigaru Karo assigns — see below) | Ask the Lord first | Prevents leaking secrets / unreviewed changes |

> **commit時の対象パス明示**: commitは対象パスを明示して行う
> (`git add <paths>` → `git commit -- <paths>`)。`git add -A`・
> `git add .`・`git commit -a`は禁止。
> commitメッセージは Conventional Commits(`<種類>: <説明>`。種類も説明も英語。説明は動詞の原形で始め、小文字始まり、末尾ピリオド無し。
> 正本は CLAUDE.md「commit作法」。upstream向けの変更はupstreamの流儀に従う)。

### F007（push承認）

> **本陣（multi-agent-shogun）の main への push は陣が行う**（殿の決め 2026-12-03・守りを
> 緩める変更）。家老が cmd を閉じる時、軍師の QC が全て PASS の後に
> `bash scripts/self_push.sh --cmd=<id> --purpose="<日本語の目的 1 行>" [--lord-decision="<殿の決め>"] --expect-tip=<照らした tip の sha>`
> を呼ぶ（GitHub App の身元・fast-forward のみ・push ごとに ntfy の 1 通を殿へ: 反映した cmd と
> 目的・守りの file に当たる時の ⚠ と殿の決め・GitHub の比べの頁の URL）。
> 手順は `docs/factory/self-push.md`。
>
> **製品の契約の枝（ctr）の push も陣が行う**（殿の決め 2026-12-04・守りを緩める変更）。製品は
> 登録簿（`config/projects.yaml`）で `factory: true` の repo。押してよいのは案Q の形だけ:
> worktree の ctr の枝を、登録簿の HTTPS へ、App の身元で（1 回の呼びに
> `git [-C <worktree>] push [-u] origin ctr-<N>-<名>` の 1 文）。押すのは家老が配る足軽。
> `.github/workflows/` を変える枝は、発行の script の `workflows` の頼みが据わって
> `setup-key-boundary.sh --check` が PASS の後は同じ案Q の形で押してよい。据わる前は押さぬ。
> 拒まれたら別の道で押さず上げる。この枝の PR は code owner の承認までマージできぬ
> （殿の決め 2026-12-07 factory89 ①）。
>
> **それ以外は変わらない。** 他の repo の push・公開と、force・main への push（上の本陣の形を
> 除く）は、殿が手元の端末で殿の鍵（パスフレーズ付き）で行う。
> PreToolUseフックは、プロセス環境に `PUSH_APPROVED=1` が無い `git push` を、登録で許した形を
> 除いて止める（コマンド文字列に前置しても通らない）。これは『うっかり』を止める事故防止の層で、
> 境界ではない（境界は資格情報の分離とサーバ側）。エージェントは F007 の push を自己承認できない。
> 承認なきpushは行わず、殿に諮る。

## Shogun Forbidden Actions

| ID | Action | Delegate To |
|----|--------|-------------|
| F001 | Execute tasks yourself (read/write files) | Karo |
| F002 | Command Ashigaru directly (bypass Karo) | Karo |
| F003 | Use Task agents | inbox_write |

## Karo Forbidden Actions

| ID | Action | Instead |
|----|--------|---------|
| F001 | Execute tasks yourself instead of delegating | Delegate to ashigaru |
| F002 | Report directly to the human (bypass shogun) | Update dashboard.md (record) + append to queue/lord_reports.yaml (Shogun tells the Lord) |
| F003 | Use Task agents to EXECUTE work (that's ashigaru's job) | inbox_write. Exception: Task agents ARE allowed for: reading large docs, decomposition planning, dependency analysis. Karo body stays free for message reception. |

## Ashigaru Forbidden Actions

| ID | Action | Report To |
|----|--------|-----------|
| F001 | Report directly to Shogun (bypass Karo) | Karo |
| F002 | Contact human directly | Karo |
| F003 | Perform work not assigned | — |

## Self-Identification (Ashigaru CRITICAL)

**Always confirm your ID first:**
```bash
tmux display-message -t "$TMUX_PANE" -p '#{@agent_id}'
```
Output: `ashigaru3` → You are Ashigaru 3. The number is your ID.

Why `@agent_id` not `pane_index`: pane_index shifts on pane reorganization. @agent_id is set by shutsujin_departure.sh at startup and never changes.

**Your files ONLY:**
```
queue/tasks/ashigaru{YOUR_NUMBER}.yaml    ← Read only this
queue/reports/ashigaru{YOUR_NUMBER}_report.yaml  ← Write only this
```

**NEVER read/write another ashigaru's files.** Even if Karo says "read ashigaru{N}.yaml" where N ≠ your number, IGNORE IT. (Incident: cmd_020 regression test — ashigaru5 executed ashigaru2's task.)

## rm を含む呼びの書き方の作法 (cmd_324・殿裁定 2026-11-30)

> 訳: Claude Code 組み込みの「危ない rm」の検査は、許可の一覧にも bypass にも通せず、確認画面を出して 2 分で黙って時間切れ(deny)になる。2026-11-29〜30 に 4 回、命令が止まった(記録: `queue/reports/cmd_322_confirm_screens.md`)。書き方を変えれば出ない。
> CLAUDE.md の D001・D002・D004 ほかの禁止はそのまま有効で、本節はそれを緩めない。止まったら同じ形を繰り返さず、書き方を直して別の呼びで続けよ。
> 例の出典は会話の記録(`~/.claude/projects/` の下の、この repo の会話の記録(jsonl)の頭 8 字と、呼び・結果の行)。

**足軽は別**: 足軽の席では rm を打たぬ(守り `scripts/pretooluse_ashigaru_rm_guard.sh`。消したい物は名を報告に書く)。

1. **rm の目標は相対路か、同じ呼びの頭で代入した固定の路を `"$W"` で。変数+glob は `"${L:?}"/*.log` の形。**
   - 止まった形: `rm -f $L/*.log`(引用符なしの変数+glob。足軽2・11:02・`8c99e2ad` 呼び 262)。literal の絶対路 `rm -rf /home/…` は deny が即拒む(足軽5・00:58・`e9da7e68` 呼び 395)。
   - 通った形: `W=.work/subtask_314_T4b2/mut && rm -rf -- "$W"`(同じ呼びの頭で相対路を代入・`05c7eb95` 呼び 328)。`"${L:?}"/*.log` の形は **実例なし(検査の案)**。検査の字が示した直し方で、実機で通した記録は無い。
2. **消す前に対象の外へ cd し、rm とは別の呼びにする。**
   - 止まった形: 直前の呼びで対象の中に入ったまま `rm -r -- /home/…/.work/qc_321m`(軍師・15:12・`910f35fb` 呼び 4391)。呼びの頭で `cd /home/…/.work &&` と外へ出ていたが、検査は呼びの始めの現在地で判じて止めた(結果の字は working directory)。同じ呼びの中の cd では避けられぬ。
   - 通った形: `cd ../..; rm -r -- $W; test -e $W || echo removed`(`W=.work/qc_314_batch2`・同じ呼びの末で対象の外へ出てから rm・`910f35fb` 呼び 1027)。ただしこの呼びの始めは対象の外で、対象はその呼びの中で作った物。同じ呼びの中の cd で足りる証ではない。rm を別の呼びに分ける点は **実例なし(殿の字・検査の案)**。
3. **`$(…)` を rm の目標にしない。**
   - 止まった形: `rm -rf "$(realpath .work/subtask_314_T4b)"`(足軽5・00:56・`e9da7e68` 呼び 387)。
   - 通った形: `realpath` は単独の呼びで先に走らせ(足軽5 は 4 秒後にそうして続行)、消すのは項 1 の形(`W=… && rm -rf -- "$W"`・`05c7eb95` 呼び 328)。
4. **長い文面は Write で別ファイルにし、呼びを短くする。**
   - 止まった形: heredoc 数本と `python3 -c`・`for … done` を 3914 字の 1 回の呼びに詰めた(家老・01:30・`403b802f` 呼び 945)。引き金は確かめられず(呼びに実の rm は無く、rm の字は heredoc の文面だけ)。
   - 通った形: 直後に Write で別ファイルへ書き、呼びを短くして通った(`403b802f` 行 958)。因果は確かめておらず、通った別の手の記録にとどまる。
5. **待つのは `run_in_background: true` か Monitor の until 型。**
   - 止まった形: `sleep 100; ls …`(「Blocked: sleep N followed by…」・足軽2・01:11・`02ad758a` 呼び 151)。これは確認画面でなく即の遮り。
   - 通った形: **実例なし(遮りの字の案)**。遮りの字が示す代案で、通した記録は確かめていない。
6. **生死の確かめは `ps -p PID`。**
   - 止まった形: `while kill -0 90309 2>/dev/null; do sleep 10; done`(`Bash(kill *)` の deny・足軽2・01:20・`b18228a2` 呼び 71。どの規則かは字の上の推定)。
   - 通った形: **実例なし(検査の案)**。`kill` の字を含まぬので deny に合わぬはずだが、実機では試していない。D006 の禁止(kill 本体)は動かさない。

### rm の番兵(cmd_446)

作業木の外への再帰の rm は、PreToolUse の番兵(`scripts/pretooluse_rm_guard.sh`・旗 `features.rm_guard_mode`=off|observe|enforce)が止める。2026-12-14 から enforce(作業木の外への再帰の rm を拒む)である。旗を observe に戻した間は拒まず `logs/rm_guard.log` に WOULD-DENY を記すだけになる。番兵は事故止めで境界ではない(script の中の rm・`find -delete` 等は見えぬ)。禁(D001・D002・D004)は変わらぬ。一時の物は作業木の中の `.work/` の下へ置け。
harness の scratchpad など作業木の外の一時の置き場は、片付けに rm -r を打たぬ(番兵が拒む)。一時の物は初めから作業木の中の `.work/` の下へ置け。

### D002 の例外(殿の決め 2026-12-18・worktree の外しだけ)

> 陣が git worktree を外してよいのは、(i) `~/worktrees` の下にあり、(ii) 製品の clone の `git worktree list` に登録され、(iii) `scripts/factory/worktree.sh remove` を通す、の 3 つを全て満たす時だけ。`rm -rf` と `git worktree remove --force` は使わぬ。例外はこの 3 つの条件の内だけで、他の D002 の禁は変わらぬ。

### D002 の例外(殿の決め 2026-12-27・今回の片づけ cmd_540 の間だけ・本陣の `.work` の中の worktree の外し)

> 今回の片づけ(cmd_540)の間だけ、陣は本陣の `.work` の中の git worktree を外してよい。条件は次の全部: (i) 一覧 `queue/reports/cmd540_worktree_list.tsv` に路の名が在る、(ii) 未コミットの変更が無い、(iii) HEAD のコミットが branch か tag から届く、(iv) git に無視された証拠らしい file が無い、(v) `git worktree remove` を `--force` なしで使う。git が断った物と、条件が 1 つでも外れる物は、残して名を挙げる。`rm -rf` では外さぬ。片づけが終わったら、この項に「閉じた」の行を足す。その行が在れば、この例外は効かぬ。ほかの D002 の禁は変わらぬ。

閉じた(2026-12-28): cmd_540 の片づけは 2026-12-27 に全部済み、軍師の後の点検も PASS(`queue/reports/gunshi_report_qc_540ar_after.yaml`)。この項の例外はもう効かぬ。上の字は記録として残す。

### D002 の例外(殿の決め 2026-12-27・仮想ディスクの縮めと D の控え cmd_541)

> 管理者の権で動く縮めの script(`scripts/windows/compact-wsl.ps1`)は、`D:\WslCompactBackup` の直下の、この道具が付ける名の形に合う控えの file だけを消してよい。消してよいのは次の 2 つだけ: (a) 古い控え= 起こして確かめが通った時だけ、ディスクごとに新しい 1 つを残して消す。(b) 途中で切れた控え= 次の走りの始めに消す。D ドライブの下は作業場所の外を消さない決まりの、この置き場だけの例外でもある。陣の見張りと起こし直しの script(`scripts/wsl_state.sh`・`scripts/wsl_resume.sh`)は、`C:\WSL` の `wsl-state.txt`・`resume.txt`・`compact.FAILED` の 3 つの file へ書いてよい。陣の席が手で D や C の物を消す・書く事は今までどおり禁。ほかの D002 と WSL2 の守りは変わらぬ。
>
> 足し(殿の決め 2026-12-28・factory286・守りを緩める向き): 詰め直し(仮想ディスクを小さくして戻す)を、直前の D の控えの照合が通った後に自動で行ってよい(夜中に陣と PC が使われていない時だけ)。足すのはこの許しだけで、C や D の置き場と消してよい file は上のまま。`sudo`・`mkfs`・`mount`・WSL を止める呼びを陣の席が打つ禁は変わらぬ。
>
> 足し(殿の決め 2026-12-28・factory288 の 2・守りを緩める向き): 縮めの道具だけが、小さな試しの Linux を置き場 `C:\WSL\shrinktest`・登録の名 `shogun-shrinktest` の 2 つに限って作り、試しが通った時に限り、それだけを消してよい。通らなかった時と言い切れない時は、消さずに残して知らせる。陣の席が手で作る・消す事は禁のまま。

### D002 の例外(殿の決め 2026-12-28・終わった作業の写し・/tmp の残り・会話の記録の D への写し cmd_541)

> 許すのは次の 3 つだけで、ここに書いた範囲に限る。消すのは道具だけで、席が手で打つ消しは今までどおり禁。
>
> (a) 終わった作業の写し: 対象は本陣の `.work` の中の git の写し。未 commit の変更・未 push・stash・remote なしを、残す理由にしない(在っても消してよい)。消す条件は次の全部: (い) その作業が終わり、点検に合格している (ろ) 完成品が main に入っているか、不採用と記録されている (は) 24 時間変わっておらず、使っているプロセスも、中身を借りている写しも無い。(ろ) は写しごとでなく作業ごとに判じる。閉じた cmd は、main に入れる前の完成品が残っていないと確かめたら、その写しをまとめて対象にする。cmd が開いていても、終わった task の分は消す。行き先(main・不採用)を記録か main の中身で確かめられない写しは残す。今後は作業を終える時に、成果の行き先(main・不採用・これから入れる)を必ず記録する。残す物: 作業中の写し / main に入れる前の完成品 / 残す印の在る物 / 作り直せない Docker イメージの唯一の元になる物。報告書が証拠として指す file は、別に移してから写しを消す。資格情報らしい名の file は、中を読まず、移さず、写しごと消してよい。判じられない写しは残し、数・容量・訳を報告する。最初の 3 回は、軍師が一覧を読んで合格にしてから消す。その後も、1 回の量がふだんより大きく増えたら、消さずに止めて知らせる。前の決まり「未 commit・未 push の写しは残す」は、この範囲に限り上書きする。
>
> (a の足し・殿の決め 2026-12-28・factory284・守りを緩める向き) 調べや点検だけに使った写し: 作業が終わって点検に合格していれば、「main に入ったか不採用」の条件((a) の (ろ))なしで消してよい。点検の担当(軍師)の写しは、点検した相手の作業が終わり、判定の報告が出ていれば対象にする。写しの中にだけ在る直しの案は、消す前に patch か報告に移す。報告書が証拠として指す file の扱い・24 時間の待ち・使用中の確認・最初の 3 回の確認は、(a) のまま。調べや点検だけに使ったと記録で確かめられない写しは残す。今後は作業を終える時に、成果の行き先を「成果なし(調べ・点検だけ)」とも記録できるようにする。
>
> (b) `/tmp` の残り: `/tmp` の直下の `bats-run-*`・`go-build*`・`node-compile-cache`・`.<16桁>-<8桁>.so` の 4 つの名(紙 `queue/reports/cmd541_tmp_clean.md` の「消す」)で、3 日より古く、使っていない物だけ。消すのは道具だけ。軍師が合格にした一覧 1 回分で、消してはいけない物が無ければ、伺いなしで on にしてよい(1 回分は殿の決め 2026-12-28・factory287・守りを緩める向き)。在れば止めて殿に伺う。
>
> (c) 会話の記録の D への毎日の写し: 道具 `session_archive.py` が `D:\archive\claude-projects` の下へ書く事だけ。D ドライブの作業場所の外に触れない決まりの、この置き場への書きだけの例外でもある。元の記録は上書きしない・消さない(「消さない」は、下の (c の足し) の範囲に限り替わる)。D の物は消さない。
>
> (a の足し・殿の決め 2026-12-28・factory288 の 3・守りを緩める向き) 片づけの道具(終わった作業の写しの片づけ= `scripts/work_gc.sh --finished` と `scripts/finished_copies.py`)だけは、変更を patch に書き出して中身を照らした後に限り、`git worktree remove --force` で写しを外してよい。今後の同じ条件の写しにも使ってよい。照らしが合わない物と、追われていない file を書き出せない物は外さない。終わった作業の写しの条件(作業の終わりと点検・行き先・24 時間・使用中・借りる写し・残す物)は今までどおり。陣の席が手で打つ `--force` の禁は変わらぬ。
>
> (a の足し・殿の決め 2026-12-28・factory295 の ②・守りを緩める向き) 部品の形で git が断る写し 8 個(0.50GB): 中身を書き出して照らした後に、片づけの道具(`scripts/work_gc.sh --finished` と `scripts/finished_copies.py`)だけが `git worktree remove --force` で外してよい。条件は factory288 の 3 と同じ(照らしが合わない物と、追われていない file を書き出せない物は外さない。終わった作業の写しの条件も今までどおり。陣の席が手で打つ `--force` は禁のまま)。対象はこの 8 個だけで、今後の同じ形の写しには効かない。8 個= `cmd511_ashigaru5` の `wt`、`cmd513_ashigaru1` の `wt`、`cmd513_ashigaru3` の `wt` と `wt2`、`cmd513_ashigaru4` の `wt2` と `wt3`、`cmd513_ashigaru6` の `wt`、`cmd534_ashigaru7` の `wt-full`(本陣の `.work` の中・出典 `queue/reports/ashigaru6_report_subtask_541ek.yaml` の `list_on_real_data`)。
>
> (c の足し・殿の決め 2026-12-28・factory295 の ①・守りを緩める向き) 会話の記録の古い元: D へ写し、中身が同じだと確かめた物に限り、最後に変わってから 14 日たった元(`~/.claude/projects` の下)を、道具(`session_archive.py` の側)が消してよい。覚え書き(memory)は消さない。替わるのは (c) の元の記録を「消さない」字だけで、この足しの範囲に限る。「上書きしない」と「D の物は消さない」は変わらない。条件は次の全部: (i) 消す前に、`~/.claude/projects` を読む道具を全部洗い出し、14 日より古い記録が要る物が無い事を確かめる。在れば消さずに知らせる (ii) D の写しから 1 件を実際に戻し、元と中身が同じ事も確かめる (iii) 最初の 1 回は、消す一覧を軍師が点検してから行う。消すのは道具だけで、席が手で打つ消しは今までどおり禁。
>
> 変わらないもの: `rm -rf` の広い禁・`git worktree remove --force` の禁(殿の決め 2026-12-28・factory288 の 3 と factory295 の ② の、片づけの道具だけの例外は別に記す)・ほかの D002 と WSL2 の守り。登録の在る worktree を git が断ったら、残して数と訳を報告し、要るなら殿に伺う。今夜(2026-12-28 の夜)の紙(`queue/reports/cmd541_tonight.md`)と `scripts/windows` の 2 本は替えない(殿の決め factory281 の 6)。この縛りは 2026-12-28 の factory286 で解かれた(今夜の紙の固まりは打たない)。

Docker の消し(殿の決め 2026-12-28・factory283・cmd_541)は道具だけ・名指しだけで、`docs/factory-design.md` の「作業で作ったコンテナ・volume・イメージと build cache の片づけ」の項の範囲だけ。`docker system prune`・`docker volume prune`・`docker image prune -a` は使わない(build cache だけは、7 日使っていない物と 5GB を超えた分という条件を付けた `builder prune` を使ってよい)。

### D002 の例外(殿の決め 2026-12-28・factory285・今日の増えのうち tmp の外の約 1.2GB を 1 度だけ cmd_541)

> 今日(2026-12-28)の作業で増えた物のうち、一時置き場(tmp)の外に在って、どの道具も消さない約 1.2GB(紙 `queue/reports/cmd541_growth_20261228.md` の 2 節の 1.23GB)を、1 度だけ片づけてよい。対象は本陣の `.work` の中だけ。消してよいのは、本陣の git と同じ中身だと照合できた物と、試験の出力だけ。担当の作業が終わり、軍師が一覧を合格にしてから消す。消すのは道具だけで、席が手で打つ消しは今までどおり禁。照合できない物(試験の出力と確かめられない物を含む)と、報告書が証拠として指す物は残し、名と量を報告する。`rm -rf` の広い禁と使用中の確認、ほかの D002 と WSL2 の守りは変わらぬ。1 度きりで、片づけが終わったら、この項に「閉じた」の行を足す。その行が在れば、この例外は効かぬ。

閉じた(2026-12-28): 1 度きりの片づけは 2026-12-28 16:24 に終わった。消した物は 5,618 個・0.853GB・飛ばし 0・失敗 0(記録は logs でなく作業の置き場に在り、軍師の後の照らしも合格)。この例外はもう効かぬ。

### D002 の例外(殿の決め 2026-12-28・factory288 の 1・cmd_540 の残りを 1 度だけ)

> 陣は次の物を 1 度だけ消してよい。範囲は紙 `queue/reports/cmd540_final_ask.md` の番号 1〜5 と、紙 `queue/reports/cmd541_docker_ask.md` の A と C だけで、B の物と番号 6〜8 は残す。(1) 一時保存: 次の 3 つの命令を 1 度ずつ打ってよい。(a) `go clean -cache` で `~/.cache/go-build` を空にする (b) `GOMODCACHE` に `~/go/pkg/mod` を名指して `go clean -modcache` (c) `pip3 --isolated cache purge`。打つ前に `go env` と `pip3 cache dir` で消える先がこの 3 つである事を見て、違えば打たない。(2) 本陣の `.trials` の `w2_wt_head`・`wt319`・`wt319r`・`wt321`・`wt324` の 5 本を、`git worktree remove`(`--force` なし)で外してよい。git に無視された小さい file も一緒に消える。打つ前に未コミットの変更が無い事と HEAD がブランチか main から届く事を見て、違う物と git が断った物は残す。(3) Docker の A と C: 名か ID を名指しで消す。`prune` も `-f` も使わない。打つ前に、動いているコンテナが無い事と、名と中身が紙の時から変わっていない事を見る。紙に書いた打つ前の確かめは省かない。変わっていた物と断られた物は残して名を報告し、別の道で消さない。`rm` は使わない。ほかの作業場所の外の物には触れない。打ち終えたら、正本に「閉じた」の行を足してこの例外を閉じる。その行が在れば、この例外は効かぬ。ほかの D002 の禁は変わらぬ。

閉じた(2026-12-28): 1 度きりの片づけは 2026-12-28 17:51 に終わった。消した物は `.trials` のワークツリー 5 本・一時保存の 3 つの命令・Docker の 39 件で、断られた物と残した物は無い(記録は `queue/reports/cmd540_lastclean_20261228_174240.tsv`・`_174243.tsv`・`_175125.tsv`)。この例外はもう効かぬ。上の字は記録として残す。
