#!/usr/bin/env bash
# Tests for auto-review.sh. Run: bash auto-review.test.sh
# Validates the invariant that reason strings stay JSON-safe (no " or \) and that
# every branch emits parseable JSON or the correct exit-0 (allow-stop) behavior.
#
# PORTABILITY: whitespace is matched with [[:space:]], never \s. BSD sed (macOS)
# does not understand \s and leaves the line untouched, which made test 1 report
# a failure against a hook that was correct -- the leading `reason="` it was
# supposed to strip stayed in the line and tripped the quote check.
set -u
H="$(dirname "$0")/auto-review.sh"
fail=0
# the skip-when-unchanged state goes to a throwaway dir, never the real one
AUTO_REVIEW_STATE_DIR=$(mktemp -d); export AUTO_REVIEW_STATE_DIR
trap 'rm -rf "$AUTO_REVIEW_STATE_DIR"' EXIT
ok()   { printf 'PASS %s\n' "$1"; }
bad()  { printf 'FAIL %s\n' "$1"; fail=1; }

# A tiny pure-bash JSON validator is not available; use python only as a TEST
# tool (not a hook dependency). Skip JSON-parse assertions if python is absent.
PY=""
command -v python  >/dev/null 2>&1 && PY=python
[ -z "$PY" ] && command -v python3 >/dev/null 2>&1 && PY=python3

valid_json() { # stdin -> 0 if valid JSON
  [ -z "$PY" ] && return 0
  "$PY" -c 'import sys,json; json.load(sys.stdin)' 2>/dev/null
}

# 1. Invariant: the VALUE of each single-line reason="..." assignment contains no
#    " or \. Strip the leading `reason="` and trailing `"` (the bash quoting),
#    then check what's left. NOTE: this is line-oriented -- a multi-line or
#    +=-concatenated reason could evade it; tests #5/#6 (valid_json on real hook
#    output) are the backstop that catches a resulting malformed JSON.
if grep -E '^[[:space:]]*reason=' "$H" \
     | sed -E 's/^[[:space:]]*reason="(.*)"[[:space:]]*$/\1/' \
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

# 6. Dirty git repo, CODE changed -> block with valid JSON forcing /code-review.
T=$(mktemp -d); git -C "$T" init -q; echo x > "$T/f.py"
out=$(printf '{"hook_event_name":"Stop","cwd":"%s"}' "$T" | bash "$H")
rm -rf "$T"
if printf '%s' "$out" | valid_json && printf '%s' "$out" | grep -q '/code-review'; then
  ok "dirty repo with code forces /code-review with valid JSON"
else
  bad "dirty repo code branch"
fi

# 7. Dirty git repo, DOCS ONLY -> cheap inline branch. Must be valid JSON, must
#    name the inline check, and must NOT summon a subagent or the review skills.
T=$(mktemp -d); git -C "$T" init -q; echo x > "$T/a.md"; echo y > "$T/b.txt"
out=$(printf '{"hook_event_name":"Stop","cwd":"%s"}' "$T" | bash "$H")
rm -rf "$T"
if printf '%s' "$out" | valid_json \
   && printf '%s' "$out" | grep -q 'documentation only' \
   && ! printf '%s' "$out" | grep -q '/code-review'; then
  ok "docs-only repo takes the cheap inline branch"
else
  bad "docs-only branch"
fi

# 8. REGRESSION: a new untracked DIRECTORY of docs. Without -uall this arrives as
#    a bare "?? sub/" with no extension and misclassifies as code.
T=$(mktemp -d); git -C "$T" init -q; mkdir -p "$T/sub/deep"; echo x > "$T/sub/deep/SKILL.md"
out=$(printf '{"hook_event_name":"Stop","cwd":"%s"}' "$T" | bash "$H")
rm -rf "$T"
printf '%s' "$out" | grep -q 'documentation only' \
  && ok "untracked docs directory classifies as docs" || bad "untracked dir expansion"

# 9. MIXED docs + code -> code branch wins (docs must not dilute a code review).
T=$(mktemp -d); git -C "$T" init -q; echo x > "$T/a.md"; echo y > "$T/s.py"
out=$(printf '{"hook_event_name":"Stop","cwd":"%s"}' "$T" | bash "$H")
rm -rf "$T"
printf '%s' "$out" | grep -q '/code-review' \
  && ok "mixed docs and code takes the code branch" || bad "mixed branch"

