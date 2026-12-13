#!/usr/bin/env python3
"""ask-guard — Stop hook for AIOS/Systems/ask-protocol.md.

A turn that ends by asking the user something in prose ("Want me to…?",
"Say go to continue") is sent back once, to ask it with the AskUserQuestion
dialog instead. Only the text written after the turn's last tool call
counts: Stop fires after a dialog has been answered, so an earlier dialog in
the turn excuses nothing written after it.

Fails open: malformed input, an unreadable transcript, a headless run
(AIOS_HEADLESS_PERMISSIONS=1, set by headless `claude -p` wrappers) or
stop_hook_active (one nudge per stop) all exit 0 with no output.
Each firing appends one line to $ASK_GUARD_LOG
(default ~/.cache/aios/ask-guard.log) so false positives can be counted.

Log-only, never blocks: a stop point that lists the user's decisions in
prose with no question in it ("Decisions for you", "waiting on you",
"when you're back") goes to $ASK_GUARD_STOP_LOG
(default ~/.cache/aios/ask-guard-stoppoint.log). ask-protocol rule 4
says that turn should have ended in a dialog. Skipped while a background job runs
(the session is waiting on a watcher), or while a file matching
$ASK_GUARD_AWAY_GLOB exists (opt-in: unset means no away check).
"""
import glob
import json
import os
import re
import sys
import time

TAIL_BYTES = 4_000_000  # the turn's end is at the tail; a session file can pass 100 MB
LAST_LINES = 8          # a user-facing ask sits at the end; earlier "?" is often rhetorical
REFIRE_SECONDS = 90     # never nudge the same session twice in a row
REASON = ("Your last message asks the user something in prose. Re-ask it with "
          "AskUserQuestion (options, recommended option first). If nothing needs "
          "the user, end without a question. If the user is away (an unattended or "
          "overnight run), do not open a dialog: park the question in the run's "
          "notes and take the next task.")
ASK = re.compile(r"(?i)\b((?<!n't )(?<!not )want me to|should i|shall i|let me know|do you want"
                 r"|(?:is|stays) your call|reply with)\b"
                 r"|(?:^|[.;:!]\s+)(?:say [\"“']|your call\b)")  # imperative "Say \"go\"", not "they say \"x\""
# Markers of a stop point that hands the user decisions without asking (log-only, see docstring).
STOP_POINT = re.compile(r"(?i)\b(decisions? for you|waiting (?:on|for) you|when you'?re back"
                        r"|your steps when back|parked (?:decisions?|questions?)"
                        r"|needs? your (?:yes|approval|go-ahead|ruling|decision)"
                        r"|for you to (?:decide|approve|answer|review)|yourself when|needs? (?:a )?rulings?)\b")
BACKGROUND_TOOLS = {"Monitor", "ScheduleWakeup", "CronCreate"}


def is_turn_start(o):
    """A typed prompt or a harness notification, not a tool result."""
    if o.get("type") != "user" or o.get("isMeta"):
        return False
    c = (o.get("message") or {}).get("content")
    if isinstance(c, str):
        return True
    if not isinstance(c, list):
        return False
    kinds = {p.get("type") for p in c if isinstance(p, dict)}
    return "text" in kinds and "tool_result" not in kinds


def final_text(lines):
    """(text after the last tool call of the current turn or None,
    whether the turn started a background job)."""
    text, bg = None, False
    for raw in lines:
        if not raw.strip():
            continue
        try:
            o = json.loads(raw)
        except ValueError:
            continue
        if not isinstance(o, dict) or o.get("isSidechain"):
            continue
        if is_turn_start(o):
            text, bg = None, False
            continue
        if o.get("type") != "assistant":
            continue
        for p in (o.get("message") or {}).get("content") or []:
            if not isinstance(p, dict):
                continue
            if p.get("type") == "tool_use":
                text = None
                inp = p.get("input") if isinstance(p.get("input"), dict) else {}
                bg = bg or inp.get("run_in_background") is True or p.get("name") in BACKGROUND_TOOLS
            elif p.get("type") == "text" and str(p.get("text", "")).strip():
                text = p["text"]
    return text, bg


def stop_point(text):
    """The line that hands the user decisions, outside code and quotes. Headings count."""
    fence = False
    for line in text.splitlines():
        s = line.strip()
        if s.startswith("```") or s.startswith("~~~"):
            fence = not fence
            continue
        if fence or not s or s.startswith(">"):
            continue
        if STOP_POINT.search(s):
            return s
    return None


