#!/usr/bin/env bash
# Tests for auto-review.sh. Run from the repo root: bash review/auto-review/claude/tests/auto-review.test.sh
# Validates the invariant that reason strings stay JSON-safe (no " or \) and that
# every branch emits parseable JSON or the correct exit-0 (allow-stop) behavior.
#
# PORTABILITY: whitespace is matched with [[:space:]], never \s. BSD sed (macOS)
# does not understand \s and leaves the line untouched, which made test 1 report
# a failure against a hook that was correct -- the leading `reason="` it was
# supposed to strip stayed in the line and tripped the quote check.
set -u
H="$(dirname "$0")/../auto-review.sh"
fail=0
# the skip-when-unchanged state goes to a throwaway dir, never the real one
AUTO_REVIEW_STATE_DIR=$(mktemp -d); export AUTO_REVIEW_STATE_DIR
trap 'rm -rf "$AUTO_REVIEW_STATE_DIR"' EXIT
ok()   { printf 'PASS %s\n' "$1"; }
bad()  { printf 'FAIL %s\n' "$1"; fail=1; }

# A tiny pure-bash JSON validator is not available; use python only as a TEST
# tool (not a hook dependency). Skip JSON-parse assertions if python is absent.
PY=""
command -v python3 >/dev/null 2>&1 && PY=python3

valid_json() { # stdin -> 0 if valid JSON
  [ -z "$PY" ] && return 0
  "$PY" -c 'import sys,json; json.load(sys.stdin)' 2>/dev/null
}

# 1. Invariant: the VALUE of each single-line reason*="..." assignment (reason,
#    reason_quick, reason_end) contains no
#    " or \. Strip the leading `reason="` and trailing `"` (the bash quoting),
#    then check what's left. NOTE: this is line-oriented -- a multi-line or
#    +=-concatenated reason could evade it; tests #5/#6 (valid_json on real hook
#    output) are the backstop that catches a resulting malformed JSON.
if grep -E '^[[:space:]]*reason[a-z_]*=' "$H" \
     | sed -E 's/^[[:space:]]*reason[a-z_]*="(.*)"[[:space:]]*$/\1/' \
     | grep -qE '["\\]'; then
  bad "reason string values must not contain double-quote or backslash"
else
  ok "reason string values are quote/backslash-free"
fi

# 2. Empty stdin -> exit 0, no output.
out=$(printf '' | bash "$H"); rc=$?
{ [ $rc -eq 0 ] && [ -z "$out" ]; } && ok "empty stdin allows stop" || bad "empty stdin"

# 3. stop_hook_active true -> exit 0, no output (anti-loop).
out=$(echo '{"stop_hook_active":true}' | bash "$H"); rc=$?
{ [ $rc -eq 0 ] && [ -z "$out" ]; } && ok "stop_hook_active allows stop" || bad "stop_hook_active"

# 4. No cwd -> block with valid JSON.
echo '{"hook_event_name":"Stop"}' | bash "$H" | valid_json \
  && ok "no-cwd emits valid JSON" || bad "no-cwd JSON"

# 5. Clean / non-git cwd -> block with valid JSON, generic reason.
T=$(mktemp -d)
out=$(printf '{"hook_event_name":"Stop","cwd":"%s"}' "$T" | bash "$H")
rm -rf "$T"
printf '%s' "$out" | valid_json && ok "non-git cwd emits valid JSON" || bad "non-git JSON"
printf '%s' "$out" | grep -q 'QUICK CHECK' && ! printf '%s' "$out" | grep -q 'AskUserQuestion' \
  && ok "outside a repo the stop asks only for the quick check" || bad "non-git cwd escalated the stop check"

# 6. Dirty git repo, CODE changed -> the quick check only. The detailed review
#    moved to the commit and push gates (review-gate.sh), so the stop must not
#    ask the user to choose a review or summon the review skills.
T=$(mktemp -d); git -C "$T" init -q -b main; echo x > "$T/f.py"
out=$(printf '{"hook_event_name":"Stop","cwd":"%s"}' "$T" | bash "$H")
rm -rf "$T"
if printf '%s' "$out" | valid_json && printf '%s' "$out" | grep -q 'QUICK CHECK' \
   && printf '%s' "$out" | grep -q 'Do NOT launch a review subagent' && ! printf '%s' "$out" | grep -q 'AskUserQuestion'; then
  ok "dirty repo with code asks for the quick check with valid JSON"
