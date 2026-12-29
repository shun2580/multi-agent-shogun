# 毎朝の定時の起こし手(schedule-daily)

製品の毎日の走り(`security.yml` の schedule)を読む `scripts/factory/schedule-watch` を、毎朝 1 度起こす仕掛け。cmd_400(subtask_400b)。

- 起こし手: `scripts/factory/schedule-daily`(ユーザー権限の裏の待ち手。sudo 0)
- 読み手: `scripts/factory/schedule-watch`(判じと ntfy はこちら。字は読み手の頭の注)
- 起動: `shutsujin_departure.sh` が `lib/watcher_lifecycle.sh` の `start_schedule_daily_if_missing` を呼ぶ(冪等)
- 状態・log(追われぬ所=`logs/` は git-ignore 済み): `logs/schedule_daily/`(`last_run_date`・`last_run_rc`・`schedule_daily.log`・`stop`・錠)、起動の出力は `logs/schedule_daily.out`

## 決めた形と、採らなかった形

調べた事実(2026-12-06):

- ユーザーの crontab は空に近い(1 行の注のみ)。`/usr/sbin/cron` は入っているが **daemon は動いておらず**、起こすには root が要る(`/etc/init.d/cron` を root が起動するか、`/etc/wsl.conf` の `[boot]` を root が書く)。
- WSL の init は systemd ではない(`ps -p 1` は `init(Ubuntu)`)。`systemctl --user` は使えぬ。
- `/etc/wsl.conf` は `[interop] enabled=false`。WSL の中から Windows のタスク スケジューラを触る道はない(殿の手で Windows 側に作る形になる)。
- 陣の常駐は既に「出陣の script が起こす裏の待ち手」の型(`scripts/watcher_supervisor.sh`・`lib/watcher_lifecycle.sh`)。

| 案 | sudo・殿の手 | WSL が落ちておる時 | 逃した朝の追い走り | 二重 | 判じ |
|----|-------------|-------------------|-------------------|------|------|
| A. ユーザーの crontab + cron の daemon | daemon の起動に sudo が要る(WSL の起動ごと) | 落ちておれば走らぬ。起こしても daemon が居らぬ | 無い(cron は逃した刻を走らぬ) | cron 次第 | **不採用**(sudo が要る) |
| B. 出陣の script が起こす裏の待ち手(**推し**) | 0 | 落ちておれば走らぬ。次の出陣で起き、その日の分を追い走る | 在る(起きた時に今日の分が無く、定時を過ぎておれば即走る) | 錠(flock)で 1 つ | **採用** |
| C. Windows のタスク スケジューラから `wsl.exe` を起こす | 殿の手(Windows 側の設定)。interop 無効ゆえ陣からは作れぬ | WSL を起こす(落ちておっても走る) | タスク側の「逃したら走る」設定で可 | B と同じ状態の file を共有すれば 1 日 1 度 | 任意の補強(下の下書き)。作らず案のみ |

B を採る理由: sudo 0 で今すぐ動く・陣の型と同じ・追い走りを自前で持てる。弱みは「陣が落ちておる間は走らぬ」ことで、その間の赤は陣が起きた時の追い走りで 1 日遅れで拾う(読み手は GitHub の最新の状態を読むゆえ、数日分を 1 度で拾える)。陣が落ちておる朝も要るなら C を重ねる。

## 動き

- 既定の刻は日本時間 07:30(`SCHEDULE_DAILY_TIME`・`SCHEDULE_DAILY_TZ` で変える)。60 秒ごとに起きて、「今日の走りの印(`last_run_date`)が無く、刻が設定の刻以後」なら読み手を 1 度走らせて今日の印を付ける。
- 追い走り: 出陣・WSL の再起動・待ち手の再起動の後、刻を過ぎて起きた最初の 1 周で走る。何日も落ちておった後も 1 度だけ走る(読み手が GitHub の最新を読むゆえ足りる)。
- 二重に走らぬ: 待ち手は `daemon.lock` の flock で 1 つだけ(2 つ目は即 exit 0)・読み手は `run.lock` で 1 つだけ・同じ日は印で 1 度だけ。
- 読み手の終了コード 0(緑)・1(緑でない。読み手が自分で知らせた)は普通。それ以外(2・3・124=時間切れ・126/127・128 以上)は読み手が仕事を果たさなんだ印で、起こし手が **1 通だけ** ntfy を打つ(誰も知らせぬ穴を塞ぐ)。同じ日は再走せぬ。
- 読み手がまだ無い・実行できぬ時は log に 1 日 1 行だけ書き、印は付けず(読み手が現れれば同じ日に走る)、ntfy も打たぬ。
- log には刻と終了コードしか書かぬ。ntfy の topic・token の値は扱わぬ(送りは `scripts/ntfy.sh` 任せ)。

