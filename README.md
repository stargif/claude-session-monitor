# Claude 会话监控 · Claude Session Monitor

macOS 菜单栏小工具 + 桌面小窗。同时开着很多个 Claude Code 会话时，一眼看到哪些在跑、哪些在等你处理、哪些跑完了还没看，不用一个个点开找。

支持 Claude 桌面 App 里的 Code 会话，也支持终端里的 `claude`。

> 非官方项目，与 Anthropic 无关。

[English](#english)

| 菜单栏面板 | 深色模式 | 桌面小窗 | 隐藏对话内容 |
| --- | --- | --- | --- |
| ![菜单栏面板](docs/panel.png) | ![深色模式](docs/panel-dark.png) | ![桌面小窗](docs/widget.png) | ![隐藏对话内容](docs/widget-hidden.png) |

（截图里都是演示数据）

## 功能

- **菜单栏计数**：橙点 = 等你处理，蓝点 = 运行中，绿点 = 跑完了还没看
- **桌面小窗**：常驻屏幕的毛玻璃小窗，拖动头部移动，位置自动记住
  - 图钉：置顶（不被窗口挡住）或贴在桌面（在所有窗口下面）
  - 左上角箭头折叠成一条；× 关闭后可在设置里重新打开
  - 找不到小窗时，设置里点「把小窗移到这块屏幕」
- **看过的不再显示**：只列等你处理、运行中、新完成；看过的完成会话收进面板底部折叠的「已读」
  - 算看过：在 Claude 桌面 App 里点开过（和 App 侧边栏的未读一致）、在本工具里点击它、右键「标为已读」、点「全部已读」，或者它跑完时你正开着它
  - 再跑完一轮会重新变成新完成
- **点击跳转**：桌面 App 会话直接跳到对应会话；终端会话切到运行它的终端
- **系统通知**：一轮运行超过阈值（默认 30 秒）跑完时提醒；需要你授权或回答时提醒
- **隐藏对话内容**：眼睛按钮。开启后会话名只显示前两个字，通知里也一样，适合共享屏幕
- **按状态 / 按项目分组**，今天已关闭的会话记录；右键会话可打开项目文件夹、复制会话 ID、在终端恢复

## 安装

需要：

- macOS 14（Sonoma）或更新
- Xcode 命令行工具：`xcode-select --install`（Swift 5.9+，不需要完整的 Xcode）
- Claude Code（桌面 App 或终端版都行）

```bash
git clone https://github.com/stargif/claude-session-monitor.git
cd claude-session-monitor
./build.sh install
```

会在本机编译，装到 `~/Applications/ClaudeSessionMonitor.app` 并启动。菜单栏出现 ✦ 图标，屏幕右上角出现小窗。

- 开机自启：点菜单栏图标 → 齿轮 → 勾「开机自动启动」
- 更新：`git pull && ./build.sh install`
- 卸载：先在设置里关掉「开机自动启动」，再执行

```bash
pkill -x ClaudeSessionMonitor
rm -rf ~/Applications/ClaudeSessionMonitor.app ~/Library/Application\ Support/ClaudeSessionMonitor
defaults delete local.tools.claude-session-monitor
```

## 使用

- **左键**菜单栏图标：打开面板。点会话跳过去，右键会话有更多操作
- **右键**菜单栏图标：快捷开关（隐藏内容、显示小窗、置顶）和退出
- 面板右下角**齿轮**：通知、阈值、小窗、开机启动等设置

## 原理

只读 Claude Code 自己维护的状态文件，不改动 Claude，不联网，不读取对话记录：

- `~/.claude/sessions/<pid>.json`：每个运行中会话的状态（`busy` / `idle` / `waiting`）和会话名。每 1.5 秒读一次，用进程号判断会话是否已退出
- `~/Library/Application Support/Claude/claude-code-sessions/…/local_<id>.json`：桌面 App 会话的 `lastFocusedAt`（最后点开时间）和 `lastTurnEdgeAt`（最后一轮结束时间），用来判断看没看过

本工具自己的数据（已关闭记录、已读记录）存在 `~/Library/Application Support/ClaudeSessionMonitor/`。

> 这些是 Claude 的内部文件，不是公开接口，升级后格式可能变化。解析做了容错；
> 如果哪天列表空了，先运行 `--dump` 看还能不能读到，欢迎提 issue。

## 调试命令

```bash
.build/release/ClaudeSessionMonitor --dump            # 打印读到的会话和已读状态
.build/release/ClaudeSessionMonitor --selftest        # 状态切换、已读判断与打码逻辑自测
.build/release/ClaudeSessionMonitor --reveal-widget   # 让正在运行的实例把小窗叫到鼠标所在屏幕
.build/release/ClaudeSessionMonitor --snapshot out.png [--widget] [--collapsed] [--hide] [--project] [--dark] [--demo-only]
```

启动诊断日志：`~/Library/Logs/ClaudeSessionMonitor.log`

## 已知限制

- 应用是本机自签名的。拿不到系统原生通知权限时，会改用 `osascript` 发通知（来源显示为「脚本编辑器」），这种通知点了不能跳转到会话
- 终端会话没有「点开过」的记录，只能靠在本工具里点击、标为已读，或者跑完时那个终端正在前台来算看过
- 菜单栏图标太多时，新图标可能被刘海挡住：按住 ⌘ 拖动图标调整位置

## License

[MIT](LICENSE)

---

## English

A macOS menu bar app with a desktop widget that shows all your Claude Code sessions at a glance: which are running, which are waiting for you, and which have finished but you haven't looked at yet. Works with Code sessions in the Claude desktop app and with `claude` in a terminal. The UI is in Chinese.

*Unofficial; not affiliated with Anthropic.*

**Install** (macOS 14+, Xcode Command Line Tools):

```bash
git clone https://github.com/stargif/claude-session-monitor.git
cd claude-session-monitor
./build.sh install
```

**How it works:** it only reads Claude Code's local state files: `~/.claude/sessions/<pid>.json` for each session's status, and the desktop app's per-session metadata for when you last opened a session. Nothing is modified or sent anywhere, and transcripts are never read. These are internal files, so a Claude update may change their format.

**Features:** menu bar counts; a floating or desktop-level widget; finished sessions disappear once you've seen them; click to jump to a session; notifications when a long turn finishes or a session needs input; a privacy mode that shows only the first two characters of each session name.
