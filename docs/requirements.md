# rexside 需求

## 定位

- **做什么**：rexside 是给本机 Rex.app 配的单机工作台，用来同时管很多 coding agent。只连本机的 Rex 服务器，只管本机的仓库，只服务下面这些核心需求。
- **不做什么**：终端的显示和输入全交给 Rex.app，rexside 不画终端，不嵌入 Rex，也不改 Rex.app。
- **替代 Rex 的侧栏**（用户 2026-12-09 定，见 decisions 9）：用户会关掉 Rex 自带的侧栏，用 rexside 的标签页列表代替。所以侧栏复刻 Rex 侧栏的会话、标签页列表和操作（新建、关闭、重命名、移动、静音、标记未读、命令面板），下面「只做 Rex 没有的部分」只适用于侧栏以外。
- **只做 Rex 没有的部分**：
  - 一处看全所有 agent；
  - 一键跳到 agent；
  - 有事时通知（改为交给 Rex.app，见 decisions 3b）；
  - 管理任务（worktree + 会话 + agent）（已取消，见 decisions 1a）；
  - Git、PR 状态；
  - 审查 agent 的改动（改成用「在应用中打开」把 worktree 开到 VS Code 里，见 decisions 2）。

## 形态

1. **贴边侧栏（主界面）**：一条窄面板，贴在 Rex 最前面那个窗口的边上。
   - **位置**：默认在左边（Rex 侧栏原来的位置，2026-12-09 改），可以设成右边。
   - **跟随**：Rex 窗口移动或缩放时面板跟着走，这需要辅助功能权限。没有这个权限时，面板就是普通浮动面板，记住自己的位置。
   - **何时显示**：只在 Rex.app 或 rexside 在前台时显示，切到别的 app 就隐藏。Rex 全屏时也能显示在全屏画面上。
   - **不抢键盘**：点面板后，键盘仍留在 Rex 的终端里。唯一的例外是行内改名标签页或会话（2026-12-09，替代 Rex 侧栏后加的）：改名期间面板临时接管键盘，回车、Esc 或点别处后交还给 Rex。
   - **要打字的操作放到快捷键面板里**（已取消，见 decisions 1a）：过滤 agent、新建任务（选仓库、填分支名、选 agent）、打开已有 worktree（过滤 checkout）都在快捷键面板里一步步完成。面板上的「新建任务」「打开 worktree」按钮只负责用对应的模式打开快捷键面板。
   - **Rex 窗口占满屏幕时**：面板默认盖住 Rex 窗口的边缘。另有开关「让 Rex 窗口让位」，默认关。
2. **快捷键面板**（已取消，见 decisions 1a）：在任何地方按全局快捷键，弹出 agent 列表，等你的排在最前面。
   - 输入文字可以过滤；回车后 Rex 跳到所选 agent，列表收起。
   - 快捷键可以改，默认值要避开系统和常用 app 的快捷键。
3. **系统通知**（改为交给 Rex.app，rexside 不发，见 decisions 3b）：agent 变成等你处理（blocked）、完成（done）或出错（error）时发通知，点通知就跳到它。通知要限频。PR 的 CI 失败、合并、关闭由 rexside 通知（用户 2026-12-09 定，见 decisions 8）。
4. **审查窗口**（已取消，改成开到 VS Code 里看，见 decisions 2）：普通大窗口，用来看 diff、写评论，审完关掉。

## 和 Rex 的边界

- **读**：会话、窗口、block 的结构，agent 程序状态，终端屏幕上的文字（只读）。
- **写**：~~只建、只关 rexside 自己的任务会话~~（已取消：不建也不关会话，见 decisions 1a）。~~向 agent 发输入（比如审查评论）只在用户明确点击时做~~（已取消：发审查评论随审查窗口删了，见 decisions 2）。
- **控制 Rex.app**：只在用户点击时让它切到某个会话或 pane 并到前台。Rex.app 没在运行时，就先打开它。
- **不碰**：Rex 的配置、Lua、hooks、设置、更新。

## 功能

只有一个阶段，下面 10 项都要做。

