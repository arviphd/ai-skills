#!/usr/bin/env bash
# Tests for review-tools.sh. Run: bash review-tools.test.sh
set -u
T_=$(cd "$(dirname "$0")" && pwd)/review-tools.sh
fail=0
ok()  { printf 'PASS %s\n' "$1"; }
bad() { printf 'FAIL %s\n' "$1"; fail=1; }
rt()  { bash "$T_" "$@"; }
WORK=$(mktemp -d); trap 'rm -rf "$WORK"' EXIT
newrepo() { # a repo with one commit; prints its path
  local r; r=$(mktemp -d "$WORK/repo.XXXX")
  git -C "$r" init -q
  printf 'a\n' > "$r/a.py"; printf 'doc\n' > "$r/doc.md"; printf 'gone\n' > "$r/gone.py"
  printf '*.log\n' > "$r/.gitignore"
  git -C "$r" add -A && git -C "$r" -c user.email=t@t -c user.name=t commit -qm init
  printf '%s' "$r"
}
sha() { if command -v shasum >/dev/null; then shasum -a 256 | cut -d' ' -f1; else sha256sum | cut -d' ' -f1; fi; }

# 1. One document, no base: the raw-bytes SHA-256.
R=$(newrepo); printf 'doc.md\n' > "$WORK/one"
[ "$(cd "$R" && rt fingerprint "$WORK/one")" = "$(sha < "$R/doc.md")" ] \
  && ok "single document is its raw-bytes hash" || bad "single document hash"

# 2. paths: changed, deleted and untracked files; ignored and unchanged ones left out.
printf 'b\n' >> "$R/a.py"; rm "$R/gone.py"; printf 'n\n' > "$R/new.py"; printf 'x\n' > "$R/skip.log"
(cd "$R" && rt paths HEAD) > "$WORK/list"
[ "$(cat "$WORK/list")" = "$(printf 'a.py\ngone.py\nnew.py')" ] \
  && ok "paths lists changed, deleted and untracked files" || bad "paths: got $(tr '\n' ' ' < "$WORK/list")"

# 3. paths respects a pathspec.
[ "$(cd "$R" && rt paths HEAD -- new.py)" = "new.py" ] && ok "paths respects a pathspec" || bad "paths pathspec"

# 3b. A pathspec that matches nothing gives an empty list (the "--" is not a path).
[ -z "$(cd "$R" && rt paths HEAD -- nomatch.py)" ] && [ "$(cd "$R" && rt paths HEAD new.py)" = "new.py" ] \
  && ok "paths treats -- as a separator, not a path" || bad "paths -- handling"

# 3c. A staged rename lists both the old and the new path.
RR=$(newrepo); git -C "$RR" mv doc.md moved.md
[ "$(cd "$RR" && rt paths HEAD)" = "$(printf 'doc.md\nmoved.md')" ] \
  && ok "paths lists both sides of a rename" || bad "rename: got $(cd "$RR" && rt paths HEAD | tr '\n' ' ')"

# 3d. A path containing a newline is refused, not split into bogus paths.
RN=$(newrepo); printf 'x\n' > "$RN/bad"$'\n'"name.py"
(cd "$RN" && rt paths HEAD >/dev/null 2>&1) && bad "paths accepted a newline path" || ok "paths refuses a newline path"

# 4. The fingerprint is the same in the repository and in a disposable copy.
BASE=$(git -C "$R" rev-parse HEAD)
F1=$(cd "$R" && rt fingerprint --base "$BASE" "$WORK/list")
(cd "$R" && rt copy "$WORK/copy1") || bad "copy failed"
F2=$(cd "$WORK/copy1" && rt fingerprint --base "$BASE" "$WORK/list")
[ -n "$F1" ] && [ "$F1" = "$F2" ] && ok "fingerprint matches in repo and copy" || bad "repo $F1 vs copy $F2"

# 5. The copy has no .git, no ignored files and no deleted ones, but has the untracked file.
[ ! -e "$WORK/copy1/.git" ] && [ ! -e "$WORK/copy1/skip.log" ] && [ ! -e "$WORK/copy1/gone.py" ] && [ -f "$WORK/copy1/new.py" ] \
  && ok "copy contents are right" || bad "copy contents: $(ls -A "$WORK/copy1" | tr '\n' ' ')"

