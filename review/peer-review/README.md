# Peer review

**Get a second, independent opinion from another AI.**

One agent reviewing its own work tends to miss the same things twice. This
skill sets up a structured review between two agents: the lead agent reviews
and makes focused fixes, while a second reviewer challenges the work without
editing it. They go back and forth until both approve the same version of the
work, or until they report a clear disagreement for you to settle.

Available for:
- **Codex** ([`codex/`](codex/)): Codex fixes, with Claude, Gemini or another
  Codex agent as the second reviewer.
- **Claude Code** ([`claude/`](claude/)): Claude fixes and Gemini reviews. The
  skill is named `review-with-gemini`.

## Good for

- Checking a SQL query, notebook or analysis script before results go out
- Challenging a model write-up, methodology note or plan document
- High-stakes milestones in a larger build

## How to use it

With another Codex agent as the reviewer:

```text
Use $peer-review Codex to review analysis/attribution_model.py. Fix confirmed
problems, but don't change what the analysis is meant to do.
```

With Claude or Gemini as the reviewer:

```text
Use $peer-review Claude to review docs/methodology.md.
```

With Claude Code leading and Gemini as the reviewer:

```text
/review-with-gemini docs/methodology.md
```

In this version Claude calls Gemini itself through the Antigravity `agy`
command-line tool, so there is nothing to paste between the two and no shared
handoff file.

## Requirements

### Codex version

- **Codex as reviewer:** needs Codex's sub-agent support; the reviewer runs
  as a fresh Codex sub-agent (`spawn_agent`).
- **Claude or Gemini as reviewer:** you run the reviewer yourself in a second
  session, either Claude Code, or Gemini (or Claude) in Google Antigravity.
  Codex gives you one kickoff prompt to paste into it. After that the two
  sessions take turns through a shared handoff file, each checking it every 30
  seconds, so you don't pass anything else between them. Both need to be able
  to read the files under review, and the reviewer needs to be able to add to
  the handoff file.
- When the reviewer can't talk to Codex directly, the two exchange findings
  through a shared Markdown file that records every finding and approval, so
  the review survives across turns. It's a working file, so keep it out of
  your project's git history (for example, add `*_Review_Handoff*.md` to
  `.gitignore`).

### Claude Code version

- **Prerequisite:** the Antigravity `agy` command-line tool, signed in. Get
  it by installing the
  [Google Antigravity extension](https://marketplace.visualstudio.com/items?itemName=Google.google-antigravity)
  in VS Code, then clicking its icon in the Activity Bar and signing in; the
  extension installs `agy` on first launch
  ([setup guide](https://antigravity.google/docs/ide/extensions/vscode)).
  Without VS Code, install the CLI directly instead, then run `agy` once to
  sign in:

  ```sh
  curl -fsSL https://antigravity.google/cli/install.sh | bash
  ```

  Either way, check it with `agy --version` in a terminal.
  In a cloud session, where `agy` isn't installed, Claude can install it in the
  sandbox with your go-ahead. You still sign in with your own Google account
  through the link or code it shows you; Claude never asks for a password or
  token.
- The Claude Code [auto-review hooks](../auto-review/) run this skill before
  every push, and a push goes through only once Gemini has approved it, or
  when you start a message with **override push gate**.
- Runs in Claude Code only (on your computer or in a cloud session), not in
  the Claude app, because it has to run `agy`, so it isn't in the Claude app
  release. The content under
  review is sent to Gemini.
- Gemini never works in your real repository. In both modes it gets a
  throwaway copy of your files that leaves out ignored files such as `.env`,
  credentials and generated outputs, since it can read anything in its
  workspace.
- By default Gemini only reads (Static mode). If running checks would
  strengthen the review, Claude asks before switching to Executing mode.
  Executing mode is not contained: an allowed interpreter such as `python3`
  can run any code with your permissions, and Gemini's sandbox did not stop it
  writing outside the copy. After every Executing call the skill checks that
  your repository's files (tracked and untracked, but not ignored ones) are
  unchanged and stops if they are not. It cannot check files outside the
  repository.
- Before the review starts, Claude checks that `agy` is installed and signed
  in (`agy --version`, `agy models`), so a sign-in problem shows up before
  any review work is done.
- The fingerprint, the throwaway copy and the change check are done by a
  small script, [`claude/scripts/review-tools.sh`](claude/scripts/review-tools.sh),
  which has its own tests (`bash claude/scripts/review-tools.test.sh`). It
  needs bash, Git, `tar`, and `shasum` or `sha256sum`.
- Install it as `~/.claude/skills/review-with-gemini/`: copy the contents of
  [`claude/`](claude/) there, or use the Claude Code loop in
  [INSTALL.md](../../INSTALL.md), which uses the skill's own name.