## 製品ごとの読む刻(`schedule_read_at`・cmd_410)

製品の走り(cron)の**後**に読む。登録簿 `config/projects.yaml` の製品に、引用符つきの `schedule_read_at: "HH:MM"`(日本時間)を持たせる。

```yaml
    schedule_read_at: "13:30"   # peak-sim: cron 03:23 UTC = 12:23 JST + 遅れ + 余裕
```

- 欄が無い製品は今までの `SCHEDULE_DAILY_TIME`(既定 07:30)。引用符を付けぬ `13:30` は YAML が数に読むゆえ不正で、`schedule-watch` が `unreadable` で知らせ、起こし手は既定の刻で読む。
- 起こし手は `schedule-watch --times`(登録簿だけを読む)で製品と刻を得て、tick ごとに「刻を過ぎ・今日まだ読んでおらぬ」製品に `schedule-watch --project <id>` を走らせる。印は製品ごと(`last_run_date.<id>`・`last_run_rc.<id>`。`last_run_date` と `last_run_rc` は「最後の走り(どの製品でも)」として残る)。
- 見張りの `no-run-today` と `run-failed` も製品ごと(種類は `no-run-today:<id>`・`run-failed:<id>`)。製品の刻 + 猶予(既定 120 分)を過ぎても今日の印が無ければ知らせる。
- **一致の検査**: 欄を持つ製品は、`schedule-watch` が workflow の cron(既に GET で読む file)を日本時間にし、`schedule_read_at` が「cron の刻 + 60 分」より前なら `unreadable` で殿へ知らせる。1 つの刻に決まらぬ cron(`*/15`・列・範囲)は検査できず、同じく知らせる。日本時間の一日の終わり近い cron(23:00 以後)は同じ日に読める刻が無く、同じく知らせる。
- 登録簿が読めぬ・工場の製品が 0 の時は、今までの形(`--project` 無しで 1 度・既定の刻)に戻る。

## 控えの週の見直し(cmd_546)

`schedule-daily` は刻(`SCHEDULE_DAILY_TIME`)以後の最初の周に 1 日 1 度 `scripts/caveat_watch.py` を呼ぶ(印は `caveat_watch_date`)。旗 `features.caveat_review` が `on` の時だけ、週(月曜はじまり)の初めて呼ばれた日に家老の inbox へ 1 通送り、30 日動かない控えの行を閉じる。陣が落ちていた週は、次に起きた日に 1 度だけ出る。控えの形と扱いは `instructions/karo.md` の Local additions 40。走っている待ち手は、起こし直すまで新しい呼びを持たない。

## 席の前後の比べ(cmd_547)

足軽の席のモデルを替えた前後の 7 日を比べる(週の使用量の増えた分・足軽が全員埋まっていた時間)。道具は `scripts/seat_load.py`(記録を読むだけ。数え方は道具の頭の注)。

1. 席が替わった刻を 1 度だけ渡す(家老): `python3 scripts/seat_load.py arm --since 2026-12-29T22:00`。渡し直すのは `--replace`。
2. `schedule-daily` は刻(`SCHEDULE_DAILY_TIME`)以後の最初の周に 1 日 1 度 `seat_load.py due` を呼ぶ(印は `seat_load_date`)。旗は無い。渡していない間は何もしない。
3. 渡した刻から 7 日たった後の最初の呼びで、比べの紙 `queue/reports/cmd547_compare.md` を作り、家老の inbox へ 1 通送る。その後は何もしない。陣が落ちていた日は、次に起きた日に出る。
4. 作れない・読めない時は、家老の inbox へ 1 通(1 日 1 度まで)知らせて、次の日にやり直す。家老の inbox へも送れない時は、待ち手が殿へ 1 日 1 度知らせる。
5. 状態は `logs/seat_load/`(`armed.json`・`failed`・`lock`)。手で値を見るのは `python3 scripts/seat_load.py --from <刻> --to <刻>`。

