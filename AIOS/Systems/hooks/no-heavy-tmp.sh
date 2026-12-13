#!/usr/bin/env bash
# PreToolUse(Bash): block heavy installs/clones into /tmp (tmpfs = RAM on many Linux hosts).
# Misses tool caches written under $TMPDIR and `cd /tmp/x` then `npm ci`;
# a tmp.mount size cap is the backstop for those. See AIOS/Systems/tmp-is-ram.md.
cmd=$(jq -r '.tool_input.command // empty' 2>/dev/null) || exit 0
[ -n "$cmd" ] || exit 0
heavy='(npm (ci|install|i)\b|pnpm (install|i)\b|yarn( install)?\b|bun (install|i)\b|git worktree add|git clone)'
if grep -Eq "$heavy" <<<"$cmd" && grep -Eq '(^|[^[:alnum:]_./-])/tmp/' <<<"$cmd"; then
  echo "Blocked: heavy install/clone into /tmp (tmpfs = RAM). Use a disk path: ~/.cache/<something> or the repo's .claude/worktrees/." >&2
  exit 2
fi
exit 0
