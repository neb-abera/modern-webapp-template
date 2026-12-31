#!/usr/bin/env bash
# Git Bash on Windows rewrites an argument that starts with a slash into a
# Windows path before a program sees it. `docker run -w /repo` reaches Docker
# as `-w "C:/Program Files/Git/repo"`, and the container never starts.
# MSYS_NO_PATHCONV=1 turns the rewrite off. Linux and macOS ignore it.
#
# The setting goes on the docker command and nowhere wider. With the rewrite
# off, git and curl cannot open a Git Bash path such as /tmp/x. An export
# reaches every program the Makefile or the script starts, and breaks each one
# that hands git or curl a temporary file.
#
#   Makefile   MSYS_NO_PATHCONV=1 docker run ... on the recipe line, or
#              `target: export MSYS_NO_PATHCONV := 1` on a target that runs
#              docker and nothing else.
#   Script     docker() { MSYS_NO_PATHCONV=1 command docker "$@"; }
#              or the setting in front of the one command.
#
# This check fails when a Makefile recipe or a script hands Docker a
# container path without the setting, when the Makefile exports the setting
# for every recipe, or when a script exports it.
#
#   check-container-paths.sh [ROOT]     Check ROOT, or the repository.
#   check-container-paths.sh --self-test
set -euo pipefail

# docker, docker compose, or a Makefile's $(DOCKER) and $(COMPOSE).
DOCKER_PATH='(docker( compose)?|[$][(](DOCKER|COMPOSE)[)]) run.*( -w | --workdir |:)/[A-Za-z]'

uncovered_targets() { # Makefile: prints each target that needs the setting and lacks it
  awk -v pattern="$DOCKER_PATH" '
    {
      text = text $0
      if (text ~ /\\$/) { sub(/\\$/, " ", text); next }
      if (text ~ /^[A-Za-z0-9_.-]+:/) {
        target = text
        sub(/:.*/, "", target)
        if (text ~ /^[A-Za-z0-9_.-]+: *export MSYS_NO_PATHCONV *:?= *1$/) covered[target] = 1
      } else if (text ~ /^\t/ && text !~ /^\t[ \t]*#/ && text ~ pattern && text !~ /MSYS_NO_PATHCONV=1 /) {
        needs[target] = 1
      }
      text = ""
    }
    END { for (t in needs) if (!(t in covered)) print t }
  ' "$1" | sort
}

check() { # root: prints one line per finding
  local root="$1" f t
  if [ -f "$root/Makefile" ]; then
    ! grep -Eq '^export MSYS_NO_PATHCONV' "$root/Makefile" ||
      echo "Makefile: 'export MSYS_NO_PATHCONV' covers every recipe. Set it on the docker run line."
    while IFS= read -r t; do
      echo "Makefile: target $t runs docker with a container path and no MSYS_NO_PATHCONV=1 on that line"
    done < <(uncovered_targets "$root/Makefile")
  fi
  for f in "$root"/scripts/*.sh "$root"/scripts/*/*.sh "$root"/tools/*/*.sh "$root"/grader/scripts/*.sh; do
    [ -f "$f" ] || continue
    [ "$(basename "$f")" != check-container-paths.sh ] || continue
    ! grep -Eq '^[[:space:]]*export MSYS_NO_PATHCONV' "$f" ||
      echo "${f#"$root"/}: 'export MSYS_NO_PATHCONV' reaches every program the script starts. Set it on the docker command."
    # No pipe: under pipefail a grep -q that stops early can fail the pipe.
    grep -Eq "$DOCKER_PATH" < <(grep -Ev '^[[:space:]]*#' "$f") || continue
    grep -q 'MSYS_NO_PATHCONV=1' "$f" ||
      echo "${f#"$root"/}: a docker run with a container path and no MSYS_NO_PATHCONV=1"
  done
}

self_test() {
  local dir failed=0 got recipe
  dir="$(mktemp -d)"
  trap 'rm -rf "$dir"' RETURN
  mkdir -p "$dir/scripts"
  expect() { # name wanted-count
    got="$(check "$dir" | wc -l | tr -d ' ')"
    if [ "$got" = "$2" ]; then echo "ok: $1"; else echo "FAIL: $1 (wanted $2 findings, got $got)"; failed=1; fi
  }
  # The container paths sit on the second line of the recipe.
  # shellcheck disable=SC2016 # the planted files keep their dollar signs
  recipe='shell: ## open a shell\n\tdocker run --rm -it --name dev \\\n\t  -v $(CURDIR):/work -w /work img\n'
  # shellcheck disable=SC2059 # the recipe is the format: it holds the escapes
  printf "shell: export MSYS_NO_PATHCONV := 1\n$recipe" > "$dir/Makefile"
  # shellcheck disable=SC2016
  printf 'docker() { MSYS_NO_PATHCONV=1 command docker "$@"; }\ndocker run --rm -v "$PWD":/src:ro -w /src img\n' > "$dir/scripts/good.sh"
  printf '# docker run -w /src in a comment\ndocker compose build app\n' > "$dir/scripts/plain.sh"
  expect "a covered tree passes" 0
  # shellcheck disable=SC2059
  printf "$recipe" > "$dir/Makefile"
  expect "a Makefile target with no setting is found" 1
  # shellcheck disable=SC2059
  printf "export MSYS_NO_PATHCONV := 1\nshell: export MSYS_NO_PATHCONV := 1\n$recipe" > "$dir/Makefile"
  expect "a Makefile that exports the setting for every recipe is found" 1
  # shellcheck disable=SC2059
  printf "shell: export MSYS_NO_PATHCONV := 1\n$recipe" > "$dir/Makefile"
  printf 'docker run --rm -w /src img\n' > "$dir/scripts/workdir.sh"
  expect "a working directory with no setting is found" 1
  # shellcheck disable=SC2016
  printf 'docker run --rm -v "$PWD":/src:ro img\n' > "$dir/scripts/mount.sh"
  expect "a mount with no setting is found" 2
  rm "$dir/scripts/workdir.sh" "$dir/scripts/mount.sh"
  # shellcheck disable=SC2016
  printf 'export MSYS_NO_PATHCONV=1\ndocker run --rm -v "$PWD":/src:ro img\n' > "$dir/scripts/export.sh"
  expect "a script that exports the setting is found" 1
  rm "$dir/scripts/export.sh"
  # shellcheck disable=SC2016
  printf 'run:\n\t$(DOCKER) run --rm -v $(CURDIR):/repo:ro img\n' > "$dir/Makefile"
  expect "a Makefile recipe that names docker by a variable is found" 1
  # shellcheck disable=SC2016
  printf 'run:\n\tMSYS_NO_PATHCONV=1 $(DOCKER) run --rm -v $(CURDIR):/repo:ro img\n' > "$dir/Makefile"
  expect "a recipe line that carries the setting passes" 0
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
  echo "error: Git Bash would rewrite a container path, or the setting reaches more than the docker command." >&2
  exit 1
fi
echo "container paths: every docker run carries the setting, and nothing wider does"