待ち手を起こし直す事: `lib/watcher_lifecycle.sh` の起こし方は、待ち手が既に走っていれば何もしない。陣を起こし直すだけでは古い待ち手が残り、新しい呼びは走らない(WSL が起き直した時は新しくなる)。`arm` は、走っている待ち手が今の `schedule-daily` より古い時に注意を 1 行出す。起こし直すには `bash scripts/factory/schedule-daily --stop` の後、待ち手が終わるのを待って(1 分以内)、`bash -c 'source lib/watcher_lifecycle.sh; start_schedule_daily_if_missing "$PWD"'` を本陣の頭で打つ。

## 起こし方と止め方

```bash
# 起こす(出陣で自動。手で起こす時)
nohup setsid bash scripts/factory/schedule-daily --loop >> logs/schedule_daily.out 2>&1 &

# 様子を見る
bash scripts/factory/schedule-daily --status
tail logs/schedule_daily/schedule_daily.log

# 今すぐ 1 度走らせる(印も今日になる)
bash scripts/factory/schedule-daily --force

# 止める(kill は使わぬ。stop の file に stop と書き、待ち手が 1 周以内に自分で終わる)
bash scripts/factory/schedule-daily --stop
bash scripts/factory/schedule-daily --resume   # 止めの印を戻す(終わった待ち手は戻らぬ。出陣か上の nohup で起こし直す)
```

陣仕舞いでは待ち手を止めぬ(既定。tmux の外で走り、毎朝の赤を知らせ続ける)。WSL ごと落ちれば止まる。止める時だけ `--stop`。次の出陣の `start_schedule_daily_if_missing` が起こし直し、その日の分を追い走る。

## WSL の再起動の後

待ち手は WSL の中のただのプロセスゆえ WSL の再起動で消える。出陣の流れ(`shutsujin_departure.sh` STEP 6.6.5)が起こし直す。出陣せぬまま WSL だけが再起動した朝は走らぬ(案 C の補強が要る場合)。見立て: 殿が毎朝出陣する運びなら B だけで足りる。出陣せぬ朝にも読みたいなら、殿の手で次の補強を足す。

### 殿の手の下書き(任意・Windows 側。陣は作らぬ・変えぬ)

タスク スケジューラで、毎日 07:35(日本時間)・「ユーザーがログオンしておらぬ時も実行」ではなく「ログオン時に実行」でよい・「スケジュールされた開始時刻を逃した場合、できるだけ早くタスクを開始する」にチェック、の操作:

```
プログラム: wsl.exe
引数:       -d Ubuntu -u <あなたの利用者名> -- bash -lc "cd ~/projects/multi-agent-shogun && bash scripts/factory/schedule-daily --tick"
```

`--tick` は印を共有するゆえ、待ち手と重なっても 1 日 1 度しか読み手を走らせぬ。WSL が落ちておっても起こして 1 度走る。

## 確かめ(2026-12-06)

- 試験: `bats tests/factory/schedule_daily.bats`(17 件・SKIP 0)。刻の前は走らず・刻で 1 度・同日は重ねず・翌日また・遅い起動の追い走り・何日か落ちた後は 1 度・終了コード 0/1 は黙る・2 と時間切れは 1 通で再走せず・読み手が無い時は印を付けず・走りの錠・loop の 1 つ限りと停止の印・時間帯・不正な設定・秘匿値が log に出ぬ・出陣側の起動の冪等。
- 実の連鎖: 起こし手 → 実の `schedule-watch --dry-run --project peak-sim` で `[NO RUN] peak-sim daily run: no schedule run has happened yet ...`、終了コード 1(普通)。ntfy は送らず(`--dry-run`)。
- 再起動そのものは打たず。見立ては上(WSL の再起動で消え、出陣で起こし直され、その日の分を追い走る)。

## 読み手自身が止まった時の知らせ(fail-loud・subtask_400h)

読み手(`schedule-watch`)は「製品の定時の走りが赤」を殿へ知らせる。では**読み手を走らせる側が止まった**時は誰が知らせるのか。ここを別の見張り `scripts/factory/schedule-guard`(別の裏の待ち手・ユーザー権限・sudo 0)が受け持つ。

### 印(起こし手が走るたび・周るたびに残す。`logs/schedule_daily/`・追われぬ所)