else
  bad "dirty repo code branch"
fi

# 7. Dirty git repo, DOCS ONLY -> cheap inline branch. Must be valid JSON, must
#    name the inline check, and must NOT summon a subagent or the review skills.
T=$(mktemp -d); git -C "$T" init -q -b main; echo x > "$T/a.md"; echo y > "$T/b.txt"
out=$(printf '{"hook_event_name":"Stop","cwd":"%s"}' "$T" | bash "$H")
rm -rf "$T"
if printf '%s' "$out" | valid_json \
   && printf '%s' "$out" | grep -q 'documentation only' \
   && ! printf '%s' "$out" | grep -q 'QUICK CHECK'; then
  ok "docs-only repo takes the cheap inline branch"
else
  bad "docs-only branch"
fi

# 8. REGRESSION: a new untracked DIRECTORY of docs. Without -uall this arrives as
#    a bare "?? sub/" with no extension and misclassifies as code.
T=$(mktemp -d); git -C "$T" init -q -b main; mkdir -p "$T/sub/deep"; echo x > "$T/sub/deep/SKILL.md"
out=$(printf '{"hook_event_name":"Stop","cwd":"%s"}' "$T" | bash "$H")
rm -rf "$T"
printf '%s' "$out" | grep -q 'documentation only' \
  && ok "untracked docs directory classifies as docs" || bad "untracked dir expansion"

# 9. MIXED docs + code -> code branch wins (docs must not dilute a code review).
T=$(mktemp -d); git -C "$T" init -q -b main; echo x > "$T/a.md"; echo y > "$T/s.py"
out=$(printf '{"hook_event_name":"Stop","cwd":"%s"}' "$T" | bash "$H")
rm -rf "$T"
printf '%s' "$out" | grep -q 'QUICK CHECK' \
  && ok "mixed docs and code takes the code branch" || bad "mixed branch"

# 10. Extensionless file (Makefile, bare script) counts as code, not docs.
T=$(mktemp -d); git -C "$T" init -q -b main; echo x > "$T/Makefile"
out=$(printf '{"hook_event_name":"Stop","cwd":"%s"}' "$T" | bash "$H")
rm -rf "$T"
printf '%s' "$out" | grep -q 'QUICK CHECK' \
  && ok "extensionless file counts as code" || bad "extensionless branch"

# 10b. Operational files wearing a doc extension count as code. requirements.txt
#      is a build input; a dependency bump must not take the cheap branch.
for f in requirements.txt requirements-dev.txt CMakeLists.txt constraints.txt; do
  T=$(mktemp -d); git -C "$T" init -q -b main; echo x > "$T/$f"
  out=$(printf '{"hook_event_name":"Stop","cwd":"%s"}' "$T" | bash "$H")
  rm -rf "$T"
  printf '%s' "$out" | grep -q 'QUICK CHECK' \
    && ok "$f counts as code" || bad "$f misclassified as docs"
done

# 10c. ...but a plain .txt in the same repo is still prose.
T=$(mktemp -d); git -C "$T" init -q -b main; echo x > "$T/PROVENANCE.txt"
out=$(printf '{"hook_event_name":"Stop","cwd":"%s"}' "$T" | bash "$H")
rm -rf "$T"
printf '%s' "$out" | grep -q 'documentation only' \
  && ok "plain .txt is still docs" || bad "plain .txt over-escalated"

# 11. CLEAN git repo -> generic reason, and it must preserve the read-only
#     escape hatch so a question-only turn can stop.
T=$(mktemp -d); git -C "$T" init -q -b main
out=$(printf '{"hook_event_name":"Stop","cwd":"%s"}' "$T" | bash "$H")
rm -rf "$T"
printf '%s' "$out" | grep -q 'simply stop' \
  && ok "clean repo keeps the read-only escape hatch" || bad "clean repo escape hatch"

# 12. Every branch must let a no-change turn stop: assert the escape hatch text
#     survives in ALL reason strings, not just the generic one.
if [ "$(grep -cE '^[[:space:]]*reason=' "$H")" -eq "$(grep -E '^[[:space:]]*reason=' "$H" | grep -c 'simply stop')" ]; then
  ok "every reason string keeps the read-only escape hatch"
