#!/usr/bin/env bash
# night_stop.sh — stop handing out work before the night disk repack (cmd_541, factory289, S-126).
#
# Nothing here is a lock that somebody has to remove: every call judges again from the flag, the clock,
# tonight's verdict and the night tool's own log. A tool that does not run, a PC that sleeps or a broken
# record all end at 05:15 at the latest. Whenever something cannot be read, work is handed out.
#
# Source this file, then call. <root> is the repository root, <now> is epoch seconds (the caller passes
# `date +%s`; tests pass a fixed one). Local time (TZ) is the Windows time the tool writes.
#
# Flag: features.night_stop in config/settings.yaml — off (default, no field) | observe | on.
#   off     nothing is judged, recorded or stopped
#   observe judged and recorded ("would have stopped"), nothing is stopped or held, no notice lines
#   on      work is stopped
#
# Functions (rc 0 unless said otherwise; none of them fails because a file is missing):
#   ns_mode <root>                       prints off | observe | on
#   ns_judge <root> <now>                judges tonight once (first call after 0:00, before 05:15) and prints
#                                        need | noneed | unknown, or nothing (no record). unknown is judged
#                                        once more by the first call 60s or later, then it stands.
#   ns_hold_state <root> <now>           prints pre (a need night, 0:00-1:59) | stop (2:00-05:14, not released)
#                                        | nothing. Judges first. Ignores on/observe.
#   ns_active <root> <now>               rc 0 = the flag is on and the state is stop (watchers: keep quiet)
#   ns_no_stop <root> <now>              for lib/night_quiet.sh, whatever the flag says. prints all (tonight the
#                                        tool certainly stops nothing) | ubuntu (nothing for the Ubuntu disk; the
#                                        Docker disk alone could still stop WSL) | nothing. Nothing too when
#                                        tonight's verdict is need, unknown or broken, or the tool or its records
#                                        cannot be read. Judged from the tool's own records, not from the estimate.
#   ns_gate <root> <now> <to> <task_id> [est_minutes] [urgent]
#                                        for dispatch.sh, before anything is written.
#                                        rc 0 = hand it out. rc 4 = stop (reason on stderr, recorded).
#                                        Block ONLY on 4:  rc=0; ns_gate ... || rc=$?; [ "$rc" -ne 4 ] || exit 4
#   ns_msg_gate <root> <now> <to> <from> <type> <content> [urgent] [extra args of inbox_write.sh ...]
#                                        for inbox_write.sh, before the inbox is written. Only karo -> ashigaruN
#                                        or gunshi, only in state stop; every type. rc 0 = write it.
#                                        rc 4 = do not write; block ONLY on 4. The message is held (delivered
#                                        later), except clear_command and model_switch: those are refused and
#                                        never delivered, since a later one could wipe a seat at other work.
#                                        urgent is kind:reason or "". The extra args (--task_id=..) are kept
#                                        with a held message. dispatch.sh that was given --urgent must pass the
#                                        same value on. inbox_write.sh exits 5 for this (4 is its unread gate).
#   ns_urgent_check <root> <kind:reason> rc 0 = a valid way through. kind: data-loss secret money fleet-stop
#                                        main-red lord. lord: the reason names a message id the owner sent
#                                        (queue/inbox) or a cmd id (queue/shogun_to_karo.yaml).
#   ns_reason_add <root> <now> <text>    keeps the output of `wsl_state.sh --check` (call every 10 minutes);
#                                        written only in state stop from 03:00 to 04:59.
#   ns_count <root> <now>                counts finished nights (today's from 06:00), each once. Prints, with
#                                        the flag on, what to tell the owner:
#                                          notquiet <n> <date> <most common reason>   at 3, then every 7 more
#                                          norun <n> <date>                           at 3, once
#   ns_release_claim <root> <now>        prints one summary for karo about nights that are over and stopped
#                                        something; each night once. rc 1 = nothing to tell.
#   ns_held_deliver <root> <now> <cmd..> calls <cmd..> <to> <content> <type> <from> (the order of
#                                        inbox_write.sh, then the kept extra args) for every held message, once. A failed call is
#                                        tried again next time. Does nothing in state stop.
#
# Records: <root>/logs/night_stop/ (NS_DIR)
#   <date>/verdict     need|noneed|unknown TAB judged-epoch TAB tries TAB why
#   <date>/released    epoch TAB the RESULT line that ended the night early
#   <date>/blocked.tsv epoch TAB to TAB task_id TAB 2:00|estimate
#   <date>/held.tsv    epoch TAB to TAB from TAB type TAB content in base64 [TAB extra args in base64]
#   <date>/delivered   line numbers of held.tsv already delivered
#   <date>/refused.tsv epoch TAB to TAB type (the summary says: send these again)
#   <date>/urgent.tsv  epoch TAB to TAB task_id-or-type TAB kind:reason
#   <date>/would.tsv   observe only: epoch TAB to TAB task_id-or-type TAB why
#   <date>/reasons.tsv epoch TAB one reason of wsl_state.sh
#   <date>/counted, <date>/reported/   done marks of ns_count and ns_release_claim
#   count-on, count-observe            "<not quiet nights> <nights without a run>"
#
# Read from (override for tests): NS_TOOL (the installed compact-wsl.ps1; its folder holds last-stop.txt,
# last-wsl.txt, gain-wsl.txt, root-wsl.txt, grow-fails.txt), NS_STATE_FILE, NS_DISK, NS_COMPACT_LOG, NS_DIR.
#
# lib/night_quiet.sh is not used: when in doubt it holds prompts, this file hands work out.