| file | 中身 | 誰が読むか |
|------|------|-----------|
| `last_run_date` / `last_run_rc` / `last_run_at` | 最後に走った日・終了コード・刻(どの製品でも) | 見張り(登録簿が読めぬ時) |
| `last_run_date.<id>` / `last_run_rc.<id>` | 製品ごとの最後の走りの日・終了コード | 見張り |
| `runs.log` | 1 走り 1 行(刻・日・終了コード・`green`/`not-green`/`failed`・製品を読んだ時は `product=<id>`) | 殿・見張りの調べ |
| `loop.pid` / `heartbeat` | 待ち手の pid と最後に周った刻(epoch) | 見張り |
| `stop` | `stop` なら待ち手は終わる。`run` なら動く | 見張り |

### 見張りが知らせる 4 つの欠け(殿へ ntfy。種類ごとに **1 日 1 通**・全て緑なら黙る)

| 種類 | 見るもの |
|------|---------|
| `loop-down` | 待ち手の process が居ない(pid が古い)・`stop` が `stop` |
| `loop-hung` | 待ち手は居るが heartbeat が 20 分(`SCHEDULE_GUARD_HUNG_SEC`)より古い。heartbeat が `loop.pid` より古い時は「この起動はまだ 1 周も回しておらぬ」と読み、鳴らさぬ(待ち手は heartbeat を `loop.pid` より先に書く) |
| `no-run-today:<id>` | その製品の読む刻(欄の刻か 07:30)+ 猶予 2 時間(`SCHEDULE_GUARD_GRACE_MIN`・既定 120)を過ぎても、その製品の今日の印が無い(登録簿が読めぬ時は `no-run-today`・07:30)。待ち手が起きてから 20 分(`SCHEDULE_GUARD_CATCHUP_SEC`・既定 1200)の間は鳴らさぬ=夕方や夜の出陣では、待ち手の最初の周期の追い走りが印を付けるのを待つ。`run-failed` はこの間も鳴る |
| `run-failed:<id>` | その製品の今日の走りの終了コードが 0・1 以外。**3 = 読み手が自分の ntfy を送れなんだ**ことも名指しで知らせる |

- 待ち手の側の `check_guard`(見張りが居らぬ知らせ)は、`guard.pid` が待ち手の起動より古い間(起動から `SCHEDULE_DAILY_GUARD_WAIT_SEC`・既定 120 秒まで)は見送る=新しい見張りが pid を書く前の照らしを誤って鳴らさぬ。起動より後に書かれた pid が死んでおれば今までどおり鳴る。
- 知らせが送れなんだ時は欠けを `ALERT` に残し、30 分後(`SCHEDULE_GUARD_RETRY_MIN`)に再び送る。欠けが直れば `ALERT` は消える。
- `ALERT` の中身は欠けの種類・初めて見た刻・字だけ。秘匿値は書かぬ。
- 見張りの死は、待ち手が見る(`guard.pid` が残っておるのに process が居らねば、07:30 以後に 1 日 1 通)。**互いに見合う**ゆえ、どちらか一方だけが死んでも殿に届く。

### 赤を台帳にも載せる(cmd_457・旗 `features.schedule_red_ledger`・既定 off)

上の 4 つの欠けは「読み手が走らなんだ」ことの知らせ。製品の定時の走りそのものの赤・走りの欠け・設定の欠けは読み手(`schedule-watch`)が知らせるが、今までは ntfy の 1 通だけで、台帳(`queue/lord_reports.yaml`)にも陣の目にも載らなんだ(12-13 の赤は陣が止まっていた間に起き、起きた後の英語の 1 通だけだった)。旗を on にすると、読み手は赤・NO RUN・NO SCHEDULE を判じた時、ntfy に加えて `bash scripts/lord_reports.sh append --cmd=cmd_457 --kind=result` で 1 件載せる。

