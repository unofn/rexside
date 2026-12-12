<p align="center">
  <img src="docs/assets/icon.png" width="96" height="96" alt="Rexside 图标" />
</p>

<h1 align="center">Rexside</h1>

<p align="center">
  <strong>给 macOS 上的 <a href="https://www.superlogical.com/rex">Rex</a> 配的原生贴边侧栏工作台：并行管理 Claude Code / Codex 等 coding agent、所有仓库的 git worktree 以及 GitHub PR / CI 状态。</strong>
</p>

<p align="center">
  <a href="https://github.com/unofn/rexside/actions/workflows/ci.yml"><img src="https://github.com/unofn/rexside/actions/workflows/ci.yml/badge.svg" alt="CI" /></a>
  <a href="https://github.com/unofn/rexside/releases"><img src="https://img.shields.io/github/v/release/unofn/rexside?include_prereleases" alt="Release" /></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-Apache--2.0-blue.svg" alt="License" /></a>
</p>

<p align="center">
  <a href="README.md">English</a> · 简体中文
</p>

<p align="center">
  <img src="docs/assets/sidebar.png" width="300" alt="Rexside 侧栏截图：仓库与 worktree、Git 和 PR/CI 状态、Claude Code 与 Codex 标签页" />
</p>

---

**Rexside** 贴在 [Rex](https://www.superlogical.com/rex) 窗口旁，用来替代 Rex 自带的侧栏（在 Rex 里关掉自带侧栏即可）。纯 **Swift 6 + SwiftUI** 编写，**零第三方依赖**，只连本机、不抢终端键盘焦点，外观自动跟随 Rex.app 主题。

> 非官方伴生工具，与 Superlogical 无关联。

## 核心功能

- **完整复刻 Rex 侧栏**：所有会话与标签页的名字、agent 状态和未读标记与 Rex 一致；支持全部标签页 / 活动视图、点击跳转、新建、关闭（带撤销）、行内重命名、拖拽排序、静音、标记未读、打开 Rex 命令面板。
- **为并行 coding agent 增强**：
  - **Agent 血缘**：由某个 agent 派生出来的子会话或标签页自动缩进在父级下面（活动视图标出 `← 父级`）。
  - **置顶与悬停预览**：把关键 agent 置顶，悬停任意行即可查看 agent 最后说的话，无需切窗。
  - **一键在外部应用打开**：右键把任意 agent 所在的 worktree 直接开到 VS Code、Cursor、Finder 等应用里审阅改动。
- **所有仓库与 worktree 的 Git / PR / CI 总览**：自动从 Rex 里打开的终端目录发现仓库和全部 worktree，零配置；实时显示未提交改动（`✎`）、领先/落后提交数（`↑`/`↓`）以及可点击打开的 GitHub PR 与 CI 状态（`✓` / `✕` / `⏱`）。
- **PR 系统通知**：agent 通知仍由 Rex.app 负责，Rexside 补齐 Rex 不知道的 PR 事件通知（CI 失败、已合并、已关闭）。
- **克制的原生贴边面板**：跟随 Rex 窗口移动与缩放，切到其他应用时自动隐藏，支持全屏 Rex，点击侧栏不抢终端焦点。
- **中英文界面**：可在设置里随时切换。

### 明确不做的事

Rexside 只聚焦核心工作台：不画终端、不建也不删 git worktree、不改 Rex 配置（`init.lua`、hooks、设置都不碰）、没有云端服务与遥测。

## 环境要求

- Apple Silicon Mac，macOS 27
- Xcode 27（Swift 6.4）
- [Rex.app](https://www.superlogical.com/rex) 1.0.1 或更高版本（API revision 31）
- 可选：已登录的 [`gh`](https://cli.github.com) CLI（用于读取 GitHub PR 和 CI 状态）

## 构建与安装

```sh
git clone https://github.com/unofn/rexside.git
cd rexside

# 首次运行：生成本机自签名证书，确保重新打包后辅助功能权限不会失效
scripts/make-signing-identity.sh

# 构建 release 应用包 -> build/Rexside.app
scripts/build-app.sh release

# 安装到 /Applications（建议移动而非复制，避免系统重复登记同一个 bundle id）
mv build/Rexside.app /Applications/Rexside.app
open /Applications/Rexside.app
```

日常使用建议：
- 关掉 Rex 自带的侧栏，让 Rexside 贴在左侧（也可以在设置里切到右侧）。
- 在 **系统设置 → 通用 → 登录项与扩展** 中添加 `Rexside` 实现开机自启。
- 它是后台贴边应用（不在 Dock 和菜单栏占位置），只要 Rex.app 在前台就会自动出现。
- 启动后自动连本机 Rex 服务器（`~/Library/Application Support/rex/server.sock`），配置与排障日志（`events.log`）存在 `~/Library/Application Support/rexside/`。

### 系统权限

在 **系统设置 → 隐私与安全性** 中手动授予：

| 权限 | 用途 | 不授予时 |
|---|---|---|
| **辅助功能** | 跟随 Rex 窗口移动和缩放 | 退化为记住位置的浮动面板 |
| **通知** | PR 状态变化通知（CI 失败、合并、关闭） | 无 PR 通知（agent 通知仍由 Rex.app 发出） |

如果辅助功能授权过期或异常，可执行 `tccutil reset Accessibility dev.usefn.rexside` 后重新勾选。

## 开发与测试

```sh
swift build                         # 编译
swift test                          # 单元与集成测试（在 .scratch/ 下起独立 Rex 服务器）
scripts/make-icon.sh                # 从 scripts/make-icon.swift 重新生成 packaging/AppIcon.icns
```

完整需求与设计记录见 [docs/requirements.md](docs/requirements.md) 和 [docs/decisions.md](docs/decisions.md)。

## 协议

[Apache-2.0](LICENSE)