NS_FROM="02:00"          # first stopped minute
NS_TO="05:15"            # first minute that is never stopped (the tool stops nothing after 05:00)
NS_PRE_STRICT="01:00"    # from here a task without est_minutes waits
NS_REASON_FROM="03:00"
NS_REASON_TO="05:00"
NS_COUNT_FROM="06:00"
NS_MAX_SEC=21600         # a verdict older than this stops nothing
NS_RETRY_SEC=60          # an unknown verdict waits this long: many watchers call in the same second
NS_IO_SEC=4              # longest wait for the Windows side; below the 5s lock wait, well above the usual 0.2s
NS_SELF="${BASH_SOURCE[0]}"; [[ "$NS_SELF" == /* ]] || NS_SELF="$PWD/$NS_SELF"   # _ns_capped reads it again
NS_URGENT_KINDS="data-loss secret money fleet-stop main-red lord"
NS_TYPED="a person typed recently"   # the reason of wsl_state.sh that means the owner was up

ns_mode() {
    local f="$1/config/settings.yaml" v=""
    if [ -f "$f" ]; then
        v=$(awk '
            /^features:/ { inf = 1; next }
            inf && /^[^ #\t]/ { inf = 0 }
            inf && /^[ \t]+night_stop:/ {
                s = $0; sub(/^[ \t]+night_stop:[ \t]*/, "", s); sub(/[ \t]*(#.*)?\r?$/, "", s); gsub(/["\047]/, "", s); print s; exit
            }
        ' "$f" 2>/dev/null) || v=""
    fi
    case "$v" in
        on|true) echo on ;;
        observe) echo observe ;;
        *) echo off ;;
    esac
}

_ns_base() { echo "${NS_DIR:-$1/logs/night_stop}"; }
_ns_date() { # <epoch> <format>
    [[ "${1:-}" =~ ^[0-9]+$ ]] || return 1
    date -d "@$1" "+$2" 2>/dev/null
}
_ns_mtime() { stat -c %Y "$1" 2>/dev/null; }
# _ns_capped <function> [args] — its output; rc 124 when it has not ended within NS_IO_SEC (the Windows side
# hangs). It runs in a shell of its own (exec): a forked one keeps bash's copies of the caller's pipes, and the
# caller's reader would wait all the same. read -t ends the wait even when the stuck process cannot be killed;
# timeout clears it when it can. The lock (fd 9) is not handed on.
_ns_capped() {
    local out="" rc=0
    IFS= read -r -d '' -t "$NS_IO_SEC" out < <(exec timeout -k 1 "$((NS_IO_SEC + 1))" \
        bash -c '. "$0" && "$@"' "$NS_SELF" "$@" < /dev/null 2>/dev/null 9>&-) || rc=$?
    [ "$rc" -le 128 ] || return 124
    printf '%s' "$out"
}
_ns_clean() { printf '%s' "$1" | tr '\t\n\r' '   '; }
# first line without BOM and CR
_ns_line() { head -n 1 -- "$1" 2>/dev/null | LC_ALL=C sed 's/^\xef\xbb\xbf//; s/\r$//'; }
_ns_number() { # <file> — its digits, or nothing
    local v
    [ -f "$1" ] || return 0
    v=$(_ns_line "$1")
    [[ "$v" =~ ^[0-9]{1,15}$ ]] && echo "$((10#$v))"
    return 0
}
_ns_const() { # <tool> <name> — the whole number it is set to, or nothing
    LC_ALL=C sed -n "s/^\\\$$2[[:space:]]*=[[:space:]]*\([0-9]\{1,6\}\)[[:space:]]*\(#.*\)\{0,1\}\r\{0,1\}\$/\1/p" "$1" 2>/dev/null | head -n 1
}