| # | 功能 | 说明 |
|---|---|---|
| 1 | Agent 总览 | 列出 Rex 里所有带程序状态的 agent（跨所有会话）：状态（idle / working / done / blocked / error）、blocked 的原因（`kind`、`msg`）、已等待多久、所属会话和 worktree、最近几行输出（纯文本）。排序：blocked 最前，其次 done、error，再其次 working，最后 idle。断线后自动重连。 |
| 2 | 跳转 | 点 agent：Rex.app 切到对应会话和 pane，并到前台；键盘留在终端里。 |
| 3 | 通知（改为交给 Rex.app，见 decisions 3b） | 见「形态」第 3 条。注意 agent 自己可能也用 OSC 9 / 777 发通知，Rex.app 会不会弹要实测，重复时以不打扰为准。 |
| 4 | 快捷键面板（已取消，见 decisions 1a） | 见「形态」第 2 条。 |
| 5 | 新建任务（已取消，见 decisions 1a） | 选仓库，选新分支或已有分支，新分支选基线（默认是仓库的默认分支）→ 建 worktree → 运行该仓库的初始化脚本（可选，按仓库配置）→ 在 Rex 里新建会话，工作目录就是这个 worktree → 启动选中的 agent（命令可配置，默认 claude、codex）。worktree 默认放在 `<仓库的上级目录>/worktrees/<仓库名>/<分支名，/ 换成 ->`，例如 `~/Code/acme/app` 的 worktree 放在 `~/Code/acme/worktrees/app/…`。这个位置可以全局改，也可以按仓库改。 |
| 6 | 打开已有 worktree（改成只跳转：仓库区列出所有 worktree，点了跳到那里已开的终端，不新建会话，见 decisions 1a；后来跳转也交给标签页列表，仓库区只管 Git 和 PR，见 decisions 3b） | 列出仓库所有 checkout：主 checkout 排第一，其余按最近提交排序，可以过滤。已经在 Rex 里开着的，直接跳过去；没开的，新建会话。 |
| 7 | 清理任务（已取消，见 decisions 1a） | 先关掉 rexside 为这个任务建的 Rex 会话，等程序退出，再 `git worktree remove`。有未提交改动、未推送的提交、子模块提交时先警告。这个目录里还有别的会话（不是 rexside 建的）时，提示用户，不去关它们。 |
| 8 | Git 状态 | 每个任务显示分支、相对上游或基线的领先/落后、未提交改动数，文件变化后自动刷新。 |
| 9 | 变更审查（已取消，改成开到 VS Code 里看，见 decisions 2） | 审查窗口里看三种 diff：工作区改动、分支相对基线、agent 最后一轮的改动（「最后一轮」暂不做，见 decisions 2）。可以逐行写评论，汇总后一次发给对应的 agent。 |
| 10 | PR 和 CI | 每个任务显示 PR 状态和 CI 结果（走 `gh`），可以一键打开 PR。 |

### 明确不做

- 不是核心需求的：用量额度（Claude、Codex），多机（Rex 的远程 host），显示 Rex 的程序续跑状态，文件预览。
- 超出定位的：画终端，嵌入 Rex，改 Rex.app 的配置，内置浏览器，模拟器，云沙箱，语音，手表，编辑器，用聊天界面代替终端。

## 非功能要求

- **轻量**：原生、快、小；不为不需要的功能付出体积和复杂度。
- **不联网**：只连本机 Rex，再加上 `git`、`gh` 自己的网络访问，不连其他第三方服务，没有遥测。
- **接口选择**：优先用 Rex 有文档的接口，即 `rex` 命令行和 `rex.control.v1` 控制接口。用到没写进文档的东西（比如 Rex.app 的客户端动作名）时，集中放在一个模块里，并记进 `docs/decisions.md`。
- **开源**（用户 2026-12-10 定）：Apache-2.0，放在 github.com/unofn/rexside。只用本机的自签名身份签名（见「签名」），不做公证，不发布编译好的 app。

## Rex 事实（2026-12-08 在本机核实）

- **CLI**
  - 路径：`/Applications/Rex.app/Contents/Helpers/Rex Server.rex/Contents/MacOS/rex`；版本 `rex 1.0.1`，API revision 31。
  - `rex __internal skill` 打印给 agent 的用法指南。
  - 文档：<https://www.superlogical.com/rex/docs>。网址后面加 `.md` 能拿到 Markdown，目录在 `llms.txt`。
