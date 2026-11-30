#!/usr/bin/env bash
# Global Stop hook: after a real task completes, force one self-review pass.
# Emits {"decision":"block","reason":...} to make Claude review before stopping.
#
# The review is SIZED TO WHAT CHANGED, because a stop hook that demands a
# multi-minute subagent pass for a one-line doc edit is one people turn off:
#   dirty repo, code touched -> /code-review + /simplify over the diff
#   dirty repo, docs only    -> cheap inline re-read, no subagent, no skills
#   clean / not a repo       -> generic reason, model self-classifies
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
# No jq on this machine, so stdin is parsed with grep and JSON emitted with printf.

input=$(cat)

# Empty stdin (pipe error / unexpected invocation): don't inject a spurious
# review -> allow the stop.
[ -z "$input" ] && exit 0

field() { # the string value of a top-level JSON field, or empty
  printf '%s' "$input" | grep -Eo "\"$1\"[[:space:]]*:[[:space:]]*\"[^\"]*\"" | head -1 | sed -E 's/.*:[[:space:]]*"([^"]*)"/\1/'
}

# Determine the working dir from the Stop JSON's "cwd" field so we can inspect
# git state rather than trusting the model to self-classify what it changed.
cwd=$(field cwd)
session=$(field session_id)

# The working state's fingerprint: a tree hash of every tracked and untracked,
# non-ignored file, written through a throwaway index so the real one is never
# touched. Empty outside a git repo or when git fails (the hook then just asks).
fingerprint() {
  [ -n "$cwd" ] && git -C "$cwd" rev-parse --is-inside-work-tree >/dev/null 2>&1 || return 0
  local idx real; idx=$(mktemp) || return 0
  # a copy of the real index keeps its stat cache, so only changed files are hashed
  real=$(git -C "$cwd" rev-parse --path-format=absolute --git-path index 2>/dev/null)
  if [ -f "$real" ]; then cp "$real" "$idx"; else rm -f "$idx"; fi
  { GIT_INDEX_FILE="$idx" git -C "$cwd" add -A . 2>/dev/null \
      && printf '%s %s\n' "$(git -C "$cwd" rev-parse --show-toplevel)" \
                           "$(GIT_INDEX_FILE="$idx" git -C "$cwd" write-tree 2>/dev/null)"; } | shasum | cut -c1-40
  rm -f "$idx"
}
state_dir="${AUTO_REVIEW_STATE_DIR:-${TMPDIR:-/tmp}/claude-auto-review}"
# keyed by the repository's top level, not cwd: a session that moves between subfolders is still one repo
top=$(git -C "${cwd:-.}" rev-parse --show-toplevel 2>/dev/null || printf '%s' "$cwd")
state="$state_dir/${session:-nosession}-$(printf '%s' "$top" | shasum | cut -c1-12)"
now=$(fingerprint)

# Detect "stop_hook_active": true (tolerant of whitespace). If present, the
# review pass is what's ending -> let it stop, no infinite loop, and record the
# state it left so its own fixes do not trigger a review on the next turn.
if printf '%s' "$input" | grep -Eq '"stop_hook_active"[[:space:]]*:[[:space:]]*true'; then
  [ -n "$now" ] && mkdir -p "$state_dir" && printf '%s\n' "$now" > "$state"
  exit 0
fi

# Nothing changed since the state last asked about or reviewed: let it stop.
if [ -n "$now" ] && [ -f "$state" ] && [ "$(cat "$state")" = "$now" ]; then
  exit 0
fi
[ -n "$now" ] && mkdir -p "$state_dir" && printf '%s\n' "$now" > "$state"

# Fallback when there is no git repo to inspect: state both paths and let the
# model classify its own turn.
reason="Before finishing, review the work you just completed this turn. If you made no concrete changes (a question-only or read-only turn), or you already reviewed this turn, simply stop without reviewing. Otherwise: if you changed code, run the /code-review skill at medium effort over the diff to catch correctness bugs, then run the /simplify skill over the diff, and apply any fixes both surface; if you changed only docs or config, just re-read your own diff for correctness and verbosity and fix what you find, without launching a subagent. After the review, end your turn with the complete answer for the user (the findings, plus any fixes the review made), so it is the last thing they read; if the turn needed no review, add nothing."

if [ -n "$cwd" ] && git -C "$cwd" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  # -uall expands untracked DIRECTORIES into their files. Without it a new
  # tree lands as a bare "?? .claude/" entry, which has no extension to
  # classify and would misread a pile of docs as code.
  changed=$(git -C "$cwd" status --porcelain -uall 2>/dev/null)
  if [ -n "$changed" ]; then
    # porcelain v1 is "XY path", or "XY orig -> new" for renames; paths with
    # odd characters arrive quoted. Take the rename TARGET and unquote.
    paths=$(printf '%s\n' "$changed" | sed -E 's/^.{3}//; s/^.* -> //; s/^"(.*)"$/\1/' | grep -v '^$')
    # A path that is not a known doc extension makes this a code turn. Files
    # with no extension at all (Makefile, a bare script) count as code: the
    # conservative side of this branch is the expensive one, deliberately.
    # The second test rescues operational files that wear a doc extension --
    # requirements.txt and CMakeLists.txt are build inputs, not prose, and a
    # dependency bump is exactly the change that deserves the full pass.
    if printf '%s\n' "$paths" | grep -qivE '\.(md|markdown|txt|rst)$' \
       || printf '%s\n' "$paths" | grep -qiE '(^|/)(requirements[^/]*|constraints[^/]*|CMakeLists)\.txt$'; then
      reason="This repository has uncommitted code changes. If you made no concrete changes this turn, or you already reviewed this exact state, simply stop. Otherwise do the final pass AFTER your last edit and over the WHOLE uncommitted diff (git diff HEAD plus new files), not only this turn: run the /code-review skill at medium effort for correctness bugs, then the /simplify skill for code longer than needed, and apply the fixes; search the repository docs for every behaviour you changed (capability, architecture and verification docs, plans, READMEs, docstrings) and update what is stale; run the mechanical checks on the changed files (the linters the repository uses, a line-length check, the relevant test suites). If a fix edits a file after the review, re-check that edit. After the review, end your turn with the complete answer for the user (the findings, plus any fixes the review made), so it is the last thing they read; if the turn needed no review, add nothing."
    else
      reason="This turn changed documentation only. Do a CHEAP inline check before finishing: re-read the diff you just wrote for factual errors, for instructions that contradict each other or the surrounding docs, and for anything longer than it needs to be, then fix what you find. If the docs contain commands, verify they run. Do NOT launch a review subagent and do NOT invoke the code-review or simplify skills for a docs-only change; the point of this branch is that it costs seconds. If you made no changes this turn, simply stop. After the review, end your turn with the complete answer for the user (the findings, plus any fixes the review made), so it is the last thing they read; if the turn needed no review, add nothing."
    fi
  fi
fi

# INVARIANT: reason must be a single-line literal with no " or \, so this raw
# interpolation stays valid JSON (no portable in-shell escaper here). Enforced by
# auto-review.test.sh, not at runtime.
printf '{"decision":"block","reason":"%s"}\n' "$reason"
