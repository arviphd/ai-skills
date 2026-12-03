#!/usr/bin/env bash
# Mechanical helpers for the review-with-gemini skill. Each prints one result
# on stdout and exits non-zero on any failure, so a broken step stops the
# review instead of passing silently. Tests: bash review-tools.test.sh
#
#   review-tools.sh paths BASE [--] [PATHSPEC...]
#       From the repository: write the sorted in-scope paths, one per line,
#       for a code diff against BASE (changed, deleted and untracked files; a
#       rename is listed as its deleted old path and its new path).
#   review-tools.sh fingerprint [--base BASE] LISTFILE
#       Fingerprint the paths listed in LISTFILE (one per line), relative to
#       the current directory. Works the same in the repository and in a
#       disposable copy with no .git, because BASE and the list are fixed
#       inputs. Without --base and with exactly one path, it is the SHA-256 of
#       that file's raw bytes.
#   review-tools.sh copy DEST
#       From the repository root: copy every tracked and untracked,
#       non-ignored file that exists into DEST (which must not exist yet).
#   review-tools.sh guard
#       From the repository: hash every tracked and untracked, non-ignored
#       file through a throwaway index. The real index is never touched.
#       Cannot see ignored files or anything outside the repository.
#
# Paths containing a newline are not supported (they are refused).
set -euo pipefail

die() { printf 'review-tools: %s\n' "$*" >&2; exit 1; }

sha256() { # stdin -> hex digest
  if command -v shasum >/dev/null 2>&1; then shasum -a 256 | cut -d' ' -f1
  elif command -v sha256sum >/dev/null 2>&1; then sha256sum | cut -d' ' -f1
  else die "need shasum or sha256sum"; fi
}

cmd_paths() {
  [ $# -ge 1 ] || die "usage: paths BASE [--] [PATHSPEC...]"
  local base=$1; shift
  [ "${1:-}" = "--" ] && shift
  git rev-parse --verify --quiet "$base^{commit}" >/dev/null || die "unknown base: $base"
  # --no-renames: a rename must list its old path too, or the fingerprint
  # never records that path's deletion.
  { git diff --name-only --no-renames -z "$base" -- "$@"
    git ls-files -o --exclude-standard -z -- "$@"; } \
    | while IFS= read -r -d '' f; do
        case $f in *$'\n'*) die "path with a newline: $f";; esac
        [ -n "$f" ] && printf '%s\n' "$f"
      done | LC_ALL=C sort -u
}

cmd_fingerprint() {
  local base=""
  if [ "${1:-}" = "--base" ]; then [ $# -ge 2 ] || die "--base needs a value"; base=$2; shift 2; fi
  [ $# -eq 1 ] || die "usage: fingerprint [--base BASE] LISTFILE"
  [ -f "$1" ] || die "no such list file: $1"
  local list; list=$(grep -v '^$' "$1" | LC_ALL=C sort -u) || true
  [ -n "$list" ] || die "empty path list"
  local n; n=$(printf '%s\n' "$list" | wc -l | tr -d ' ')
  if [ -z "$base" ] && [ "$n" -eq 1 ]; then
    [ -f "$list" ] || die "missing file: $list"
    sha256 < "$list"; return
  fi
  # Framed inventory: every field is NUL-terminated, so no path can be confused
  # with another field. Git tracks only the executable bit, so that is the mode.
  { printf 'review-with-gemini-v1\0base\0%s\0' "$base"
    while IFS= read -r p; do
      if [ -L "$p" ]; then
        printf '%s\0link\0%s\0' "$p" "$(readlink "$p" | sha256)"
      elif [ -f "$p" ]; then
        local mode=644; [ -x "$p" ] && mode=755
        printf '%s\0%s\0%s\0' "$p" "$mode" "$(sha256 < "$p")"
      elif [ -e "$p" ]; then
        die "not a regular file: $p"
      else
        printf '%s\0deleted\0-\0' "$p"
      fi
    done <<< "$list"; } | sha256
}

cmd_copy() {
  [ $# -eq 1 ] || die "usage: copy DEST"
  local dest=$1
  [ -e "$dest" ] && die "destination exists: $dest (delete it first)"
  [ "$(git rev-parse --show-toplevel)" = "$(pwd -P)" ] || die "run from the repository root"
  mkdir -p "$dest"
  # ls-files -c also lists tracked files deleted from the working tree: skip
  # those, so any error tar still reports is real.
  git ls-files -co --exclude-standard -z \
    | while IFS= read -r -d '' f; do
        case $f in *$'\n'*) die "path with a newline: $f";; esac
        if [ -e "$f" ] || [ -L "$f" ]; then printf '%s\0' "$f"; fi
      done \
    | tar --null -T - -cf - | tar -xf - -C "$dest"
}

cmd_guard() {
  [ $# -eq 0 ] || die "usage: guard"
  git rev-parse --is-inside-work-tree >/dev/null 2>&1 || die "not inside a git work tree"
  local idx real top
  top=$(git rev-parse --show-toplevel)
  idx=$(mktemp)
  trap 'rm -f "$idx"' RETURN
  real=$(git rev-parse --path-format=absolute --git-path index)
  if [ -f "$real" ]; then cp "$real" "$idx"; else rm -f "$idx"; fi
  GIT_INDEX_FILE="$idx" git -C "$top" add -A .
  GIT_INDEX_FILE="$idx" git -C "$top" write-tree
}

sub=${1:-}; [ $# -gt 0 ] && shift
case $sub in
  paths) cmd_paths "$@" ;;
  fingerprint) cmd_fingerprint "$@" ;;
  copy) cmd_copy "$@" ;;
  guard) cmd_guard "$@" ;;
  *) die "usage: review-tools.sh {paths|fingerprint|copy|guard} ..." ;;
esac