# The judgments below are shared by the verdict (_ns_look) and by ns_no_stop: what the night tool's own records
# say (compact-wsl.ps1: Get-Decision and the "stopped recently" gate). Days are counted to 3:00, when the tool is
# started every night.
# an installed tool that writes no RESULT line could never release the night
_ns_tool_current() { # <tool>
    [ -f "$1" ] && [ -r "$1" ] && { grep -Eq '^\$GrowGB[[:space:]]*=' "$1" && grep -q 'RESULT ' "$1"; } 2>/dev/null
}
_ns_t3() { # <now> — 3:00 of that day
    local day
    day=$(_ns_date "$1" %F) && date -d "$day 03:00" +%s 2>/dev/null
}
# <file> <t3> <seconds> — rc 0 = the file was written less than that before t3
_ns_younger() {
    local m
    m=$(_ns_mtime "$1") && [ -n "$m" ] && [ $(($2 - m)) -lt "$3" ]
}
# / was left small: grow (the tool grows it) | stopped (given up) | nothing
_ns_small_root() { # <dir> <RootMinGB> <GrowTries>
    local root fails
    root=$(_ns_number "$1/root-wsl.txt")
    [ -n "$root" ] && [ "$root" -lt "$2" ] || return 0
    fails=$(_ns_number "$1/grow-fails.txt")
    if [ "${fails:-0}" -ge "$3" ]; then echo stopped; else echo grow; fi
}
# the last compaction gave back too little for an estimate to be trusted yet
_ns_small_last() { # <dir> <t3> <SmallGainGB> <SmallRetryDays>
    local text
    text=$(_ns_line "$1/gain-wsl.txt")
    [[ "$text" =~ ^-?[0-9]{1,15}$ ]] && _ns_younger "$1/last-wsl.txt" "$2" $(($4 * 86400)) &&
        awk -v b="$text" -v s="$3" 'BEGIN { exit !(sprintf("%.1f", b / 1073741824) + 0 < s) }'
}
_ns_no_stop_read() { # <now> — the words of ns_no_stop
    local tool dir stop small retry rootmin tries t3 root m
    tool="${NS_TOOL:-/mnt/c/Program Files/WslCompact/compact-wsl.ps1}"
    dir="${tool%/*}"
    _ns_tool_current "$tool" || return 0
    stop=$(_ns_const "$tool" StopEveryDays); small=$(_ns_const "$tool" SmallGainGB)
    retry=$(_ns_const "$tool" SmallRetryDays); rootmin=$(_ns_const "$tool" RootMinGB); tries=$(_ns_const "$tool" GrowTries)
    for m in "$stop" "$small" "$retry" "$rootmin" "$tries"; do [ -n "$m" ] || return 0; done
    t3=$(_ns_t3 "$1") || return 0
    root=$(_ns_small_root "$dir" "$rootmin" "$tries")
    # a / to be grown back is not held back by a recent stop
    [ "$root" != grow ] || return 0
    if _ns_younger "$dir/last-stop.txt" "$t3" $((stop * 86400)); then echo all; return 0; fi
    if [ "$root" = stopped ] || _ns_younger "$dir/last-wsl.txt" "$t3" 86400 ||
        _ns_small_last "$dir" "$t3" "$small" "$retry"; then
        echo ubuntu
    fi
}

