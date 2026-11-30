# Auto-review hook

**Get a review automatically after every coding turn.**

A small script that runs when the agent finishes a turn. If the agent changed
code, it asks for one review pass (correctness first, then
[simplify](../simplify/)) before the agent hands back to you. If only
documentation changed, it asks for a quick re-read instead, or nothing at all.

Available for:
- **Codex** ([`codex/`](codex/)): a Codex lifecycle hook (Python)
- **Claude Code** ([`claude/`](claude/)): a Claude Code `Stop` hook (bash)

These are hooks, not skills, so they're installed differently (see below).

## Good for

- Making sure every change to your analysis or model code gets a second look,
  without having to ask for it each time

## Codex version

### Install

Requirements: macOS, Python 3, Git, and a Codex version that supports hooks.

```sh
mkdir -p "$HOME/.codex/hooks"
cp coding/auto-review/codex/auto-review.py "$HOME/.codex/hooks/auto-review.py"
cp coding/auto-review/codex/hooks.json "$HOME/.codex/hooks.json"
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
| `CODEX_AUTO_REVIEW_MAX_CANDIDATES` | `50` | Most changed paths considered in one turn |
| `CODEX_AUTO_REVIEW_MAX_FILE_BYTES` | `26214400` | Largest file the hook will inspect |
| `CODEX_AUTO_REVIEW_MAX_DISPLAY_PATHS` | `40` | Most changed paths listed in the review request |
| `CODEX_AUTO_REVIEW_STATE_TTL_DAYS` | `7` | Age after which old hook state is deleted |
| `CODEX_AUTO_REVIEW_STATE_DIR` | `~/Library/Caches/CodexAutoReview/state` | Where the hook keeps its temporary state |

## Claude Code version

### Install

Requirements: bash, Git and `shasum` (all standard on macOS and most Linux
systems). The review pass uses Claude Code's bundled
[`/code-review`](https://code.claude.com/docs/en/code-review-local) and
[`/simplify`](https://code.claude.com/docs/en/commands) skills, which come
with Claude Code; see [bundled skills](https://code.claude.com/docs/en/skills#bundled-skills).

```sh
mkdir -p "$HOME/.claude/hooks"
cp coding/auto-review/claude/auto-review.sh "$HOME/.claude/hooks/auto-review.sh"
```

Then add the `Stop` hook to `~/.claude/settings.json`.
[`settings.example.json`](claude/settings.example.json) shows the entry,
with a 60-second timeout and the status line "Sizing the self-review". If your
settings file already has a `"hooks"` section, add the `Stop` entry to it
rather than replacing the file.

### How it behaves

- **Sized to the change.** If code changed, it asks for `/code-review` and
  `/simplify` over the whole uncommitted diff, a check of the docs that
  describe the changed behaviour, and the project's linters and tests. If only
  documentation changed (`.md`, `.txt`, `.rst`), it asks for a quick re-read
  with no subagent. Build files that look like text, such as
  `requirements.txt` or `CMakeLists.txt`, count as code.
- **Quiet when nothing changed.** It fingerprints the repository's files and
  stays silent when they match what it last asked about, or what the last
  review left, in the same session. Question-only turns can always finish
  without a review.
- **No loops.** When the review pass itself finishes, the hook lets it stop.
- **Leaves Git alone.** The fingerprint uses a temporary index, so your staged
  changes are never touched.

### Settings

| Variable | Default | Purpose |
| --- | --- | --- |
| `AUTO_REVIEW_STATE_DIR` | `$TMPDIR/claude-auto-review` | Where the hook keeps its per-session fingerprints |

### Tests

```sh
bash coding/auto-review/claude/auto-review.test.sh
```

The tests cover each branch, the JSON output, the quiet-when-unchanged logic
and that the real Git index isn't modified. They need Python only as a JSON
checker.
