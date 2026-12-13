# 🧠 /tmp is RAM — no heavy scratch in tmpfs

**A machine lesson for Linux hosts.** Version-controlled here like
[[ponytail-amendment]] and [[effort-table]]. Import it from your global agent config
so every session reads it. Scope-neutral: no identity content, so the import crosses
no wall.

## Rule
On many Linux distributions `/tmp` is tmpfs: every byte written there is RAM, and on a
machine without swap a full `/tmp` starves everything else. Never `npm ci` /
`npm install`, `git clone`, or `git worktree add` under `/tmp`, including the scratch
folder your agent harness may put there. Heavy scratch work goes on disk:
`~/.cache/<something>` or the repo's own `.claude/worktrees/`. Small files (logs,
diffs, screenshots, query scripts) in `/tmp` are fine.

Check yours with `findmnt /tmp`. If it says `tmpfs`, this rule applies. macOS keeps
`/tmp` on disk, so there the rule is harmless and the hook below never matters.

## Enforcement (three layers, outermost last)
1. `AIOS/Systems/hooks/no-heavy-tmp.sh` — PreToolUse hook on Bash (needs `jq`).
   Exits 2 when a command pairs an install, clone or worktree-add with a `/tmp/`
   path. Known gap: `cd /tmp/x` in one call and `npm ci` in the next — the hook sees
   no `/tmp` in the second command. Known false positive: a heredoc whose *prose*
   mentions both; write such files with the editor tool instead.
2. This note, in every session's context.
3. A kernel cap on the tmpfs size, e.g. a systemd drop-in
   `/etc/systemd/system/tmp.mount.d/size.conf` with `Options=...,size=3G`. The worst
   case becomes one session hitting `ENOSPC`, not the whole machine thrashing. This
   covers the hook's gap.

Register the hook in `~/.claude/settings.json`:

```json
{
  "hooks": {
    "PreToolUse": [
      {
        "matcher": "Bash",
        "hooks": [
          {
            "type": "command",
            "command": "bash \"$HOME/aios/AIOS/Systems/hooks/no-heavy-tmp.sh\""
          }
        ]
      }
    ]
  }
}
```

Test it with `bash AIOS/Systems/hooks/test_no_heavy_tmp.sh`.

## Diagnosing it
Memory pinned in tmpfs shows in the `shared` column of `free`, not in any process's
RSS, so `ps` finds nothing. Check in this order: `free -h` (large `shared`) →
`df -h -t tmpfs` (`/tmp` near 100%) → `du -xsh /tmp/*` → `git worktree list | grep tmp`.
