# Installing the skills

Pick the section for the tool you use. Each skill also has its own page with
anything extra it needs (for example, the answer check needs an API key).

## Claude app (web, desktop, mobile)

Skills that need Claude Code (such as the Gemini peer review, which runs a
local command-line tool) aren't in the release; install them as shown under
Claude Code below.

1. Download the skill's zip from the
   [latest release](https://github.com/arviphd/ai-skills/releases/tag/skills).
2. In Claude, open **Customize → Skills**, click **+**, choose
   **Create skill → Upload a skill**, and select the zip.
3. Make sure code execution is turned on in **Settings → Capabilities**.

Skills you turn on in the Claude app also load in Claude Code when you sign in
with the same account.

To make a zip yourself from a clone of this repo, zip the skill's `claude/`
folder under the skill's own name (the folder inside the zip must match the
skill name):

```sh
mkdir -p /tmp/skill-zips
cp -R build/algo-tech-implementation/claude /tmp/skill-zips/algo-tech-implementation
(cd /tmp/skill-zips && zip -r algo-tech-implementation.zip algo-tech-implementation)
```

## Claude Code

Clone the repo, then copy every Claude skill into your personal skills folder.

macOS or Linux:

```sh
git clone https://github.com/arviphd/ai-skills.git
cd ai-skills
for d in */*/claude; do
  [ -f "$d/SKILL.md" ] || continue          # skip the auto-review hooks
  # install under the skill's own name (from SKILL.md), which can differ from the repo folder
  name=$(sed -n 's/^name:[[:space:]]*"\{0,1\}\([^"]*\)"\{0,1\}[[:space:]]*$/\1/p' "$d/SKILL.md" | head -1)
  mkdir -p "$HOME/.claude/skills/$name"
  cp -R "$d/." "$HOME/.claude/skills/$name/"
done
```

Windows (PowerShell):

```powershell
git clone https://github.com/arviphd/ai-skills.git
cd ai-skills
Get-ChildItem -Path *\*\claude -Directory |
  Where-Object { Test-Path (Join-Path $_.FullName 'SKILL.md') } |
  ForEach-Object {
    $name = (Select-String -Path (Join-Path $_.FullName 'SKILL.md') -Pattern '^name:\s*"?([^"\s]+)"?' |
             Select-Object -First 1).Matches[0].Groups[1].Value
    $dest = Join-Path $HOME ".claude\skills\$name"
    New-Item -ItemType Directory -Force -Path $dest | Out-Null
    Copy-Item -Recurse -Force -Path (Join-Path $_.FullName '*') -Destination $dest
  }
```

To install a single skill, copy just that skill's `claude/` folder to
`~/.claude/skills/<skill-name>/`, using the `name:` from its `SKILL.md` (the
Claude peer review, for example, is `review-with-gemini`). For a project-only install, use
`<project>/.claude/skills/<skill-name>/` instead.

## Codex

Clone the repo, then copy every Codex skill into your skills folder.

macOS or Linux:

```sh
git clone https://github.com/arviphd/ai-skills.git
cd ai-skills
for d in */*/codex; do
  [ -f "$d/SKILL.md" ] || continue          # skip the auto-review hooks
  name=$(basename "$(dirname "$d")")
  mkdir -p "$HOME/.agents/skills/$name"
  cp -R "$d/." "$HOME/.agents/skills/$name/"
done
```

Windows (PowerShell):

```powershell
git clone https://github.com/arviphd/ai-skills.git
cd ai-skills
Get-ChildItem -Path *\*\codex -Directory |
  Where-Object { Test-Path (Join-Path $_.FullName 'SKILL.md') } |
  ForEach-Object {
    $dest = Join-Path $HOME ".agents\skills\$($_.Parent.Name)"
    New-Item -ItemType Directory -Force -Path $dest | Out-Null
    Copy-Item -Recurse -Force -Path (Join-Path $_.FullName '*') -Destination $dest
  }
```

Codex picks up new skills automatically; restart it if one doesn't appear.
For a project-only install, copy into `<project>/.agents/skills/<skill-name>/`.

## Auto-review hooks

The [auto-review hooks](review/auto-review/) (Codex and Claude Code versions)
are installed separately; their page has the steps. They rely on skills, so
install those first:

- **Codex hook:** this repo's `simplify` skill, which the Codex loop above
  installs.
- **Claude Code hooks:** this repo's `review-with-gemini` skill, which the
  Claude Code loop above installs, plus the `agy` tool (see
  [peer review](review/peer-review/)). Claude Code's built-in `/code-review`
  and `/simplify` come with Claude Code.

## Updating

Pull the latest changes (`git pull`) and run the same copy commands again, or
download and upload the new zip in the Claude app.

The answer check keeps your TypeSafe API key inside its `SKILL.md`, and the
update replaces that file with the copy that has the placeholder. Put your key
back after updating, or leave `jev-check` out when you copy.
