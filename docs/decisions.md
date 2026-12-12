# rexside 设计决定

记录模块划分、Rex 接口用法、依赖的未写进文档的东西、遇到的 Rex 限制。新的决定往后加，改了的决定直接改原条目并写明原因。

## 1. 模块划分

SwiftPM 一个包，五个 target（另有测试 target：每个模块一个）：

| target | 内容 | 归属 |
|---|---|---|
| `RexsideCore` | 共享模型和协议：agent 状态和名字、Rex 结构、Git/PR 状态、仓库总览、血缘、设置、路径/环境变量 | lead |
| `RexKit` | Rex 控制连接（WebSocket over Unix socket）、`RexMonitor`（结构、状态、最近输出、cwd、断线重连）、`RexService`（跳转）、`RexCommands`（标签页和会话的操作，见 9） | Rex worker |
| `GitKit` | git 调用、Git 状态、文件变化监听、`gh` PR/CI、所有仓库的 worktree 总览 | Git worker |
| `RexsideUI` | SwiftUI 界面和 AppKit 胶水：侧栏面板（跟随、可见性）、设置窗口、调试命令 | UI worker（`ServiceWiring.swift` 归 lead） |
| `rexside` | 可执行文件，只有 `main.swift` | lead |

依赖方向：`RexsideUI → RexKit, GitKit → RexsideCore`。`RexKit` 和 `GitKit` 互不依赖，经 `RexsideCore` 的协议对接：

- `RexControlling`（RexKit 实现）：跳转，用户点了才做（见 1a）。标签页列表的写操作走 `RexCommanding`（见 9）。
- `GitServicing`、`PRServicing`（GitKit 实现）。
- 界面只读可观察的 store：`RexMonitor`（agent 和会话）、`RepoOverviewStore`（所有仓库的 worktree、Git 状态、PR）、`LineageStore`、`SettingsStore`，写操作都走上面的协议。
- 具体类型只在 `RexsideUI/ServiceWiring.swift` 里出现，lead 合并时把占位实现换成真的。

### 具体类型的名字和构造（合并时 lead 按这个接）

```swift
// RexKit
public final class RexService: RexControlling { public init(monitor: RexMonitor) }
// GitKit
public struct GitService: GitServicing { public init() }
public struct GHService: PRServicing { public init(ghPath: String?) }      // nil = 在 PATH 上找 gh
@MainActor public final class RepoOverviewMonitor {   // 填 RepoOverviewStore
    public init(git: GitServicing, pr: PRServicing, store: RepoOverviewStore)
    public func setSources(_ directories: Set<String>)   // Rex 里终端的工作目录
    public func start(); public func stop()
    public func refresh(repo: String?)                    // nil = 所有仓库
}
```

接线（`ServiceWiring.make`、`AppController`）：`monitor.lineage = LineageStore`（要在 `start()` 前设）；`RexMonitor.cwds` 的值一变就交给 `RepoOverviewMonitor.setSources`。

## 1a. 定位：Rex 的增强控制台（用户定的）

rexside 只做 Rex 做不到的事，Rex 能做的就不做。按这条，用户在真 Rex.app 上试用后删掉了：

- **新建任务**（建 worktree、初始化脚本、建会话、启动 agent）和**打开 worktree**：会话和标签页在 Rex 里开。
- **清理任务**（关会话、删 worktree）。
- **快捷键面板和全局快捷键**：Rex 有自己的会话切换，侧栏点一下就能跳。
- **设置里的仓库、worktree 位置、初始化脚本、agent 命令**：仓库从 Rex 里终端的工作目录自动发现，不用配置。
- **点没有终端的 worktree 时新建会话**：现在只跳到那里已经开着的终端，没有就提示。（2026-12-10 用户改了主意，见 3b「仓库行的 ⊕」：Rex 自己新建会话选不了仓库，这件事 Rex 做不到。）

保留的：agent 总览（含血缘关系）、跳转、所有仓库的 worktree 和 Git/PR/CI 状态、审查改动并把评论发给 agent（后来取消，改用「在应用中打开」开到 VS Code 里看，见 2）。
对 Rex 的写操作只剩跳转和发审查评论，都是用户点了才做（发审查评论后来删了；替代 Rex 侧栏后又加了标签页和会话的操作，见 9）。`docs/requirements.md` 里新建、清理任务和快捷键面板
那几条因此不再做（需求文档本身没改，等用户确认怎么改）。

## 2. 审查改动（2026-12-09 取消，用「在应用中打开」开到 VS Code 里看）

- **用户定：不要 rexside 自己的审查窗口**。仓库区 worktree 行和标签页的右键菜单里，「审查改动」换成「在 VS Code 中打开」：用 VS Code（`com.microsoft.VSCode`）打开 worktree 的文件夹，改动在 VS Code 自己的源代码管理视图里看；把评论汇总发给 agent 不要了。
- **后来去掉了单独的「在 VS Code 中打开」**（用户同日：和「在应用中打开 › Visual Studio Code」重复）。看改动就是「在应用中打开」里选 VS Code，打开的目录和其他应用一样：worktree 行是这个 worktree；标签页是它的 agent 所在的 worktree（包含工作目录的最深的那个），没有就是 agent 或终端的目录（shell 标签页开在子目录里就是那个子目录，VS Code 自己会找上层的仓库）。
- **删掉的**：审查窗口、diff 模型和解析、GitKit 读 diff（`DiffService`、`GitService.diff`）、给 agent 发审查文字（`RexControlling.sendToAgent`）、设置里的「发送评论后按回车提交」（旧设置文件里的 `submitReviewWithEnter` 照样能读，读到就忽略）、`review` 调试命令。原来的设计（按 worktree 打开和发送对象、diff 不往仓库写东西的做法、「agent 最后一轮」）和实现都在 `60f2cdb`。

## 3. 两种 diff 的定义（随审查窗口删了，见 2）

原来是工作区改动（`HEAD` 对工作区，含未跟踪文件）和分支相对基线（`merge-base(base, HEAD)` 对工作区）。基线的取法仍用在仓库区的领先 / 落后上：默认是仓库默认分支，优先 `origin/<默认分支>`。

## 3a. Git 层的其他决定

- **只读用户的仓库**：仓库区、Git 状态、PR 都只读（`GIT_OPTIONAL_LOCKS=0`，不 fetch）。建 worktree、删 worktree、跑初始化脚本随新建任务和清理一起删了。
- **仓库从哪来**：Rex 里每个终端的工作目录解析到所在仓库的主 checkout（`rev-parse --show-toplevel --git-common-dir`），再列出这个仓库所有 worktree。最后一个在这个仓库里的终端离开时，仓库从侧栏消失。
- **文件监听**：每个仓库两路 FSEvents：所有 checkout 的目录级事件（归到最深的 checkout，`git check-ignore` 忽略的不算），和 git 公共目录的文件级事件（`index` 只刷新那个 checkout，`HEAD` 重列，`refs/heads/x` 刷新用到 x 的 checkout，`objects`、`logs`、锁文件等忽略）。所有 git 调用都带 `GIT_OPTIONAL_LOCKS=0`，最多同时 4 个。
- **PR**：每个仓库两次 `gh pr list`（open 带检查、全部状态不带，见 8），按分支名对上 worktree：有开着的取开着的，否则取最近更新的；陌生人 fork 的同名分支不算。所有仓库共用一个队列，一次只跑一个 gh，每个仓库 60 秒一轮，有 worktree 的分支上有 CI 在跑时 15 秒，push 后马上查一次。没 PR 算 `noPullRequest`，没有远程、远程不在 GitHub 上也算没 PR；gh 缺失、没登录、出错算 `failed`，侧栏不显示错误标记（原仓库行上的橙色「PR」标记在 2026-12-11 按用户要求去掉），只继续按轮询重试。开发时的 `dev-watch.sh` 默认不跑 gh，要看真 PR 得显式给 `REXSIDE_GH`。`scripts/fake-gh` 按 `FAKE_GH_SCENARIO` 或 `FAKE_GH_FIXTURE` 返回固定 JSON，URL 指向 `github.invalid`。