| 決め | 内容 |
|------|------|
| 載せる種類 | 赤(`red`)・走りの欠け(`norun`)・設定の欠け(`noschedule`)。`unreadable`(読めぬ)は載せぬ(ntfy だけ・英語のまま) |
| 字 | 3 行・400 字以内・平易な現代の日本語(lord_reports の様式の検査を通る)。1 行目=どの製品の main の何が赤か・**赤の run の刻(日本時間)**と URL / 2 行目=頼むこと(「なし(陣が直しの契約を立てます)」) / 3 行目=急ぎか。ntfy の字も同じ 1 行目に刻と URL を入れた日本語になる(旗 off の間は今までの英語のまま) |
| 刻 | **run の刻**(GitHub の `created_at` を日本時間に直した物)。読んだ刻ではない。陣が止まっていた間の赤を追い走りで読んだ時も、起きた後に同じ形で載り、刻は赤の run の刻 |
| 重ねぬ | 赤は run の id ごとに 1 度(毎日の「N 日目」の ntfy では重ねぬ)。走りの欠け(NO RUN)は「その製品の最後に見た run の id」ごとに 1 度(鍵 `norun:<run の id>`。新しい run が出てまた欠ければ 1 件・同じ欠けが続く間は足さぬ。run がまだ 1 つも無い・workflow が止まっている状態も、続く間は 1 件)。設定の欠け(NO SCHEDULE)は「その状態に入った日」ごとに 1 度(続く間は足さず、schedule が戻って green・走り中・赤・skipped を読んだ後にまた消えれば 1 件。読みが読めぬ(unreadable)間は戻ったと数えぬ)。入った日は `.work/schedule-watch/state.json` の `ledger` に持つ。ntfy の出し方は替えぬ。印は `logs/schedule_daily/red_ledger_sent`(追われぬ所)。green は載せず、印も触れぬ |
| 添えの道 | 台帳への書きが失敗しても ntfy の送りも終了コードも変えぬ(失敗は log に残し、印は付けぬ=次の読みで再び試す)。ntfy が失敗した時も台帳には載せ、印が二重を防ぐ。`--dry-run` は載せる字を表に出すだけで何も書かぬ |
| `--cmd=` の値 | `cmd_457`(台帳に cmd に依らぬ知らせの形は無い。使用量の知らせ `usage_gate.sh` が `cmd_448` を使うのと同じ作法) |
| `schedule-guard` | 変えぬ。見張りの `run-gap`・`no-run-today` は「読み手が走らなんだ」ことの知らせで、製品の赤そのものではない。赤は陣が起きた後の追い走りで読み手が読み、上の道で台帳に載る |

旗の on は軍師の QC の後に家老が別に行う。試験は `tests/factory/schedule_watch.bats` の「ledger」の群(偽の lord_reports と、本物の `lord_reports.sh` を捨ての台帳に当てる形の両方)。

### factory でない動いている repo の赤も読む(cmd_457・公開の道・旗 `features.schedule_public_watch`・既定 off)

`schedule-watch` は `factory: true` の製品だけを読む(App の token で `gh-factory` を通す)。殿の手で日次の検査を入れる repo(第 1 に advisory-runbook の依存の検査)は factory でなく、App も token も無いので、このままでは赤が GitHub のメールにしか出ず、陣の目と台帳に載らぬ。そこで、認証の無い公開の API を読む枝を足した。旗を on にするまで何も読まず、何も変わらぬ。

| 決め | 内容 |
|------|------|
| 指し方 | 追われる小さな一覧 `config/schedule_public_watch.yaml`(`repos:` の各項=`id`・`repo`(owner/name)・`workflow`(file 名)・`branch`・任意の `schedule_read_at`・`schedule_expected`(既定 true))。登録簿 `config/projects.yaml` には足さぬ(登録簿は git で追わず、/etc の写しの据え付けに殿の sudo が要る。一覧なら旗 off の commit にも旗 on にも殿の手が要らぬ)。`config/settings.yaml` も変えぬ(旗の欄が無い=off) |
| 読み | `GET https://api.github.com/repos/<repo>/actions/workflows/<file>`・`.../contents/.github/workflows/<file>?ref=<branch>`・`.../actions/workflows/<file>/runs?event=schedule&per_page=30&branch=<branch>` の 3 回。`curl -q`(~/.curlrc を読まぬ)・`-n`/`--netrc` 無し・Authorization の字無し・token は環境から外して渡す・`--proto =https`・`--max-redirs 0`(移された repo は読めぬ扱い)。判じは製品と同じ `judge()`(green・red・NO RUN・NO SCHEDULE・pending・skipped・unreadable) |
| 回数 | 認証の無い読みは 1 時間 60 回まで(**同じ住所の全員で共有**。同じ機械で足軽が公開 API を読めばその分も減る)。1 repo 1 日 1 回=3 回。足りぬ時(HTTP 403・429)・404・時間切れ・JSON でない答えは **unreadable**(ntfy で知らせる・黙って緑にせぬ・台帳には載せぬ) |
| 赤の扱い | ntfy と台帳は製品と同じ形(赤は run の id ごとに 1 度・NO RUN と NO SCHEDULE は状態ごとに 1 度・刻は run の刻の日本時間と URL つき)。**台帳に載るのは `features.schedule_red_ledger` も on の時**(旗は別。公開の道の旗だけ on なら ntfy のみで、英語の字) |
| 読む刻 | `schedule-watch --times` が一覧の repo も出す(旗 on の時だけ)ので、`schedule-daily` と `schedule-guard` は製品と同じく `--project <id>` でその刻に読む。`schedule_read_at` を持てば cron + 60 分の一致の検査も同じ |
| 守り | 一覧の `id` が factory の製品と同じなら製品が勝ち、一覧の項は無視する。一覧が読めぬ・項が不正(repo・workflow・branch の字が不正・id が無い)は unreadable で知らせ、他の項は読む。旗が off の間は一覧を開きもせぬ |
| 旗を on にする前に | (1) 一覧の repo の workflow が main に入っておること(入る前は 404 の unreadable が毎日鳴る)。(2) 台帳にも載せるなら `schedule_red_ledger` も on。(3) 上の 60 回の共有を踏まえ、読む刻に他の足軽が公開 API を多く叩かぬこと |