else
  bad "a reason string drops the read-only escape hatch"
fi

# 13. Unchanged state stays quiet: the same session and the same working state
#     block once, then let the stop through; a new edit blocks again.
T=$(mktemp -d); git -C "$T" init -q -b main; echo x > "$T/f.py"
run() { printf '{"hook_event_name":"Stop","session_id":"S1","cwd":"%s"%s}' "$T" "${1:-}" | bash "$H"; }
first=$(run); second=$(run); echo y >> "$T/f.py"; third=$(run)
if printf '%s' "$first" | grep -q 'QUICK CHECK' \
   && [ -z "$second" ] && printf '%s' "$third" | grep -q 'QUICK CHECK'; then
  ok "unchanged state is quiet; a new edit asks again"
else
  bad "skip when unchanged"
fi

# 14. A finished review pass records its state: its own fixes do not trigger a
#     review on the next turn, and a new untracked file still counts as a change.
echo z >> "$T/f.py"; active=$(run ',"stop_hook_active":true'); after=$(run)
echo n > "$T/new.py"; untracked=$(run)
if [ -z "$active" ] && [ -z "$after" ] && printf '%s' "$untracked" | grep -q 'QUICK CHECK'; then
  ok "a finished review records its state; a new file asks again"
else
  bad "review-pass state or untracked change"
fi

# 14b. A large change still gets only the quick check: size no longer escalates
#      the stop to a full review or a question to the user.
for i in $(seq 1 60); do echo "line $i"; done >> "$T/f.py"; large=$(run)
if printf '%s' "$large" | grep -q 'QUICK CHECK' && ! printf '%s' "$large" | grep -q 'AskUserQuestion'; then
  ok "a large change still gets only the quick check"
else
  bad "a large change escalated the stop check"
fi

# 14e. Only a doc changed since the last reviewed state, with code still
#      uncommitted -> the cheap docs branch, not a re-review of the code.
echo note > "$T/notes.md"; docs=$(run)
printf '%s' "$docs" | grep -q 'documentation only' && ! printf '%s' "$docs" | grep -q 'QUICK CHECK' \
  && ok "a doc edit on top of reviewed code takes the docs branch" || bad "doc edit re-reviewed the code"

# 14g. One review per user turn. After a prompt, the first stop asks; a later
#      stop of the same turn (the review's own fixes, made after a pause for
#      background reviewers, so without stop_hook_active) is let through, even
#      when it is large. A notification is not a new turn. A new prompt is.
prompt() { printf '{"hook_event_name":"UserPromptSubmit","session_id":"S1","cwd":"%s","prompt":"%s"}' "$T" "$1" | bash "$H"; }
p1=$(prompt 'fix the thing'); echo t1 >> "$T/f.py"; asked=$(run)
for i in $(seq 1 30); do echo "fix $i"; done >> "$T/f.py"; fixes=$(run)
n1=$(prompt '<task-notification> a reviewer finished'); echo t2 >> "$T/f.py"; after_note=$(run)
n2=$(prompt '\n<system-reminder>\n[SYSTEM NOTIFICATION - NOT USER INPUT]'); echo t3 >> "$T/f.py"; after_note2=$(run)
n3=$(prompt '<agent-message from=\\"x\\">\n[Subagent hand-back] done'); echo t3b >> "$T/f.py"; after_note3=$(run)
sleep 1; p2=$(prompt 'now another change'); echo t4 >> "$T/notes.md"; next_turn=$(run)
if [ -z "$p1$n1$n2$n3$p2" ] && [ -n "$asked" ] && [ -z "$fixes" ] && [ -z "$after_note" ] && [ -z "$after_note2" ] && [ -z "$after_note3" ] && [ -n "$next_turn" ]; then
  ok "one review per user turn; a notification is not a new turn"
else
  bad "review asked twice in one turn, or a new turn not asked"
fi
# ...and the state those quiet stops recorded is the baseline for the next turn:
# a doc edit on top of it is a docs-only change, not a re-check of the code the
# quiet stops already saw.
printf '%s' "$next_turn" | grep -q 'documentation only' \
  && ok "the review's own fixes become the reviewed state" || bad "quiet stops did not record the state"

