#!/usr/bin/env bash
# PreToolUse hook on Bash: the commit and push review gates.
#
# The detailed review runs here, at commit and push, not at every stop (the Stop
# hook, auto-review.sh, only asks for a quick check):
#   git commit -> code-review at medium effort over what is being committed,
#                 the stale-docs search, linters and tests; then commit again
#   git push   -> review-with-gemini over the commits being pushed, then simplify
#                 over the same range, tests after every fix; then push again
#
# The commit gate denies the FIRST commit of a user turn and lets the rest of the
# turn through, until the push gate has fired: from then on every commit needs
# its own review (the commit gate remembers the HEAD it was cleared for), so the
# fixes made during the push review are each reviewed.
#
# The push gate lets a push through only when Gemini's approval is on record and
# checks out: the record names the commit that holds exactly what Gemini
# approved, the gate rebuilds those files from that commit and recomputes the
# review-with-gemini fingerprint, and the Gemini output must hold APPROVE with
# that fingerprint. Commits after the approved one (simplify and test fixes) are
# allowed; each went through the commit gate. The record names its turn and its
# repository, and counts only in that turn, for a push run in that repository.
# If Gemini cannot approve, only the user can let the push through, by starting
# a prompt with override push gate (auto-review.sh records it for that turn). The turn id comes from auto-review.sh, which stamps it on
# UserPromptSubmit into the same state directory.
#
# Matching is a heuristic over the command text, not a shell parser. Known gaps:
# git started from a string (bash -c 'git push', eval) or from a heredoc fed to
# a shell (bash <<EOF) is not seen, and a quoted string holding a separator or a
# newline then git push (grep "x;git push", a -m message with a line starting
# "git push") is a false match. Heredoc bodies are skipped, so a commit message
# or file text written through a heredoc is not. Also missed: a comment line
# ending in a backslash before git, and text that looks like a heredoc opener
# but is not one (a quoted <<EOF, or $((1<<n))) when a later line closes it.
# Only the Bash tool is gated: git run through another tool is not seen. HEAD
# and the approval are judged in the repository git runs in: the session folder,
# or the one a single git -C names, written out (cd first is refused for an
# approval). The turn's state is kept per session: a commit cleared in one
# repository clears the turn in another, and once the push gate has fired for
# one repository, a second repository's push waits for the next turn. An --amend
# of the commit the push gate fired at is refused for the rest of the turn (the
# approval must include that commit).
#
# No jq dependency: stdin is parsed with grep and awk, and JSON emitted with printf.

input=$(cat)
[ -z "$input" ] && exit 0
# Most Bash calls never mention git: let them through before any parsing.
case $input in *git*) ;; *) exit 0 ;; esac

field() { # the string value of a top-level JSON field, or empty
  printf '%s' "$input" | grep -Eo "\"$1\"[[:space:]]*:[[:space:]]*\"[^\"]*\"" | head -1 | sed -E 's/.*:[[:space:]]*"([^"]*)"/\1/'
}
# The command, decoded once from its JSON string into the real shell text:
# \\ \n \t \" become a backslash, a newline, a tab and a quote, and a line
# continuation (backslash-newline) is joined. Every later step works on real
# text, one shell line per line, so ^ marks the start of a line.
cmd=$(printf '%s' "$input" | grep -Eo '"command"[[:space:]]*:[[:space:]]*"([^"\\]|\\.)*"' | head -1 \
      | sed -E 's/^"command"[[:space:]]*:[[:space:]]*"//; s/"$//' \
      | awk '{ gsub(/\\\\/, "\001"); gsub(/\\n/, "\n"); gsub(/\\t/, "\t"); gsub(/\\"/, "\"")
               gsub(/\001\001/, "\002")   # an escaped backslash (\\) does not continue a line
               gsub(/\001\n/, ""); gsub(/\001/, "\\"); gsub(/\002/, "\\\\"); printf "%s", $0 }')
[ -z "$cmd" ] && exit 0