# 10. Extensionless file (Makefile, bare script) counts as code, not docs.
T=$(mktemp -d); git -C "$T" init -q; echo x > "$T/Makefile"
out=$(printf '{"hook_event_name":"Stop","cwd":"%s"}' "$T" | bash "$H")
rm -rf "$T"
printf '%s' "$out" | grep -q '/code-review' \
  && ok "extensionless file counts as code" || bad "extensionless branch"

# 10b. Operational files wearing a doc extension count as code. requirements.txt
#      is a build input; a dependency bump must not take the cheap branch.
for f in requirements.txt requirements-dev.txt CMakeLists.txt constraints.txt; do
  T=$(mktemp -d); git -C "$T" init -q; echo x > "$T/$f"
  out=$(printf '{"hook_event_name":"Stop","cwd":"%s"}' "$T" | bash "$H")
  rm -rf "$T"
  printf '%s' "$out" | grep -q '/code-review' \
    && ok "$f counts as code" || bad "$f misclassified as docs"
done

# 10c. ...but a plain .txt in the same repo is still prose.
T=$(mktemp -d); git -C "$T" init -q; echo x > "$T/PROVENANCE.txt"
out=$(printf '{"hook_event_name":"Stop","cwd":"%s"}' "$T" | bash "$H")
rm -rf "$T"
printf '%s' "$out" | grep -q 'documentation only' \
  && ok "plain .txt is still docs" || bad "plain .txt over-escalated"

# 11. CLEAN git repo -> generic reason, and it must preserve the read-only
#     escape hatch so a question-only turn can stop.
T=$(mktemp -d); git -C "$T" init -q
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
T=$(mktemp -d); git -C "$T" init -q; echo x > "$T/f.py"
run() { printf '{"hook_event_name":"Stop","session_id":"S1","cwd":"%s"%s}' "$T" "${1:-}" | bash "$H"; }
first=$(run); second=$(run); echo y >> "$T/f.py"; third=$(run)
if printf '%s' "$first" | grep -q '/code-review' && ! printf '%s' "$first" | grep -q 'QUICK CHECK' \
   && [ -z "$second" ] && printf '%s' "$third" | grep -q '/code-review'; then
  ok "unchanged state is quiet; a new edit asks again"
else
  bad "skip when unchanged"
fi

# 14. A finished review pass records its state: its own fixes do not trigger a
#     review on the next turn, and a new untracked file still counts as a change.
echo z >> "$T/f.py"; active=$(run ',"stop_hook_active":true'); after=$(run)
echo n > "$T/new.py"; untracked=$(run)
if [ -z "$active" ] && [ -z "$after" ] && printf '%s' "$untracked" | grep -q '/code-review'; then
  ok "a finished review records its state; a new file asks again"
else
  bad "review-pass state or untracked change"
fi

# 14b. Small code change since the last reviewed state -> ask the user, full or
#      quick. The first stop of a session (test 13) must not offer the choice.
echo q >> "$T/f.py"; small=$(run)
if printf '%s' "$small" | valid_json && printf '%s' "$small" | grep -q 'AskUserQuestion' \
   && printf '%s' "$small" | grep -q 'only 1 lines of non-test code in 1 file' && printf '%s' "$small" | grep -q 'QUICK CHECK'; then
  ok "a small change since the last review asks full or quick"
else
  bad "small-change tier"
fi

# 14b2. Tests and docs do not size a change: two lines of code with a 30-line test and a doc edit still asks.
mkdir -p "$T/tests"; echo q2 >> "$T/f.py"; echo q3 >> "$T/f.py"
for i in $(seq 1 30); do echo "assert $i"; done > "$T/tests/test_f.py"; echo words > "$T/notes.md"
sized=$(run)
if printf '%s' "$sized" | grep -q 'AskUserQuestion' && printf '%s' "$sized" | grep -q 'only 2 lines of non-test code in 1 file'; then
  ok "test and doc lines do not make a change large"
else
  bad "test or doc lines counted toward the size"
fi

# 14c. A large change since the last reviewed state -> full review, no choice.
for i in $(seq 1 30); do echo "line $i"; done >> "$T/f.py"; large=$(run)
if printf '%s' "$large" | grep -q '/code-review' && ! printf '%s' "$large" | grep -q 'AskUserQuestion'; then
  ok "a large change since the last review forces the full review"
else
  bad "large change offered the quick check"
fi

# 14d. The threshold is the total over files: two files, 12 lines each.
for i in $(seq 1 12); do echo "a $i"; done >> "$T/f.py"; for i in $(seq 1 12); do echo "b $i"; done >> "$T/new.py"
spread=$(run)
! printf '%s' "$spread" | grep -q 'AskUserQuestion' && printf '%s' "$spread" | grep -q '/code-review' \
  && ok "lines are summed across files" || bad "per-file line count"