## 3b. 界面层的决定

- **侧栏**：`NSPanel`（`[.nonactivatingPanel, .borderless]`，平时 `canBecomeKey == false`，只有行内改名时临时可以成为 key（`PanelKeyboard`，见 9），`[.canJoinAllSpaces, .fullScreenAuxiliary]`），app 是 accessory。只在 Rex.app 或 rexside 在前台时显示。没有辅助功能权限时是浮动面板，靠顶部把手拖动，位置存在 `AppSettings.floatingFrame`。
- **跟随**：只做 C（跟着鼠标走），纯几何和拖动判定放在 `PanelGeometry`、`FollowTracker`，有单元测试；AppKit 部分在 `WindowFollower`。「让 Rex 窗口让位」打开时，用辅助功能把 Rex 窗口收窄，只在跟随模式下生效，默认关。
- **布局（照 herdr 的结构、Rex 的外观，见 3c；下面的 Agents 区已被 9 的标签页列表替换，这段只留作历史）**：一行一个，分区标题是普通灰字（「仓库」「Agents 5」），不放多余按钮和提示文字。上面是仓库区（每个仓库的主 checkout 一行，所有 worktree 缩进在下面，↑↓、未提交改动数、PR 号和 CI 点、在那里干活的 agent 的状态），默认按内容高度、最多占 45%；和 Agents 之间的分隔线可以拖（悬停变蓝），拖过后按侧栏高度的比例记住，双击恢复自动（后来改成拖的只是上限，见下面「仓库区的高度」）；没有仓库时整块不显示。下面是 Agents，照 herdr：标题右边的排序按钮在「按会话分组」（默认：按 Rex 会话分组，组内按 Rex 里标签页的顺序，不按紧急程度挪位置；由别的 agent 的终端开出来的会话或标签页缩进在它下面）和「优先级」（按状态分组：等你、完成、出错、工作中、空闲，组标题用状态色并带数量，组内等得最久的在前）之间切换；右键「置顶」的 agent 排在最上面的「置顶」组。跨会话的行写成「会话 · 名字」。空闲的 agent 名字变暗；完成是蓝点，工作中是琥珀色转圈，等你是橙色脉冲（和 herdr 一样）。第二行只给需要你的 agent：等你的原因，或完成、出错时最后说的话。每个组标题点一下可以收起或展开（悬停或收起时显示箭头）。排序方式、置顶、收起的组都记在设置里。
- **仓库区只管 Git 和 PR，标签页列表做了的它不做**（用户 2026-12-10：「上下的职责要分清，下面区域已经做了的，上面的就不需要了」）：agent 的状态、Rex.app 正在看哪里、跳到终端，都是下面标签页列表的事。所以仓库区去掉了最右一格的 agent 状态、「Rex 正在看的那个仓库」的高亮、点 worktree 行跳到那里的 agent（以及仓库行菜单里的「跳到这里的 agent」）。仓库区现在能点的只有：有 worktree 的仓库行（展开 / 收起）、PR 号（打开 PR）、悬停时的 ⊕（见下）、右键「在应用中打开」。悬停时每一行都有同样的浅底色（每行都有 ⊕ 和右键菜单；只给点了能折叠的仓库行上色，用户觉得两种行效果不一致），按下的反馈只在点了有作用的行上。PR 通知点了还是跳到那个 worktree 的 agent（通知不在两个区里）。
- **仓库行的 ⊕**（用户 2026-12-10 要和会话标题一样能新建，评估后选了「在这里开新会话」，不是新建 worktree：那个和 1a、AGENTS.md「不建也不删 worktree」冲突）：仓库行或 worktree 行悬停时行首的图标（仓库的色块、worktree 的分支图标）变成 ⊕，点了在那个 checkout（仓库行是主 checkout）开一个新的 Rex 会话，会话名用仓库名或 worktree 目录名，Rex 随即切过去（`RexCommand.newSession` 带 `cwd`，和工具栏的新建会话同一条路）。Rex 自己的新建会话只能从家目录或当前标签页的目录开始，挑不了仓库，所以这件事归仓库区；和下面会话标题的 ⊕（在已有会话里加标签页）不重复。放在行首不放行尾：行尾是 Git 标记和 PR 号，⊕ 放那里要么盖住 PR 号（悬停整行才能点 PR，正好被盖），要么悬停时把它们挤开，要么一直留一格空位（第一版就是留空位，名字被截断、每行右边空一截，用户：「ui 不太好吧」）。行首的图标位本来就在，换成 ⊕ 不挪也不盖任何东西。
- **仓库区每行的标记**（用户 2026-12-10：「这些状态是什么意思，梳理一下优化展示」）：从左到右是名字、分支（worktree 名和分支不一样时才写）、Git 状态、PR。原来几种意思都用小圆点（未提交改动是橙点加数字，PR 后面的 CI 是彩色点，最右边是 agent 状态），颜色还和「等你」撞。改成：
  - **Git 状态**（中性灰，不催人）：`✎3` 是 3 个文件有未提交的改动；`↑2` 是 2 个提交还没推到上游，`↓1` 是上游有 1 个提交还没拉下来（没有上游的 worktree 比的是基线，如 origin/main）。
  - **PR**：`#5007` 按 PR 状态上色（开着绿、草稿灰、合并紫、关闭暗），开着时后面跟 CI：✓ 通过（绿）、✕ 失败（红）、灰色时钟是还在跑。点了打开 PR。
  - 每个标记悬停都有说明（具体数字、对的是哪个上游或基线）。
- **仓库区的高度**（用户 2026-12-10）：默认按内容高度，最多占 45%，内容更多时滚动。拖分隔线时它一直跟着指针走，松手停在哪就是哪（比内容低也行，下面留空），按比例记住；双击分隔线回到按内容自适应（滑过去）。中间试过两版都不对：拖的只是上限、超过内容就拖不动（用户：「现在拖拽不了了」），以及跟手但松手后弹回内容高度；用户给了分隔线停在下面的截图：「我是想要这样子的」。
- **鼠标指针**（用户 2026-12-10：「鼠标样式梳理一下并优化」）：rexside 从来不是前台 app（侧栏不抢 Rex 的焦点），SwiftUI 的 `pointerStyle` 和 AppKit 的 cursor rect 都只对前台 app 生效，所以指针一律由 `onHoverAlways(cursor:)`（常开的 tracking area）来设，原来分隔线上两套并用、窗口把手的 cursor rect 实际不起作用。按 macOS 的惯例只有三处不是箭头：
  - 分隔线：系统的上下调整指针（`NSCursor.rowResize`），到硬性边界（仓库区最小高度、标签页列表最小高度）时只画还能动的方向，拖动中保持。
  - PR 号：会打开网页，像链接一样是手指。
  - 浮动面板左上角的把手：张开的手，拖窗口时握拳。
  - 其余（标签页行、会话标题、仓库行、按钮、拖标签页时）都是箭头，和 Rex 的侧栏一样；改名时输入框里是 I 形（那时侧栏临时成为 key）。按住按键拖出某个设了指针的区域时不重置指针，免得拖分隔线时闪回箭头。