# Heredoc bodies are data (file text, a commit message), not commands: drop each
# body and its terminator line, keeping the line that opens it, so text such as
# a line starting "git push" inside one is not taken for a push. A heredoc
# without its terminator is kept, so it is still checked, and so is a body line
# of an unquoted heredoc that holds $( or a backtick, which the shell runs.
cmd=$(printf '%s\n' "$cmd" | awk -v q="'" '
n > 0 {                                  # inside a heredoc body
  buf = buf $0 "\n"; t = $0; sub(/^\t+/, "", t)
  if (t == w[1]) {
    for (i = 1; i < n; i++) { w[i] = w[i + 1]; qd[i] = qd[i + 1] }
    n--; if (n == 0) buf = ""
  } else if (!qd[1] && ($0 ~ /\$\(/ || index($0, "`"))) print
  next
}
{
  print; s = $0
  while (match(s, "<<-?[ \t]*(\\\\?[A-Za-z_][A-Za-z0-9_]*|" q "[^" q "]*" q "|\"[^\"]*\")")) {
    pre = substr(s, 1, RSTART - 1); m = substr(s, RSTART, RLENGTH); s = substr(s, RSTART + RLENGTH)
    if (substr(pre, length(pre), 1) == "<") continue          # <<< here-string
    sub(/^<<-?[ \t]*/, "", m); quoted = (m ~ "[\"" q "\\\\]"); gsub("[\"" q "\\\\]", "", m)
    w[++n] = m; qd[n] = quoted
  }
}
END { printf "%s", buf }' | sed -E 's/(^|[[:space:]])#[^"'"'"']*$//')

# git in COMMAND position: at the start of a line, or after ; & | ( ) { `, then
# any VAR=value assignments and prefix words with their options (if, then,
# env -i, command, sudo -E, time -p, timeout 60, nice, ...), an optional path
# (/usr/bin/git), global options (-C dir, -c key=val with quoted values,
# --no-pager, --git-dir x, -p), and the subcommand as a whole word. Text that
# only mentions git push, after echo or inside a quoted message, does not match.
# TOK is one shell word: plain characters and quoted runs ("a b" or 'a b') in
# any mix, so user.name="Jane Doe" is one word.
TOK='(\\.|\$\([^)]*\)|"[^"]*"|'"'"'[^'"'"']*'"'"'|[^[:space:]"'"'"'\\])+'
PREFIX='([A-Za-z_][A-Za-z0-9_]*=('"$TOK"')?|(if|then|do|else|elif|while|until|!|env|command|time|sudo|nohup|exec|xargs|timeout|gtimeout|nice|caffeinate)([[:space:]]+(-[^[:space:]]+([[:space:]]+[^-[:space:]][^[:space:]]*)?|[0-9]+[smhd]?))*)'
GIT_PRE='(^|[;&|(){`])[[:space:]]*('"$PREFIX"'[[:space:]]+)*([^[:space:];&|()`]*/)?git'
GIT_OPTS='([[:space:]]+(-[cC][[:space:]]*'"$TOK"'|--(git-dir|work-tree|namespace|super-prefix|config-env)[[:space:]]+'"$TOK"'|--[A-Za-z-]+(='"$TOK"')?|-[pP]))*'
git_head() { printf '%s' "${GIT_PRE}${GIT_OPTS}[[:space:]]+$1"; } # up to the subcommand

# git_dir <segment> <head>: the folder git runs in: the session folder, or the
# one a single -C names. Empty when it cannot be read (two -C, a $, a backtick
# or a backslash).
git_dir() {
  local pre v n
  case $1 in *-C*) ;; *) printf '%s' "$cwd"; return ;; esac
  pre=$(printf '%s' "$1" | grep -Eo "$2" | head -1)
  n=$(printf '%s' "$pre" | grep -Eo '[[:space:]]-C' | wc -l)
  [ "$n" -eq 0 ] && { printf '%s' "$cwd"; return; }
  [ "$n" -eq 1 ] || return
  v=$(printf '%s' "$pre" | sed -nE "s#.*[[:space:]]-C[[:space:]]*(\"([^\"]*)\"|'([^']*)'|([^[:space:]\"']+)).*#\2\3\4#p")
  case $v in ''|*'$'*|*'`'*|*'\'*) return ;; '~'|'~/'*) v="$HOME${v#\~}" ;; esac
  case $v in /*) ;; *) v="$cwd/$v" ;; esac
  printf '%s' "$v"
}
# tags_known <tag>... | --tags: do the remotes already hold every tagged commit?
# (judged in $dir, the folder git runs in)
tags_known() {
  local t r; [ -n "$dir" ] || return 1
  if [ "$1" = --tags ]; then r=$(git -C "$dir" rev-list -n1 --tags --not --remotes 2>/dev/null) && [ -z "$r" ]; return; fi
  for t in "$@"; do
    r=$(git -C "$dir" rev-list -n1 "refs/tags/$t" --not --remotes 2>/dev/null) && [ -z "$r" ] || return 1
  done
}
# real_sub <sub>: does some simple command run git <sub> for real? The command
# is split into simple commands at ; & | ( ) { } backticks and newlines, and each
# is judged on its own words (quoted runs and redirections dropped): --dry-run
# and --help change nothing, and a push that only deletes branches (--delete,
# -d, :branch) or only pushes tags whose commits the remotes already hold
# carries no new code. If the whole command
# holds more matches than the pieces do (a separator inside a quoted value cut
# one apart), it counts. A quoted value spanning lines is caught by also
# matching the command with its lines joined.
real_sub() {
  local head re seg args words raw refs tags dir saw=0 nb=0 n1 n2
  head=$(git_head "$1"); re="$head([^[:alnum:]_-]|\$)"
  n1=$(printf '%s\n' "$cmd" | grep -Eo "$re" | wc -l)
  n2=$(printf '%s' "$cmd" | tr '\n' ' ' | grep -Eo "$re" | wc -l)
  [ "$n2" -gt "$n1" ] && n1=$n2
  [ "$n1" -gt 0 ] || return 1
  while IFS= read -r seg; do
    case $seg in *[![:space:]]*) nb=$((nb + 1)) ;; esac
    case $seg in *git*) ;; *) continue ;; esac
    printf '%s' "$seg" | grep -Eq "$re" || continue
    saw=$((saw + 1))
    dir=$(git_dir "$seg" "$head")
    # an escaped quote (\") is not a delimiter: blank it before dropping quoted
    # runs; a quote left open (its run was cut at a separator) ends the words,
    # and so does a # comment
    args=$(printf '%s' "$seg" | sed -E -e 's#\\"#E#g' -e "s#'\\\\''#E#g" -e "s#^${head}##" \
             -e 's#"[^"]*"# Q #g' -e "s#'[^']*'# Q #g" -e "s#[\"'].*\$# Q #" -e 's@(^|[[:space:]])#.*$@@' \
             -e 's#[0-9]*[<>]+[[:space:]]*[^[:space:]]*##g')
    words=$(printf '%s' "$args" | tr -s ' \t' '\n' | grep -v '^$')
    printf '%s\n' "$words" | grep -Eq '^(--dry-run|--help|-h)$' && continue
    if [ "$1" = push ]; then
      printf '%s\n' "$words" | grep -Eq '^(--delete|-d|-n)$' && continue
      words=$(printf '%s\n' "$words" | awk 'k { k = 0; next } /^(-o|--push-option|--receive-pack|--exec)$/ { k = 1; next } 1')
      raw=$(printf '%s\n' "$words" | grep -v '^-' | sed 1d) # after the remote
      # tag refspecs (tag NAME, refs/tags/...) carry no new code when the
      # remotes already hold the tagged commits
      refs=$(printf '%s\n' "$raw" | awk 'p { p = 0; next } $0 == "tag" { p = 1; next } /^\+?refs\/tags\/[^:]*(:refs\/tags\/[^:]*)?$/ { next } NF')
      tags=$(printf '%s\n' "$raw" | awk 'p { print; p = 0; next } $0 == "tag" { p = 1; next }
             /^\+?refs\/tags\/[^:]*(:refs\/tags\/[^:]*)?$/ { t = $0; sub(/^\+?refs\/tags\//, "", t); sub(/:.*/, "", t); print t }')
      # only tags (named or --tags), or only branch deletions plus tags: free
      # when every tag pushed is already on a remote. A bare : is a push, not a
      # deletion; a push with no refspecs and no tags is gated.
      if [ -z "$refs" ] || ! printf '%s\n' "$refs" | grep -qv '^:.'; then
        if printf '%s\n' "$words" | grep -qx -- '--tags'; then tags_known --tags && continue
        elif [ -n "$tags" ]; then tags_known $tags && continue
        elif [ -n "$refs" ]; then continue
        fi
      fi
    fi
    sub_words=$words; sub_count=$n1; sub_read=1; sub_first=$((nb == 1)); gdir=$dir
    return 0
  done <<EOF
