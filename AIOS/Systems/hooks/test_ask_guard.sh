#!/bin/sh
# Self-test for ask-guard.py (Stop hook, ask-protocol.md). Builds transcript
# fixtures in a temp dir, pipes a Stop payload in, and checks block vs. pass.
set -u
SRC=$(CDPATH= cd "$(dirname "$0")" && pwd)
HOOK="$SRC/ask-guard.py"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
export ASK_GUARD_LOG="$TMP/ask-guard.log"
export ASK_GUARD_STOP_LOG="$TMP/stop-point.log"
export ASK_GUARD_AWAY_GLOB="$TMP/no-away-*.lock"  # never the machine's real lock
unset AIOS_HEADLESS_PERMISSIONS
export CLAUDE_CODE_ENTRYPOINT=cli  # an interactive session; `claude -p` sets sdk-cli
FAILS=0

# Fixture lines in the real transcript shape: one content block per line.
python3 -I - "$TMP" <<'PY'
import json, os, sys
d = sys.argv[1]
U = lambda t: {"type": "user", "message": {"role": "user", "content": t}}
A = lambda t: {"type": "assistant", "message": {"content": [{"type": "text", "text": t}]}}
T = lambda n, i: {"type": "assistant", "message": {"content": [{"type": "tool_use", "id": i, "name": n, "input": {}}]}}
TB = lambda n, i: {"type": "assistant", "message": {"content": [{"type": "tool_use", "id": i, "name": n, "input": {"run_in_background": True}}]}}
R = lambda i, t: {"type": "user", "message": {"role": "user", "content": [{"type": "tool_result", "tool_use_id": i, "content": t}]}}
cases = {
    "prose_question": [U("queue it"), T("Bash", "b1"), R("b1", "ok"), A("PR #42 is green.\nWant me to queue #42 now?")],
    "say_x": [U("go"), A('Plan ready.\nSay "go" to continue.')],
    "dialog_then_done": [U("next?"), T("AskUserQuestion", "q1"), R("q1", "Approve"), A("Recorded: approve as written. Starting Task 1.")],
    "dialog_then_prose": [U("next?"), T("AskUserQuestion", "q1"), R("q1", "Approve"), A("Done.\nShould I also merge it?")],
    "text_before_tool": [U("go"), A("Checking now?"), T("Bash", "b1"), R("b1", "ok")],
    "code_fence": [U("show"), A("Run this:\n```\nread -p 'continue?'\n```\nThat is the command.")],
    "quote_heading": [U("why"), A("## Why did it stop?\n> Want me to retry?\nIt stopped at the queue.")],
    "no_question": [U("status"), A("Done. PR #42 opened.")],
    "old_turn_question": [U("a"), A("Want me to do X?"), U("no, do Y"), T("Bash", "b1"), R("b1", "ok")],
    "reported_speech": [U("check"), A('I did not read the notes, so I do not know whether they say "ready".')],
    "stays_your_call": [U("status"), A("PR #42 is green.\nMerging #42 stays your call.")],
    "past_your_call": [U("status"), A("A1 was dropped, per your call.")],
    "dont_want_me_to": [U("status"), A("You said you don't want me to merge it, so #42 stays open.")],
    "stop_point": [U("status"), T("Bash", "b1"), R("b1", "ok"), A("All green.\n**Decisions for you**\n1. Merge #42 once green.")],
    "stop_point_bg": [U("status"), TB("Bash", "b2"), R("b2", "started"), A("Watcher armed.\n**Decisions for you**\n1. Merge #42 once green.")],
    "stop_point_quoted": [U("status"), A("> Decisions for you\nDone.")],
    "race": [U("go"), T("Bash", "b1"), R("b1", "ok")],  # live: the final text is not flushed yet at Stop
}
for name, events in cases.items():
    with open(os.path.join(d, name + ".jsonl"), "w") as f:
        for e in events:
            f.write(json.dumps(e) + "\n")
with open(os.path.join(d, "big.jsonl"), "w") as f:
    filler = json.dumps({"type": "api-request-blob", "message": {"content": [{"type": "text", "text": "x" * 4000}]}}) + "\n"
    for _ in range(3000):  # about 12 MB: past the 4 MB tail read, small enough for tmpfs
        f.write(filler)
    for e in cases["prose_question"]:
        f.write(json.dumps(e) + "\n")
PY

run() {  # run <fixture> [stop_hook_active]
  printf '{"session_id":"%s","transcript_path":"%s","stop_hook_active":%s}' "${3:-$1}" "$TMP/$1.jsonl" "${2:-false}" \
    | python3 -I "$HOOK"
}
expect_block() {
  out=$(run "$@")
  case "$out" in *'"decision": "block"'*) echo "ok   block: $1" ;; *) echo "FAIL block: $1 (got: ${out:-nothing})"; FAILS=$((FAILS + 1)) ;; esac
}
expect_pass() {
  out=$(run "$@"); rc=$?
  if [ -z "$out" ] && [ "$rc" -eq 0 ]; then echo "ok   pass:  $1"; else echo "FAIL pass:  $1 (rc=$rc, got: $out)"; FAILS=$((FAILS + 1)); fi
}