- **没有手动刷新（用户定的：应该自己刷）**：仓库区和 agent 的 Git、PR 状态都自动更新：文件和 git 的变化（编辑、暂存、提交、切分支、fetch）靠文件监听，PR 每 60 秒重读一次。菜单里不放「刷新」。
- **侧栏的层级**：Rex 在前台时侧栏是浮动层（可能盖住 Rex 窗口边缘，要在 Rex 上面）；rexside 自己的设置窗口在前台时，侧栏降成普通窗口、排在那个窗口下面，不会盖住它。回到 Rex 时恢复浮动层。
- **所有窗口跟随 Rex.app 的深浅色和主题**（见 3c）。早先是固定深色（用户定的「跟 Rex 一样用深色」），现在直接读 Rex 当前用的主题，Rex 换浅色主题时一起变浅。
- **名字和 Rex.app 一样**：自己改过的标签页名 > 程序设的终端标题（不是 shell 设的，去掉开头的转圈字符）> 状态里的 title 或程序名（`Agent.displayTitle`、`RexNaming`）。默认标签页名是 `Window ` 加 window ID 最后 8 位，不算自己改过的。
- **动画**：工作中是转圈的弧，等你是往外扩散的点（都用 `TimelineView` 按显示时钟画，父视图的动画影响不到），状态切换时图标缩放淡入；行的增删和挪动用 `.snappy` 弹簧，等待时长数字滚动，悬停高亮淡入淡出。系统开了「减少动态效果」时不转不闪。
- **没有全局快捷键**：先是用户不要 ⌃⌥⌘J、改成默认不设，后来按 1a 整个删了。
- **agent 的通知不发（用户定的；PR 的通知见 8）**：agent 等你、完成时 Rex.app 自己会弹系统通知（真 Rex.app 上实测：「verify-agent - Waiting for an answer」和完成各一条），rexside 再发就是一件事两个横幅。用户的决定：重复的通知不应该有，也不给选项，所以 rexside 不发任何通知，相关代码（通知策略、通知控制器、通知设置、agent 自己 OSC 9/777 的跟踪、`REXSIDE_NO_NOTIFY`）都删了，也不再请求通知权限。怎么提醒在 Rex.app 的设置里调。agent 出错时 Rex.app 也会发通知。这是 2026-12-11 从系统日志查到的：用户平时用的 agent 出错过两次，Rex 每次都提交了通知请求，系统也收下了，但横幅上写了什么没看到。所以 rexside 也不补出错通知。只有 rexside 知道的事件，和用户讨论后再做（后来定了 PR 事件，见 8）。
  - 查 Rex 发过哪些通知，不用截屏：`/usr/bin/log show --last 1d --predicate 'process == "Rex" AND eventMessage CONTAINS "program activity notification"'`。每行的通知 id 末尾是状态（done、blocked、error）。同一时刻 Rex 还有一行 `Added notification request: [ hasError: 0 …]`，说明系统收下了。在 zsh 里要写全路径，因为 `log` 是 zsh 的内建命令。
- **调试命令**（`REXSIDE_DEBUG=1`，按实例名寻址）：`snapshot`（也画隐藏着的侧栏）、`settings`、`panel-frame`、`appearance`、`close`、`quit`。`review` 那几条随审查窗口删了（见 2）。
- **假服务**：app 里的 `REXSIDE_FAKES` 随新建任务一起删了；测试里的假 `RexControlling`、`DiffProviding`（`Tests/RexsideUITests/Fakes.swift`）只给审查窗口用，随它删了。

## 3c. 外观跟随 Rex.app（用户 2026-12-09：「ux ui 要好好优化，适配 rex」）

结构照 herdr（用户早先定的），颜色、材质、尺寸、图标照 Rex.app，让侧栏看起来是 Rex 窗口的一部分。全部只读，都在 `Sources/RexsideUI/RexLook.swift` 一个文件里；Rex.app 按 bundle id（`com.superlogical.rex`）找，不往仓库里复制 Rex 的任何资源。找不到 Rex.app 或格式变了时用内置的 Merino Dark（Rex 的默认深色主题），其余（图标、当前会话）就没有。

- **主题**：Rex 的偏好设置 `Workspace.appearance`（dark / light / 跟随系统）、`Workspace.darkThemeID` / `lightThemeID` 选出主题，颜色取 Rex.app 自带的 `SuperUI_SuperDesignTokens.bundle/.../themes.json` 里这个主题的 `semantic`（content、contentSecondary、surface、strokeSubtle、accent、danger、success、warning、info、terminalAnsi*）。状态色也取主题的：完成 info（蓝）、工作中 warning（琥珀）、出错 danger、等你是 danger 和 warning 的混色（橙）、PR 和 CI 通过 success。每秒读一次偏好（cfprefsd 有缓存，很便宜），Rex 里换主题、切深浅色，rexside 所有窗口跟着变（设 `NSApp.appearance`）。
- **窗口材质**：照 Rex 的 `Workspace.interfaceStyle` 选做法：blendTheme（用户现在用的）是玻璃上盖 80% 的主题 surface 色（浅色主题 72%）；modern 是玻璃上盖 62% 黑；useTheme 用主题 canvas 纯色；system 用系统窗口色。起初照搬 Rex.app 里 `MaterialStyles-*.json` 的数值（玻璃、surface 50% 着色、垫 40% 黑），但同样的数值在 SwiftUI 玻璃上淡得多，真屏幕上压在浅色窗口上会透出背后的内容；现在的数值是放在 Rex 旁边取色对出来的（Merino Dark：rexside #161a22，Rex 侧栏 #17191d）。浅色主题和 modern 没在真屏幕上量过。侧栏圆角 16pt 连续曲线，和 Rex 窗口一样（从截图量的）。
- **尺寸**：行高 28pt、8pt 连续圆角、悬停是 5% 的文字色、选中是 15%，和 Rex 的标签行一样（选中行真屏幕取色：rexside #373c42，Rex #393a40）；组标题 11.5pt；侧栏顶部 48pt 高，列表和 Rex 自己的侧栏从同一高度开始。
- **图标**：Rex 标签页用的程序字形（Rex.app 里 `SuperBlockIcons_SuperBlockIcons.bundle` 的 `block-glyph-claude`、`codex`、`terminal`、`git`）运行时读出来，画在小圆角方块上（Claude 橙底白字，其他是浅色底）。worktree 行用 Rex 的 git 字形。读不到时退回 SF Symbols。
- **当前标签页高亮**：Rex.app 切会话时把当前会话写进偏好 `Workspace.lastFocusedSession`；再从 Rex 服务器的会话视图取这个会话的当前标签页（`active_window_id`）和其中有焦点的窗格（`focused_block_id`），对应的 agent 行、以及它所在的 worktree 行用 Rex 选中标签的样子高亮。不知道时不高亮。真机上从侧栏跳到测试会话，两秒内的截图里高亮已经跟上；具体延迟没量。
- **行上的「…」**：鼠标移到行上时右边出现「…」，点开就是右键菜单的内容（Rex 的标签行也是这样）。
- **悬停**：侧栏从不抢焦点（Rex 留在前台），而 SwiftUI 的 `onHover` 只在本 app 是前台时才有，真屏幕上 Rex 在前台时悬停全部失效。所以侧栏里的悬停（行、组标题、按钮、分隔线和它的光标）都用始终生效的 AppKit 跟踪区（`onHoverAlways`，在 `Look.swift`），它不接点击，点击照样落到下面的内容；视图挪动后会重新判断指针在不在里面。
- **审查窗口**：已删（见 2），所以也不再读 Rex 设置里的终端字体。设置窗口的底色仍是 Rex 的终端底色。
- **调试**：进程内截图画不出玻璃，截图时临时换成接近玻璃的纯色（`RexLook.snapshotting`）。`rexsidectl <实例> '{"cmd":"rexlook","theme":"merino-light"}'` 临时换主题看效果，`{"cmd":"rexlook"}` 恢复。截图在 `.scratch/shots/ux/`。
- **Agents 区不收缩**：Rex 自己也有按优先级分组的 Activity 列表（偏好 `Workspace.sidebarShowsActivity`、`activityGrouping`，用户目前关着），看起来和 Agents 区重叠。用户定（2026-12-09）：「Rex 的没有血缘关系」，所以 Agents 区留着；它比 Rex 多的就是血缘（谁开出了谁），默认的「按会话分组」把血缘缩进画出来。

## 4. Rex 接口用法