# _ns_look <now> — "<verdict> TAB <why>" from what the night tool itself reads
_ns_look() {
    local now="$1" tool dir state disk t3
    local min stop small retry usedmax rootmin tries root m text size gain ok
    tool="${NS_TOOL:-/mnt/c/Program Files/WslCompact/compact-wsl.ps1}"
    dir="${tool%/*}"
    state="${NS_STATE_FILE:-/mnt/c/WSL/wsl-state.txt}"
    disk="${NS_DISK:-/mnt/c/WSL/Ubuntu/ext4.vhdx}"
    [ -f "$tool" ] && [ -r "$tool" ] || { printf 'unknown\ttool-missing\n'; return 0; }
    _ns_tool_current "$tool" || { printf 'unknown\ttool-old\n'; return 0; }
    min=$(_ns_const "$tool" MinReclaimGB); stop=$(_ns_const "$tool" StopEveryDays)
    small=$(_ns_const "$tool" SmallGainGB); retry=$(_ns_const "$tool" SmallRetryDays)
    usedmax=$(_ns_const "$tool" UsedMaxDays); rootmin=$(_ns_const "$tool" RootMinGB); tries=$(_ns_const "$tool" GrowTries)
    for m in "$min" "$stop" "$small" "$retry" "$usedmax" "$rootmin" "$tries"; do
        [ -n "$m" ] || { printf 'unknown\tno-constant\n'; return 0; }
    done

    # a / that was not grown back comes before every other judgment, as in the tool
    root=$(_ns_small_root "$dir" "$rootmin" "$tries")
    case "$root" in
        stopped) printf 'noneed\tgrow-stopped\n'; return 0 ;;
        grow) printf 'need\tgrow-back\n'; return 0 ;;
    esac

    t3=$(_ns_t3 "$now") || { printf 'unknown\tclock\n'; return 0; }
    if _ns_younger "$dir/last-wsl.txt" "$t3" 86400; then printf 'noneed\tcooldown\n'; return 0; fi
    if _ns_younger "$dir/last-stop.txt" "$t3" $((stop * 86400)); then printf 'noneed\ttoo-soon\n'; return 0; fi

    [ -e "$state" ] || { printf 'noneed\tno-estimate\n'; return 0; }
    m=$(_ns_mtime "$state") || { printf 'unknown\tstate-unreadable\n'; return 0; }
    if [ $((now - m)) -gt $((usedmax * 86400)) ]; then printf 'noneed\tno-estimate\n'; return 0; fi
    text=$(head -c 65 -- "$state" 2>/dev/null | tr -d '\r\n')
    # empty or cut off: the writer may be in the middle of it
    [[ ${#text} -le 64 && "$text" =~ ^([0-9]{1,15})\ ([0-9]{1,12})\ ([0-9]{1,12})(\ ([0-9]{1,4})\ ([0-9]{1,15}))?$ ]] \
        || { printf 'unknown\tstate-unreadable\n'; return 0; }
    if [ -z "${BASH_REMATCH[6]}" ] || [ "$((10#${BASH_REMATCH[1]}))" -lt 1073741824 ]; then
        printf 'noneed\tno-estimate\n'; return 0
    fi
    local after="${BASH_REMATCH[6]}"
    size=$(stat -c %s "$disk" 2>/dev/null) || { printf 'unknown\tdisk-unreadable\n'; return 0; }
    read -r gain ok < <(awk -v s="$size" -v a="$after" -v m="$min" 'BEGIN {
        size = sprintf("%.1f", s / 1073741824) + 0
        g = sprintf("%.1f", size - a / 1073741824)
        print g, (g + 0 >= m ? 1 : 0) }')
    [ "${ok:-0}" = 1 ] || { printf 'noneed\tbelow-line %s\n' "${gain:-?}"; return 0; }

    if _ns_small_last "$dir" "$t3" "$small" "$retry"; then printf 'noneed\tsmall-last\n'; return 0; fi
    printf 'need\testimate %s\n' "$gain"
}

# sets NS_V NS_J NS_T from <night dir>/verdict. rc 1 = no file, rc 2 = broken
_ns_verdict() {
    local v="" j="" t="" why=""
    NS_V="" NS_J="" NS_T=""
    [ -e "$1/verdict" ] || return 1
    IFS=$'\t' read -r v j t why 2>/dev/null < "$1/verdict" || true
    [[ "$v" =~ ^(need|noneed|unknown)$ && "$j" =~ ^[0-9]{1,12}$ && "$t" =~ ^[0-9]$ ]] || return 2
    NS_V="$v" NS_J="$j" NS_T="$t"
}

# <now> — nothing to judge again (yet)
_ns_settled() {
    [ "$NS_V" = need ] || [ "$NS_V" = noneed ] || [ "${NS_T:-0}" -ge 2 ] || [ $(($1 - NS_J)) -lt "$NS_RETRY_SEC" ]
}

ns_judge() {
    local root="$1" now="$2" day hm d rc=0
    [ "$(ns_mode "$root")" != off ] || return 0
    day=$(_ns_date "$now" %F) && hm=$(_ns_date "$now" %H:%M) || return 0
    d="$(_ns_base "$root")/$day"
    _ns_verdict "$d" || rc=$?
    [ "$rc" -ne 2 ] || return 0
    if ! { [ "$rc" -eq 0 ] && _ns_settled "$now"; } && [[ "$hm" < "$NS_TO" ]]; then
        mkdir -p "$d" 2>/dev/null || return 0
        (
            flock -w 5 9 || exit 0
            rc=0; _ns_verdict "$d" || rc=$?
            [ "$rc" -ne 2 ] || exit 0
            if [ "$rc" -eq 0 ] && _ns_settled "$now"; then exit 0; fi
            got=$(_ns_capped _ns_look "$now") || got=$'unknown\ttimeout'
            IFS=$'\t' read -r v why <<< "$got"
            [ -n "${v:-}" ] || exit 0
            printf '%s\t%s\t%s\t%s\n' "$v" "$now" "$(( ${NS_T:-0} + 1 ))" "${why:-}" > "$d/verdict.tmp" &&
                mv -f "$d/verdict.tmp" "$d/verdict"
        ) 2>/dev/null 9> "$d/.lock"
        _ns_verdict "$d" || return 0
    fi
    [ -z "$NS_V" ] || echo "$NS_V"
    return 0
}

ns_no_stop() {
    local NS_V="" NS_J="" NS_T="" day rc=0
    day=$(_ns_date "$2" %F) || return 0
    _ns_verdict "$(_ns_base "$1")/$day" || rc=$?
    case "$rc" in
        0) [ "$NS_V" = noneed ] || return 0 ;;
        1) ;;
        *) return 0 ;;
    esac
    _ns_capped _ns_no_stop_read "$2" || true
}