試験は `tests/factory/schedule_watch.bats` の「public road」の群(偽の curl `schedule_watch_fixtures/fake-curl`)。旗の on は軍師の QC の後に家老が別に行う。

### テストが本当に走ったかも毎日読む(`test-duty-watch`・旗 `features.test_duty_watch`・既定 off・2026-12-25)

必須の検査 `ci` が緑でも、テストが 1 本も走っていないことがある(本数の検査が無い・古い写し・「テストなし」で 0 終了する道具)。緑の走りの log は誰も読まないので、`scripts/factory/test-duty-watch` が 1 日 1 回読む。起こし手は `schedule-daily` の拾いで、刻(`SCHEDULE_DAILY_TIME`)以後の最初の周に 1 度呼ぶ(印は `test_duty_date`)。呼びが失敗しても log に残すだけで、ほかの読みは止めない。

| 読む物(仕組みの製品=登録簿の `factory: true`。default の枝) | 抜け |
|------|------|
| 枝の決まり(`rules/branches/<枝>`) | 必須の検査に `ci` が無い |
| `ci.yml` の push の走りのうち、終わった最新の 1 件 | 成功でない・1 度も走っていない |
| その走りの log の `check-test-count: head: N executed (… S skipped) …` の行(古い写しも同じ字)。読むのは step「Check the number of executed tests」を持つ job、無ければ名に test を含む job | 行が無い・N が 0・S が 1 以上 |
| `scripts/ci/check-test-count.sh` の中身 | 無い・この repo の HEAD の `templates/factory-product/repo/scripts/ci/check-test-count.sh` と違う |
| default の枝の `.github/workflows/ci.yml` の、本数の検査を呼ぶ行(GET 1 回。本数の検査が無い製品では読まない) | 抜けではない。どの呼びにも `--base=<値>` が無ければ「本数の比べは無し」(下の項)。読めなければ「読めませんでした」 |
| 台帳の `main_flow_check` と `config/main_flow_evidence.yaml` の項(手元の 2 file。読むのは `scripts/factory/main_flow.py`。値の定めは `docs/factory-design.md` の「主な流れの確かめ方」) | 欄か項が無い・形が崩れる・2 つが食い違う |
| 根拠の `watch` の file の、記録した commit と枝の比べ(`watch` が空でない製品につき GET 1 回) | 1 つでも変わった・記録した commit が枝の歴史に無い(`auto` は読み直すまで `manual` と同じ扱い。`manual` の記録の古びも知らせる) |