- **程序状态**：程序通过 OSC 7501 上报，文档是 `build/program-status.md`。
  - 状态有 `idle`、`working`、`done`、`blocked`、`error` 五种，`blocked` 会带 `kind` 和 `msg`（base64 编码）。
  - 例子：`printf '\e]7501;state=%s:msg=%s\e\\' blocked "$(printf '%s' 需要确认 | base64)"`。
  - Rex.app 目前只在会话选择器和 tab 标题上显示状态。文档里没提到 Rex 会为状态发系统通知，但实测会为等你、完成、出错发（见 decisions 3b）。
- **读取状态**
  - API 里有 block 方法 `com.superlogical.terminal.program_status` 和 `program_resume_records`，用 `rex api call help.all` 能查到。
  - Lua 事件里有 `terminal.program_status_changed`。
  - 控制接口里对应的事件名还没核实。
- **事件流**
  - `rex events --json` 逐行输出事件：会话的创建、删除和状态变化。
  - 加 `-s <会话>` 只看一个会话，包括它的 block 发出的自定义事件。
  - 加 `--all` 看全部事件，包括客户端连接和断开。
- **结构**
  - `rex ls --json` 列会话；`rex block ls --json` 列 block，字段有 `block_id`、`creator_name`、`flavor`、`label`、`owner`、`placement`、`window_id`，不含状态。
  - `session.view` 返回一个会话的窗口布局和 block。
  - `rex new <名字> -c <目录> --window <名字> --json -- <命令>` 新建会话，返回 `session_id`，以及 `initial_windows[]` 里的 `window_id` 和 `block_ids`。
- **控制 Rex.app**
  - Rex.app 作为客户端连在服务器上，类型是 `app`。
  - `rex client inspect <id> --json` 列出它开放的动作，包括 `session.select`、`session.switch`、`client.tab.goto`、`pane.focus`、`client.visibility.toggle`。
  - 执行方式：`rex -C <客户端> do <动作> key=value …`，或 API `client.perform`。各动作的参数还要用 `--json` 核实。
  - 服务端另有 `session.focus_block`、`session.focus_window`。