- **连接**：控制接口 `rex.control.v1`，WebSocket，`GET /api/control`，走 Unix socket。服务器自己在 `GET /llms.txt` 提供完整文档（API revision 31），这是我们依据的文档。
  - Network.framework 的 WebSocket 不能用在 `.unix` 端点上带请求路径（实测握手直接失败），所以 `RexKit/UnixWebSocket.swift` 自己实现了一个最小的客户端：掩码帧、ping/pong、分片重组、不压缩。
  - hello 里 `client.kind` 报 `other`，免得按 `kind=app` 找 Rex.app 时找到自己。
- **只读接入**：`session.attach_all`（`event_scope: all`），不 `session.attach` 任何会话，所以 rexside 不会出现在用户会话的客户端列表里，也不占 block 的 owner。
- **初始状态**：`attach_all` 之后对每个会话 `session.view`，对每个终端 block 调 `com.superlogical.terminal.program_status`。之后靠事件更新：`session_created/destroyed/moved`，`session_event` 里的 `session_view_changed`（按 revision 去重后重读 view）、`session_label_changed`、`block_closed`，以及 `block_event` 里的 `program_status_changed`、`program_status_removed`、`pwd_changed`、`process_changed`。
- **状态记录**：一个 block 可能有多条记录（root + 子 id）。按优先级取代表记录：blocked > done > error > working > idle，同级取最新。`msg`、`title` 在事件和方法结果里都已经是解码后的文字。
- **等待时长**：block 的代表状态变化时记下当时记录的 `updated_at`；同一状态的后续上报不重置。重连后状态没变就保留原来的起点。
- **最近输出**：`format`（`text`、`trim`、`unwrap`、`max_bytes`）只返回开头，超过时用 `total` 加 `blob_read` 从 `total - 8KiB` 读到结尾，丢掉第一行半截。每 2 秒刷新一次有状态的 block，状态变化时立即刷新。
- **cwd**：终端方法 `process` 的 `foreground.cwd`（没有就 `child.cwd`），`pwd_changed`/`process_changed` 时重读。
- **前台进程**：以 `process_changed` 为准；为了 cwd 读 `process` 时也顺带更新进程名。机器忙时 Rex 对一闪而过的程序可能一个 `process_changed` 都不发（自查时测试里抓到：事件说 zsh，中间一次读看到脚本，之后再没事件），读到的程序退出后也没有事件来纠正，标签页就一直停在那个程序上。所以读到的进程和最后一个事件说的不一样时，隔 1 秒再读，每次加倍到 5 秒，直到读的和事件一致或者来了新事件。
- **重连**：连接断了就 0.5s 起指数退避（最多 5s）重连，重新 `attach_all` 并全量重读。断开期间界面保留旧数据并显示「已断开」。
- **读结果和事件合并**：按 `seq` 合并（`StatusLedger`）：读结果已经包含的事件跳过，读的过程中到达的事件先存着再重放，删掉的记录不会被晚到的读结果带回来。旧连接的结果丢弃，已销毁的会话不会被晚到的 view 复活。初始读时单个会话或 block 出错就跳过，不让整个连接失败。
- **给 agent 发审查文字**（随审查窗口删了，见 2）：原来是一次 `block.event` 的 `paste`（CRLF 换成 LF），确认后再单独写一个 `\r`。多行中日韩文字只算一次提交（假 agent 实测）。
- **跳转**（`RexAppBridge`）：`session.focus_block` → `client.list {kinds:["app"]}` 选 Rex.app → `client.perform session.select` → 选中成功后才激活 Rex.app。只有连的是用户默认服务器时才会等待或启动 Rex.app；独立服务器上没有 Rex.app 客户端就直接报错，不碰真 Rex.app。

## 5. 依赖的未写进文档的东西

集中在 RexKit 的 `RexAppBridge`（Rex worker 实现）：

- Rex.app 作为 `kind=app`、`name=Rex` 的客户端连在服务器上，它开放的动作 `session.select`（参数 `session_id`、可选 `window_id`）。用 `client.perform` 调。动作名和参数来自 `client.inspect`，不在公开文档里。
- 跳转顺序（已在真 Rex.app 上验证）：先 `session.focus_block`，再对 Rex.app 客户端 `session.select`，最后 `NSRunningApplication.activate()`。
- Rex.app 的 bundle id `com.superlogical.rex`。
- 侧栏跟随读 Rex 窗口位置用的是 `CGWindowListCopyWindowInfo`，按 Rex 的 pid 找窗口。
- 鼠标指针：rexside 总在后台，窗口服务器默认不理后台 app 设的指针（用户实测分隔线上一直是普通箭头）。启动时用私有的 `CGSSetConnectionProperty(conn, conn, "SetsCursorInBackground", true)` 打开后台设指针（`Panel/BackgroundCursor.swift`，`dlsym` 找符号，找不到就记一行日志，指针保持箭头，其他不受影响）。每种指针第一次设时在 events.log 记一行有没有生效。

## 6. Rex 的限制

- 没有界面插件：服务器只能建 `terminal`、`fs`、`tunnel`、`onboarding` 四种 block，所以 rexside 只能是独立窗口。
- 控制连接上没有「输出变化」事件（只有数据连接能流式拿输出，而数据连接需要 `session.attach`），最近输出只能轮询 `format`。
- `format` 的 `max_bytes` 只截开头，读结尾要两次调用。
- 在独立服务器上没有 Rex.app 客户端，跳转只能单元测试调用顺序，真跳转留到最后在真 Rex.app 上验收。
- `blob_read` 从 UTF-8 字符中间开始读时，每个零散字节返回一个 U+FFFD，下一次的 offset 要把它们各算 1 字节，不是 3。
- 每个 block 只保留约 4 个存起来的结果，新的 `format` 会挤掉旧的；结果已经没了就重读一次。
- `format` 不带 `max_bytes` 时，输出超过 1 MiB 就报 `too_large`。
- 用 `shell: none` 加默认的 `login` 启动的命令，前台进程一直是 root 的 `/usr/bin/login`，读不到 cwd（测试里用 `login: false`）。
- 程序在 shell 提示符下退出时，Rex 以原因 `foreground` 移除它的状态记录；`pwd_changed` 的 `pwd` 是 `file://host/...`。
- 超过服务器 `max_message_bytes` 的请求会让整条连接被关掉，所以发之前先检查大小，超了只让这一个请求失败。
- 往用户的登录 shell 里打的命令会进 shell 历史。测试和开发用的假 agent 命令以空格开头（用户开了 `histignorespace`）。
- Rex.app 自己有「系统通知」类设置（`client.setting.notifications.activity.system_notifications` 等动作名），rexside 不能读也不能改它（不碰设置）。实测 Rex.app 会为等你和完成弹通知（出错没测），rexside 因此不发 agent 的通知（PR 的见 8）。

## 7. 开发约定

- 环境变量（`RexsideCore/RexsideEnvironment.swift`）：`REXSIDE_REX_SERVER`、`REXSIDE_DATA_DIR`、`REXSIDE_GH`、`REXSIDE_PANEL=floating`、`REXSIDE_ALWAYS_SHOW=1`、`REXSIDE_HEADLESS=1`、`REXSIDE_DEBUG=1`、`REXSIDE_INSTANCE`、`REXSIDE_NOTIFY_LOG=1`（PR 通知只写 `notifications.jsonl`，不弹系统通知；无界面时也是这样，在 `Notify/PRNotifier.swift` 里读）。
- 脚本：`scripts/dev-watch.sh`（改了 `Sources/` 就重新打包并重启 app，边改边看；默认连用户的服务器只读，数据在 `.scratch/data-live`，调试实例名 `live`）、`scripts/rex-server.sh <名字> start|stop|rex …`（独立服务器）、`scripts/build-app.sh`（打包并用「rexside dev」签名；钥匙串按主 checkout 的绝对路径找，worktree 里也能用）、`scripts/dev-run.sh <名字>`（指向 `.scratch` 运行）、`scripts/rexsidectl <实例> snapshot …`（调试命令，进程内截图，不需要屏幕录制权限）、`scripts/fake-agent.py`（假 agent）。
- 截图：`REXSIDE_HEADLESS=1` 时窗口完全透明且不接鼠标，不打扰用户屏幕；`rexsidectl snapshot` 在进程内把窗口内容画成 PNG。
- 数据：`<数据目录>/settings.json`、`lineage.json`、`events.log`、`pr-seen.json`（PR 通知的基线）、`notifications.jsonl`（无界面或 `REXSIDE_NOTIFY_LOG` 时的 PR 通知）。
- 本地事件日志 `<数据目录>/events.log`（`RexsideUI/EventLog.swift`）：跳转、侧栏显示隐藏、跟随落点（验收时还记过快捷键、点通知和通知决定，那些代码已删）。没有屏幕录制权限时，真 Rex.app 验收靠它取证。
- 用户在用屏幕时测界面（用户 2026-12-10：「cua 能不能在不干扰正常使用的情况下测」）：
  - 用 `HEADLESS=0 REXSIDE_PANEL_BEHIND=1 scripts/dev-run.sh <名字>` 起一个连独立服务器的实例，面板压在所有窗口后面。
  - cua-driver 只按可访问性元素、截单个窗口：不切前台，不动指针。
  - 测试包用 `REXSIDE_APP` 打到 `.scratch`，用完 `lsregister -u` 后删掉。
