# Auto-review hooks

**Get your code reviewed automatically, without asking each time.**

Small scripts that make the agent review its own work before handing it back.

Available for:
- **Codex** ([`codex/`](codex/)): a Codex lifecycle hook (Python). When a turn
  changed code, it asks for one review pass (correctness first, then
  [simplify](../simplify/)) before the agent hands back to you.
- **Claude Code** ([`claude/`](claude/)): bash hooks that review at three
  points: a quick self-check when Claude stops, a code review before each
  commit, and a Gemini review before each push.

These are hooks, not skills, so they're installed differently (see below).

## Skills the hooks need

The hooks don't review anything themselves: they tell the agent which skills
to run. Install these before turning the hooks on.

| Hook | Skill | Where it comes from | Used for | If it's missing |
| --- | --- | --- | --- | --- |
| Codex | `simplify` | This repo: [review/simplify](../simplify/) (install as shown in [INSTALL.md](../../INSTALL.md)) | The clean-up step of every review | The hook still asks for `$simplify`, so that step can't run |
| Claude Code | `/code-review` | Built into Claude Code ([docs](https://code.claude.com/docs/en/code-review-local)) | The review before each commit | Comes with Claude Code; older versions may lack it |
| Claude Code | `/simplify` | Built into Claude Code ([docs](https://code.claude.com/docs/en/commands)) | The clean-up before each push | Comes with Claude Code; older versions may lack it |
| Claude Code | `review-with-gemini` | This repo: [review/peer-review](../peer-review/), installed as `~/.claude/skills/review-with-gemini/`, plus the `agy` tool set up as described there | The Gemini review before each push | No push goes through until you start a message with **override push gate** |

Claude Code's built-in `/simplify` is a different skill from this repo's
Codex `simplify`. The Claude Code hooks don't use the repo's version.

## Good for

- Making sure every change to your analysis or model code gets a second look,
  without having to ask for it each time

## Codex version

### Install

Requirements: Python 3, Git, and a Codex version that supports hooks. It's
written for macOS. On Linux it works, but keeps its state under
`~/Library/Caches` unless you set `CODEX_AUTO_REVIEW_STATE_DIR`.

```sh
mkdir -p "$HOME/.codex/hooks"
cp review/auto-review/codex/auto-review.py "$HOME/.codex/hooks/auto-review.py"
cp review/auto-review/codex/hooks.json "$HOME/.codex/hooks.json"
```

`hooks.json` is a complete example configuration and the last command
replaces any existing one. If you already use other hooks, merge its
`UserPromptSubmit` and `Stop` entries into your file by hand instead.

Then open `/hooks` in Codex and trust the new hook definition; Codex skips
hooks you haven't trusted. Install the [simplify](../simplify/) skill too,
since the review uses it.

### How it behaves

- At the start of a turn it records a small snapshot of the repository's Git
  state; at the end it compares.
- It only asks for a review when it is sure source or executable code changed,
  and it ignores documentation-only changes.
- If anything goes wrong inside the hook, it lets Codex finish normally rather
  than blocking.

### Settings

Optional environment variables:

| Variable | Default | Purpose |
| --- | ---: | --- |
| `CODEX_AUTO_REVIEW_MAX_CANDIDATES` | `50` | Most changed paths considered in one turn; with more, the hook skips that turn's review |
| `CODEX_AUTO_REVIEW_MAX_FILE_BYTES` | `26214400` | Largest file the hook will inspect |
| `CODEX_AUTO_REVIEW_MAX_DISPLAY_PATHS` | `40` | Most changed paths listed in the review request |
| `CODEX_AUTO_REVIEW_STATE_TTL_DAYS` | `7` | Age after which old hook state is deleted |
| `CODEX_AUTO_REVIEW_STATE_DIR` | `~/Library/Caches/CodexAutoReview/state` | Where the hook keeps its temporary state |

## Claude Code version

The Claude Code version splits the work by cost: a quick self-check when
Claude stops, a code review before each commit, and a Gemini review before
each push.

### Install

Requirements: bash, Git and `shasum` (all standard on macOS and most Linux
systems); no `jq` needed. The reviews use Claude Code's bundled
[`/code-review`](https://code.claude.com/docs/en/code-review-local) and
[`/simplify`](https://code.claude.com/docs/en/commands) skills, which come
with Claude Code; see [bundled skills](https://code.claude.com/docs/en/skills#bundled-skills).
The push review uses the `review-with-gemini` skill, which is part of this
repository: it's the Claude Code version of [peer review](../peer-review/), in
`review/peer-review/claude/`. Install it as
`~/.claude/skills/review-with-gemini/` and set up `agy` as described on that
page. It is required for pushing: without the skill or a working `agy`, Gemini
can't approve, so every push stops until you start a message with
**override push gate**. If you don't want a Gemini review, leave out the
`PreToolUse` entry below; that also removes the commit review.

```sh
mkdir -p "$HOME/.claude/hooks"
cp review/auto-review/claude/auto-review.sh review/auto-review/claude/review-gate.sh "$HOME/.claude/hooks/"
```

Then register the scripts in `~/.claude/settings.json`:
[`settings.example.json`](claude/settings.example.json) has all three entries.

- `Stop` runs `auto-review.sh`: the quick self-check.
- `PreToolUse` on `Bash` runs `review-gate.sh`: the commit and push gates.
- `UserPromptSubmit` runs `auto-review.sh` too: it marks the start of each of
  your turns, which both scripts use to tell what was already reviewed.

If your settings file already has a `"hooks"` section, add these entries to it
rather than replacing the file.

### How it behaves

**When Claude stops** (`auto-review.sh`):

- If code changed, Claude re-reads the changed lines and runs the linters and
  the relevant tests. If only documentation changed (`.md`, `.txt`, `.rst`),
  it re-reads the diff. No review skills run here.
- Outside a Git repository it can't see what changed, so it asks Claude to
  check its own work at every stop; Claude simply stops if it changed
  nothing. In a repository it asks once at the first stop of a session, even
  when nothing has changed yet.
- It asks once per turn, stays quiet when the files match what it last asked
  about, and never touches your staged changes (it fingerprints through a
  temporary index).

**Before a commit** (`review-gate.sh`):

- The first commit of each of your turns is stopped once. Claude runs
  `/code-review` at medium effort over what is being committed, fixes the
  findings, updates docs the change made stale, and runs the linters and
  tests. Then the same commit goes through, and so do the turn's later
  commits.
- Only real commits count: dry runs, `--help`, and the words appearing in a
  message, a comment or a file written by a heredoc are let through.

**Before a push** (`review-gate.sh`):

- The first push of a turn is stopped. Uncommitted work is committed first
  (through the commit gate) or set aside. Then Gemini reviews the commits being
  pushed with `review-with-gemini` in read-only (Static) mode, for up to 3
  rounds, followed by `/simplify` and the tests. Every commit made during the
  push review gets its own code review.
- Claude records Gemini's approval in a small file. The push goes through only
  when that approval checks out:
  - it was made in this turn;
  - the push runs on its own, as the first command, in the repository the
    approval names (the session folder, or the one `git -C` names), and pushes
    only the current branch (tags must point into it);
  - the approved commit includes everything committed before the push review
    began, and every later commit passed its own commit review (no merges or
    cherry-picks);
  - the reviewed range starts at a commit the remote already holds, and every
    changed file was in the reviewed list;
  - the gate rebuilds the reviewed files from the approved commit, recomputes
    the review fingerprint, and finds Gemini's `APPROVE <fingerprint>` in its
    actual output.
- If Gemini can't approve, Claude stops and tells you. Only you can let that
  push through, by starting your next message with **override push gate**. It
  counts for that turn only.
- Pushing tags whose commits the remote already has needs no review.

### Limits

The gate reads the command text; it is not a shell parser. It does not see git
started from a string (`bash -c`, `eval`) or a script, git run by a tool other
than Bash, or deliberately disguised spellings such as `\git`. A push run in another
repository with `git -C <dir>` is judged in that repository (the approval record
names its repository); one that starts with `cd` is refused for an approval. The approval
record is a file Claude writes, so the gate guards against mistakes, not
against a model that sets out to forge it. If a hook times out, Claude Code
lets the command through.

### Settings

| Variable | Default | Purpose |
| --- | --- | --- |
| `AUTO_REVIEW_STATE_DIR` | `$TMPDIR/claude-auto-review` (or `/tmp/claude-auto-review` if `TMPDIR` isn't set) | Where both scripts keep their per-session state, including `<session>.turn-log`, which records the first 80 characters of each prompt that started a turn |
| `REVIEW_TOOLS` | found under `~/.claude/skills` or `~/.claude/plugins` | Path to `review-with-gemini`'s `scripts/review-tools.sh` |

### Tests

```sh
bash review/auto-review/claude/tests/auto-review.test.sh
bash review/auto-review/claude/tests/review-gate.test.sh
```

They need Python only as a JSON checker. The approval tests use this repo's
copy of `review-with-gemini`'s `review-tools.sh` (or `REVIEW_TOOLS`, if set).
