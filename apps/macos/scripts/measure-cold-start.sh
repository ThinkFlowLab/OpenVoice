#!/usr/bin/env bash
# Cold-start measurement for #245: quit, launch, time host and speech-model
# readiness, and one dictation through the host, with memory sampled idle and
# after the dictation. Uses /v1/dictate directly (the host's HTTP endpoint),
# not the real microphone and OS paste: that still needs a signed, permitted
# build and is #245's remaining gap (see docs/verification/cold-start-baseline.md).
#   ./scripts/measure-cold-start.sh <path-to-OpenVoice.app> <label> [runs]
# Appends one JSON line per run to cold-start-<label>.jsonl in the cwd.
set -euo pipefail

APP="$1"
LABEL="$2"
RUNS="${3:-5}"
OUT="cold-start-$LABEL.jsonl"
FIXTURE="${OPENVOICE_FIXTURE:-/tmp/openvoice-cold-start-fixture.wav}"
HOST_PORT=8765
ASR_PORT=8100
LOGDIR="$HOME/Library/Logs/OpenVoice"
# A launched process's command line may show its path without the "/private"
# that the kernel (and this script, given an absolute path) uses for /tmp
# (apps/macos/README.md, "An app run from /private/tmp..."). Matching on the
# path with "/private" stripped is a substring of either form.
APP_NOPRIV="${APP#/private}"
PYTHON_MARK="$APP_NOPRIV/Contents/Resources/host/python/bin/python3"
APP_MARK="$APP_NOPRIV/Contents/MacOS/OpenVoice"

now_ms() { python3 -c 'import time; print(int(time.time()*1000))'; }

if [ ! -f "$FIXTURE" ]; then
    echo "==> generating fixture: $FIXTURE"
    say -o "$FIXTURE" --data-format=LEI16@16000 "The quick brown fox jumps over the lazy dog."
fi

quit_everything() {
    osascript -e 'tell application id "dev.openvoice.app" to quit' >/dev/null 2>&1 || true
    for _ in $(seq 1 20); do
        pgrep -f "$APP_MARK" >/dev/null 2>&1 || break
        sleep 0.5
    done
    pkill -9 -f "$APP_MARK" >/dev/null 2>&1 || true
    pkill -9 -f "$PYTHON_MARK" >/dev/null 2>&1 || true
    for _ in $(seq 1 20); do
        pgrep -f "$APP_MARK" >/dev/null 2>&1 || pgrep -f "$PYTHON_MARK" >/dev/null 2>&1 || break
        sleep 0.5
    done
}

wait_for() {  # wait_for <url>, echoes ms elapsed since $1 (epoch ms) on success
    local url="$1" start="$2" t
    for _ in $(seq 1 600); do  # up to 60s
        if curl -fsS -m 1 -o /dev/null "$url" 2>/dev/null; then
            t=$(now_ms)
            echo $(( t - start ))
            return 0
        fi
        sleep 0.1
    done
    echo "-1"
}

role_rss() {  # sum RSS (KB), deduplicated by pid, of processes whose command
              # line contains any of the given substrings (one per argument)
    local pattern total=0 pid rss seen=" "
    for pattern in "$@"; do
        while read -r pid rss; do
            [ -n "$pid" ] || continue
            case "$seen" in *" $pid "*) continue ;; esac
            seen="$seen$pid "
            total=$(( total + rss ))
        done < <(ps -eo pid=,rss=,command= | awk -v p="$pattern" 'index($0,p){print $1, $2}')
    done
    echo "$total"
}

echo "==> measuring $RUNS cold launches of $APP as \"$LABEL\""
for i in $(seq 1 "$RUNS"); do
    echo "-- run $i/$RUNS --"
    quit_everything
    rm -f "$LOGDIR"/host.log "$LOGDIR"/asr.log "$LOGDIR"/asrFast.log
    T0=$(now_ms)
    open -n "$APP"

    HOST_MS=$(wait_for "http://127.0.0.1:$HOST_PORT/v1/capabilities" "$T0")
    ASR_MS=$(wait_for "http://127.0.0.1:$ASR_PORT/v1/models" "$T0")

    APP_RSS_IDLE=$(role_rss "$APP_MARK")
    HOST_RSS_IDLE=$(role_rss "host.sessions")
    ASR_RSS_IDLE=$(role_rss "mlx_asr.py" "vllm.entrypoints")

    DICTATE_START=$(now_ms)
    RESPONSE=$(curl -fsS -m 30 -w '\n%{http_code}' -X POST "http://127.0.0.1:$HOST_PORT/v1/dictate" \
        -F "audio=@${FIXTURE};type=audio/wav" 2>&1) || RESPONSE="ERROR: $RESPONSE"
    DICTATE_END=$(now_ms)
    DICTATE_MS=$(( DICTATE_END - DICTATE_START ))
    TOTAL_MS=$(( DICTATE_END - T0 ))

    APP_RSS_POST=$(role_rss "$APP_MARK")
    HOST_RSS_POST=$(role_rss "host.sessions")
    ASR_RSS_POST=$(role_rss "mlx_asr.py" "vllm.entrypoints")

    echo "   host ${HOST_MS}ms  asr ${ASR_MS}ms  dictate ${DICTATE_MS}ms  total ${TOTAL_MS}ms"
    python3 - "$OUT" "$LABEL" "$i" "$HOST_MS" "$ASR_MS" "$DICTATE_MS" "$TOTAL_MS" \
        "$APP_RSS_IDLE" "$HOST_RSS_IDLE" "$ASR_RSS_IDLE" \
        "$APP_RSS_POST" "$HOST_RSS_POST" "$ASR_RSS_POST" <<'PYEOF'
import json, sys
(_, out, label, run, host_ms, asr_ms, dictate_ms, total_ms,
 app_idle, host_idle, asr_idle, app_post, host_post, asr_post) = sys.argv
row = {
    "label": label, "run": int(run),
    "stage_ms": {"host_ready": int(host_ms), "asr_ready": int(asr_ms),
                 "dictate": int(dictate_ms), "total_to_first_dictation": int(total_ms)},
    "memory_kb": {
        "idle": {"app": int(app_idle), "host": int(host_idle), "asr": int(asr_idle)},
        "post_dictation": {"app": int(app_post), "host": int(host_post), "asr": int(asr_post)},
    },
}
with open(out, "a") as f:
    f.write(json.dumps(row) + "\n")
PYEOF
done

quit_everything
echo "==> wrote $OUT"
python3 - "$OUT" <<'PYEOF'
import json, statistics, sys
rows = [json.loads(l) for l in open(sys.argv[1])]
totals = [r["stage_ms"]["total_to_first_dictation"] for r in rows if r["stage_ms"]["total_to_first_dictation"] > 0]
if totals:
    print(f"total_to_first_dictation: n={len(totals)} min={min(totals)} median={statistics.median(totals):.0f} max={max(totals)}")
PYEOF