- 标签页行和会话标题的可访问性子元素：
  - 行下面是一组按钮（`TabAccessibilityButtons`，会话标题用 `SessionMenu`），内容是右键菜单里当下能做的项，加上悬停才出现的 ×。
  - 为什么不用 `accessibilityActions`：自定义动作 cua-driver 调不了，它只能按下树里的元素，或执行几种标准动作（试过，2026-12-10）。只用一种做法，VoiceOver 也不会读两遍。
  - 后台右键打不开 SwiftUI 的右键菜单。打开菜单也会在用户屏幕上弹出来，所以不走这条路。
  - 这些按钮替换了行原来的子元素：行的文字在 label 里，活动视图卡片上的文字放进 value。
  - 合成按钮的位置是 SwiftUI 算的，不在行上。VoiceOver 的高亮框会画在行下面。
  - 「在应用中打开」不放进去，按下会把别的 app 切到前台。仓库行的「在这里新建会话」还是自定义动作。
- 独立服务器上测不了静音和标为未读：这两个是 Rex.app 客户端的动作，没有 Rex.app 就不生效。
- 「重命名」会让面板拿走键盘焦点（`panelKeyboard`），用户正在打字时不要在后台按它。
- 滚动测不了：cua-driver 发的滚轮事件（不管发给整个桌面还是只发给侧栏窗口）都滚不动侧栏列表，用户用真触控板滚是好的（2026-12-10）。列表滚动只能人手验。

## 8. PR 通知（用户 2026-12-09 定）

agent 的等你、完成由 Rex.app 通知，rexside 不重复；rexside 只为 Rex 不知道的 PR 事件发系统通知：**CI 变失败、PR 被合并、PR 被关闭（未合并）**。

- **什么算一次事件**（`GitKit/PREvents.swift` 的 `PREventDetector`，纯逻辑）：按（仓库, 分支, PR 号）和上次看到的比。
  - CI 失败：PR 是 open 或 draft，CI 从非 failure（success、pending，或 none：很快就失败的检查可能根本看不到 pending）变成 failure。CI 离开 failure（修好、重跑、新 push）之后再失败会再发一次，一直失败不重复发（lead 定的：新的失败是新消息；worker 最初的「每个 PR 只发一次」会漏掉修好后又坏的）。
  - 合并 / 关闭：上次是 open 或 draft，这次是 merged / closed。每个 PR 只发一次（重开后再关不再发）。
  - 第一次看到的 PR 只记基线，不发（已经失败、已经合并的都不算）。分支换了新 PR 号也算第一次看到。
- **只管仓库区里有 worktree 的分支**：别人的 PR 不发、也不记基线。gh 的结果可能比 worktree 列表先到（刚启动时），所以列表更新后会再比一次，停机期间的变化不会因此丢掉；gh 失败时不比。
- **基线持久化** `<数据目录>/pr-seen.json`：dev-watch 每次重启 app 都不重发，停机期间合并、关闭、CI 失败的，重启后发一次。先存基线再发通知；没变化不写；状态和 CI 90 天没变、现在也不在仓库区的条目删掉；文件读不懂就从头记。
- **刷新更及时**（`RepoOverviewMonitor`）：每个仓库一个 PR 定时器，每次结果回来重新排：有 worktree 的分支上有 open PR 的 CI 是 pending，15 秒（`pendingPRInterval`）后再读，否则 60 秒。别人的 pending PR 不算：忙的仓库里总有在跑的，会变成一直 15 秒。git 公共目录里 `refs/remotes/...` 或 `packed-refs` 变了（push，或者 fetch）就马上重读这个仓库的 PR，两次至少隔 `minRefreshGap`。gh 仍然所有仓库共用一个队列，一次一个。
- **通知**（`RexsideUI/Notify/PRNotifier.swift`）：标题「demo #5001 CI 失败」「… 已合并」「… 已关闭（未合并）」（英文界面是「demo #5001 CI failed」「… merged」「… closed (not merged)」，按发通知那一刻的语言，见 11），正文是 PR 标题和分支。通知 id 按（PR, 种类）固定。点通知：那个 worktree 里有 agent 就跳到最急的那个，没有就用浏览器打开 PR。点击需要的东西都放在通知的 userInfo 里，app 重启后点旧通知也能用。
- **权限和测试**：启动时 `requestAuthorization` 一次，权限由用户手动授予，不用脚本改。无界面运行（`REXSIDE_HEADLESS=1`）或设了 `REXSIDE_NOTIFY_LOG=1` 时不碰通知中心，改为追加写 `<数据目录>/notifications.jsonl`（每行一条，带 `at`）。这个变量在 `PRNotifier` 里读，没放进 `RexsideEnvironment`。
- **通知图标空白只能换 bundle id**（2026-12-09 实测）：当时的 bundle id 的通知图标一直是空白，app 本身的图标正常；注销多余的 LaunchServices 登记、重启 `usernoted` 和 `NotificationCenter`、把图标编进 `Assets.car` 都没用。同一个包只改 bundle id做的探针，申请通知权限的提示里图标正常。所以判断是系统按旧 bundle id 记了一份坏记录（可能来自早先在已删掉的 worker 副本里发的第一条通知），这份数据库受系统保护，只能换 id。换 id 后辅助功能和通知权限都要重新授予，旧 id 的两条授权可以在系统设置里删掉。换 id 后通知图标正常了：2026-12-10 用户截到正在用的侧栏发的两条「CI 失败」PR 通知，图标就是 Rexside 的。
- **PR 查询拆成两次**（lead 在一个真实的大仓库上实测，32 个 open PR）：`--state all --limit 100` 带 `statusCheckRollup` 13 秒后稳定报 `HTTP 504`，侧栏一个 PR 都出不来；`--state open` 带检查 7 秒，`--state all` 不带检查 2 秒。所以每个仓库查两次，在同一个串行队列里一次接一次（这条取代 3a 里「每个仓库一次 `gh pr list --state all`」）：
  - `--state open` 带 `statusCheckRollup`、`reviewDecision`：CI 只对 open/draft 有意义。
  - `--state all` 只要 number、title、url、state、isDraft、headRefName、updatedAt、isCrossRepository、headRepositoryOwner：给没有 open PR 的分支找最近的 merged/closed，合并、关闭的检测靠它。merged/closed 的 PR 因此不再带 CI 状态。
  - 同一个 PR 两次都有时用 open 那次的；只在第二次里出现的 open PR（两次之间刚开的，或者超过 100 个 open）没有 CI 状态。
  - 任何一次失败，整次查询按失败处理；open 那次失败就不跑第二次。不拿 open 那次的结果凑数：那样已合并的分支会显示成「没有 PR」。
