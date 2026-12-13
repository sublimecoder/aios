#!/usr/bin/env bash
# Self-test for no-heavy-tmp.sh: pipes PreToolUse payloads in, checks block (exit 2) vs pass (exit 0).
set -u
HOOK="$(cd "$(dirname "$0")" && pwd)/no-heavy-tmp.sh"
FAILS=0
check() {  # check <want-exit> <command>
  rc=0
  jq -n --arg c "$2" '{tool_input: {command: $c}}' | bash "$HOOK" 2>/dev/null || rc=$?
  if [ "$rc" -eq "$1" ]; then echo "ok   exit $rc: $2"; else echo "FAIL want $1 got $rc: $2"; FAILS=$((FAILS + 1)); fi
}
check 2 "cd /tmp/x && npm ci"
check 2 "git clone https://example.com/r.git /tmp/r"
check 2 "git worktree add /tmp/wt main"
check 2 "pnpm install --dir /tmp/app"
check 2 "cd /tmp/app && bun install"
check 0 "npm ci"
check 0 "git clone https://example.com/r.git ~/.cache/work/r"
check 0 "ls /tmp/"
check 0 "npm ci --prefix ./var/tmp/app"
rc=0; printf 'not json' | bash "$HOOK" 2>/dev/null || rc=$?
if [ "$rc" -eq 0 ]; then echo "ok   malformed stdin passes"; else echo "FAIL malformed stdin: exit $rc"; FAILS=$((FAILS + 1)); fi
[ "$FAILS" -eq 0 ] && echo "no-heavy-tmp selftest: all cases passed." && exit 0
echo "no-heavy-tmp selftest: $FAILS case(s) failed."; exit 1