# 14e. Only a doc changed since the last reviewed state, with code still
#      uncommitted -> the cheap docs branch, not a re-review of the code.
echo note > "$T/notes.md"; docs=$(run)
printf '%s' "$docs" | grep -q 'documentation only' && ! printf '%s' "$docs" | grep -q '/code-review' \
  && ok "a doc edit on top of reviewed code takes the docs branch" || bad "doc edit re-reviewed the code"

# 14f. A state file from the older one-word format has no tree to compare
#      against -> full review, no choice.
for f in "$AUTO_REVIEW_STATE_DIR"/S1-*; do printf 'oldformatfingerprint\n' > "$f"; done
echo o >> "$T/f.py"; old=$(run)
printf '%s' "$old" | grep -q '/code-review' && ! printf '%s' "$old" | grep -q 'AskUserQuestion' \
  && ok "an old-format state file falls back to the full review" || bad "old-format state"

# 14g. One review per user turn. After a prompt, the first stop asks; a later
#      stop of the same turn (the review's own fixes, made after a pause for
#      background reviewers, so without stop_hook_active) is let through, even
#      when it is large. A notification is not a new turn. A new prompt is.
prompt() { printf '{"hook_event_name":"UserPromptSubmit","session_id":"S1","cwd":"%s","prompt":"%s"}' "$T" "$1" | bash "$H"; }
p1=$(prompt 'fix the thing'); echo t1 >> "$T/f.py"; asked=$(run)
for i in $(seq 1 30); do echo "fix $i"; done >> "$T/f.py"; fixes=$(run)
n1=$(prompt '<task-notification> a reviewer finished'); echo t2 >> "$T/f.py"; after_note=$(run)
n2=$(prompt '\n<system-reminder>\n[SYSTEM NOTIFICATION - NOT USER INPUT]'); echo t3 >> "$T/f.py"; after_note2=$(run)
sleep 1; p2=$(prompt 'now another change'); echo t4 >> "$T/f.py"; next_turn=$(run)
if [ -z "$p1$n1$n2$p2" ] && [ -n "$asked" ] && [ -z "$fixes" ] && [ -z "$after_note" ] && [ -z "$after_note2" ] && [ -n "$next_turn" ]; then
  ok "one review per user turn; a notification is not a new turn"
else
  bad "review asked twice in one turn, or a new turn not asked"
fi
# ...and the state those quiet stops recorded is the baseline for the next turn:
# one line since then is a small change, not everything since the review.
printf '%s' "$next_turn" | grep -q 'only 1 lines of non-test code in 1 file' \
  && ok "the review's own fixes become the reviewed state" || bad "quiet stops did not record the state"

# 15. The fingerprint never touches the repository's real index.
git -C "$T" add f.py; before=$(git -C "$T" diff --cached --name-only); echo w >> "$T/f.py"; run >/dev/null
[ "$(git -C "$T" diff --cached --name-only)" = "$before" ] && [ -z "$(git -C "$T" diff --cached --name-only -- new.py)" ] \
  && ok "real index untouched" || bad "fingerprint changed the real index"
rm -rf "$T"

# 16. Another session asks again for the same state.
T=$(mktemp -d); git -C "$T" init -q; echo x > "$T/f.py"
printf '{"hook_event_name":"Stop","session_id":"A","cwd":"%s"}' "$T" | bash "$H" >/dev/null
out=$(printf '{"hook_event_name":"Stop","session_id":"B","cwd":"%s"}' "$T" | bash "$H")
rm -rf "$T"
printf '%s' "$out" | grep -q '/code-review' && ok "a new session asks again" || bad "session keying"

# 17. REGRESSION: the same repo seen from a subfolder is the same state. Keyed by
#     cwd, a session moving between folders was asked again for an unchanged repo.
T=$(mktemp -d); git -C "$T" init -q; mkdir -p "$T/sub"; echo x > "$T/sub/f.py"
printf '{"hook_event_name":"Stop","session_id":"C","cwd":"%s"}' "$T" | bash "$H" >/dev/null
out=$(printf '{"hook_event_name":"Stop","session_id":"C","cwd":"%s/sub"}' "$T" | bash "$H")
rm -rf "$T"
[ -z "$out" ] && ok "a subfolder of the same repo is the same state" || bad "keyed by cwd, not the repo"

exit $fail
