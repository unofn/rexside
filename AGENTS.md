# rexside

rexside 是在本机并行跑 coding agent（Claude Code、Codex 等）的单机 macOS 工作台，只服务
核心需求。终端全在 Rex.app 里，rexside 是贴在 Rex 窗口旁的侧栏，用来替代 Rex 自带的侧栏（用户关掉 Rex 的）：
复刻 Rex 侧栏的会话和标签页列表及其操作（新建、关闭、重命名、移动标签页和会话等，见 decisions 9），
再加上 agent 血缘、所有仓库所有 worktree 的 Git 和 PR 状态；看 agent 的改动就把 worktree 开到 VS Code 里。不画终端，不建也不删 worktree。

- 需求：`docs/requirements.md`。设计决定记在 `docs/decisions.md`。
- 技术栈：Swift 6（严格并发检查）、SwiftUI + Observation；AppKit 只用在 SwiftUI 做不到的地方（贴边面板、跟随别的窗口、全局快捷键）；测试用 Swift Testing；最低 macOS 27。
- 不引入第三方依赖；确实需要时，在 `docs/decisions.md` 写明理由。
- 界面上给人看的字符串写成 `L("English", zh: "中文")`，见 decisions 11；要匹配、存盘、发给 Rex 的字符串和日志不翻译。
- 新写的代码只放必要的注释（用户 2026-12-10 定）。
- 以 SwiftPM 为主，不手改 `.pbxproj`；打包成 `.app` 用项目里的脚本。需要安装新工具（如 XcodeGen）先问用户。

## 不能碰用户正在用的东西

- **Rex.app 尽量不动**：
  - 不改 Rex 的配置：`init.lua`、Rex.app 设置、agent hooks 都不碰。
  - 不加 Lua 动作，不重启 Rex 服务器。
  - 不调用 Rex.app 的更新、重启、设置这类动作。
- **用户的 Rex 服务器**（`~/Library/Application Support/rex/server.sock`）：
  - 默认只读。
  - 例外只有两种：
    - 在 lead 自己的会话里开 worker 标签页（只限「多 agent 协作」里说的例外）；
    - 经用户同意后，为真 Rex.app 验证新建测试会话。
  - 只关闭本项目建的会话、窗口和 block。
  - 不向用户自己开的会话发输入。
- 开发和自动测试一律用独立的 Rex 服务器（见下）。
- **必须用真 Rex.app 的验证**（跳转、贴边跟随、点通知跳转）：
  - 集中放到最后做。
  - 做之前先在本标签页说明要做什么、会切换 Rex.app 的画面，等用户同意。
  - 只跳到本项目建的测试会话。
- 系统权限（辅助功能、通知、屏幕录制）由用户手动授予，不要用脚本改权限数据库。
- worktree 操作只在 `.scratch/` 里的测试仓库上做，不碰用户的真实仓库。
- 测试里的 agent 用会发 Rex 程序状态序列的假脚本，不启动真的 claude / codex。
- 测 PR 和 CI 用返回固定 JSON 的假 `gh` 脚本，不连 GitHub。
- 远程仓库是 github.com/unofn/rexside（公开）。本地提交可以；push 前先问用户。提交里不放用户的本机路径、公司名和内部仓库名。

## 隔离

- bundle id 为 `dev.usefn.rexside`。
- app 必须能用环境变量指定两样东西：Rex 服务器地址、数据目录（设置、任务记录）。开发运行一律指向 `.scratch/` 下的路径。
- 独立 Rex 服务器的用法如下。socket 放在项目 `.scratch/` 下：macOS 的 Unix socket 路径不能超过约 104 字符，放进很深的临时目录会启动失败。

  ```sh
  REX="/Applications/Rex.app/Contents/Helpers/Rex Server.rex/Contents/MacOS/rex"   # 不在 PATH 上
  S="unix://$PWD/.scratch/rex-<名字>.sock"
  mkdir -p .scratch/rex-<名字> && : > .scratch/rex-<名字>/init.lua
  "$REX" server run --listen "$S" --state-dir .scratch/rex-<名字>/state --restore=false --config .scratch/rex-<名字>/init.lua &
  "$REX" -S "$S" --autostart=false ls --json      # 所有命令都带 -S 和 --autostart=false
  "$REX" -S "$S" --autostart=false server stop    # 用完关掉自己的
  ```

## 多 agent 协作

- **lead 的职责**：先定好模块接口和文件归属，提交到 `main`，再派 worker；负责合并、跑检查、验收。
- **worker 用 subagent**：lead 用 Agent 工具并发派 subagent，加 `isolation: "worktree"`，每个 worker 有自己的 git worktree。
  - 同时最多 3 个 worker。
  - 每个 worker 用自己 worktree 下的 `.scratch` 数据目录和独立 Rex 服务器，用完关掉自己的服务器。
  - 任务说明里写清：负责的模块和文件、要遵守的接口、分支名、完成标准。做完先在 worktree 里切到这个分支提交，再汇报改了什么、测了什么、哪些没验证。
  - lead 收到汇报后自己看 diff、跑检查，再合并。
- **用完的 worktree 要回收**：
  - 合并后先确认三件事：worker 的独立 Rex 服务器已经关掉；worktree 里没有未提交的改动；分支已经进了 `main`。确认后再 `git worktree remove <路径>`、`git branch -d <分支>`。
  - 不用 `--force`、`-D` 绕过未提交的改动或没合并的提交。要放弃某个 worker 的成果时，先在本标签页说明，等用户同意再删。
  - 收尾时 `git worktree list` 只剩主 checkout，也没有遗留的 Rex 服务器进程。
- **例外：需要用户长时间盯着的 worker**，可以改在 lead 自己的 Rex 会话里开标签页：
  - 开之前先在本标签页说明为什么。
  - 开标签页：`"$REX" window new <名字> -c <worktree> -- claude "<任务说明>" -n <名字>`。
  - 开好后立刻 `capture` 一次。如果 Claude 停在「是否信任这个文件夹」或权限确认上，在本标签页告诉用户，不要替用户回答。
  - 跟进：`"$REX" capture -b <block> --trim`。worker 完成后关掉它的标签页。
- 分支名用 `feat/…`、`fix/…`；合并回 `main` 用 `git merge --no-ff`。
- 提交信息用小写 conventional commits，单行。

## 验收

- 界面上的结果要截图证明，截图放 `.scratch/shots/`。
- 汇报要如实：没跑的检查、没验证的路径、绕过的问题都写明。