$(printf '%s\n' "$cmd" | tr ';&|(){}`' '\n')
EOF
  sub_words=""; sub_count=$n1; sub_read=0; sub_first=0
  [ $saw -lt "$n1" ] || return 1
  gdir="" # counted from a match no segment could read: its folder is unknown
}
cwd=$(field cwd)
is_commit=0; is_push=0
gdir=""   # the folder git runs in, set by the matching real_sub
real_sub commit && is_commit=1
real_sub push && is_push=1
[ $is_commit -eq 0 ] && [ $is_push -eq 0 ] && exit 0

session=$(field session_id)
state_dir="${AUTO_REVIEW_STATE_DIR:-${TMPDIR:-/tmp}/claude-auto-review}"
turn_file="$state_dir/${session:-nosession}.turn"
# Without a turn id (the UserPromptSubmit hook did not run, or TMPDIR was
# cleared) a gate passes at most for the current hour, not for the rest of the session.
if [ -f "$turn_file" ]; then turn=$(cat "$turn_file"); else turn="noturn-$(date +%Y%m%d%H)"; fi
gate_file() { printf '%s/%s.gate-%s' "$state_dir" "${session:-nosession}" "$1"; }
gate() { cat "$(gate_file "$1")" 2>/dev/null; }
passed() { g=$(gate "$1"); [ "${g%% *}" = "$turn" ]; } # a record is "<turn>" or "<turn> <HEAD>"
# If the state cannot be written the retry could never pass, so let the command through.
mark() { { mkdir -p "$state_dir" && printf '%s\n' "${2:-$turn}" > "$(gate_file "$1")"; } 2>/dev/null || exit 0; }