- **没有远程、或远程都不在 GitHub 上**：gh 报 `no git remotes found` 或 `none of the git remotes ... point to a known GitHub host` 时算「没有 PR」（和 `no pull requests found` 一样），不算失败，照常 60 秒一次。
- **假 gh**：`FAKE_GH_LIST_JSON=<文件>` 时 `gh pr list` 用这个文件里的 PR，每次调用都重读；测试改写它（写临时文件再 mv）来翻 CI 和状态，PR 号不变。`pr list` 像真 gh 一样只留 `--state` 的 PR（默认 open，closed 含 merged）和 `--json` 要的字段（用 python3 过滤）。`FAKE_GH_FAIL_STATE=open|all` 让那一次报 504；`FAKE_GH_SCENARIO=noremote|nogithub` 模拟没有远程、没有 GitHub 远程。

## 9. 复刻 Rex 的侧栏（用户 2026-12-09）

用户：rexside 的 Agents 区「是 Rex 自带侧栏功能的复刻，在此基础上增加我们需要的功能；后续正常使用时会关闭 Rex 自带的 sidebar，使用 rexside」。Rex 的写操作全搬（新建、关闭、重命名、其余标签页操作，「合适的都搬」）。侧栏默认贴在 Rex 左边。参照截图在本地的 `.scratch/shots/rex-ref/`，不在仓库里。

- **行是标签页，不是 agent**：Rex 侧栏一行是一个标签页（Rex 接口里的 window），普通 shell 也列。标签页层叠在 agent（block）层上面，通知、血缘、仓库区的 agent 标记仍按 block。
- **名字**（真 Rex 上核对）：用户或脚本起的名字（不是默认的「Window」加 ID 后 8 位）优先；否则焦点窗格的程序自己设的标题（shell 设的「user@host:~/…」不算）；否则前台进程名加目录，目录灰字（「zsh ~/Code/usefn/rexside」）。分屏的标签页只占一行：名字跟焦点窗格，图标叠放，状态取所有窗格里最急的。
- **两个视图**：眼睛按钮切换 All Tabs（按会话分组，有血缘缩进）和 Activity（按 Blocked、Failed、Working、Done 分组的两行卡片，标出「← 父 agent」）。旧的「按会话分组 / 优先级」排序菜单由它代替。
- **未读**：和 Rex 一致。Rex 把提醒记在偏好 `Workspace.programActivitySeen.alerted`、已读记在 `.receipts`（按 block，时间是那次活动的时间；真机上看了一眼后一秒内写入）。某个 block 最近一次提醒之后没有已读记录，就是未读：图标角上蓝点，出错红点。菜单里「标记为未读」记在另一个偏好 `Workspace.unreadMarks`（`{block, date, server, session}` 的列表，「标记为已读」把那条删掉；2026-12-09 真 Rex 上看到的格式），算作一次提醒。程序又在工作时不显示蓝点（真 Rex 上：lead 按记录是未读，但正在工作，Rex 只显示「•••」；只看到这一例）。
- **写操作只按 ID**：都在 `RexCommand` 白名单里。服务器调用都带明确的会话、标签页 ID；Rex.app 只用带 ID 或无目标的客户端动作（`client.tab.mute`、`client.tab.unread`、`client.palette.toggle`，跳转和新建后显示用的 `session.select`）。不用那些作用于「Rex 当前显示的东西」的客户端动作（`client.tab.close`、`client.tab.rename`、`session.close` 等），以免改到用户正在看的标签页。Rex.app 的更新、重启、设置动作不可达。
- **关闭什么时候确认**（用户 2026-12-09：完成了的 agent、会话里最后一个标签页，关的时候不要确认）：照 Rex。Rex.app 的关闭确认（`TabCloseConfirmation`，「Did you mean to close this tab?」）列的理由是：程序还在工作、在等回答、有没看过的回复或输出、标了未读（从 Rex.app 的字符串里看到的，没在真 Rex 上触发过）。所以 × 只在 agent 在工作或等你、或这个标签页未读时确认；完成、空闲、出错的 agent 直接关；关最后一个标签页（连带会话）本身不再确认。Rex 的关闭能撤销，rexside 的当时还不能，所以一度还多确认两种：前台是 shell 和 agent 以外的程序（编辑器、开发服务器）、还没读到前台进程。2026-12-10 rexside 的关闭也能撤销了（见下一条，真 Rex 上验过），这两种就不再确认，和 Rex 一样。会话菜单的「关闭会话」（用户 2026-12-10 定）也照这样：会话里有一个标签页的 × 会确认，它就确认，并写出第一个理由；否则直接关。Rex 的菜单项没有省略号，rexside 的也去掉了。
- **可撤销的关闭**（2026-12-10 做了，真 Rex 上验过）：rexside 和 Rex.app 一样只是 Rex 服务器的客户端（用户提醒），关标签页（`session.close_window`）、关会话（`session.destroy`）都带 `undoable`，服务器把关掉的东西保留 60 秒（实测），程序这期间照常运行，同一个客户端用 `client.undo_close` 撤回。独立服务器上实测的规矩，照着做的：
  - 只有 `session.attach` 到那个会话的客户端关的才保留（只 `attach_all` 的撤不回，`not_found`），而且一离开会话（`session.detach`，或连接断开）保留的东西立刻释放、程序被结束。所以关之前在 monitor 那条连接上 `session.attach`，attach 和关用同一条连接；attach 失败就不关。关标签页后一直附加着，等这个会话里最后一次关闭过了 62 秒才 `session.detach`；关会话时服务器自己把所有客户端都解除附加。附加期间 rexside 出现在这个会话的 `session.list_clients` 里，事件不会重复（同一条连接 `attach_all` 加 `attach`，实测）。
  - 撤销记录每个客户端一份、整个服务器共用，撤销总是拿回最新的一次。所以侧栏只有一个撤销条（面板底部「已关闭「名字」 撤销 ×」），给最新一次；55 秒后撤销条消失（会话的到期没有事件可等，留点余量）；连接换了（重连）撤销条也消失，因为旧连接一断服务器就释放了。× 只是收起撤销条，下一次关闭再出来。服务器说没东西可撤（`not_found`）就清空。一个标签页关了以后，它所在的会话又被彻底关掉（把最后一个标签页拖走、在 Rex.app 里关），这个标签页就不再提供撤销；rexside 自己可撤销地关掉那个会话时照旧提供（服务器文档：会话撤回后，之前在里面关的还能接着撤）。
  - 撤回的标签页：同一个窗口 ID 回到原位，成为当前标签页，block 的 owner 变成撤销的客户端（`reason: take`）。终端的大小和颜色跟 owner 走，所以 rexside 撤回后马上 `session.disown_block` 放掉；原来的 owner（Rex.app）拿不拿回来要在真 Rex 上看。先关标签页、再关它的会话、再撤回两次时，标签页回到的会话 rexside 已经没附加了，这时它回来就没有 owner（实测，不用 disown，没附加也 disown 不了）。撤回的会话：同一个会话 ID 回到会话列表原位（`session_created`，不在最后时再来 `session_moved`），没有客户端附加，block 没有 owner。撤回后照 Rex 的「重新打开」请 Rex.app 显示它（`session.select`，会弹「rexside: Go to Session」）。
  - monitor 原来把关掉的会话 ID 记成已删除，撤回的会话永远出不来（Rex.app 自己的撤销也一样），改成 `session_created` 时把它从已删除里拿掉；撤回的会话和标签页不是新建的，不记血缘（不然刚好连着的 `rex` 命令行会被当成它的创建者，覆盖原来的血缘）；新出现的会话再读一次会话顺序。置顶在还能撤销的这段时间里不删：发出关闭之前就记进可撤销的列表（关会话时 monitor 可能先收到 `session_destroyed`），撤回后等 monitor 重新看到它才从列表里拿掉（第一版撤回后立刻拿掉，置顶被当成标签页没了删掉了，无界面实测查出来的）。
  - 撤销条的文案：Rex 二进制里只读到动作说明「Reopens the pane you closed most recently. Repeat to reopen the one before.」，动作名是内联的短字符串读不到；rexside 用「Undo / 撤销」。
  - 真 Rex 上验过（2026-12-10，用户同意，在用户的 Rex 服务器上建了两个测试会话，验完关掉）：侧栏换成这个分支的版本，用 cua-driver 真点 × 和「撤销」，owner 和客户端用 `session.view`、`session.list_clients` 只读地看。
    - 关标签页：Rex.app 像平常关标签页一样换到下一个标签页，对 rexside 附加到会话没有任何可见的反应；关掉期间那个 shell 一直在跑。撤回后标签页回到原位、成为当前标签页，Rex.app 显示它，owner 马上又是 Rex.app，同一个 shell（屏幕上的内容还在），终端大小正常。62 秒后 rexside 离开了这个会话。
    - 关会话（Rex.app 正显示着它）：会话从 Rex.app 里消失，Rex.app 换到之前的会话，shell 一直在跑。撤回后会话回到列表原位，Rex.app 自己重新附加、拿回 owner，并显示它。
