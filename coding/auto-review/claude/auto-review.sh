#!/usr/bin/env bash
# Global Stop hook: after a real task completes, force one cheap self-check.
# Emits {"decision":"block","reason":...} to make Claude check before stopping.
#
# The stop check is deliberately CHEAP: the detailed passes (code-review,
# simplify, review-with-gemini) run at the commit and push gates in
# review-gate.sh, once per unit of work, instead of at every stop.
#   dirty repo, code touched -> quick check: re-read, linters, relevant tests
#   dirty repo, docs only    -> inline re-read of the diff
#   clean / not a repo       -> generic quick check, model self-classifies
# Every branch keeps the read-only escape hatch. A dirty tree is NOT proof this
# turn changed anything (the files may predate the session), so the model is
# always allowed to stop when it made no changes.
#
# In a git repo the hook also stays QUIET when nothing changed: it fingerprints
# the working state (tracked and untracked files, through a throwaway index) and
# lets the stop through when that matches the state it last asked about, or that
# a finished review pass left, in this session. Without this it fired on every
# turn of a session with uncommitted work, question-only turns included.
#
# No jq dependency: stdin is parsed with grep, and JSON emitted with printf.

input=$(cat)

# Empty stdin (pipe error / unexpected invocation): don't inject a spurious
# review -> allow the stop.
[ -z "$input" ] && exit 0

field() { # the string value of a top-level JSON field, or empty
  printf '%s' "$input" | grep -Eo "\"$1\"[[:space:]]*:[[:space:]]*\"[^\"]*\"" | head -1 | sed -E 's/.*:[[:space:]]*"([^"]*)"/\1/'
}
session=$(field session_id)
state_dir="${AUTO_REVIEW_STATE_DIR:-${TMPDIR:-/tmp}/claude-auto-review}"
save() { mkdir -p "$state_dir" && printf '%s\n' "$2" > "$1"; } # save <file> <value>

