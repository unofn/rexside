# rexside

[English](README.md)

rexside 是贴在 Rex 窗口左边的侧栏，用来替代 Rex 自带的侧栏（关掉 Rex 的那个）：

- Rex 侧栏的复刻：每个会话、每个标签页，名字、状态、未读和 Rex 一样；All Tabs 和 Activity 两个视图；点一下跳过去；新建、关闭、重命名、移动标签页和会话，标记未读，⌘ 打开 Rex 的命令面板；
- 再加上 rexside 自己的：血缘（agent 开出来的标签页缩进在它下面，Activity 里标「← 父 agent」）、置顶、悬停详情浮层、在应用中打开；
- 所有仓库的所有 worktree：Git、PR 和 CI 状态，哪个 worktree 里有 agent 在干活；
- 在应用中打开 worktree（Finder、VS Code、终端等）；看 agent 的改动就开到 VS Code 里，用它的源代码管理视图。

rexside 不画终端，不建也不删 worktree，不改 Rex 的配置；对 Rex 的修改只按明确的会话、标签页 ID 做；外观跟着 Rex.app 的主题走。agent 的通知由 Rex.app 发，rexside 只为 Rex 不知道的 PR 事件（CI 失败、合并、关闭）发通知。

rexside 是非官方的配套工具，和 Superlogical 没有关系。

需求见 `docs/requirements.md`，设计决定见 `docs/decisions.md`。

## 环境

- macOS 27，Apple Silicon
- Xcode 27（Swift 6.4）
- Rex.app 1.0.1 或更新（API revision 31）
- 可选：`gh`（显示 PR 和 CI），已 `gh auth login`

## 构建

```sh
swift build                         # 编译
swift test                          # 单元测试和集成测试（集成测试会在 .scratch/ 里起独立的 Rex 服务器）
scripts/make-signing-identity.sh    # 只要一次：建自签名身份
scripts/build-app.sh                # 打包成 build/Rexside.app（debug）
scripts/build-app.sh release        # release 版
```

`build-app.sh` 用固定的自签名身份「rexside dev」签名（`make-signing-identity.sh` 建的，钥匙串在主 checkout 的
`.scratch/signing/dev.keychain-db`，不进钥匙串搜索列表），这样重新编译后辅助功能权限不会丢。找不到钥匙串时退回 ad-hoc 签名，此时每次重新编译都要重新授权辅助功能。

## 运行

正式使用：

```sh
open build/Rexside.app
```

它连接本机 Rex 服务器（`~/Library/Application Support/rex/server.sock`），数据放在
`~/Library/Application Support/rexside/`（`settings.json`、`lineage.json`）。

- 侧栏只在 Rex.app 或 rexside 在前台时显示，默认贴在 Rex 窗口左边。
- 仓库不用配置：Rex 里有终端开在某个 git 仓库（或它的 worktree）里，这个仓库就出现在侧栏上。
- 通知：agent 等你、完成时的系统通知由 Rex.app 自己发，在 Rex.app 的设置里调；rexside 只在 PR 的 CI 变失败、PR 被合并或关闭时发（要装 gh 并登录）。
- 设置窗口在侧栏的齿轮按钮里：界面语言（跟随系统、English、简体中文）、侧栏贴哪边、让不让 Rex 窗口让位。
- 排查用的本地事件日志：`<数据目录>/events.log`（跳转、侧栏显示隐藏、跟随落点），只在本机，约 1 MiB 后重写。

边改边看（改了 `Sources/` 自动重新打包、重启；连你的 Rex 服务器只读，数据在 `.scratch/data-live`）：

```sh
scripts/dev-watch.sh
scripts/rexsidectl live snapshot "$PWD/.scratch/shots/live" v1   # 进程内截图，侧栏隐藏时也能截
```

开发运行（不碰真实的 Rex 服务器和数据）：

```sh
scripts/rex-server.sh dev start                # 独立 Rex 服务器，socket 在 .scratch/rex-dev.sock
scripts/build-app.sh
HEADLESS=0 scripts/dev-run.sh dev              # 指向 .scratch 的服务器和数据目录；HEADLESS=0 才在屏幕上显示
scripts/rex-server.sh dev rex new demo -c /tmp -- python3 "$PWD/scripts/fake-agent.py" cycle
scripts/rexsidectl dev snapshot "$PWD/.scratch/shots" demo   # 进程内截图
scripts/rexsidectl dev quit
scripts/rex-server.sh dev stop
```

可用的环境变量见 `docs/decisions.md` 第 7 节。

## 需要授予的权限

都在「系统设置 → 隐私与安全性」里手动授予，rexside 不会用脚本改权限。

| 权限 | 用途 | 没有时 |
|---|---|---|
| 辅助功能 | 侧栏跟随 Rex 窗口（读窗口位置变化、监听鼠标拖动） | 侧栏变成普通浮动面板，记住自己的位置 |
| 通知 | PR 事件 | 收不到 PR 通知 |

不需要屏幕录制权限：读 Rex 窗口位置用的是窗口列表信息，截图用的是进程内渲染。

改签名身份或第一次授权后如果跟随不生效，可以只清掉 rexside 自己的旧授权再重新授予：
`tccutil reset Accessibility dev.usefn.rexside`。

## 目录

```
Sources/RexsideCore   共享模型、协议、设置、界面语言、血缘记录
Sources/RexKit        Rex 控制连接、状态模型、标题和血缘、跳转、标签页和会话的操作
Sources/GitKit        git、所有 worktree 的总览、PR/CI
Sources/RexsideUI     侧栏、设置
Sources/rexside       入口
scripts/              打包、开发运行、独立 Rex 服务器、假 agent、假 gh
packaging/            app 图标（AppIcon.icns，改图后用 scripts/make-icon.sh 重新生成）
```

## 许可证

[Apache-2.0](LICENSE)