- **Activity 和 Rex 一样**（真 Rex 上看过）：一行是一个程序：名字和图标用 agent 自己的（分屏标签页焦点在 shell 上时，All Tabs 显示「zsh …」，Activity 仍显示 agent 的名字），空闲的 agent 放在「完成」里，Rex 没有单独的空闲组。
- **关闭的细节**：关掉会话里最后一个标签页时整个会话一起关（走服务器只关标签页会留下空会话，Rex 自己的侧栏不会出现这种情况）；要确认时（见上）确认框写「关闭会话」，并说明会话也会关掉。悬停详情浮层在指针停住 0.5 秒后出现，出现后换行立刻跟着换。
- **静音和行内改名**：一度藏在 `REXSIDE_UNVERIFIED=1` 后面（Rex 的 `session.view` 不报告静音，菜单没法显示「取消静音」；行内改名要面板临时接管键盘，没接管成功打的字会进 Rex 当前的终端）。2026-12-09 在真 Rex 的测试会话上验过，开关已删，两项一直显示。
- **跳转时 Rex 的「rexside: Go to Session」提示去不掉**（2026-12-09 在用户的 Rex 上用两个测试会话实测）：Rex.app 对别的客户端用 `client.perform` 请它做的每个动作都在窗口底部弹「客户端名: 动作名」。`origin` 填 key、palette、menu、sidebar、mouse 或不填，提示都一样；Rex 的偏好里没有关掉它的项（只有允许别的客户端执行动作的总开关）。不用 `client.perform` 也不行：`session.focus_block`、`session.focus_window` 只改服务器上的当前标签页，Rex.app 显示的会话和标签页都不跟（窗口标题一直是原来的）。所以侧栏的跳转、⌘、静音、标记未读都会带这个提示。要去掉只能 Rex 那边加选项，或者改 Rex 的配置，都不归 rexside 做。
- **退出的程序不算**：程序退出后服务器有时还留着它的状态记录（真 Rex 上见过：`antigravity` 的 idle 记录，`owner.pid` 那个进程已经没了），Rex.app 把这个标签页显示成它的 shell（「zsh ~/Code/usefn」）。rexside 同样不算报告进程已经不在的记录（`StatusRecord.running`）；前台进程变化时和每 2 秒的刷新时检查一次。和服务器断开时不检查：服务器停了，它开的程序也跟着没了，断开期间保留最后的状态（第一版没管这点，`MonitorIntegrationTests` 的重连测试查出来的）。
- **静音状态从 Rex 的偏好读**：Rex.app 把静音的标签页存在偏好 `Workspace.mutedTabs`（`{server, session, window}` 的列表，取消静音就删掉那条；2026-12-09 真 Rex 上看到的格式）。侧栏按它在行尾画 Rex 那样的「喇叭加斜线」，菜单显示「静音」或「取消静音」。
- **新建后让 Rex 显示新标签页**：Rex 自己的 + 和新建会话会切过去。服务器上新标签页会成为它所在会话的当前标签页，但 Rex.app 不跟服务器（见上一条提示的说明），所以新建标签页、新建会话之后再请 Rex.app `session.select` 到它，同样会弹一次「rexside: Go to Session」。没有 Rex.app 的独立服务器上照样新建，只是不切。
- **会话标题上的 ⊕**（用户 2026-12-09 截图指出没做）：和 Rex 一样，指针在会话标题上时右边出现 ⊕（新建标签页，加在这个会话末尾，目录取这个会话当前标签页的，和会话菜单的「新建标签页」一样）和折叠箭头。⊕ 的高度不超过标题这一行，出现时下面的行不动（截图对比过）。置顶组的标题没有 ⊕。
- **拖拽**（用户 2026-12-09：Rex 有，补上）：All Tabs 里按住标签页拖，落在同一个会话里用 `session.move_window` 换位置，落进别的会话用 `session.transfer_window`（程序不停，标签页带着滚动记录过去）；拖走后再向 Rex 现查一次原会话（`session.view`），确实空了才关掉它（和关最后一个标签页一样），不按 monitor 的缓存判断，免得把刚开的标签页连同程序一起关掉。拖会话标题用 `session.move` 换会话顺序。
  - 样子（第一版变淡加一条线，用户说不如 Rex 流畅，重做）：行（或会话标题）浮起跟着指针，原来的位置收起，落点处让出空位，中间的行滑开；松手后浮起的行落进空位，列表保持新顺序直到 Rex 报告移动完成（最多等 2 秒；Rex 报错就立刻放回去），不会先跳回再跳过去。落回原处，或拖到侧栏左右两边外面，就放回去。拖到列表上下边缘（或拖出去）时列表自动滚动，越靠边越快，落点跟着更新。拖动时行不随指针高亮。拖到收起的会话标题上就放进那个会话（标题亮起）。拖会话时只浮起它的标题。浮起的行画在整个侧栏之上，不被列表裁掉。
  - 不能拖的：置顶的行（它的位置是置顶的顺序，不是 Rex 的）、正在改名的行。带着血缘子标签页的行，子标签页跟着一起走：拖动时收进原处，空位按整组的高度让出，落点不算它们。
  - 判断「落回原处」按显示出来的行：Rex 顺序里夹着看不见的标签页（置顶的、嵌在别处父标签页下的），不算移动，不会让 Rex 白动一次。
  - 松手时闪一下（用户反馈）的原因：Rex 报告移动后列表按新顺序重排时还带着列表动画，同时空位瞬间消失、原来收起的行从零高度长回来，下面的行先跳上去再滑下来；浮起的行也可能没落到位就消失，或者落到位时背景、缩进、标题位置和真行不一样。改成：拖动期间列表不做重排动画；Rex 报告移动的那一帧里，行直接画在新位置（先不显示），空位同时去掉；真行的位置和空位不一样时（比如上面被拖空的会话关掉了），浮起的行跟过去；落到位后浮起的行已经去掉了阴影、放大和只在浮起时有的背景，缩进和真行一样，这时才换成真行。
  - 行在拖动中消失（标签页被关、血缘到了把它挪到父标签页下）时手势会丢，收不到松手：拖动期间每帧看一眼鼠标键，松开一会儿还没结束就放回去；被拖的标签页或会话没了也放回去。
  - 自查时修的一个老问题：行和会话标题的位置登记（悬停卡片和拖拽都靠它）原来在视图消失时按「位置相同」判断是不是自己登记的，侧栏整个重建（比如 Rex 的窗口样式变了、调试截图）时新视图登记的位置和旧的一样，旧视图一走就把它删了，之后拖不动、悬停卡片不出来，直到行动一下。改成按视图身份判断。
  - 验证：无界面实例上用调试命令拖、放（同会话换位、拖进别的会话、拖空会话、拖会话），看过 Rex 的顺序和拖拽状态的时间线；真鼠标没试，Rex.app 自己的拖拽也没对照过（里面有 `InsertionIndicatorView`、`SessionDragLiftView`、`TabDragHoverSuppression` 这些部件）。