- **本数の比べの有無**(`compare`): 本数の検査があっても、`--base` 無しで呼ぶ製品は、テストが前より減っても落ちない。main への push の走りはどの製品も `--base` に値が無いので、走りの log ではなく `ci.yml` の呼びで見分ける。毎回の行(標準出力と `watch.log`)に次の 1 つを必ず出す。
  - 「本数の比べは在り」: どの呼びも `--base=<値>` を付ける。
  - 「本数の検査はあります。本数の比べは無し(前より減っても落ちません)」: どの呼びにも `--base` の値が無い。**抜け(直す物)には数えない**。初めて見えた時に 1 度だけ知らせ(同じ回に抜けがあれば 1 通に束ねる)、比べが在る形に替われば記しから落とし、また無くなれば改めて知らせる。
  - 「本数の比べは読めませんでした」: `ci.yml` が無い・読めない、または呼びが見慣れない形(`if` などの条件の中・`&&` `||` パイプ付き・job や step に `if:` か `continue-on-error`・`--base=` 以外の引数・`env` に script の名・`--base` 有りと無しの混在・呼びが見つからない)。「在る」とも「無い」とも言わない。
  - 「本数の検査そのものがありません」: 本数の検査の file が無い。知らせは本数の検査の抜けだけで、二重には言わない。
- 仕組みの製品でない公開の repo(`config/schedule_public_watch.yaml`)は、走りの成否だけを認証なしの GET 1 回で読む(workflow は項の `ci_workflow`、無ければ `ci.yml`)。本数と雛形は見ない。この読みは `schedule_public_watch` の旗に依らない。
- 読めない時は「読めませんでした」と知らせ、「ない」とは言わない。分かっていた抜けは残す。GitHub は古い走りの log を消すので、長く push の無い製品は「読めませんでした」になる。
- 抜けは製品と検査の組ごとに 1 回だけ知らせ、直るまで `logs/test_duty_watch/state.json`(追われない所)に残す。直れば消し、また抜けたら改めて知らせる。
- 1 回の読みで新しく見つかった分は、台帳(`lord_reports` の `result`)1 件と ntfy 1 通に束ねる。送れなかった側だけを次の回に再び送る。`schedule_red_ledger` の旗には依らない。
- 見るだけの確かめ: `scripts/factory/test-duty-watch --dry-run`(旗が off でも読む。台帳・通知・状態・log は書かない)。
- **弱い所**: 本数は log の字を信じる。テストを走らせる script(製品の `scripts/ci/test.sh`)が偽の本数を書けば通る。その script は持ち主の承認が要るパスにある。本数の比べは `ci.yml` の形だけを見る。PR の走りで `--base` に実の値が入るか、製品の写しの script が本当に比べるかは見ない(雛形と違う中身の写しは、別の抜けとして知らせる)。呼びの前に `exit 0` で抜ける形や `set +e` の類があっても「在り」と読む(今の 4 製品と雛形には無い)。
- 試験: `bats tests/factory/test_duty_watch.bats`。

### 自動マージの見張りも毎日呼ぶ(`dark-sample`・旗 `features.dark_watch`・既定 off・2026-12-25)

起こし手は、製品の毎日の読みの後に 1 度、次の順で呼ぶ(印は読みの印と同じ)。旗が on の字でなければ何も呼ばぬ。

| 呼び | すること |
|------|----------|
| `dark-sample product <id>` | 終了 3=登録簿の仕組みの製品でない(公開の道の repo など)。以下を呼ばぬ |
| `dark-sample watch <id>` | 依存の自動マージの後の main の `ci`・`security`。マージから 24 時間の内の物と、**判じの済んでおらぬ古い物**(古い物はマージから 24 時間の内の commit だけを見る)。赤か読めねば旗を切り、知らせる |
| `dark-sample audit <id>` | 仕組みの App がマージした PR のうち、判定の合格の記録が無い物。台帳に無い物は旗を切る。台帳に後から記した物(`adopt`)は `no-record:` の行で挙げる(旗は記した時に切れている)。持ち主がマージした PR は挙げぬ |