deny() { # the reason goes into the JSON as is: one line, with no " or \
  local r; r=$(printf '%s' "$1" | tr -d '"\\' | tr '\n\t' '  ')
  printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"%s"}}\n' "$r"
  exit 0
}

top=""; [ -n "$gdir" ] && top=$(git -C "$gdir" rev-parse --show-toplevel 2>/dev/null)
head_now=""; [ -n "$top" ] && head_now=$(git -C "$top" rev-parse -q --verify HEAD 2>/dev/null)
: "${head_now:=none}"

# The commit gate's record is "<turn> <HEAD it was cleared at>". Before the push
# gate fires, a commit cleared in this turn clears the rest of the turn; after
# it, each commit needs its own review: the HEAD must match, and the record is
# removed once its commit goes through.
commit_seen() { c=$(gate commit); [ "${c%% *}" = "$turn" ]; }
commit_cleared() {
  if passed push; then [ "$(gate commit)" = "$turn $head_now" ]; else commit_seen; fi
}

if [ $is_commit -eq 1 ] && ! commit_cleared; then
  mark commit "$turn $head_now"
  passed push && deny "Commit review gate (push review under way): every commit made during the push review gets its own review. Run the code-review skill at medium effort over exactly what this commit holds, apply the fixes, and run the relevant tests. Then run the same commit command again. Report the findings and fixes in your answer."
  deny "Commit review gate: before this commit, run the code-review skill at medium effort over exactly what will be committed (the staged changes, plus what this command stages, such as all tracked changes for commit -a, and for --amend the commit being amended), apply the fixes, search the repository docs for every behaviour the change alters and update what is stale, and run the linters and the relevant tests for the changed files. Then run the same commit command again; it will go through for the rest of this turn. If the commit holds only docs or config, a careful re-read of the diff replaces the code-review skill. Report the findings and fixes in your answer."