# One review per user turn. The same script also runs on UserPromptSubmit, where
# it only stamps a new turn id (and prints nothing: that hook's output would go
# into the conversation). A stop that asks for a review notes the turn it asked
# in; later stops of the SAME turn are the review's own fixes -- typically made
# after a pause for background reviewers, which arrives without
# stop_hook_active -- and are let through. A prompt that is a background-task
# or agent notification is not a user turn and keeps the turn id. Without the
# UserPromptSubmit hook there is no turn id and nothing is let through.
# review-gate.sh reads the same turn file.
turn_file="$state_dir/${session:-nosession}.turn"
if [ "$(field hook_event_name)" = "UserPromptSubmit" ]; then
  if ! printf '%s' "$input" | grep -Eq '"prompt"[[:space:]]*:[[:space:]]*"([[:space:]]|\\n)*(<task-notification|<system-reminder|\[SYSTEM NOTIFICATION|Another Claude session)'; then
    t="$(date +%s)-$RANDOM"; save "$turn_file" "$t"
    # Log how each new turn began (its first 80 characters; the last 50 turns),
    # so a notification format the filter above misses can be found and added.
    { printf '%s %s\n' "$t" "$(printf '%s' "$input" | grep -Eo '"prompt"[[:space:]]*:[[:space:]]*"([^"\\]|\\.){0,80}' | head -1 | sed -E 's/^"prompt"[[:space:]]*:[[:space:]]*"//')" \
      >> "$state_dir/${session:-nosession}.turn-log"
      tail -n 50 "$state_dir/${session:-nosession}.turn-log" > "$state_dir/${session:-nosession}.turn-log.tmp" \
        && mv "$state_dir/${session:-nosession}.turn-log.tmp" "$state_dir/${session:-nosession}.turn-log"; } 2>/dev/null
    # Only the user can lift the push gate's Gemini check, by starting a prompt
    # with these words; it holds for that turn (review-gate.sh reads it).
    printf '%s' "$input" | grep -Eqi '"prompt"[[:space:]]*:[[:space:]]*"([[:space:]]|\\n)*override push gate' && save "$state_dir/${session:-nosession}.gate-override" "$t"
  fi
  exit 0
fi

# Determine the working dir from the Stop JSON's "cwd" field so we can inspect
# git state rather than trusting the model to self-classify what it changed.
cwd=$(field cwd)
top=""; [ -n "$cwd" ] && top=$(git -C "$cwd" rev-parse --show-toplevel 2>/dev/null)
# keyed by the repository's top level, not cwd: a session that moves between subfolders is still one repo
state="$state_dir/${session:-nosession}-$(printf '%s' "${top:-$cwd}" | shasum | cut -c1-12)"

# The working state's fingerprint: a tree hash of every tracked and untracked,
# non-ignored file, written through a throwaway index so the real one is never
# touched. The state file is already per repository, so the tree is the whole
# fingerprint, and the next stop can diff it to see which files changed. Empty
# outside a git repo or when git fails (the hook then just asks).
fingerprint() {
  [ -n "$top" ] || return 0
  local idx real; idx=$(mktemp) || return 0
  # a copy of the real index keeps its stat cache, so only changed files are hashed.
  # The hashed blobs do land in the repository's object store (git gc prunes them).
  real=$(git -C "$top" rev-parse --path-format=absolute --git-path index 2>/dev/null)
  if [ -f "$real" ]; then cp "$real" "$idx"; else rm -f "$idx"; fi
  # :/ is the repository root. If git add fails (an unreadable file, a nested
  # repo with no commits) this prints nothing, so the hook asks every time
  # instead of storing a fingerprint that never changes.
  GIT_INDEX_FILE="$idx" git -C "$top" add -A :/ 2>/dev/null \
    && GIT_INDEX_FILE="$idx" git -C "$top" write-tree 2>/dev/null
  rm -f "$idx"
}
turn=""; [ -f "$turn_file" ] && turn=$(cat "$turn_file")
now=$(fingerprint)
last=""; [ -f "$state" ] && read -r last _ < "$state"

# Detect "stop_hook_active": true (tolerant of whitespace). If present, the
# review pass is what's ending -> let it stop, no infinite loop, and record the
# state it left so its own fixes do not trigger a review on the next turn.
if printf '%s' "$input" | grep -Eq '"stop_hook_active"[[:space:]]*:[[:space:]]*true'; then
  [ -n "$now" ] && save "$state" "$now"
  exit 0
fi

if [ -n "$now" ]; then
  # Nothing changed since the state last asked about or reviewed: let it stop.
  [ "$last" = "$now" ] && exit 0
  # A review was already asked for in this user turn: these are its own fixes.
  if [ -n "$turn" ] && [ "$(cat "$state.asked" 2>/dev/null)" = "$turn" ]; then
    save "$state" "$now"
    exit 0
  fi
  [ -n "$turn" ] && save "$state.asked" "$turn"
  save "$state" "$now"
fi

# The quick check shared by the code branch and the no-repo fallback.
reason_quick="do a QUICK CHECK, no subagents: re-read the lines you changed this turn for correctness, update any doc those lines make stale, and run the linters and the relevant tests for the changed files. Do NOT launch a review subagent and do NOT invoke the code-review, simplify or review-with-gemini skills here: they run at the commit and push review gates (review-gate.sh)."
reason_end="After the check, end your turn with the complete answer for the user (anything the check found and fixed), so it is the last thing they read; if the turn needed no check, add nothing."
# Fallback when there is no git repo to inspect: the model classifies its own
# turn. Outside a repo there is no commit gate to defer to, so this stays the
# quick check too; the detailed review is for code that will be committed.
reason="Before finishing, check the work you just completed this turn. If you made no concrete changes (a question-only or read-only turn), or you already checked this turn, simply stop. Otherwise, if you changed code, $reason_quick If you changed only docs or config, re-read your own diff for correctness and verbosity and fix what you find. $reason_end"

if [ -n "$top" ]; then
  # -uall expands untracked DIRECTORIES into their files. Without it a new
  # tree lands as a bare "?? .claude/" entry, which has no extension to
  # classify and would misread a pile of docs as code.
  changed=$(git -C "$cwd" status --porcelain -uall 2>/dev/null)
  if [ -n "$changed" ]; then
    # porcelain v1 is "XY path", or "XY orig -> new" for renames; paths with
    # odd characters arrive quoted. Take the rename TARGET and unquote.
    paths=$(printf '%s\n' "$changed" | sed -E 's/^.{3}//; s/^.* -> //; s/^"(.*)"$/\1/' | grep -v '^$')
    # Since the last asked-about or reviewed state, decide WHICH check runs from
    # the files that changed since then (the diff of the two recorded trees),
    # not from everything uncommitted.
    if [ -n "$last" ] && [ -n "$now" ] && git -C "$cwd" cat-file -e "$last^{tree}" 2>/dev/null; then
      delta=$(git -C "$cwd" -c core.quotepath=off diff --name-only --no-renames "$last" "$now" 2>/dev/null)
      [ -n "$delta" ] && paths=$delta
    fi
    # A path that is not a known doc extension makes this a code turn. Files
    # with no extension at all (Makefile, a bare script) count as code. The
    # second test rescues operational files that wear a doc extension:
    # requirements.txt and CMakeLists.txt are build inputs, not prose.
    if printf '%s\n' "$paths" | grep -qivE '\.(md|markdown|txt|rst)$' \
       || printf '%s\n' "$paths" | grep -qiE '(^|/)(requirements[^/]*|constraints[^/]*|CMakeLists)\.txt$'; then
      reason="This repository has uncommitted code changes. If you made no concrete changes this turn, or you already checked this exact state, simply stop. Otherwise $reason_quick $reason_end"
    else
      reason="This turn changed documentation only. Do a CHEAP inline check before finishing: re-read the diff you just wrote for factual errors, for instructions that contradict each other or the surrounding docs, and for anything longer than it needs to be, then fix what you find. If the docs contain commands, verify they run. Do NOT launch a review subagent and do NOT invoke the code-review or simplify skills for a docs-only change; the point of this branch is that it costs seconds. If you made no changes this turn, simply stop. After the review, end your turn with the complete answer for the user (the findings, plus any fixes the review made), so it is the last thing they read; if the turn needed no review, add nothing."
    fi
  fi
fi

# INVARIANT: every reason* value must be a single-line literal with no " or \, so
# this raw interpolation stays valid JSON (no portable in-shell escaper here).
# Enforced by auto-review.test.sh, not at runtime.
printf '{"decision":"block","reason":"%s"}\n' "$reason"
