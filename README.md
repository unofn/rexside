# rexside

A sidebar for [Rex](https://www.superlogical.com/rex) on macOS, for running many coding agents (Claude Code,
Codex, …) side by side. It sits against the edge of the Rex window and replaces Rex's own sidebar, which you
turn off:

- **Rex's sidebar, rebuilt**: every session and tab, with the same names, states and unread marks as Rex;
  the All Tabs and Activity views; click to jump; new, close, rename and move tabs and sessions, mark unread,
  and open Rex's command palette.
- **Plus what Rex doesn't show**: lineage (tabs an agent opened are nested under it, and Activity marks
  "← parent"), pins, a hover card with the agent's last words, and "Open in" (Finder, VS Code, …).
- **Every worktree of every repo**: Git status, PRs and CI, and which worktrees have agents working in them.
  Repos are found from the directories Rex's terminals are in; there is nothing to configure.
- **English and Simplified Chinese**, switchable in Settings.

rexside doesn't draw terminals, doesn't create or delete worktrees, and doesn't change Rex's configuration.
It changes Rex only through explicit session and tab IDs, and its look follows Rex.app's theme. Rex.app sends
the notifications for agents; rexside notifies only about PR events Rex can't know about (CI failed, merged,
closed).

rexside is an unofficial companion app, not affiliated with Superlogical.

## Requirements

- macOS 27 on Apple Silicon
- Xcode 27 (Swift 6.4)
- Rex.app 1.0.1 or later (API revision 31)
- Optional: [`gh`](https://cli.github.com), signed in, for PRs and CI

## Build

```sh
swift build                         # compile
swift test                          # unit and integration tests (integration tests start their own Rex servers in .scratch/)
scripts/make-signing-identity.sh    # once: a self-signed identity, so the Accessibility grant survives rebuilds
scripts/build-app.sh                # build/Rexside.app (debug)
scripts/build-app.sh release        # release build
```

Without the signing identity, `build-app.sh` signs ad hoc and you have to grant Accessibility again after
every rebuild.

## Run

```sh
open build/Rexside.app
```

It connects to the local Rex server (`~/Library/Application Support/rex/server.sock`) and keeps its data in
`~/Library/Application Support/rexside/`.

- The sidebar shows only while Rex.app or rexside is in front, attached to the left of the Rex window by
  default.
- Settings (the gear in the sidebar): language, which side of Rex the sidebar sits on, and whether the Rex
  window makes room for it.
- PR notifications need `gh`. Agent notifications are Rex.app's; configure them in Rex.app.
- A local event log for troubleshooting is kept at `<data dir>/events.log`.

### Permissions

Granted by hand in System Settings → Privacy & Security.

| Permission | Used for | Without it |
|---|---|---|
| Accessibility | Following the Rex window as it moves and resizes | The sidebar is a plain floating panel that remembers its position |
| Notifications | PR events | No PR notifications |

To reset a stale Accessibility grant: `tccutil reset Accessibility dev.usefn.rexside`.

## Development

Development runs use their own Rex server and data directory under `.scratch/`, never your real ones:

```sh
scripts/rex-server.sh dev start                # an isolated Rex server, socket at .scratch/rex-dev.sock
scripts/build-app.sh
HEADLESS=0 scripts/dev-run.sh dev              # HEADLESS=0 puts the windows on screen
scripts/rex-server.sh dev rex new demo -c /tmp -- python3 "$PWD/scripts/fake-agent.py" cycle
scripts/rexsidectl dev snapshot "$PWD/.scratch/shots" demo   # in-process screenshot
scripts/rexsidectl dev '{"cmd":"language","value":"zh-Hans"}'
scripts/rexsidectl dev quit
scripts/rex-server.sh dev stop
```

`scripts/dev-watch.sh` rebuilds and relaunches on every change to `Sources/`, connected read-only to your
real Rex server with its data in `.scratch/data-live`.

Environment variables are listed in `docs/decisions.md` §7. Design notes (in Chinese) are in
`docs/requirements.md` and `docs/decisions.md`; `AGENTS.md` holds the rules for coding agents working on
this repo.

```
Sources/RexsideCore   shared models, settings, localization
Sources/RexKit        Rex control connection, state, titles and lineage, jumping, tab and session actions
Sources/GitKit        git, the worktree overview, PRs and CI
Sources/RexsideUI     sidebar, panel, settings, notifications
Sources/rexside       entry point
scripts/              packaging, dev runs, isolated Rex servers, fake agent, fake gh
packaging/            app icon (regenerate with scripts/make-icon.sh)
```

## License

[Apache-2.0](LICENSE)