# the RESULT lines the night tool wrote on <date> at 2:00 or later
_ns_results() { _ns_capped _ns_results_read "$1" || true; }
_ns_results_read() {
    local log="${NS_COMPACT_LOG:-/mnt/c/WSL/compact.log}"
    [ -f "$log" ] && [ -r "$log" ] || return 0
    timeout 10 tail -n 500 -- "$log" 2>/dev/null | LC_ALL=C sed 's/^\xef\xbb\xbf//; s/\r$//' |
        LC_ALL=C grep -aE "^$1 (0[2-9]|1[0-9]|2[0-3]):[0-5][0-9]:[0-9]{2} RESULT (ok|skip|fail) reason=[a-z-]+( |\$)"
    return 0
}

ns_hold_state() {
    local root="$1" now="$2" day hm d line
    [ "$(ns_mode "$root")" != off ] || return 0
    day=$(_ns_date "$now" %F) && hm=$(_ns_date "$now" %H:%M) || return 0
    [[ "$hm" < "$NS_TO" ]] || return 0
    ns_judge "$root" "$now" > /dev/null
    d="$(_ns_base "$root")/$day"
    _ns_verdict "$d" || return 0
    [ "$NS_V" = need ] || return 0
    [ ! -e "$d/released" ] || return 0
    [ "$now" -ge "$NS_J" ] && [ $((now - NS_J)) -le "$NS_MAX_SEC" ] || return 0
    if [[ "$hm" < "$NS_FROM" ]]; then echo pre; return 0; fi
    line=$(_ns_results "$day" | tail -n 1)
    if [ -n "$line" ]; then
        printf '%s\t%s\n' "$now" "$(_ns_clean "$line")" 2>/dev/null > "$d/released"
        return 0
    fi
    echo stop
}

ns_active() {
    [ "$(ns_mode "$1")" = on ] && [ "$(ns_hold_state "$1" "$2")" = stop ]
}