fi

# A commit cleared during the push review: note the HEAD it was made on, so the
# approval check can tell reviewed commits from ones made another way (merge,
# cherry-pick, ...). A commit and push in one command is left out: the approval
# refuses it, so the commit does not run.
if [ $is_commit -eq 1 ] && [ $is_push -eq 0 ] && passed push; then
  { printf '%s %s\n' "$turn" "$head_now" >> "$(gate_file cleared)"; } 2>/dev/null
  rm -f "$(gate_file commit)"
fi

[ $is_push -eq 1 ] || exit 0

# approval_ok: does the Gemini approval on record cover what is being pushed?
# Sets why when it does not.
rec="$state_dir/${session:-nosession}.gemini-approval"
approval_ok() {
  local val ahead base list out up mb missing tools tmp fp
  [ -f "$rec" ] || { why="there is no approval record at $rec"; return 1; }
  # The approval is judged in the repository the push runs in, so that must be
  # readable: the session folder or a single git -C, nothing that moves it.
  if [ -z "$top" ] || printf '%s' "$cmd" | grep -Eq 'env[^;&|]*[[:space:]](-[[:alnum:]]*C|--chdir)|--git-dir|--work-tree|GIT_DIR=|GIT_WORK_TREE=|GIT_COMMON_DIR='; then
    why="the push must run in a repository the gate can read: the session folder or a single git -C, without cd, env -C, --git-dir, --work-tree, GIT_DIR, GIT_WORK_TREE or GIT_COMMON_DIR"; return 1
  fi
  # The check sees the repository before the command runs, so nothing may run
  # before the push (a cd, a commit, a checkout, a script that commits or tags).
  [ "$sub_first" = 1 ] || { why="the push must be the first command; run it on its own"; return 1; }
  [ "$sub_read" = 1 ] || { why="the push command could not be read word by word; run a plain push"; return 1; }
  # ...and push only the current branch: one push per command, no --all or
  # --mirror, and each refspec's source is HEAD or the current branch (tags and
  # deletions aside).
  [ "$sub_count" -le 1 ] || { why="the command runs more than one push; run one push at a time"; return 1; }
  local branch r src
  branch=$(git -C "$top" symbolic-ref -q --short HEAD 2>/dev/null)
  printf '%s\n' "$sub_words" | grep -Eq '^--(all|mirror|branches|repo.*)$' && { why="--all, --mirror, --branches and --repo are not allowed with an approval; push the current branch to a named remote"; return 1; }
  # A tag must point at HEAD or one of its ancestors, which the checks below cover.
  tag_ok() {
    local tc; tc=$(git -C "$top" rev-parse -q --verify "refs/tags/$1^{commit}" 2>/dev/null)
    [ -n "$tc" ] && git -C "$top" merge-base --is-ancestor "$tc" "$head_now" 2>/dev/null && return 0
    why="tag $1 points at a commit outside the reviewed branch"; return 1
  }
  # --tags: one rev-list finds any tag pointing at a commit that is neither on
  # a remote nor in HEAD's history (tag_ok per tag would cost a git call each)
  if printf '%s\n' "$sub_words" | grep -qx -- '--tags' \
     && [ -n "$(git -C "$top" rev-list -n1 --tags --not --remotes "$head_now" 2>/dev/null)" ]; then
    why="--tags would push a tag that points outside the reviewed branch"; return 1
  fi
  local skip=0
  for r in $(printf '%s\n' "$sub_words" | grep -v '^-' | sed 1d); do
    [ $skip -eq 1 ] && { skip=0; tag_ok "$r" || return 1; continue; }     # the name after tag
    [ "$r" = tag ] && { skip=1; continue; }
    src=${r#+}; src=${src%%:*}
    case $src in
      ''|HEAD|@) case $r in :|+:) why="a bare : pushes every matching branch"; return 1 ;; esac ;;
      refs/tags/*) case $r in *:*:*) why="the push sends a tag to a branch"; return 1 ;;
                     *:*) case ${r#*:} in refs/tags/*) ;; *) why="the push sends a tag to a branch"; return 1 ;; esac ;; esac
                   tag_ok "${src#refs/tags/}" || return 1 ;;
      *) [ -n "$branch" ] && { [ "$src" = "$branch" ] || [ "$src" = "refs/heads/$branch" ]; } && continue
         why="the push names $src, but the approval covers only the current branch ${branch:-(detached HEAD)}"; return 1 ;;
    esac
  done
  val() { sed -n "s/^$1=//p" "$rec" | head -1; }
  # An approval counts only in the turn whose push review produced it: a later
  # turn's push carries commits no review has seen.
  [ "$(val turn)" = "$turn" ] || { why="the approval record belongs to another turn (this turn is $turn)"; return 1; }
  [ "$(val repo)" = "$top" ] || { why="the approval record is for $(val repo), but this push runs in $top"; return 1; }
  ahead=$(val head); base=$(val base); list=$(val list); out=$(val out)
  [ -f "$list" ] && [ -f "$out" ] || { why="the list or out file named in $rec does not exist"; return 1; }
  git -C "$top" merge-base --is-ancestor "$ahead" "$head_now" 2>/dev/null \
    || { why="the approved commit ($ahead) is not HEAD or an ancestor of it"; return 1; }
  # Commits made before the push gate fired had no review of their own, so the
  # approved commit must come at or after the HEAD the gate fired at.
  passed push || { why="the push review has not started in this turn"; return 1; }
  local fired; fired=$(gate push); fired=${fired#* }
  if [ "$fired" != none ]; then
    git -C "$top" merge-base --is-ancestor "$fired" "$ahead" 2>/dev/null \
      || { why="the approved commit does not include the commits made before the push review began ($fired)"; return 1; }
  fi
  local c p
  for c in $(git -C "$top" rev-list "$ahead..$head_now" 2>/dev/null); do
    p=$(git -C "$top" rev-list --parents -n1 "$c" | cut -d' ' -f2-)
    case $p in *' '*) why="commit $c after the approved one is a merge, which no review covered"; return 1 ;; esac
    grep -qx "$turn $p" "$(gate_file cleared)" 2>/dev/null \
      || { why="commit $c after the approved one did not pass the commit review gate"; return 1; }
  done
  git -C "$top" merge-base --is-ancestor "$base" "$ahead" 2>/dev/null \
    || { why="the base ($base) is not an ancestor of the approved commit"; return 1; }
  # The reviewed range must start at a commit the remote already holds: within
  # the upstream branch, or, for a new branch without one, on any remote.
  up=$(git -C "$top" rev-parse -q --verify '@{upstream}' 2>/dev/null)
  if [ -n "$up" ]; then
    mb=$(git -C "$top" merge-base "$up" "$head_now" 2>/dev/null)
    git -C "$top" merge-base --is-ancestor "$base" "$mb" 2>/dev/null \
      || { why="the reviewed range starts after the upstream branch, so it misses commits being pushed"; return 1; }
  elif [ -n "$(git -C "$top" rev-list -n1 "$base" --not --remotes 2>/dev/null)" ]; then
    why="the base ($base) is on no remote, so commits before it would be pushed unreviewed; review from a commit the remote holds"; return 1
  fi
  missing=$(git -C "$top" diff -z --name-only --no-renames "$base" "$ahead" 2>/dev/null | tr '\0' '\n' | grep -vxF -f "$list" | head -3 | tr '\n' ' ')
  [ -z "$missing" ] || { why="files changed in the approved range are missing from the reviewed list: $missing"; return 1; }
  tools=${REVIEW_TOOLS:-$HOME/.claude/skills/review-with-gemini/scripts/review-tools.sh}
  [ -f "$tools" ] || tools=$(find "$HOME/.claude/plugins" -path '*review-with-gemini/scripts/review-tools.sh' -not -path '*/.trash/*' 2>/dev/null | head -1)
  [ -f "$tools" ] || { why="review-tools.sh of the review-with-gemini skill was not found"; return 1; }
  # Rebuild the listed files as the approved commit holds them, and fingerprint them there.
  tmp=$(mktemp -d) || { why="no temporary folder"; return 1; }
  GIT_INDEX_FILE="$tmp.idx" git -C "$top" read-tree "$ahead" 2>/dev/null
  git -C "$top" ls-tree -r -z --name-only "$ahead" | tr '\0' '\n' | grep -xF -f "$list" | tr '\n' '\0' \
    | GIT_INDEX_FILE="$tmp.idx" git -C "$top" checkout-index -z --stdin --prefix="$tmp/" 2>/dev/null
  rm -f "$tmp.idx"
  fp=$(cd "$tmp" && bash "$tools" fingerprint --base "$base" "$list" 2>/dev/null)
  rm -rf "$tmp"
  [ -n "$fp" ] || { why="the fingerprint could not be computed"; return 1; }
  grep -q '"conversation_id"' "$out" && grep -q "APPROVE $fp" "$out" \
    || { why="the Gemini output $out holds no APPROVE line for the approved commit's fingerprint $fp"; return 1; }
}

passed override && exit 0
# The gate must know which repository is being pushed before it can start a review.
[ -n "$gdir" ] || deny "Push review gate: the gate cannot read the folder this push runs in (git -C with a variable, \$(...), a backslash, or two -C). Run it again with the folder written out, for example git -C /path/to/repo push ..."
approval_ok && exit 0

if ! passed push; then
  # Uncommitted work goes through the commit gate before the push review starts.
  # Asked once per turn, so changes that do not belong in the push (scratch
  # files) do not block it forever.
  if [ $is_commit -eq 0 ] && ! commit_seen && ! passed dirty && [ -n "$top" ] \
     && [ -n "$(git -C "$top" status --porcelain 2>/dev/null)" ]; then
    mark dirty
    deny "Push review gate: there are uncommitted changes in this repository. If they belong in this push, commit them first (the commit review gate will run), then push again. If they do not belong in it, leave them uncommitted and say so in your answer, then push again: the next push goes on to the push review."
  fi
  mark push "$turn $head_now"
  rm -f "$(gate_file commit)" # from here each commit gets its own review
  # agy is installed under ~/.gemini/bin, which is not always on PATH: name the
  # real binary so the review never concludes it is missing.
  agy_bin=$(command -v agy 2>/dev/null)
  [ -z "$agy_bin" ] && [ -x "$HOME/.gemini/bin/agy" ] && agy_bin="$HOME/.gemini/bin/agy"
  if [ -n "$agy_bin" ]; then agy_note="$agy_bin"; else agy_bin=agy; agy_note="no path found (it normally lives in ~/.gemini/bin/agy)"; fi
  found=""; [ -f "$rec" ] && found=" (The approval on record does not cover it: $why.)"
  deny "Push review gate:$found before this push, review the commits being pushed (from the upstream branch, or the default branch if there is none, to HEAD). First run the review-with-gemini skill over that range in Static mode, with the range start as its base: validate each finding against the code, fix the confirmed ones, run the tests after each fix, and continue until Gemini approves the current fingerprint or 3 Gemini rounds have run. Gemini runs through the agy CLI at $agy_note; check it with $agy_bin models before the first round. Commit exactly what Gemini approved, then write the approval record to $rec as six lines: turn=$turn, repo=$top, head=<full sha of the commit holding the approved files>, base=<full base sha, the same string the fingerprint was computed with>, list=<absolute path of the path list used for the fingerprint: commit or remove untracked files first, so the list is the files changed between base and head>, out=<absolute path of the agy JSON output holding the APPROVE line>. Then run the simplify skill over the same range, apply its fixes, run the relevant tests, and commit. From now on in this turn each commit goes through the commit review gate on its own. Then run the same push command again: this gate checks the approval and lets the push through. If agy fails, or Gemini has not approved after 3 rounds, stop and tell the user which findings are still disputed: only the user can let this push through, by starting their next message with override push gate. Report the findings and fixes in your answer."
fi
deny "Push review gate: no valid Gemini approval covers this push: $why. Finish the Gemini review and write the approval record as the first denial of this turn described. If Gemini cannot approve, stop and tell the user: only the user can let this push through, by starting their next message with override push gate."