- **右键菜单只放必要的**（用户 2026-12-09）：点一下就能做的不再放进菜单。仓库和 worktree 行去掉了悬停时浮出的「…」（右键就是同一个菜单），菜单里去掉「跳到这里的 agent」（当时点行就是；后来仓库区不再跳转，见 3b）和「打开 PR」（点 PR 号就是），只剩「在应用中打开」「审查改动」（后来取消，见 2；现在只剩「在应用中打开」）。点仓库行就是展开 / 收起它的 worktree，收起时的「+N」只是个数；主 checkout 的 PR 号也画在仓库行上，点了打开。（中间一度把「跳到这里的 agent」放回仓库行菜单，随即按 3b 的分工去掉了。）标签页菜单去掉「跳到这里」。
- **调试命令里的写操作**（`tabs` 的 `commit`、`close`、`confirmClose`、`reopen`、`move`、`newTab`、`newSession`、`drop`）只对独立服务器上的实例生效，连着用户服务器时拒绝并记日志（live 实例上验过）。
- **悬停提示改成浮层**：真机上证实，Rex 在前台时系统的悬停提示不显示（rexside 不是前台 app），所以名字以外的信息（最后说的话、目录、PR）放进像 Rex 那样的悬停详情浮层。之后给面板设了 `allowsToolTipsWhenApplicationIsInactive`（AppKit 默认只给前台 app 显示提示），Rex 在前台时这些提示也能出来：2026-12-10 在真屏幕上看到了眼睛按钮的「显示活动」。⊕ 的「新建标签页」、仓库行的路径等提示用的是同一个设置，没有逐个看。
- **依赖的未写进文档的东西**加上：客户端动作名 `client.tab.mute`、`client.tab.unread`、`client.palette.toggle` 和它们的参数；偏好 `Workspace.programActivitySeen`；Rex 主窗口的辅助功能标识以 `session-` 开头（窗口跟随用它排除对话框和设置窗口）。

## 10. 名字和标识（用户 2026-12-10；2026-12-11 统一大小写并去掉侧栏顶部产品名）

- 产品展示名统一为 **Rexside**（首字母大写，对齐 Rex；用于应用名 `Rexside.app`、设置窗口标题、权限提示、README 与 GitHub 简介）；仓库名、可执行文件 `rexside`、调试脚本 `rexsidectl`、数据目录 `~/Library/Application Support/rexside` 与 bundle id `dev.usefn.rexside` 保持小写。
- 模块 `RexsideCore`、`RexsideUI`，环境变量前缀 `REXSIDE_`，调试通知名 `dev.usefn.rexside.debug`。
- 签名身份「rexside dev」，用 `scripts/make-signing-identity.sh` 建在主 checkout 的 `.scratch/signing/dev.keychain-db`（密码 `rexside`）。
- 侧栏顶栏左上角不再显示产品名和常驻绿点，改为「全部 / 活动」（`Tabs` / `Activity`）分段切换器（未读红/蓝点挂在「活动」上），同时去掉右上角表意偏隐晦的眼睛图标；连接状态只在连接中或已断开时显示。

## 11. 界面双语（用户 2026-12-10）

用户要 i18n，设置里能改。项目要开源，英文是基础语言，另有简体中文。

- **怎么写**：`L("English", zh: "中文")`（`RexsideCore/Localization.swift`），两种语言都写在调用处，所以不会漏翻；GitKit、RexKit、通知、AppKit 的字符串都能用。没用 String Catalog：`swift build` 加手工打包的 `.app` 要另外保证资源包能找到，而且系统的查找跟的是进程的语言，做不到设置里一改就生效。以后要加第三种语言时再换。
- **设置**：`language`（跟随系统 / English / 简体中文），默认跟随系统：系统首选语言是中文（任何文字、地区）就用中文，否则英文。旧的 `settings.json` 没有这个键，按跟随系统读。改了立刻生效：`Localization` 是可观察的，调用了 `L` 的视图会重画；AppKit 里一次性设好的文字（设置窗口标题等）用 `ObservationLoop` 跟着改。
- **不翻译**：要匹配的文字（`gh` 的输出等）、存盘的键、通知 id、发给 Rex 的名字、日志、调试命令。照 Rex.app 原样用英文的标签（All Tabs、Activity、Blocked 等）中文界面里也照旧。
- **中文不变**：转换时 `zh:` 用原来的中文原文，中文界面和改之前一样。
- **测试**：默认英文（app 启动时才设语言），要看中文的测试用 `Localization.$override.withValue(.zhHans) { ... }`；测试并行跑，不改 `Localization.shared`。`LocalizationTests` 扫 `Sources/`：带中文的字符串字面量必须是 `L` 的 `zh:` 参数，确实不该翻译的在那一行标 `i18n-exempt`。
- **术语**：session 会话，tab 标签页，pane 窗格，sidebar 侧栏，repo 仓库，main checkout 主 checkout，branch 分支，uncommitted changes 未提交改动，ahead/behind 领先/落后，unread 未读，mute 静音，pin 置顶，parent agent 父 agent，Open in 在应用中打开，command palette 命令面板，merged 已合并，closed (not merged) 已关闭（未合并），draft 草稿。照搬 Rex.app 菜单的项用 Rex.app 的英文原词。
- **Rex 原词怎么核对**（2026-12-10）：Rex.app 没有 `.strings`，界面文字编在二进制 `Contents/MacOS/Rex` 里。Swift 把 15 字节以内的字面量编进指令，读不出来，所以只能证实 16 字节以上的词，短词只能排除长的候选。要直接在二进制里找字节（Python 的 `bytes.find`），不要只看 `strings` 的输出：`strings` 只认 ASCII，遇到「…」「’」就断开，「Rename Session…」会显示成「Rename Session」。核对结果：
  - 会话菜单（`SidebarView+Delegates.swift` 附近）有「Rename Session…」（带省略号）、「New Tab in Session」「New Local Session」「New Session on Host」「Move Session Down」。所以会话菜单的「新建标签页」改成「New Tab in Session」；「Rename Session…」「Rename Tab…」本来就对（中间一度误去掉省略号，又改回来了）。
  - 等你的原因：Rex 有「Waiting for permission」「Waiting for an answer」「Waiting for a password」，协议的 kind 是 permission、question、auth。permission 对「Waiting for permission」有 Rex 参照截图为证；question 对 answer、auth 对 password 原来是按意思配的，2026-12-10 在真 Rex 上用 `fake-agent.py script blocked/question`、`blocked/auth` 的测试 agent 证实了（Activity 和 Rex 自己的系统通知都这么写）。英文照这三个改了（原来是 Needs your …）。中文：permission 是「要授权」，question 是「要回答」，auth 原来是「要登录」，用户 2026-12-10 定改成「要输密码」，和英文一致。
  - 「Mark as Read / Unread」：Rex 有多选时的「Mark Tabs as Read / Unread」，没有「Mark Tab as …」，单个的应是短词，和现在一致。
  - 真 Rex 上看过的（2026-12-10，测试会话上右键）：标签页菜单是「Rename Tab…」「Mute Tab」「Mark as Unread」「Move Tab Up」「Move Tab Down」「Move into Current Tab」「Move to Session ›」「Close Tab」；会话菜单是「New Tab in Session」「Rename Session…」「Move Session Up」「Move Session Down」「Close Session」（不带省略号）。rexside 用到的英文都对得上。
  - 也在真 Rex 上看过：静音后菜单是「Unmute Tab」；工具栏眼睛的提示是「Show Activity (⌘.)」和「Show All Tabs (⌘.)」（View 菜单里也是「Show Activity」）。rexside 的英文都对得上（rexside 的提示不带快捷键）。
  - 工具栏 ⌘ 的提示「Rex Command Palette」是 rexside 自己的说法（Rex 里叫「Command Palette…」，侧栏里加上 Rex 说明打开的是谁的）。
