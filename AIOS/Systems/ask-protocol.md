# 💬 Ask protocol — decisions in the dialog, work keeps moving

**How an agent hands a decision to the user, and when not to.** Version-controlled
here like [[ponytail-amendment]] and [[effort-table]]. Import it from your global
agent config so it reaches every repo on the machine.

**Scope-neutral infra** — pure interaction rules, no identity content, so the import
crosses no wall. A repo's own write tiers decide what counts as reversible there.

## Rules
1. **A decision that belongs to the user goes in the AskUserQuestion dialog.**
   Give 2–4 concrete options with the recommended one first, labelled "(Recommended)",
   and up to 4 questions per dialog. Each question stands alone: name the ticket, PR,
   file or finding it is about, since earlier text may not be on screen.
   Finish the work that does not depend on the answer first, then ask in one batch.
2. **Never end a turn on a prose question.** "Want me to…?", "Should I…?",
   "Say X to continue", "your call" at the end of a report: ask it in the dialog
   instead. The Stop hook `AIOS/Systems/hooks/ask-guard.py` sends such a turn back once.
3. **Reversible steps go ahead without asking.** The repo's tier list (or, without
   one: local, undoable, no outside effect) says what is reversible. A cheap choice
   gets a default, stated in one line. Asking more often is not the goal. A question
   from the user is not an order: answer it, and act only when told to.
4. **A stop point ends with a dialog.** When a unit of work finishes or is blocked,
   end with one dialog: the open decisions, plus "What next?" with the 2–3 best next
   steps, recommended first. A plain answer to a plain question is not a stop point
   (see [[reasoning-doctrine]] §1, "a question is a question").
5. **Headless runs** (`claude -p`, no dialog tool): put the questions in the run's
   report, each with options and a recommendation, and stop there.

## Wiring the hook
Import this file from your global `CLAUDE.md`, then register the Stop hook in
`~/.claude/settings.json` (adjust the path to where your vault lives):

```json
{
  "hooks": {
    "Stop": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "python3 -I \"$HOME/aios/AIOS/Systems/hooks/ask-guard.py\""
          }
        ]
      }
    ]
  }
}
```

The hook fails open, sends a turn back at most once per stop, and logs each firing
to `~/.cache/aios/ask-guard.log` (override with `ASK_GUARD_LOG`) so false positives
can be counted. Rule 4 is detected but never blocked: a stop point that lists the
user's decisions without asking is logged to `~/.cache/aios/ask-guard-stoppoint.log`.
If you run unattended sessions, set `ASK_GUARD_AWAY_GLOB` to a lock-file glob (for
example `~/.claude/*away*.lock`): while a matching file exists, that detector is skipped.
Test it with `sh AIOS/Systems/hooks/test_ask_guard.sh`.

## Changelog
- Created. In one measured run the rule file alone cut prose questions at turn ends
  by more than ten times; the hook is the backstop. Its first version read the
  transcript, which Claude Code writes asynchronously, so the final message was not
  there yet at Stop; it now reads `last_assistant_message` from the Stop payload.
