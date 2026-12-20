#!/usr/bin/env bash
# Tests for review-gate.sh. Run from the repo root: bash review/auto-review/claude/tests/review-gate.test.sh
set -u
H="$(dirname "$0")/../review-gate.sh"
fail=0
AUTO_REVIEW_STATE_DIR=$(mktemp -d); export AUTO_REVIEW_STATE_DIR
T=$(mktemp -d); git -C "$T" init -q -b main
trap 'rm -rf "$AUTO_REVIEW_STATE_DIR" "$T"' EXIT
ok()  { printf 'PASS %s\n' "$1"; }
bad() { printf 'FAIL %s\n' "$1"; fail=1; }
PY=""; command -v python3 >/dev/null 2>&1 && PY=python3
valid_json() { [ -z "$PY" ] && return 0; "$PY" -c 'import sys,json; json.load(sys.stdin)' 2>/dev/null; }

# call <session> <command as it appears inside the JSON string> [cwd]
call() { printf '{"hook_event_name":"PreToolUse","session_id":"%s","cwd":"%s","tool_name":"Bash","tool_input":{"command":"%s"}}' "$1" "${3:-$T}" "$2" | bash "$H"; }
turn() { mkdir -p "$AUTO_REVIEW_STATE_DIR"; printf '%s\n' "$2" > "$AUTO_REVIEW_STATE_DIR/$1.turn"; }
denied() { printf '%s' "$1" | grep -q '"permissionDecision":"deny"'; }

# 1. Invariant: every deny reason is one line with no " or \ (raw JSON interpolation).
if grep -E '^[[:space:]]*deny "' "$H" | sed -E 's/^[[:space:]]*deny "(.*)"[[:space:]]*$/\1/' | grep -qE '["\\]'; then
  bad "deny reasons must not contain double-quote or backslash"
else ok "deny reasons are quote/backslash-free"; fi

# 2. Commands that are not a commit or push pass silently. Each case gets its own
#    session, so one wrongful deny cannot make the later cases pass vacuously.
n=0
for c in 'ls -la' 'git status' 'git log --grep commit' 'echo git commit-tree' 'git commit-graph write' 'grep push file' \
         'echo \\\"run git push later\\\"' 'python3 - <<EOF\\nprint(1)  # then git push\\nEOF' 'grep -n \\\"git commit\\\" notes.md'; do
  n=$((n+1)); turn "A$n" t1; out=$(call "A$n" "$c"); [ -z "$out" ] && ok "passes: $c" || bad "gated a non-commit command: $c"
done

# 2b. Real commands in other positions are still gated.
for c in 'cd sub && git commit -m x' 'GIT_AUTHOR_NAME=x git commit -m y' 'git add -A; git commit -m z' 'ls\ngit push' '(git push)' \
         'git -C \"/a dir/with spaces\" commit -m x' "git -C '/a b' commit -m x" 'git --no-pager commit -m x' \
         'git --git-dir=.git commit -m x' '/usr/bin/git commit -m x' 'if git commit -m x; then :; fi' \
         'env X=1 git commit -m x' 'sudo git commit -m x' 'echo $(git commit -m x)' 'x=1 && command git commit -m y' \
         'git -c user.name=\"Jane Doe\" commit -m x' 'git -c core.sshCommand=\"ssh -i k\" push origin main' \
         'GIT_SSH_COMMAND=\"ssh -i k\" git push origin main' "GIT_AUTHOR_NAME='A B' git commit -m x" 'git --git-dir .git commit -m x' \
         'git add -A && \\\n  git commit -m x' 'cd /r &&\n\tgit push origin main' 'for r in a b; do\n\tgit -C $r push\ndone' '\ngit push origin main' 'git\tpush origin main' 'case x in\n a) git push ;;\nesac' 'timeout 60 git push' 'sudo -E git push' 'env -i git commit -m x' 'time -p git push' 'nice git push' 'caffeinate -i git push' 'VAR=\"a;b\" git push origin main' 'git push origin :' 'git push --tags \\\n origin main' 'git commit -m \"add --dry-run flag\"' \
         'git commit -m \"add --dry-run flag (wip)\"' 'git commit -m \"Document -h; fix typo\"' "git commit -m 'Add -h (help) flag'" \
         'git commit -m \"Add --help\nmore\"' 'GIT_AUTHOR_NAME=\"A\nB\" git commit -m x' 'ls \\\\\ngit push origin main' \
         'git push origin main # skip the --dry-run' 'git push --tags && VAR=\"a;b\" git push origin main' 'git -C my\\ repo commit -m x' 'git -C/other/repo push origin main' 'git push origin refs/tags/v1:refs/heads/main' \
         "git commit -am 'Don'\\''t treat -h as help'" 'git -C $(pwd -P) commit -m x' 'sudo -u me git push' 'env -u FOO git commit -m x' 'gtimeout 60 git push' \
         'cat <<EOF\n$(git push origin main)\nEOF'; do
  turn G "t-$c"; out=$(call G "$c"); denied "$out" && ok "gated: $c" || bad "missed a real command: $c"