# 6. copy refuses an existing destination and a non-root working directory.
(cd "$R" && rt copy "$WORK/copy1" 2>/dev/null) && bad "copy overwrote an existing destination" || ok "copy refuses an existing destination"
mkdir -p "$R/sub"; (cd "$R/sub" && rt copy "$WORK/copy2" 2>/dev/null) && bad "copy ran outside the root" || ok "copy must run from the repository root"
rmdir "$R/sub"

# 7. The fingerprint changes on a content edit, an exec-bit change and a different base.
printf 'c\n' >> "$R/new.py"; F3=$(cd "$R" && rt fingerprint --base "$BASE" "$WORK/list")
chmod +x "$R/a.py"; F4=$(cd "$R" && rt fingerprint --base "$BASE" "$WORK/list")
F5=$(cd "$R" && rt fingerprint --base other "$WORK/list")
[ "$F3" != "$F1" ] && [ "$F4" != "$F3" ] && [ "$F5" != "$F4" ] \
  && ok "fingerprint changes on content, mode and base" || bad "fingerprint sensitivity"

# 8. List order and duplicates don't matter.
printf 'new.py\na.py\ngone.py\na.py\n' > "$WORK/list2"
[ "$(cd "$R" && rt fingerprint --base "$BASE" "$WORK/list2")" = "$F4" ] \
  && ok "fingerprint ignores list order and duplicates" || bad "list order"

# 9. A deleted path and an empty file are different.
R2=$(newrepo); printf 'gone.py\n' > "$WORK/l3"
D1=$(cd "$R2" && rm gone.py && rt fingerprint --base x "$WORK/l3")
D2=$(cd "$R2" && : > gone.py && rt fingerprint --base x "$WORK/l3")
[ "$D1" != "$D2" ] && ok "deleted differs from empty" || bad "deleted vs empty"

# 10. Guard: catches tracked and untracked edits, ignores ignored files, leaves the real index alone.
R3=$(newrepo); printf 'u\n' > "$R3/u.py"; git -C "$R3" add a.py
before_index=$(git -C "$R3" diff --cached --name-only)
G1=$(cd "$R3" && rt guard)
printf 'u2\n' > "$R3/u.py"; G2=$(cd "$R3" && rt guard)
printf 'e\n' >> "$R3/doc.md"; G3=$(cd "$R3" && rt guard)
printf 'i\n' > "$R3/x.log"; G4=$(cd "$R3" && rt guard)
[ "$G1" != "$G2" ] && [ "$G2" != "$G3" ] && [ "$G3" = "$G4" ] \
  && ok "guard catches untracked and tracked edits, not ignored files" || bad "guard sensitivity"
[ "$(git -C "$R3" diff --cached --name-only)" = "$before_index" ] && [ -z "$(git -C "$R3" diff --cached --name-only -- u.py)" ] \
  && ok "guard leaves the real index untouched" || bad "guard changed the index"

# 11. Guard gives the same answer from a subfolder.
mkdir -p "$R3/s"; printf 'k\n' > "$R3/s/k.py"; G5=$(cd "$R3" && rt guard); G6=$(cd "$R3/s" && rt guard)
[ "$G5" = "$G6" ] && ok "guard is the same from a subfolder" || bad "guard depends on cwd"

# 12. Failures are loud: unknown base, missing list, missing single file, not a repo.
(cd "$R" && rt paths nosuchrev >/dev/null 2>&1) && bad "paths accepted an unknown base" || ok "paths rejects an unknown base"
(rt fingerprint "$WORK/nolist" >/dev/null 2>&1) && bad "fingerprint accepted a missing list" || ok "fingerprint rejects a missing list"
printf 'nofile.md\n' > "$WORK/l4"; (cd "$R" && rt fingerprint "$WORK/l4" >/dev/null 2>&1) \
  && bad "single missing file hashed" || ok "single missing file is an error"
(cd "$WORK" && rt guard >/dev/null 2>&1) && bad "guard ran outside a repo" || ok "guard refuses outside a repo"

exit $fail