# <file> <field...> — one TAB separated line, under the night's lock
_ns_row() {
    local f="$1" out="" x
    shift
    for x in "$@"; do out+="$(_ns_clean "$x")"$'\t'; done
    (
        flock -w 5 9 || exit 1
        printf '%s\n' "${out%$'\t'}" >> "$f"
    ) 2>/dev/null 9> "${f%/*}/.lock"
}

ns_urgent_check() {
    local root="$1" value="${2:-}" kind why ref ledger seen=0 f
    [[ "$value" == *:* ]] || return 1
    kind="${value%%:*}" why="${value#*:}"
    [ -n "${why//[[:space:]]/}" ] || return 1
    [[ " $NS_URGENT_KINDS " == *" $kind "* && "$kind" != *" "* && -n "$kind" ]] || return 1
    [ "$kind" = lord ] || return 0
    local refs
    refs=$(grep -oE 'msg_[A-Za-z0-9_]+|cmd_[0-9]+' <<< "$why") || return 1
    ledger="$root/queue/shogun_to_karo.yaml"
    for ref in $refs; do
        if [[ "$ref" == cmd_* ]]; then
            [ -r "$ledger" ] || continue
            seen=1
            grep -qE "^[[:space:]-]*id:[[:space:]]*[\"']?${ref}[\"']?[[:space:]]*\$" "$ledger" && return 0
        else
            for f in "$root"/queue/inbox/*.yaml; do
                [ -r "$f" ] || continue
                seen=1
                awk -v ref="$ref" '
                    function done_one() { if (id == ref && from == "lord") ok = 1; id = ""; from = "" }
                    /^- / { done_one() }
                    /^(- |  )(id|from):/ {
                        s = substr($0, 3); key = s; sub(/:.*/, "", key); sub(/^[a-z]+:[ \t]*/, "", s); gsub(/["\047 \r]/, "", s)
                        if (key == "id") id = s; else from = s
                    }
                    END { done_one(); exit !ok }
                ' "$f" && return 0
            done
        fi
    done
    # nothing could be looked at: do not keep urgent work back
    [ "$seen" -eq 0 ]
}

