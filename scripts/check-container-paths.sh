#!/usr/bin/env bash
# Git Bash on Windows rewrites an argument that starts with a slash into a
# Windows path before a program sees it. `docker run -w /repo` reaches Docker
# as `-w "C:/Program Files/Git/repo"`, and the container never starts.
# MSYS_NO_PATHCONV=1 turns the rewrite off. Linux and macOS ignore it.
#
# This check fails when the Makefile does not export it, or when a script
# hands Docker a container path without setting it.
#
#   check-container-paths.sh [ROOT]     Check ROOT, or the repository.
#   check-container-paths.sh --self-test
set -euo pipefail

check() { # root: prints one line per finding
  local root="$1" f
  grep -Eq '^export MSYS_NO_PATHCONV *:?= *1$' "$root/Makefile" 2>/dev/null ||
    echo "Makefile: no 'export MSYS_NO_PATHCONV := 1'"
  for f in "$root"/scripts/*.sh "$root"/scripts/*/*.sh "$root"/tools/*/*.sh "$root"/grader/scripts/*.sh; do
    [ -f "$f" ] || continue
    [ "$(basename "$f")" != check-container-paths.sh ] || continue
    grep -Ev '^[[:space:]]*#' "$f" |
      grep -Eq 'docker( compose)? run.*( -w | --workdir |:)/[A-Za-z]' || continue
    grep -q 'MSYS_NO_PATHCONV=1' "$f" ||
      echo "${f#"$root"/}: a docker run with a container path and no MSYS_NO_PATHCONV=1"
  done
}

self_test() {
  local dir failed=0 got
  dir="$(mktemp -d)"
  trap 'rm -rf "$dir"' RETURN
  mkdir -p "$dir/scripts"
  expect() { # name wanted-count
    got="$(check "$dir" | wc -l | tr -d ' ')"
    if [ "$got" = "$2" ]; then echo "ok: $1"; else echo "FAIL: $1 (wanted $2 findings, got $got)"; failed=1; fi
  }
  printf 'export MSYS_NO_PATHCONV := 1\n' > "$dir/Makefile"
  # shellcheck disable=SC2016 # the planted scripts keep their dollar signs
  printf 'export MSYS_NO_PATHCONV=1\ndocker run --rm -v "$PWD":/src:ro -w /src img\n' > "$dir/scripts/good.sh"
  printf '# docker run -w /src in a comment\ndocker compose build app\n' > "$dir/scripts/plain.sh"
  expect "a covered tree passes" 0
  printf 'all:\n' > "$dir/Makefile"
  expect "a Makefile without the export is found" 1
  printf 'docker run --rm -w /src img\n' > "$dir/scripts/workdir.sh"
  expect "a working directory with no setting is found" 2
  # shellcheck disable=SC2016
  printf 'docker run --rm -v "$PWD":/src:ro img\n' > "$dir/scripts/mount.sh"
  expect "a mount with no setting is found" 3
  return "$failed"
}

if [ "${1:-}" = --self-test ]; then
  self_test
  exit
fi
root="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
found="$(check "$root")"
if [ -n "$found" ]; then
  printf '%s\n' "$found" >&2
  echo "error: Git Bash would rewrite these container paths. Set MSYS_NO_PATHCONV=1 there." >&2
  exit 1
fi
echo "container paths: the Makefile and every script that calls docker run are covered"