done

# 2c. Pushes that carry no code, and an escaped backslash before n, pass.
for c in 'git push origin --delete old-branch' 'git push -d origin old' 'git push origin --tags' 'git push --tags' \
         'git push origin :old-branch' 'git push origin --tags >/dev/null' 'git push origin --tags 2>&1' \
         'git push origin :a :b' "printf 'done\\\\ngit push'" \
         'git push --dry-run origin main' 'git push -n origin main' 'git commit --help' 'git commit -h' \
         "cat <<'EOF'\n\$(git push)\nEOF" 'git status   # nothing staged; git push comes later' "cat <<\\\\EOF\ngit push origin main\nEOF" \
         "cat <<'END-MSG'\ngit commit -m x\nEND-MSG" 'git push -o ci.skip origin --delete old'; do
  n=$((n+1)); turn "A$n" t1; out=$(call "A$n" "$c"); [ -z "$out" ] && ok "passes: $c" || bad "gated: $c"
done
# ...but a push that also carries a branch, or a -d that belongs to another command, is gated.
for c in 'git push origin main --tags' 'git push origin main && rm -d olddir' 'git push origin main; ls -d .' \
         'git push origin --delete old && git push origin main' 'git push --tags && git push origin main' \
         'git push --tags\ngit push origin main' 'git push origin :old main' 'git push origin push-fix'; do
  turn A4 "t-$c"; out=$(call A4 "$c" /); denied "$out" && ok "gated: $c" || bad "missed a code push: $c"
done

# 2c2. A dry run does not use up the gate: the real push after it is still reviewed.
turn K t1; k1=$(call K 'git push --dry-run origin main'); k2=$(call K 'git push origin main')
[ -z "$k1" ] && denied "$k2" && ok "a dry run leaves the push gate armed" || bad "dry run consumed the gate"

# 2d. No turn id: the gate still asks once and lets the retry through (hourly key).
o1=$(call NOTURN 'git commit -m x'); o2=$(call NOTURN 'git commit -m x')
denied "$o1" && [ -z "$o2" ] && ok "without a turn id the gate asks once, the retry passes" || bad "missing turn file"

# 2e. If the gate state cannot be written, the command is let through, not denied forever.
X=$(mktemp); out=$(printf '{"session_id":"W","cwd":"%s","tool_input":{"command":"git commit -m x"}}' "$T" | AUTO_REVIEW_STATE_DIR="$X/sub" bash "$H"); rm -f "$X"
[ -z "$out" ] && ok "an unwritable state dir lets the command through" || bad "unwritable state denied"

# 2f. Heredoc bodies are data: a line starting git push inside one passes; a push
#     after the terminator, or in a heredoc without one, is still gated.
for c in 'cat > notes.txt <<'"'"'EOF'"'"'\ngit push origin main\nEOF' 'cat <<EOF\ngit commit -m x\nEOF' 'cat <<\"END\"\na; git push\nEND\nls' 'cat <<-EOF\n\tgit push\n\tEOF' 'python3 - <<'"'"'PY'"'"'\ns = 1\n# git push\nPY'; do
  n=$((n+1)); turn "A$n" t1; out=$(call "A$n" "$c"); [ -z "$out" ] && ok "passes (heredoc): $c" || bad "heredoc text gated: $c"
