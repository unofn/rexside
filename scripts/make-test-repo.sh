#!/bin/sh
# Builds a demo repository for end-to-end runs of rexside (new task, open worktree, cleanup, diffs, PRs).
#
#   scripts/make-test-repo.sh <dir> [--no-submodule]
#
# <dir> must be inside this repository's .scratch/ (anything else is refused) and empty or missing.
# It gets:
#   origin.git                 bare "remote" (local, no network)
#   lib-origin.git             bare remote of the submodule
#   demo/                      the main checkout; origin/HEAD -> main
#     main                     4 commits, pushed (README, src/, a CJK-named doc, .gitignore)
#     feature/pushed           1 commit, pushed, tracking origin/feature/pushed
#     feature/local            1 commit, never pushed
#     origin/feature/remote    only on the remote (no local branch)
#     vendor/lib               a submodule (skipped with --no-submodule)
# demo/.git/config sets a demo identity and protocol.file.allow=always (for the file:// submodule).
# Prints the path of demo/ last.
set -eu

usage() { echo "usage: $0 <dir inside .scratch/> [--no-submodule]" >&2; exit 2; }
[ $# -ge 1 ] || usage
TARGET=$1
SUBMODULE=1
[ "${2:-}" = "--no-submodule" ] && SUBMODULE=0

ROOT=$(cd "$(dirname "$0")/.." && pwd -P)
SCRATCH="$ROOT/.scratch"
mkdir -p "$SCRATCH"

TARGET=${TARGET#./}
case "$TARGET" in /*) ;; *) TARGET="$PWD/$TARGET" ;; esac
case "/$TARGET/" in */../*|*/./*) echo "refusing a path with . or .. components: $TARGET" >&2; exit 1 ;; esac
case "$TARGET" in
  "$SCRATCH"/?*) ;;
  *) echo "refusing $TARGET: test repositories go inside $SCRATCH/" >&2; exit 1 ;;
esac
mkdir -p "$TARGET"
TARGET=$(cd "$TARGET" && pwd -P)
case "$TARGET" in
  "$SCRATCH"/?*) ;;
  *) echo "refusing $TARGET (resolves outside $SCRATCH/)" >&2; exit 1 ;;
esac
if [ -n "$(ls -A "$TARGET")" ]; then
  echo "refusing $TARGET: not empty" >&2; exit 1
fi

# Isolated from the user's git config; never walks up into the rexside repository.
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_CEILING_DIRECTORIES="$SCRATCH"
export GIT_AUTHOR_NAME="rexside demo" GIT_AUTHOR_EMAIL="demo@rexside.invalid"
export GIT_COMMITTER_NAME="rexside demo" GIT_COMMITTER_EMAIL="demo@rexside.invalid"
g() { git -c init.defaultBranch=main -c commit.gpgsign=false -c protocol.file.allow=always "$@"; }
# commit <dir> <message> <day>: everything, at a fixed date (2026-11-<day>) so orderings are stable.
commit() {
  d=$(printf '2026-11-%02dT12:00:00Z' "$3")
  g -C "$1" add -A
  GIT_AUTHOR_DATE="$d" GIT_COMMITTER_DATE="$d" g -C "$1" commit -q -m "$2"
}

ORIGIN="$TARGET/origin.git"
DEMO="$TARGET/demo"
g init -q --bare -b main "$ORIGIN"
g init -q -b main "$DEMO"
g -C "$DEMO" config user.name "rexside demo"
g -C "$DEMO" config user.email "demo@rexside.invalid"
g -C "$DEMO" config commit.gpgsign false
g -C "$DEMO" config protocol.file.allow always

printf '# demo\n\nA demo repository for rexside end-to-end runs.\n' > "$DEMO/README.md"
printf 'build/\nnode_modules/\n*.log\n' > "$DEMO/.gitignore"
commit "$DEMO" "init" 1
mkdir -p "$DEMO/src"
printf 'fn main() {\n    println!("hello");\n}\n' > "$DEMO/src/main.rs"
commit "$DEMO" "add main" 2
mkdir -p "$DEMO/docs"
printf '# 说明\n\n这是演示仓库。\n' > "$DEMO/docs/说明.md"
commit "$DEMO" "add docs" 3
printf 'pub fn add(a: i32, b: i32) -> i32 {\n    a + b\n}\n' > "$DEMO/src/lib.rs"
commit "$DEMO" "add lib" 4
g -C "$DEMO" remote add origin "$ORIGIN"
g -C "$DEMO" push -q -u origin main
g -C "$DEMO" remote set-head origin main

g -C "$DEMO" checkout -q -b feature/pushed
printf 'pub fn sub(a: i32, b: i32) -> i32 {\n    a - b\n}\n' >> "$DEMO/src/lib.rs"
commit "$DEMO" "add sub" 5
g -C "$DEMO" push -q -u origin feature/pushed

g -C "$DEMO" checkout -q -b feature/remote main
printf '# Changelog\n\n- remote work\n' > "$DEMO/CHANGELOG.md"
commit "$DEMO" "add changelog" 6
g -C "$DEMO" push -q origin feature/remote
g -C "$DEMO" checkout -q main
g -C "$DEMO" branch -q -D feature/remote

g -C "$DEMO" checkout -q -b feature/local main
printf 'fn main() {\n    println!("hello, local");\n}\n' > "$DEMO/src/main.rs"
commit "$DEMO" "local greeting" 7
g -C "$DEMO" checkout -q main

if [ "$SUBMODULE" = 1 ]; then
  LIB_ORIGIN="$TARGET/lib-origin.git"
  LIB_SRC="$TARGET/lib-src"
  g init -q --bare -b main "$LIB_ORIGIN"
  g init -q -b main "$LIB_SRC"
  printf 'shared library\n' > "$LIB_SRC/lib.txt"
  commit "$LIB_SRC" "lib" 1
  g -C "$LIB_SRC" remote add origin "$LIB_ORIGIN"
  g -C "$LIB_SRC" push -q origin main
  rm -rf "$LIB_SRC"
  g -C "$DEMO" submodule add -q "$LIB_ORIGIN" vendor/lib
  commit "$DEMO" "add lib submodule" 8
  g -C "$DEMO" push -q origin main
fi

echo "demo repository: $DEMO" >&2
echo "  branches: main, feature/pushed (pushed), feature/local (local only), origin/feature/remote (remote only)" >&2
[ "$SUBMODULE" = 1 ] && echo "  submodule: vendor/lib (in new worktrees: git -C <worktree> submodule update --init)" >&2
echo "$DEMO"