# 15. The fingerprint never touches the repository's real index.
git -C "$T" add f.py; before=$(git -C "$T" diff --cached --name-only); echo w >> "$T/f.py"; run >/dev/null
[ "$(git -C "$T" diff --cached --name-only)" = "$before" ] && [ -z "$(git -C "$T" diff --cached --name-only -- new.py)" ] \
  && ok "real index untouched" || bad "fingerprint changed the real index"
rm -rf "$T"

# 16. Another session asks again for the same state.
T=$(mktemp -d); git -C "$T" init -q -b main; echo x > "$T/f.py"
printf '{"hook_event_name":"Stop","session_id":"A","cwd":"%s"}' "$T" | bash "$H" >/dev/null
out=$(printf '{"hook_event_name":"Stop","session_id":"B","cwd":"%s"}' "$T" | bash "$H")
rm -rf "$T"
printf '%s' "$out" | grep -q 'QUICK CHECK' && ok "a new session asks again" || bad "session keying"

# 17. REGRESSION: the same repo seen from a subfolder is the same state. Keyed by
#     cwd, a session moving between folders was asked again for an unchanged repo.
T=$(mktemp -d); git -C "$T" init -q -b main; mkdir -p "$T/sub"; echo x > "$T/sub/f.py"
printf '{"hook_event_name":"Stop","session_id":"C","cwd":"%s"}' "$T" | bash "$H" >/dev/null
out=$(printf '{"hook_event_name":"Stop","session_id":"C","cwd":"%s/sub"}' "$T" | bash "$H")
[ -z "$out" ] && ok "a subfolder of the same repo is the same state" || bad "keyed by cwd, not the repo"
# 17b. ...and from the subfolder, an edit OUTSIDE it still counts as a change.
echo y > "$T/root.py"
out=$(printf '{"hook_event_name":"Stop","session_id":"C","cwd":"%s/sub"}' "$T" | bash "$H")
rm -rf "$T"
printf '%s' "$out" | grep -q '"decision":"block"' && ok "an edit outside the session's subfolder is seen" || bad "fingerprint limited to cwd"

# 18. REGRESSION: when git add fails (an unreadable file), the hook keeps asking
#     instead of storing a fingerprint that never changes and going quiet for good.
T=$(mktemp -d); git -C "$T" init -q -b main; echo x > "$T/f.py"; echo s > "$T/locked.txt"; chmod 000 "$T/locked.txt"
printf '{"hook_event_name":"Stop","session_id":"L","cwd":"%s"}' "$T" | bash "$H" >/dev/null
echo y >> "$T/f.py"
out=$(printf '{"hook_event_name":"Stop","session_id":"L","cwd":"%s"}' "$T" | bash "$H")
chmod 600 "$T/locked.txt"; rm -rf "$T"
printf '%s' "$out" | grep -q '"decision":"block"' && ok "a failing git add does not silence the hook" || bad "quiet forever after git add failed"

# The turn log keeps the start of each prompt that began a turn, the last 50.
for i in $(seq 1 55); do
  printf '{"hook_event_name":"UserPromptSubmit","session_id":"TL","prompt":"prompt number %s with \\"quotes\\" and a long tail that goes past eighty characters for sure"}' "$i" | bash "$H"
done
printf '{"hook_event_name":"UserPromptSubmit","session_id":"TL","prompt":"<task-notification> done"}' | bash "$H"
printf '{"hook_event_name":"UserPromptSubmit","session_id":"TL","prompt":"<agent-message from=\\"x\\">\\n[Subagent hand-back] done"}' | bash "$H"
TLOG="$AUTO_REVIEW_STATE_DIR/TL.turn-log"
if [ "$(wc -l < "$TLOG")" -eq 50 ] && tail -1 "$TLOG" | grep -q 'prompt number 55 with' && ! grep -q 'task-notification\|agent-message' "$TLOG" \
   && [ "$(tail -1 "$TLOG" | cut -d' ' -f2- | wc -c)" -le 90 ]; then
  ok "the turn log keeps the first 80 characters of the last 50 turn-starting prompts"
else bad "turn log: $(wc -l < "$TLOG") lines, last: $(tail -1 "$TLOG")"; fi

exit $fail