- 判定の記録が無い PR は URL を添えて **PR ごとに 1 度だけ**知らせる(`logs/schedule_daily/dark_told.<id>`。送れた時だけ記す。file を消せば改めて知らせる)。1 通に URL は 5 件まで、残りは件数。
- `audit` が読めなかった時(`ERROR:`・時間切れ・清いの行が無い)は、「読めなかったため確かめきれていません」と知らせる(1 日 1 度)。清いとは言わぬ。
- 残る弱点の一覧(`scripts/factory/advisory-watch <id>`): 製品の読みの後に日に 1 度呼ぶ。main の依存の監査の log の 1 行を読み、残る組(開発用・監査が赤にしない重さを含む)を家老の inbox へ 1 日 1 度知らせる。監査は打たず、GitHub は読むだけ。旗は `features.advisory_watch`(既定 off)。失敗は log に残し、読めぬ時も家老へ 1 日 1 度知らせる。依存の監査の job の一番新しい終わった走りが success でも failure でもない時(時間切れ・取り消し・skipped など)も読めぬとし、古い走りを代わりに読まない。
- 見張り(`dark-sample watch`)か残る弱点の一覧(`advisory-watch`)が、終わりまで行けず自分で知らせもしなかった時(時間切れ・異常終了・`ERROR:`・知らない終了コード)は、起こし手が製品ごとに 1 日 1 度 ntfy で知らせる(`dark_watch_failed.<id>`・`advisory_failed.<id>`。送れた時だけ記す)。
- 判じの済み(旗を切れた red、または 24 時間の窓が閉じた後に見て clean)は `.work/dark/watched` に残す(`dark-merge` の見張りも同じ file を読み書きする)。`pending` と読めぬは判じに数えぬ。file が無い・壊れた時は、古い物も見直す。
- 赤の読み: `security` の赤が監査の仕事(`dependencies (…)`)だけで、赤にする弱点が全てマージの前から在って直していない物なら、赤に数えぬ(依存の見分けの仕事がマージした head に残した行で照らす。main が赤の時だけ読む)。
- on にする前に知ること: 旗が切れると、**テストと文書だけの自動マージも止まる**(旗は 1 つ)。`audit` は自動マージの呼びが無い製品にも毎日走るので、記録の無いマージがあれば、その日に旗が切れる。

### 配線の表

| 何を | どこから | 止まる道 | 起こし直る道 |
|------|---------|---------|-------------|
| 待ち手(起こし手) | 出陣の STEP 6.6.5 → `start_schedule_daily_if_missing`(冪等) | `schedule-daily --stop`(`stop` に `stop`)・WSL の落ち・陣仕舞いでは止めぬ | `--resume` + `start_schedule_daily_if_missing`、または次の出陣 |
| 見張り | 同じ STEP の直後 → `start_schedule_guard_if_missing`(冪等) | `schedule-guard --stop`(`guard_stop`)・WSL の落ち・陣仕舞いでは止めぬ | `start_schedule_guard_if_missing` か `schedule-guard --start`、または次の出陣 |
| 出陣の時の見 | 出陣の同じ STEP の `schedule-guard --at-start`(60 秒で切る) | — | 毎出陣 |
| 見張りが待ち手を照らす | 見張りの周期(300 秒ごと・起動後 10 秒で最初) | — | — |
| 待ち手が見張りを照らす | 待ち手の周期(60 秒ごと・07:30 以後) | — | — |

- **殿が待ち手を意図して止める時**(`--stop`)は、見張りが `loop-down` を 1 通知らせる。黙って止めたい時は先に `schedule-guard --stop` で見張りを止める。止めた見張りは黙る(`guard.pid` を残さぬゆえ待ち手も騒がぬ)。
- **陣が落ちておる間**(WSL ごと落ちた・出陣せず): 待ち手も見張りも居らず、何も知らせぬ(ここは案 C でしか補えぬ)。次の出陣の `--at-start` が、最後の走りが昨日より前なら `run-gap`(走らなんだ日があった)を 1 通だけ知らせる。読み手は GitHub の最新を読むゆえ、日々の穴は読み手の追い走りで埋まる。
- 見張りは `schedule-watch` の判じ・登録簿(`config/projects.yaml`)に触れぬ。

### 確かめ(2026-12-06)

- 試験: `bats tests/factory/schedule_guard.bats`(偽の時計・偽の ntfy)。印あり緑で黙る・印が無い・走りが落ちた(2 と 3)・待ち手が居ない(pid が古い・`stop`)・heartbeat が古い・同じ欠けは 1 日 1 通で翌日また・送れぬ時の `ALERT` と再送の間・出陣の見・待ち手が見張りの死を 1 通で知らせる・秘匿値が書かれぬ・不正な設定。SKIP 0。
- 実で止めて確かめた: 待ち手を `schedule-daily --stop` で止める(kill は使わず)→ 見張り(偽の ntfy に差した試しの 1 本・点検の間隔 5 秒)が止めの 4 秒後(14:00:29 → 14:00:33)に `loop-down` を出し、同じ欠けは追って 12 秒待っても 1 通のまま → `--resume` と起こし直しで `ALERT` が消えた。実の ntfy は殿へ送っておらぬ。確かめの後、待ち手 1 本・見張り 1 本が生きておることを ps で示した(報告に貼る)。
