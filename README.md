<p align="center">
  <img src="docs/assets/icon.png" width="96" height="96" alt="Rexside icon" />
</p>

<h1 align="center">Rexside</h1>

<p align="center">
  <strong>A native macOS sidebar for <a href="https://www.superlogical.com/rex">Rex</a> to manage parallel coding agents (Claude Code, Codex, …), git worktrees, and GitHub PR / CI status.</strong>
</p>

<p align="center">
  <a href="https://github.com/unofn/rexside/actions/workflows/ci.yml"><img src="https://github.com/unofn/rexside/actions/workflows/ci.yml/badge.svg" alt="CI" /></a>
  <a href="https://github.com/unofn/rexside/releases"><img src="https://img.shields.io/github/v/release/unofn/rexside?include_prereleases" alt="Release" /></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-Apache--2.0-blue.svg" alt="License" /></a>
</p>

<p align="center">
  English · <a href="README.zh-CN.md">简体中文</a>
</p>

<p align="center">
  <img src="docs/assets/sidebar.png" width="300" alt="Rexside sidebar showing repos, git worktrees, PR/CI status, and Claude Code / Codex tabs" />
</p>

---

**Rexside** docks against the edge of your [Rex](https://www.superlogical.com/rex) terminal window and replaces Rex's built-in sidebar (which you turn off). Built in pure **Swift 6 + SwiftUI** with **zero third-party dependencies**, it stays local-only, never steals keyboard focus from your terminals, and follows Rex.app's theme.

> Unofficial companion app for Rex, not affiliated with Superlogical.

## Features

- **Rex's sidebar, rebuilt**: All sessions and tabs with the same names, live agent states, and unread marks as Rex; All Tabs and Activity views; click to jump; create, close (with undo), rename, drag-reorder, mute, mark unread, and open Rex's command palette.
- **Built for parallel coding agents**:
  - **Agent lineage**: Tabs and sessions spawned by another agent nest cleanly underneath their parent (and Activity marks `← parent`).
  - **Pins & hover card**: Pin important agents to the top and hover any row to peek at the agent's last words without switching panes.
  - **One-click "Open in"**: Open any agent's worktree directly in VS Code, Cursor, Finder, or other editors to review changes.
- **Live Git, worktree, PR & CI overview**: Automatically discovers every git repository and worktree open in Rex—zero configuration. Shows uncommitted changes (`✎`), ahead/behind commits (`↑`/`↓`), and clickable GitHub PR numbers with live CI status (`✓` / `✕` / `⏱`).
- **PR notifications**: Rex.app handles agent notifications; Rexside adds native macOS notifications for PR events Rex doesn't know about (CI failed, merged, closed).
- **Non-intrusive native panel**: Tracks the Rex window as you move or resize it, hides automatically when Rex isn't in front, works over fullscreen Rex, and keeps keyboard focus in your terminal.
- **English & Simplified Chinese**: Switchable anytime in Settings.

### What Rexside doesn't do

Rexside keeps a tight scope: it never draws terminals, never creates or deletes git worktrees, never modifies Rex's configuration (`init.lua`, hooks, or settings), and has no telemetry or cloud backend.

## Requirements

- macOS 27 on Apple Silicon
- Xcode 27 (Swift 6.4)
- [Rex.app](https://www.superlogical.com/rex) 1.0.1 or later (API revision 31)
- Optional: [`gh`](https://cli.github.com) (signed in) for GitHub PR and CI status

## Build & Install

```sh
git clone https://github.com/unofn/rexside.git
cd rexside

# Once: create a local self-signed identity so macOS Accessibility permission survives rebuilds
scripts/make-signing-identity.sh

# Build release bundle -> build/Rexside.app
scripts/build-app.sh release

# Install to /Applications (move instead of copying so LaunchServices only registers one copy)
mv build/Rexside.app /Applications/Rexside.app
open /Applications/Rexside.app
```

Tips for daily use:
- Turn off Rex's built-in sidebar so Rexside sits cleanly on the left edge (or switch sides in Settings).
- Add `Rexside` to **System Settings → General → Login Items** to launch automatically at login.
- Rexside is a background accessory app (no Dock or menu bar icon)—it appears automatically whenever Rex.app is in the foreground.
- Connects automatically to your local Rex server (`~/Library/Application Support/rex/server.sock`) and stores its own data and event log (`events.log`) in `~/Library/Application Support/rexside/`.

### Permissions

Granted manually in **System Settings → Privacy & Security**:

| Permission | Used for | Without it |
|---|---|---|
| **Accessibility** | Following the Rex window as it moves and resizes | Falls back to a floating panel that remembers its position |
| **Notifications** | GitHub PR events (CI failed, merged, closed) | No PR notifications (agent notifications still come from Rex.app) |

Without the local signing identity, `build-app.sh` signs ad hoc and Accessibility must be re-granted after rebuilds. To reset a stale grant: `tccutil reset Accessibility dev.usefn.rexside`.

## Development

```sh
swift build                         # compile
swift test                          # unit & integration tests (uses isolated Rex servers in .scratch/)
scripts/make-icon.sh                # regenerate packaging/AppIcon.icns from scripts/make-icon.swift
```

Development runs always target isolated Rex servers and data directories under `.scratch/`, never your real sessions:

```sh
scripts/rex-server.sh dev start
scripts/build-app.sh
HEADLESS=0 scripts/dev-run.sh dev
scripts/rex-server.sh dev rex new demo -c /tmp -- python3 "$PWD/scripts/fake-agent.py" cycle
scripts/rexsidectl dev snapshot "$PWD/.scratch/shots" demo
scripts/rexsidectl dev quit
scripts/rex-server.sh dev stop
```

`scripts/dev-watch.sh` rebuilds and relaunches on every change under `Sources/`, reading your real Rex server with settings isolated in `.scratch/data-live`.

### Repository Layout

```text
Sources/RexsideCore   shared models, settings, localization
Sources/RexKit        Rex control connection, state, titles, lineage, jumping, tab & session actions
Sources/GitKit        git status, FSEvents watcher, worktree overview, gh PR & CI polling
Sources/RexsideUI     sidebar views, non-activating panel, window follower, settings, notifications
Sources/rexside       app entry point
scripts/              app packaging, icon generator, dev runs, isolated Rex servers, fake agent & gh
packaging/            AppIcon.icns
docs/                 requirements, design decisions, and README assets
```

Environment variables are documented in [docs/decisions.md](docs/decisions.md) §7. Design notes are in [docs/requirements.md](docs/requirements.md) and [docs/decisions.md](docs/decisions.md).

## License

[Apache-2.0](LICENSE)