expect_block prose_question
expect_block say_x
expect_block dialog_then_prose
expect_pass dialog_then_done
expect_pass text_before_tool
expect_pass code_fence
expect_pass quote_heading
expect_pass no_question
expect_pass old_turn_question
expect_pass reported_speech                # 'they say "x"' is not an imperative
expect_block stays_your_call
expect_pass past_your_call                 # past tense: a report, not an ask
expect_pass dont_want_me_to                # reported preference, not an offer
expect_pass prose_question true active     # stop_hook_active, on a session the loop guard has never seen
expect_block prose_question false loopy
expect_pass prose_question false loopy     # same session again within 90 s: never a loop
expect_pass does_not_exist                 # unreadable transcript
runp() {  # runp <session> <last_assistant_message> [background status]: the live Stop payload, race transcript
  python3 -I -c 'import json,sys; t=[{"id":"x","status":sys.argv[4]}] if len(sys.argv)>4 else []; print(json.dumps({"session_id":sys.argv[1],"transcript_path":sys.argv[2],"stop_hook_active":False,"last_assistant_message":sys.argv[3],"background_tasks":t}))' "$@" \
    | python3 -I "$HOOK"
}
out=$(runp p1 "$TMP/race.jsonl" "PR #42 is green.
Want me to queue it now?")
case "$out" in *'"decision": "block"'*) echo "ok   block: payload text, transcript not flushed (the live miss)" ;; *) echo "FAIL block: payload text, transcript not flushed"; FAILS=$((FAILS + 1)) ;; esac
out=$(runp p2 "$TMP/race.jsonl" "Done. PR #42 opened.")
if [ -z "$out" ]; then echo "ok   pass:  payload plain report"; else echo "FAIL pass:  payload plain report"; FAILS=$((FAILS + 1)); fi
out=$(runp p3 "$TMP/race.jsonl" "All green.
**Decisions for you**
1. Merge #42." running)
if [ -z "$out" ]; then echo "ok   pass:  payload stop point, watcher running (not logged)"; else echo "FAIL pass:  payload stop point, watcher running"; FAILS=$((FAILS + 1)); fi
out=$(runp p4 "$TMP/race.jsonl" "All green.
**Decisions for you**
1. Merge #42." completed)
if [ -z "$out" ]; then echo "ok   pass:  payload stop point, watcher done (logged)"; else echo "FAIL pass:  payload stop point, watcher done"; FAILS=$((FAILS + 1)); fi
expect_pass stop_point                     # rule-4 detector is log-only: never blocks
expect_pass stop_point_bg                  # waiting on a watcher: not logged
expect_pass stop_point_quoted              # quoted text: not logged
touch "$TMP/away-1.lock"
out=$(ASK_GUARD_AWAY_GLOB="$TMP/away-*.lock" run stop_point false away)
if [ -z "$out" ]; then echo "ok   pass:  stop_point under an away lock"; else echo "FAIL pass:  stop_point under an away lock"; FAILS=$((FAILS + 1)); fi
rm -f "$TMP/away-1.lock"

out=$(printf 'not json' | python3 -I "$HOOK"); rc=$?
if [ -z "$out" ] && [ "$rc" -eq 0 ]; then echo "ok   pass:  malformed stdin"; else echo "FAIL pass:  malformed stdin"; FAILS=$((FAILS + 1)); fi

out=$(AIOS_HEADLESS_PERMISSIONS=1 run prose_question false headless)
if [ -z "$out" ]; then echo "ok   pass:  headless run"; else echo "FAIL pass:  headless run"; FAILS=$((FAILS + 1)); fi
out=$(CLAUDE_CODE_ENTRYPOINT=sdk-cli run prose_question false sdk)
if [ -z "$out" ]; then echo "ok   pass:  claude -p run (sdk-cli)"; else echo "FAIL pass:  claude -p run (sdk-cli)"; FAILS=$((FAILS + 1)); fi

start=$(date +%s%N); expect_block big; end=$(date +%s%N)
ms=$(( (end - start) / 1000000 ))
if [ "$ms" -lt 1000 ]; then echo "ok   12 MB transcript in ${ms} ms"; else echo "FAIL 12 MB transcript took ${ms} ms"; FAILS=$((FAILS + 1)); fi

n=$(grep -c . "$ASK_GUARD_LOG" 2>/dev/null || echo 0)
if [ "$n" -eq 7 ]; then echo "ok   7 firings logged"; else echo "FAIL want 7 logged firings, got $n"; FAILS=$((FAILS + 1)); fi

n=$(grep -c . "$ASK_GUARD_STOP_LOG" 2>/dev/null || echo 0)
if [ "$n" -eq 2 ] && [ "$(grep -c "Decisions for you" "$ASK_GUARD_STOP_LOG")" -eq 2 ]; then echo "ok   2 stop points logged (no watcher running, no lock, not quoted)"; else echo "FAIL want 2 logged stop points, got $n"; FAILS=$((FAILS + 1)); fi

[ "$FAILS" -eq 0 ] && echo "ask-guard selftest: all cases passed." && exit 0
echo "ask-guard selftest: $FAILS case(s) failed."; exit 1