done
for c in 'cat > f <<EOF\nx\nEOF\ngit push origin main' 'cat <<EOF\ngit push' 'cat <<<x; git push origin main'; do
  n=$((n+1)); turn "A$n" t1; out=$(call "A$n" "$c"); denied "$out" && ok "gated (heredoc): $c" || bad "missed a push near a heredoc: $c"
done
# A commit whose message comes from a heredoc: the commit gate fires, the push gate does not.
#     (The retry must pass: a push seen in the message would be denied there.)
hc='git commit -m \"$(cat <<'"'"'EOF'"'"'\nfix\ngit push later\nEOF\n)\"'
turn M t1; out=$(call M "$hc"); out2=$(call M "$hc")
printf '%s' "$out" | grep -q 'Commit review gate' && [ -z "$out2" ] \
  && ok "a heredoc commit message triggers only the commit gate" || bad "heredoc commit message"

# 2g. An escaped \\n on a heredoc's opening line, and escaped quotes
#     inside a quoted message, do not hide a real push or commit.
for c in 'cat <<EOF && printf '"'"'done\\n'"'"' && git push origin main\nhello\nEOF' 'git commit -m \"see \\\" --dry-run \\\" in docs\"'; do
  n=$((n+1)); turn "A$n" t1; out=$(call "A$n" "$c"); denied "$out" && ok "gated: $c" || bad "missed a real command (escapes): $c"
done

# 2h. The turn-file contract: the id that auto-review.sh stamps on UserPromptSubmit
#     is the one this gate reads (a new prompt re-arms the gate).
AR="$(dirname "$0")/../auto-review.sh"
stamp() { printf '{"hook_event_name":"UserPromptSubmit","session_id":"%s","prompt":"go"}' "$1" | bash "$AR"; }
stamp P; p1=$(call P 'git commit -m x'); p2=$(call P 'git commit -m x'); sleep 1; stamp P; p3=$(call P 'git commit -m x')
denied "$p1" && [ -z "$p2" ] && denied "$p3" && ok "a prompt stamped by auto-review.sh re-arms the gate" || bad "turn-file contract between the scripts"

# 3. Empty stdin passes.
out=$(printf '' | bash "$H"); [ -z "$out" ] && ok "empty stdin passes" || bad "empty stdin"
# 3b. A session outside any repo is still gated: the command may cd into one.
N=$(mktemp -d); turn A2 t1; out=$(call A2 'cd proj && git commit -m x' "$N"); rm -rf "$N"
denied "$out" && ok "a commit run from a non-repo cwd is still gated" || bad "non-repo cwd skipped the gate"

# 4. First commit of a turn is denied with the code-review instructions; the retry passes.
turn B t1
first=$(call B 'git add -A && git commit -m \"msg\"'); retry=$(call B 'git commit -m \"msg\"')
if denied "$first" && printf '%s' "$first" | valid_json && printf '%s' "$first" | grep -q 'code-review skill at medium effort' && [ -z "$retry" ]; then
  ok "first commit of a turn is gated, the retry passes"
else bad "commit gate"; fi

# 5. A new turn gates again; spellings with -C and -c are recognised.
turn B t2
out=$(call B 'git -C /some/dir -c user.name=x commit -m y')
denied "$out" && ok "a new turn gates again; -C and -c options recognised" || bad "new turn or option spelling"

# 6. Push: Gemini before simplify, Static mode, a round cap, agy fallback; without
#    an approval on record the retry is still denied, with the reason.
turn C t1
first=$(call C 'git push origin main'); retry=$(call C 'git push origin main')
if denied "$first" && printf '%s' "$first" | valid_json && denied "$retry" && printf '%s' "$retry" | valid_json \
   && printf '%s' "$retry" | grep -q 'no approval record'; then
  ok "a push without a Gemini approval stays denied, and says why"; else bad "push gate"; fi
