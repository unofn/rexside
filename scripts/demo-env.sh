#!/bin/sh
# A demo for screenshots and hand checks on an isolated Rex server (never the user's):
#   scripts/demo-env.sh <name>        # starts server <name> (scripts/rex-server.sh), fills it
# Sessions: api (a blocked agent and a plain shell tab), login (a done agent in a worktree),
# flaky (a working agent split with a shell, and an idle agent), each with fake agents
# (scripts/fake-agent.py), never real claude or codex. Run the app against it with
#   HEADLESS=1 scripts/dev-run.sh <name>      (REXSIDE_GH=scripts/fake-gh FAKE_GH_FIXTURE=.scratch/<name>-gh-fixture for PRs)
# The agents' titles and messages are English; DEMO_LANG=zh makes them Chinese.
set -eu
cd "$(dirname "$0")/.."
NAME="${1:?server name}"
scripts/rex-server.sh "$NAME" start
REPO=".scratch/$NAME-repo"
rm -rf "$REPO"
scripts/make-test-repo.sh "$REPO" --no-submodule >/dev/null
D="$PWD/$REPO/demo"
git -C "$D" worktree add -q ../demo-login feature/local
git -C "$D" worktree add -q -b fix/flaky-test ../demo-flaky
echo "tweak" >> "$PWD/$REPO/demo-login/README.md"
printf 'feature/local open-passing\nfix/flaky-test open-pending\nmain none\n' > ".scratch/$NAME-gh-fixture"
R() { scripts/rex-server.sh "$NAME" rex "$@"; }
F="$PWD/scripts/fake-agent.py"
if [ "${DEMO_LANG:-en}" = zh ]; then
  ASK="要运行数据库迁移吗？" MIGRATE="迁移数据库" FIXED="登录跳转修好了，测试全过" LOGIN="修复登录跳转"
  FLAKY="排查偶发失败的测试" NOTES="写发布说明" EDITING="正在改代码"
else
  ASK="Run the database migration?" MIGRATE="Migrate the database" FIXED="Login redirect fixed, all tests pass"
  LOGIN="Fix the login redirect" FLAKY="Find the flaky test" NOTES="Write release notes" EDITING="Editing code"
fi
R new api --cwd "$D" -- python3 "$F" script blocked --app claude --msg "$ASK" --title "$MIGRATE" >/dev/null
R window new -s api --focus=false --cwd "$D" >/dev/null
R new login --cwd "$PWD/$REPO/demo-login" -- python3 "$F" script done --app codex --msg "$FIXED" --title "$LOGIN" >/dev/null
R new flaky --cwd "$PWD/$REPO/demo-flaky" -- python3 "$F" script working --app claude --msg "$EDITING" --title "$FLAKY" >/dev/null
R split -s flaky --cwd "$PWD/$REPO/demo-flaky" >/dev/null
R window new -s flaky --focus=false -- python3 "$F" script idle --app claude --title "$NOTES" >/dev/null
R ls