- **已在真 Rex.app 上验证（2026-12-08）**：验证程序的源码在 `.scratch/probe/src/main.swift`（第三版，构建脚本是同目录的 `build.sh`）。它只是一次性的验证代码，可以参考，不要直接搬进项目；里面的 A、B 两种跟随方式只用来对比，项目里只做 C。
  - **跳到指定 pane**：先调 `session.focus_block`（服务端 API）把那个 block 设成焦点，再 `rex -C <Rex.app 客户端> do session.select session_id=… window_id=…`。Rex.app 会切到那个会话和 tab，之后发给 Rex 的按键进入这个 pane。
  - **到前台**：`session.select` 不会把 Rex 调到前台，工作台要自己激活它（`NSRunningApplication.activate()`）。
  - **建会话不切画面**：用 `rex new` 建会话不会让 Rex.app 切过去，但 Rex.app 的会话列表里会多出这个会话。
  - **Rex 侧栏位置**：Rex.app 自己的会话侧栏在窗口左边，所以工作台起初默认放右边。后来用户关掉 Rex 的侧栏、由 rexside 代替，默认就改成了左边（2026-12-09，见「形态」里的「位置」）。
  - **面板配置**：用 `NSPanel`，样式 `[.nonactivatingPanel, .borderless]`，`canBecomeKey` 平时返回 `false`（行内改名时例外，见上面「不抢键盘」），`collectionBehavior` 设为 `[.canJoinAllSpaces, .fullScreenAuxiliary]`，app 用 `LSUIElement`（accessory）。这样点面板上的按钮，Rex 留在前台并保持键盘焦点；Rex 全屏时面板也能显示在全屏画面上（用户确认过）。`canBecomeKey` 如果返回 `true`，点 SwiftUI 按钮会让面板接管键盘。
  - **窗口跟随（用户选定做法 C：面板跟着鼠标走）**：
    - **背景**：跨进程没有办法把面板挂成 Rex 窗口的子窗口，只能自己跟。
    - **读位置**：
      - 辅助功能的窗口移动通知、辅助功能读到的窗口位置，拖动时都约 110ms 才更新一次，只能用来发现变化，不能用来跟随。
      - 读窗口服务用 `CGWindowListCopyWindowInfo([.optionIncludingWindow], 窗口号)`，一次约 0.06ms，偶尔 15ms。
      - 不要用 `CGWindowListCreateDescriptionFromArray` 传 `NSNumber` 数组，它会返回空。第二版验证程序就是因此一直退回到辅助功能读数；之前记的「约 20ms」是看错了数据，作废。
      - 窗口号：鼠标按下时，在 `CGWindowListCopyWindowInfo` 里从前往后找第一个包含鼠标位置的普通窗口，属于 Rex 的就是它。
    - **实测（2026-12-08）**：
      - 拖标题栏时，窗口服务把 Rex 窗口和鼠标按 1:1 一起移动：按「起点窗口位置 + 鼠标位移」算出的位置和实际位置平均差 0.8pt，最大 2.7pt。
      - 鼠标事件约 565 次/秒，从发生到收到中位数 0.2ms。
      - 鼠标开始移动后约 77ms，窗口位置读数才第一次变化（拖动起步）。
      - 这块屏 60Hz，每帧读位置的做法总要落后至少一帧。
    - **做法 C**：
      - 用只监听的 event tap（`CGEvent.tapCreate`，`.listenOnly`）收左键按下、拖动、松开。
      - 鼠标在 Rex 窗口上按下时，记下鼠标起点和窗口起点，并开始每帧（`CADisplayLink`）读窗口位置。
      - 读到窗口位置第一次变化且大小没变，就认定是在拖窗口。之后每个鼠标事件都把面板放到「窗口起点 + 鼠标位移」，窗口顶边不高过菜单栏。
      - 选文字、拖分隔条、拖 tab 时窗口位置不变，面板不动。大小变了（拖边缘缩放）就改成每帧按读到的位置跟。
      - 纠偏：鼠标停下 0.25 秒且位置读数稳定后，按实际位置校正面板，处理被菜单栏挡住、贴边平铺等情况。松开后跟到窗口停稳为止。
      - 贴外侧还是盖在窗口上，只在拖动开始和结束时决定，拖动过程中不切换。结束时需要切换的话，用动画过去。
      - 跟随期间用 `ProcessInfo.beginActivity([.userInitiated, .latencyCritical])` 防止定时被系统合并，结束后释放。
      - 只挪位置时用 `setFrameOrigin`，不触发重新布局。
      - 面板现在按鼠标事件的频率移动（约 550 次/秒），可以取整到整点再合并。
    - 拖动以外的变化（键盘移动、缩放、全屏、切换窗口）由辅助功能通知触发，之后每帧读位置，直到窗口停稳。
  - **签名**：
    - ad-hoc 签名的 app 重新编译后会丢掉辅助功能权限（已实测）。
    - 已建好固定的自签名代码签名身份「rexside dev」，用 `scripts/make-signing-identity.sh` 建，放在独立钥匙串（主 checkout 的 `.scratch/signing/dev.keychain-db`）里，密码 `rexside`。这个钥匙串不在系统的钥匙串搜索列表里，用户的登录钥匙串没动。
    - 签名前先 `security unlock-keychain -p rexside <钥匙串>`，再 `codesign --force --keychain <钥匙串> -s "rexside dev" <app>`。用法见 `scripts/build-app.sh`。
    - 已实测：这样签名后重新编译，辅助功能权限不会丢。
    - `tccutil reset Accessibility <bundle id>` 可以只清掉自己这个 app 的旧授权。
- **没有界面插件**：服务器能建的 block 只有 `terminal`、`fs`、`tunnel`、`onboarding` 四种（`block_creator.list`），没有可以嵌进 Rex.app 的界面插件。
- **可参考的代码**
  - Shepherd 的 `src/rex/`（Rust，MIT），里面有 Rex 会话、状态、跳转的实现，本机有一份在主 checkout 的 `.scratch/ref/shepherd`（commit 05a96ad，不进 git）。
  - Herdr 的 worktree 交互：本机有一份在主 checkout 的 `.scratch/ref/herdr-worktree-mod`（herdr-app，Apache-2.0，不进 git）。