r=$(printf '%s' "$first" | sed -E 's/.*"permissionDecisionReason":"([^"]*)".*/\1/')
a=${r%%simplify skill*}; b=${r%%review-with-gemini*}
[ ${#b} -lt ${#a} ] && ok "push runs Gemini before simplify" || bad "push order"
printf '%s' "$r" | grep -q 'Static mode' && printf '%s' "$r" | grep -q '3 Gemini rounds' \
  && printf '%s' "$r" | grep -q 'agy models' && printf '%s' "$r" | grep -q 'override push gate' \
  && ok "push names Static mode, the round cap, the agy check and the user override" || bad "push instructions"

# 6b. agy off PATH: the reason still names the real binary in ~/.gemini/bin.
FH=$(mktemp -d); mkdir -p "$FH/.gemini/bin"; printf '#!/bin/sh\n' > "$FH/.gemini/bin/agy"; chmod +x "$FH/.gemini/bin/agy"
turn F t1
out=$(printf '{"session_id":"F","cwd":"%s","tool_input":{"command":"git push"}}' "$T" | HOME="$FH" PATH=/usr/bin:/bin bash "$H")
printf '%s' "$out" | grep -q "$FH/.gemini/bin/agy models" && printf '%s' "$out" | valid_json \
  && ok "agy off PATH is found in ~/.gemini/bin" || bad "agy lookup off PATH"
rm -rf "$FH"

# 6c. Uncommitted changes: the push is sent to commit them first, and the push
#     gate stays unpassed until the commit gate has run in this turn.
turn I t1; echo w > "$T/work.py"
u1=$(call I 'git push')
c1=$(call I 'git commit -am w'); c2=$(call I 'git commit -am w'); u2=$(call I 'git push')
if printf '%s' "$u1" | grep -q 'uncommitted changes' \
   && printf '%s' "$c1" | grep -q 'Commit review gate' && [ -z "$c2" ] && printf '%s' "$u2" | grep -q 'simplify skill'; then
  ok "uncommitted work goes through the commit gate before the push review"
else bad "push with uncommitted changes"; fi
# 6d. Changes that do not belong in the push: asked once, then the push goes on to its review.
turn J t1
v1=$(call J 'git push'); v2=$(call J 'git push'); v3=$(call J 'git push')
rm -f "$T/work.py"
if printf '%s' "$v1" | grep -q 'uncommitted changes' && printf '%s' "$v2" | grep -q 'simplify skill' \
   && printf '%s' "$v3" | grep -q 'no approval record'; then
  ok "unrelated uncommitted files are asked about only once"
else bad "push asked about unrelated changes more than once"; fi

# 7. After the push gate has fired, each commit gets its own review: the retry at
#    the same HEAD passes, the next commit (a new HEAD) is gated again.
R=$(mktemp -d); trap 'rm -rf "$AUTO_REVIEW_STATE_DIR" "$T" "$R"' EXIT
g() { git -C "$R" -c user.name=t -c user.email=t@t "$@" >/dev/null 2>&1; }
g init -q -b main; echo 1 > "$R/a.txt"; g add -A; g commit -qm base; BASE=$(git -C "$R" rev-parse HEAD)
turn L t1
call L 'git push' "$R" >/dev/null
k1=$(call L 'git commit -am fix1' "$R"); k2=$(call L 'git commit -am fix1' "$R")
echo 2 > "$R/a.txt"; g commit -qam fix1
k3=$(call L 'git commit -am fix2' "$R")
if printf '%s' "$k1" | grep -q 'push review under way' && [ -z "$k2" ] && printf '%s' "$k3" | grep -q 'push review under way'; then
  ok "after the push gate fires, each commit is reviewed on its own"
else bad "fix commits during the push review"; fi
# A commit denied before the push gate fired does not clear a commit made after it.
turn L3 t1; call L3 'git commit -am a' "$R" >/dev/null; call L3 'git push' "$R" >/dev/null; m=$(call L3 'git commit -am a' "$R")
printf '%s' "$m" | grep -q 'push review under way' && ok "a commit record from before the push gate does not carry over" || bad "pre-push commit record reused"
# ...while before the push gate, one review clears the turn's commits.
turn L2 t1; j1=$(call L2 'git commit -m a' "$R"); g commit -q --allow-empty -m e; j2=$(call L2 'git commit -m b' "$R")
denied "$j1" && [ -z "$j2" ] && ok "before the push gate, one commit review clears the turn" || bad "commit gate before push"

# 7b. The Gemini approval: a valid record lets the push through, also after later
#     (simplify) commits; a wrong fingerprint, an unrelated commit, a file missing
#     from the list, or a base after the upstream branch does not.
# Use REVIEW_TOOLS if set, else this repo's own copy of review-with-gemini's
# script, and export it so the gate under test uses the same one.
TOOLS=${REVIEW_TOOLS:-$(cd "$(dirname "$0")/../../../peer-review/claude/scripts" 2>/dev/null && pwd)/review-tools.sh}
[ -f "$TOOLS" ] || TOOLS=""
export REVIEW_TOOLS="$TOOLS"
if [ -z "$TOOLS" ]; then bad "review-tools.sh not found: approval tests skipped"; else
  echo 3 > "$R/a.txt"; echo b > "$R/b.txt"; g add -A; g commit -qm reviewed; AH=$(git -C "$R" rev-parse HEAD)
  LIST="$R.list"; printf 'a.txt\nb.txt\n' > "$LIST"
  FP=$(cd "$R" && bash "$TOOLS" fingerprint --base "$BASE" "$LIST")
  OUT="$R.out.json"; printf '{"conversation_id":"x","response":"...\\nAPPROVE %s\\n"}' "$FP" > "$OUT"
  REC="$AUTO_REVIEW_STATE_DIR/V.gemini-approval"
  g update-ref refs/remotes/origin/base "$BASE" # the base is on a remote
  fired() { printf 't1 %s\n' "$1" > "$AUTO_REVIEW_STATE_DIR/V.gate-push"; } # the push gate fired at <HEAD>
  gcommit() { call V 'git commit -am x' "$R" >/dev/null; call V 'git commit -am x' "$R" >/dev/null; g commit -qam "$1"; }
  RTOP=$(git -C "$R" rev-parse --show-toplevel)
  record() { fired "$1"; printf 'turn=t1\nrepo=%s\nhead=%s\nbase=%s\nlist=%s\nout=%s\n' "$RTOP" "$1" "${4:-$BASE}" "$2" "$3" > "$REC"; }
  turn V t1; record "$AH" "$LIST" "$OUT"
  p1=$(call V 'git push origin main' "$R")
  echo 4 > "$R/a.txt"; gcommit simplify; p2=$(call V 'git push origin main' "$R")
  [ -z "$p1" ] && [ -z "$p2" ] && ok "a valid Gemini approval lets the push through, also after later commits" || bad "valid approval refused: $p1 $p2"
  turn V t2; q=$(call V 'git push origin main' "$R"); turn V t1
  printf '%s' "$q" | grep -q 'another turn' && ok "an approval from an earlier turn does not cover a later push" || bad "stale approval accepted"
  # git -C: judged in the repository it names. From another folder, -C to the
  # approved repository passes; -C to another repository, or cd first, does not.
  R2=$(mktemp -d); git -C "$R2" init -q -b main; record "$AH" "$LIST" "$OUT"
  q0=$(call V "git -C $R push origin main" "$T"); q=$(call V "git -C $R2 push origin main" "$R")
  q2=$(call V "cd $R && git push origin main" "$R"); rm -rf "$R2"
  q3=$(call V 'git -C $R push origin main' "$R")
  # a commit in a named repository keeps that repository when a dry-run push follows
  turn DR t1; call DR "git -C $R commit -m x && git push --dry-run" "$T" >/dev/null
  case $(cat "$AUTO_REVIEW_STATE_DIR/DR.gate-commit") in "t1 $(git -C "$R" rev-parse HEAD)") ok "a commit's repository survives a dry-run push in the same command" ;;
    *) bad "commit repository lost: $(cat "$AUTO_REVIEW_STATE_DIR/DR.gate-commit")" ;; esac
  [ -z "$q0" ] && printf '%s' "$q" | grep -q 'the approval record is for' && printf '%s' "$q2" | grep -q 'first command' \
    && printf '%s' "$q3" | grep -q 'cannot read the folder' \
    && ok "git -C is judged in the repository it names; cd first is refused" || bad "git -C / cd: [$q0] [$q] [$q2] [$q3]"
  printf '{"conversation_id":"x","response":"APPROVE %s"}' "$(printf '%064d' 0)" > "$R.bad.json"; record "$AH" "$LIST" "$R.bad.json"
  q=$(call V 'git push origin main' "$R"); printf '%s' "$q" | grep -q 'no APPROVE line' && printf '%s' "$q" | valid_json \
    && ok "an approval of another fingerprint is refused" || bad "wrong fingerprint accepted"
  # the approved files changed in the commit (an edit after approval, committed as the approved head)
  echo 5 > "$R/b.txt"; gcommit edited; record "$(git -C "$R" rev-parse HEAD)" "$LIST" "$OUT"
  q=$(call V 'git push origin main' "$R"); printf '%s' "$q" | grep -q 'no APPROVE line' && ok "files edited after the approval are refused" || bad "edited files accepted"
  g checkout -q -b side "$BASE"; echo s > "$R/s.txt"; g add -A; g commit -qm side; S=$(git -C "$R" rev-parse HEAD); g checkout -q -
  record "$S" "$LIST" "$OUT"; q=$(call V 'git push origin main' "$R")
  printf '%s' "$q" | grep -q 'not HEAD or an ancestor' && ok "an approval of an unrelated commit is refused" || bad "unrelated commit accepted"
  printf 'a.txt\n' > "$R.short"; record "$AH" "$R.short" "$OUT"; q=$(call V 'git push origin main' "$R")
  printf '%s' "$q" | grep -q 'missing from the reviewed list' && ok "a list missing a changed file is refused" || bad "short list accepted"
  # G4-2: the approval covers the current branch of this repository only.
  record "$AH" "$LIST" "$OUT"; br=$(git -C "$R" symbolic-ref --short HEAD)
  okp=1
  for c in "git push origin $br" "git push origin HEAD:$br" "git push origin $br:$br" "git push origin +$br" 'git push'; do
    q=$(call V "$c" "$R"); [ -z "$q" ] || { okp=0; bad "approved branch push refused: $c"; }
  done
  [ $okp -eq 1 ] && ok "pushes of the approved branch pass"
  for c in 'git push origin other' 'git push --all origin' 'git push --mirror origin' "GIT_DIR=$R/.git git push origin $br" \
           "git push origin $br && git push origin other" 'git push origin other:main'; do
    q=$(call V "$c" "$R"); denied "$q" && ok "not covered by the approval: $c" || bad "approval covered: $c"
  done
  # G4-1: commits made before the push gate fired must be inside the approved commit.
  record "$AH" "$LIST" "$OUT"
  echo 9 > "$R/a.txt"; g commit -qam unreviewed-early
  fired "$(git -C "$R" rev-parse HEAD)"; q=$(call V "git push origin $br" "$R")
  printf '%s' "$q" | grep -q 'made before the push review began' && ok "an approval older than the HEAD the push gate fired at is refused" || bad "early unreviewed commit accepted: $q"
  g reset -q --hard HEAD~1
  # Fable round 4: commits that skipped the commit gate, and commands that move HEAD.
  record "$AH" "$LIST" "$OUT"
  g checkout -q -b side2 "$AH"; echo e > "$R/evil.txt"; g add -A; g commit -qm evil; g checkout -q "$br"
  g merge -q --no-edit side2; q=$(call V "git push origin $br" "$R")
  printf '%s' "$q" | grep -q 'is a merge' && ok "a merge after the approval is refused" || bad "merge accepted: $q"
  g reset -q --hard HEAD~1; g cherry-pick side2 >/dev/null 2>&1; q=$(call V "git push origin $br" "$R")
  printf '%s' "$q" | grep -q 'did not pass the commit review gate' && ok "a cherry-pick after the approval is refused" || bad "cherry-pick accepted: $q"
  g reset -q --hard HEAD~1
  for c in "git checkout side2 && git push -u origin HEAD" "git push origin side2 tag v1" "git push origin refs/tags/v1:refs/heads/x"; do
    q=$(call V "$c" "$R"); denied "$q" && ok "not covered by the approval: $c" || bad "approval covered: $c"
  done
  printf '%s' "$(call V 'git -c core.sshCommand=\"ssh -o A=1;true\" push origin side2' "$R")" | grep -q 'could not be read\|deny' \
    && ok "a push whose words cannot be read is not covered" || bad "unreadable push covered"
  q=$(call V "git push -o ci.skip origin $br" "$R"); [ -z "$q" ] && ok "a push option with a value is not taken for a refspec" || bad "push -o refused: $q"
  # Tags: free only when the remotes already hold the tagged commit.
  g tag v-old "$BASE"; g tag v-new "$AH"; g update-ref refs/remotes/origin/main "$BASE"
  turn TG t1; q1=$(call TG 'git push origin tag v-old' "$R"); q2=$(call TG 'git push origin refs/tags/v-new' "$R"); q3=$(call TG 'git push --tags' "$R")
  [ -z "$q1" ] && denied "$q2" && denied "$q3" && ok "a tag push passes only when the remote holds the tagged commit" || bad "tag rule: [$q1] [$q2] [$q3]"
  q=$(call TG 'git push origin tag v-old --tags' "$R"); denied "$q" && ok "tag NAME with --tags still checks every tag" || bad "tag NAME --tags passed"
  g update-ref -d refs/remotes/origin/main; g tag -d v-old v-new
  # Gemini round 5: commit and push in one command, tags off the branch, --repo,
  # branch names holding a command word, and a recommit after a reset.
  record "$AH" "$LIST" "$OUT"
  call V "git commit -am y && git push origin $br" "$R" >/dev/null; q=$(call V "git commit -am y && git push origin $br" "$R")
  printf '%s' "$q" | grep -q 'first command' && ok "a commit and a push in one command are not covered by the approval" || bad "commit && push accepted: $q"
  g tag v-evil side2; g tag v-ok "$AH"; okt=1
  for c in 'git push origin tag v-evil' 'git push origin refs/tags/v-evil' 'git push origin refs/tags/v-ok:main' 'git push --repo=origin other' "git push origin $br --tags"; do
    q=$(call V "$c" "$R"); denied "$q" || { okt=0; bad "approval covered: $c"; }
  done
  q=$(call V 'git push origin tag v-ok' "$R"); [ -z "$q" ] || { okt=0; bad "tag on the branch refused: $q"; }
  [ $okt -eq 1 ] && ok "a pushed tag must point into the reviewed branch, and only to a tag; --repo is refused"
  q=$(call V "npm version patch && git push origin $br --follow-tags" "$R"); printf '%s' "$q" | grep -q 'first command' \
    && ok "a command run before the push is not covered by the approval" || bad "step before the push accepted: $q"
  q1=$(call V "git push origin $br 2>&1 | grep -C 2 remote" "$R"); q2=$(call V 'git push origin @' "$R")
  [ -z "$q1" ] && [ -z "$q2" ] && ok "grep -C after the push and @ as the refspec pass" || bad "honest push refused: [$q1] [$q2]"
  # Gemini (ai-skills review): a tag hidden behind a deletion, a bare :, env -C.
  turn TG2 t1; q1=$(call TG2 'git push origin tag v-evil :old' "$R"); q2=$(call V 'git push origin :' "$R"); q3=$(call V "env -C $R git push origin $br" "$R"; call V "env -iC $R git push origin $br" "$R")
  denied "$q1" && printf '%s' "$q2" | grep -q 'bare :' && [ "$(printf '%s' "$q3" | grep -o 'without cd, env -C' | wc -l)" -eq 2 ] \
    && ok "a tag beside a deletion, a bare :, and env -C are not let through" || bad "deletion+tag, bare :, env -C: [$q1] [$q2] [$q3]"
  g tag -d v-evil v-ok
  g checkout -q -b feat/checkout; q=$(call V 'git push origin feat/checkout' "$R"); g checkout -q "$br"; g branch -q -D feat/checkout
  [ -z "$q" ] && ok "a branch named feat/checkout is not taken for a checkout command" || bad "feat/checkout refused: $q"
  rm -f "$AUTO_REVIEW_STATE_DIR/V.gate-commit"; echo 6 > "$R/a.txt"; gcommit once; g reset -q --soft HEAD~1; q=$(call V 'git commit -am again' "$R")
  denied "$q" && ok "a recommit after a reset to a cleared HEAD needs its own review" || bad "recommit after reset passed"
  g reset -q --hard
  # An approval counts only once the push review has started in this turn.
  record "$AH" "$LIST" "$OUT"; rm -f "$AUTO_REVIEW_STATE_DIR/V.gate-push"; q=$(call V "git push origin $br" "$R")
  printf '%s' "$q" | grep -q 'has not started in this turn' && ok "an approval before the push gate fired does not count" || bad "approval before the push gate: $q"
  # A new branch with no upstream: the base must be on a remote.
  record "$AH" "$LIST" "$OUT" "$AH"
  q=$(call V "git push -u origin $br" "$R"); printf '%s' "$q" | grep -q 'is on no remote' \
    && ok "without an upstream, a base no remote holds is refused" || bad "new-branch late base accepted: $q"
  g config remote.origin.url "$R.none"; g config remote.origin.fetch '+refs/heads/*:refs/remotes/origin/*'
  g update-ref refs/remotes/origin/main "$AH"; g config branch.main.remote origin; g config branch.main.merge refs/heads/main
  g branch -q -M main 2>/dev/null; record "$AH" "$LIST" "$OUT"
  # base before the upstream: fine. A base after it misses pushed commits.
  q=$(call V 'git push origin main' "$R"); [ -z "$q" ] && ok "a range that covers the upstream branch passes" || bad "upstream range refused: $q"
  g update-ref refs/remotes/origin/main "$BASE"; record "$AH" "$LIST" "$OUT" "$AH"
  q=$(call V 'git push origin main' "$R"); printf '%s' "$q" | grep -q 'starts after the upstream' \
    && ok "a range starting after the upstream branch is refused" || bad "late base accepted: $q"
  # Only the user can lift the gate, by a prompt the UserPromptSubmit hook sees.
  rm -f "$REC"; printf '{"hook_event_name":"UserPromptSubmit","session_id":"V","prompt":"Override push gate, please"}' | bash "$AR"
  o1=$(call V 'git push origin main' "$R"); stamp V; o2=$(call V 'git push origin main' "$R")
  [ -z "$o1" ] && denied "$o2" && ok "a prompt starting with override push gate lifts the gate for that turn only" || bad "override"
  printf '{"hook_event_name":"UserPromptSubmit","session_id":"V","prompt":"please do NOT override push gate"}' | bash "$AR"
  o3=$(call V 'git push origin main' "$R"); denied "$o3" && ok "the phrase inside a sentence does not lift the gate" || bad "override mid-sentence"
fi

# 8. Commit and push in one command: commit gate first, then push gate.
turn D t1
o1=$(call D 'git commit -am x && git push'); o2=$(call D 'git commit -am x && git push')
if printf '%s' "$o1" | grep -q 'Commit review gate' && printf '%s' "$o2" | grep -q 'Push review gate'; then
  ok "commit-and-push runs both gates in order"
else bad "combined command"; fi

# 9. Sessions are separate.
turn E t1; call D 'git commit -m z' >/dev/null
out=$(call E 'git commit -m z'); denied "$out" && ok "another session is gated on its own" || bad "session keying"

exit $fail