ns_gate() {
    local root="$1" now="$2" to="$3" task="$4" est="${5:-}" urgent="${6:-}" mode st day d two why bad=""
    mode=$(ns_mode "$root"); [ "$mode" != off ] || return 0
    st=$(ns_hold_state "$root" "$now"); [ -n "$st" ] || return 0
    day=$(_ns_date "$now" %F) || return 0
    d="$(_ns_base "$root")/$day"
    why="$NS_FROM"
    if [ "$st" = pre ]; then
        why="estimate"
        if [[ "$est" =~ ^[0-9]{1,6}$ ]]; then
            two=$(date -d "$day $NS_FROM" +%s 2>/dev/null) || return 0
            [ $((now + 10#$est * 60)) -gt "$two" ] || return 0
        else
            [[ ! "$(_ns_date "$now" %H:%M)" < "$NS_PRE_STRICT" ]] || return 0
        fi
    fi
    if [ "$mode" = observe ]; then
        _ns_row "$d/would.tsv" "$now" "$to" "$task" "$why"
        return 0
    fi
    if [ -n "$urgent" ]; then
        if ns_urgent_check "$root" "$urgent"; then
            _ns_row "$d/urgent.tsv" "$now" "$to" "$task" "$urgent"
            return 0
        fi
        bad=" --urgent は通せない(種類は ${NS_URGENT_KINDS}。形は 種類:訳。lord は殿の文の id か cmd の番号を訳に書く)。"
    fi
    _ns_row "$d/blocked.tsv" "$now" "$to" "$task" "$why"
    printf '[night_stop] 夜の詰め直しのため配らない: %s %s(%s)。%s までに解ける。手で task の status を assigned にした時は戻せ(開いた task が在ると詰め直しが走らない)。%s\n' \
        "$to" "$task" "$([ "$why" = estimate ] && echo "見込みの分数が $NS_FROM を超える" || echo "$NS_FROM を過ぎた")" "$NS_TO" "$bad" >&2
    return 4
}

ns_msg_gate() {
    local root="$1" now="$2" to="$3" from="$4" type="$5" content="$6" urgent="${7:-}" mode day d b64 extra="" bad=""
    shift "$(($# < 7 ? $# : 7))"
    [ "$from" = karo ] && [[ "$to" =~ ^(ashigaru[0-9]+|gunshi)$ ]] || return 0
    mode=$(ns_mode "$root"); [ "$mode" != off ] || return 0
    [ "$(ns_hold_state "$root" "$now")" = stop ] || return 0
    day=$(_ns_date "$now" %F) || return 0
    d="$(_ns_base "$root")/$day"
    if [ "$mode" = observe ]; then
        _ns_row "$d/would.tsv" "$now" "$to" "$type" "$NS_FROM"
        return 0
    fi
    if [ -n "$urgent" ]; then
        if ns_urgent_check "$root" "$urgent"; then
            _ns_row "$d/urgent.tsv" "$now" "$to" "$type" "$urgent"
            return 0
        fi
        bad=" --urgent は通せない(種類は ${NS_URGENT_KINDS}。形は 種類:訳)。"
    fi
    if [ "$type" = clear_command ] || [ "$type" = model_switch ]; then
        _ns_row "$d/refused.tsv" "$now" "$to" "$type"
        printf '[night_stop] 夜の詰め直しのため断った(控えない・後で届かない): %s %s。%s までに解ける。解けたら打ち直せ。手で書いた task の status を assigned にした時は戻せ(開いた task が在ると詰め直しが走らない)。%s\n' \
            "$to" "$type" "$NS_TO" "$bad" >&2
        return 4
    fi
    b64=$(printf '%s' "$content" | base64 -w0) || return 0
    [ $# -eq 0 ] || extra=$(printf '%s\n' "$@" | base64 -w0) || return 0
    # a message that cannot be kept must not be lost: send it
    _ns_row "$d/held.tsv" "$now" "$to" "$from" "$type" "$b64" ${extra:+"$extra"} || return 0
    printf '[night_stop] 夜の詰め直しのため控えた(解けた時に届ける): %s %s。送り直さなくてよい。手で書いた task の status を assigned にした時は戻せ(開いた task が在ると詰め直しが走らない)。%s\n' "$to" "$type" "$bad" >&2
    return 4
}

ns_reason_add() {
    local root="$1" now="$2" text="$3" hm day d line
    [ "$(ns_mode "$root")" != off ] || return 0
    hm=$(_ns_date "$now" %H:%M) && day=$(_ns_date "$now" %F) || return 0
    [[ ! "$hm" < "$NS_REASON_FROM" && "$hm" < "$NS_REASON_TO" ]] || return 0
    [ "$(ns_hold_state "$root" "$now")" = stop ] || return 0
    d="$(_ns_base "$root")/$day"
    while IFS= read -r line; do
        line="${line#not quiet: }"
        [ -n "$line" ] && [ "$line" != quiet ] || continue
        _ns_row "$d/reasons.tsv" "$now" "$line"
    done <<< "$text"
    return 0
}

# the most common reason of a night; the owner being up wins a tie
_ns_top_reason() {
    [ -r "$1/reasons.tsv" ] || return 0
    awk -F'\t' -v typed="$NS_TYPED" '
        { n[$2]++ }
        END {
            for (r in n) if (n[r] > max || (n[r] == max && r < top)) { max = n[r]; top = r }
            if (max && n[typed] == max) top = typed
            print top
        }' "$1/reasons.tsv"
}

ns_count() {
    local root="$1" now="$2" mode base day hm
    mode=$(ns_mode "$root"); [ "$mode" != off ] || return 0
    day=$(_ns_date "$now" %F) && hm=$(_ns_date "$now" %H:%M) || return 0
    base=$(_ns_base "$root")
    [ -d "$base" ] || return 0
    (
        flock -w 5 9 || exit 0
        cf="$base/count-$mode"
        for d in "$base"/????-??-??; do
            [ -d "$d" ] && [ ! -e "$d/counted" ] || continue
            dd="${d##*/}"
            [[ "$dd" < "$day" || ( "$dd" == "$day" && ! "$hm" < "$NS_COUNT_FROM" ) ]] || continue
            nq=0 nr=0
            [ ! -r "$cf" ] || read -r nq nr < "$cf" || true
            [[ "$nq" =~ ^[0-9]+$ ]] || nq=0
            [[ "$nr" =~ ^[0-9]+$ ]] || nr=0
            lines=$(_ns_results "$dd")
            tell=""
            if grep -q ' RESULT ok ' <<< "$lines"; then
                nq=0 nr=0
            elif _ns_verdict "$d" && [ "$NS_V" = need ]; then
                if [ -z "$lines" ]; then
                    nr=$((nr + 1))
                    [ "$nr" -ne 3 ] || tell="norun $nr $dd"
                else
                    nr=0
                    reason=$(tail -n 1 <<< "$lines"); reason="${reason#* reason=}"; reason="${reason%% *}"
                    top=$(_ns_top_reason "$d")
                    if [[ "$reason" == not-quiet || "$reason" == too-late ]] && [ "$top" != "$NS_TYPED" ]; then
                        nq=$((nq + 1))
                        if [ "$nq" -ge 3 ] && [ $(((nq - 3) % 7)) -eq 0 ]; then tell="notquiet $nq $dd ${top:-unknown}"; fi
                    fi
                fi
            fi
            printf '%s %s\n' "$nq" "$nr" > "$cf" && : > "$d/counted" || continue
            if [ -n "$tell" ] && [ "$mode" = on ]; then echo "$tell"; fi
        done
    ) 2>/dev/null 9> "$base/count.lock"
    return 0
}

ns_release_claim() {
    local root="$1" now="$2" base day d dd st told=1
    base=$(_ns_base "$root")
    [ -d "$base" ] || return 1
    day=$(_ns_date "$now" %F) || return 1
    st=""
    [ "$(ns_mode "$root")" != on ] || st=$(ns_hold_state "$root" "$now")
    for d in "$base"/????-??-??; do
        [ -d "$d" ] && [ ! -e "$d/reported" ] || continue
        [ -s "$d/blocked.tsv" ] || [ -s "$d/held.tsv" ] || [ -s "$d/refused.tsv" ] || [ -s "$d/urgent.tsv" ] || continue
        dd="${d##*/}"
        if [ "$dd" = "$day" ] && [ -n "$st" ]; then continue; fi
        mkdir "$d/reported" 2>/dev/null || continue
        told=0
        printf '夜の配り止め(%s)を解いた。' "$dd"
        if [ -s "$d/blocked.tsv" ]; then
            printf '止めた配り(配り直せ): %s。' "$(awk -F'\t' '{ k = $2 " " $3; if (!seen[k]++) out = out (out ? ", " : "") k } END { print out }' "$d/blocked.tsv")"
        fi
        if [ -s "$d/held.tsv" ]; then
            printf '控えた便り %s 件(宛て先へ順に届ける)。' "$(wc -l < "$d/held.tsv")"
        fi
        if [ -s "$d/refused.tsv" ]; then
            printf '断った便り(打ち直せ): %s。' "$(awk -F'\t' '{ k = $2 " " $3; if (!seen[k]++) out = out (out ? ", " : "") k } END { print out }' "$d/refused.tsv")"
        fi
        if [ -s "$d/urgent.tsv" ]; then
            # one urgent hand-out passes both doors: name it once
            printf '急ぎで通した物: %s。' "$(awk -F'\t' '{ if (!seen[$2 FS $4]++) out = out (out ? ", " : "") $2 " " $3 " (" $4 ")" } END { print out }' "$d/urgent.tsv")"
        fi
        printf '\n'
    done
    return "$told"
}

ns_held_deliver() {
    local root="$1" now="$2" base
    shift 2
    [ $# -gt 0 ] || return 0
    base=$(_ns_base "$root")
    [ -d "$base" ] || return 0
    ! ns_active "$root" "$now" || return 0
    (
        flock -n 9 || exit 0
        for d in "$base"/????-??-??; do
            [ -s "$d/held.tsv" ] || continue
            n=0
            while IFS=$'\t' read -r -u 8 _ to from type b64 extra; do
                n=$((n + 1))
                grep -qx "$n" "$d/delivered" 2>/dev/null && continue
                content=$(printf '%s' "$b64" | base64 -d 2>/dev/null) || continue
                args=()
                [ -z "${extra:-}" ] || mapfile -t args < <(printf '%s' "$extra" | base64 -d 2>/dev/null)
                if "$@" "$to" "$content" "$type" "$from" ${args[@]+"${args[@]}"} < /dev/null 8<&- 9>&-; then echo "$n" >> "$d/delivered"; fi
            done 8< "$d/held.tsv"
        done
    ) 2>/dev/null 9> "$base/deliver.lock"
    return 0
}