def log_stop_point(hook, text, bg):
    """Log-only rule-4 detector; never blocks and never raises."""
    away = os.environ.get("ASK_GUARD_AWAY_GLOB")
    if bg or (away and glob.glob(os.path.expanduser(away))):
        return
    hit = stop_point(text)
    if not hit:
        return
    log = os.environ.get("ASK_GUARD_STOP_LOG") or os.path.expanduser("~/.cache/aios/ask-guard-stoppoint.log")
    try:
        os.makedirs(os.path.dirname(log), exist_ok=True)
        with open(log, "a", encoding="utf-8") as f:
            f.write(f"{time.strftime('%Y-%m-%dT%H:%M:%S')}\t{hook.get('session_id', '')}\t{hit[:120]}\n")
    except OSError:
        pass


def prose_ask(text):
    """The line that asks the user something, outside code, quotes and headings."""
    kept, fence = [], False
    for line in text.splitlines():
        s = line.strip()
        if s.startswith("```") or s.startswith("~~~"):
            fence = not fence
            continue
        if fence or not s or s.startswith((">", "#")):
            continue
        kept.append(s)
    for s in kept[-LAST_LINES:]:
        if s.endswith("?") or ASK.search(s):
            return s
    return None


def recently_fired(log, session):
    """Loop guard that does not trust stop_hook_active alone: one nudge per
    session per REFIRE_SECONDS."""
    try:
        with open(log, "rb") as f:
            f.seek(0, os.SEEK_END)
            f.seek(max(0, f.tell() - 8192))
            tail = f.read().decode("utf-8", "replace").splitlines()
    except OSError:
        return False
    for line in reversed(tail):
        parts = line.split("\t")
        if len(parts) >= 2 and parts[1] == session:
            try:
                fired = time.mktime(time.strptime(parts[0], "%Y-%m-%dT%H:%M:%S"))
            except ValueError:
                return False
            return time.time() - fired < REFIRE_SECONDS
    return False


def from_payload(hook):
    """(final text, background job running) from the Stop payload, or (None, False).
    The transcript is written asynchronously: in live testing the final text was
    not in it yet at Stop, so the hook never fired. The payload's
    last_assistant_message is the turn's final text."""
    text = hook.get("last_assistant_message")
    if not isinstance(text, str) or not text.strip():
        return None, False
    tasks = hook.get("background_tasks")
    bg = isinstance(tasks, list) and any(isinstance(t, dict) and t.get("status") == "running" for t in tasks)
    return text, bg


def main():
    try:
        hook = json.loads(sys.stdin.read() or "{}")
    except ValueError:
        return
    if not isinstance(hook, dict) or hook.get("stop_hook_active"):
        return
    if os.environ.get("AIOS_HEADLESS_PERMISSIONS") == "1":
        return
    if os.environ.get("CLAUDE_CODE_ENTRYPOINT", "").startswith("sdk"):
        return  # `claude -p` (sdk-cli): no dialog tool, the questions belong in the run's report
    text, bg = from_payload(hook)
    if text is None:
        path = hook.get("transcript_path")
        if not isinstance(path, str) or not path:
            return
        try:
            with open(path, "rb") as f:
                f.seek(0, os.SEEK_END)
                size = f.tell()
                f.seek(max(0, size - TAIL_BYTES))
                lines = f.read().split(b"\n")
        except OSError:
            return
        if size > TAIL_BYTES:
            lines = lines[1:]  # first line is cut mid-record
        text, bg = final_text(lines)
    hit = prose_ask(text) if text else None
    if not hit:
        if text:
            log_stop_point(hook, text, bg)
        return
    log = os.environ.get("ASK_GUARD_LOG") or os.path.expanduser("~/.cache/aios/ask-guard.log")
    if recently_fired(log, str(hook.get("session_id", ""))):
        return
    try:
        os.makedirs(os.path.dirname(log), exist_ok=True)
        with open(log, "a", encoding="utf-8") as f:
            f.write(f"{time.strftime('%Y-%m-%dT%H:%M:%S')}\t{hook.get('session_id', '')}\t{hit[:120]}\n")
    except OSError:
        pass
    print(json.dumps({"decision": "block", "reason": REASON}))


if __name__ == "__main__":
    try:
        main()
    except Exception:  # fail open: a broken guard must never trap a session
        pass
    sys.exit(0)
