import SwiftUI
import AppKit

struct PanelActions {
    var open: (Session) -> Void = { _ in }
    var reveal: (Session) -> Void = { _ in }
    var copyId: (Session) -> Void = { _ in }
    var resume: (Session) -> Void = { _ in }
    var setLaunchAtLogin: (Bool) -> Void = { _ in }
    var testNotify: () -> Void = {}
    var markRead: (Session) -> Void = { _ in }
    var revealWidget: () -> Void = {}
    var quit: () -> Void = {}
}

private struct HeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

struct PanelView: View {
    @ObservedObject var store: SessionStore
    @ObservedObject var settings: AppSettings
    var actions: PanelActions
    var forSnapshot = false
    @State private var showClosed = false
    @State private var showRead = false
    @State private var contentHeight: CGFloat = 120

    init(store: SessionStore, settings: AppSettings, actions: PanelActions, forSnapshot: Bool = false, showClosed: Bool = false) {
        self.store = store
        self.settings = settings
        self.actions = actions
        self.forSnapshot = forSnapshot
        _showClosed = State(initialValue: showClosed)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().opacity(0.6)
            if forSnapshot {
                list
            } else {
                ScrollView {
                    list.background(GeometryReader { g in
                        Color.clear.preference(key: HeightKey.self, value: g.size.height)
                    })
                }
                .frame(height: min(max(contentHeight, 64), 480))
                .onPreferenceChange(HeightKey.self) { contentHeight = $0 }
            }
            Divider().opacity(0.6)
            footer
        }
        .frame(width: 360)
    }

    // MARK: - 头部

    private var header: some View {
        HStack(spacing: 8) {
            Text("Claude 会话").font(.system(size: 13, weight: .semibold))
            Spacer()
            SegmentToggle(left: "按状态", right: "按项目", isRight: $settings.groupByProject)
            Button {
                settings.hideContent.toggle()
            } label: {
                Image(systemName: settings.hideContent ? "eye.slash.fill" : "eye")
                    .font(.system(size: 13))
                    .frame(width: 24, height: 22)
                    .foregroundStyle(settings.hideContent ? Color.accentColor : Color.secondary)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(settings.hideContent ? "显示对话内容" : "隐藏对话内容（只显示前两个字）")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }

    // MARK: - 列表

    private var visible: [Session] { SessionGrouping.visible(store.live, unread: store.unreadDone) }
    private var readIdle: [Session] { SessionGrouping.readIdle(store.live, unread: store.unreadDone) }

    private var list: some View {
        VStack(alignment: .leading, spacing: 0) {
            if store.live.isEmpty {
                emptyState(icon: "moon.zzz", text: "现在没有打开的 Claude 会话")
            } else if visible.isEmpty {
                emptyState(icon: "checkmark.circle", text: "都看过了，没有需要你关注的会话")
            } else if settings.groupByProject {
                ForEach(projectGroups, id: \.name) { g in
                    SectionHeader(title: g.name, icon: "folder", count: g.items.count)
                    ForEach(g.items) { s in row(s, showProject: false) }
                }
            } else {
                ForEach(statusGroups, id: \.title) { g in
                    SectionHeader(title: g.title, icon: nil, count: g.items.count,
                                  actionTitle: g.title == SessionGrouping.doneTitle ? "全部已读" : nil,
                                  action: { store.markAllRead() })
                    ForEach(g.items) { s in row(s, showProject: true) }
                }
            }
            if !readIdle.isEmpty {
                DisclosureRow(title: "已读", count: readIdle.count, expanded: $showRead)
                if showRead {
                    ForEach(readIdle) { s in row(s, showProject: true) }
                }
            }
            if !store.closedToday.isEmpty {
                DisclosureRow(title: "今天已关闭", count: store.closedToday.count, expanded: $showClosed)
                if showClosed {
                    ForEach(store.closedToday.prefix(20)) { s in row(s, showProject: true) }
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func emptyState(icon: String, text: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: icon).font(.system(size: 20)).foregroundStyle(.tertiary)
            Text(text).font(.system(size: 12)).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 20)
    }

    private func row(_ s: Session, showProject: Bool) -> some View {
        SessionRow(
            session: s,
            subtitle: subtitle(for: s, showProject: showProject),
            hide: settings.hideContent,
            isNew: store.unreadDone.contains(s.id),
            actions: actions,
            animated: !forSnapshot
        )
    }

    private func subtitle(for s: Session, showProject: Bool) -> String {
        SessionGrouping.subtitle(s, store: store, hide: settings.hideContent, showProject: showProject)
    }

    private var statusGroups: [(title: String, items: [Session])] { SessionGrouping.byStatus(visible) }
    private var projectGroups: [(name: String, items: [Session])] { SessionGrouping.byProject(visible) }

    // MARK: - 底部

    private var footer: some View {
        HStack(spacing: 10) {
            summary
            Spacer()
            Menu {
                Toggle("隐藏对话内容（只显示前两个字）", isOn: $settings.hideContent)
                Divider()
                Toggle("跑完时通知", isOn: $settings.notifyDone)
                Picker("运行多久以上才通知", selection: $settings.doneThreshold) {
                    Text("每次都通知").tag(0)
                    Text("30 秒").tag(30)
                    Text("1 分钟").tag(60)
                    Text("3 分钟").tag(180)
                }
                Toggle("等你处理时通知", isOn: $settings.notifyWaiting)
                Toggle("通知声音", isOn: $settings.playSound)
                Button("发送测试通知") { actions.testNotify() }
                Divider()
                Toggle("显示桌面小窗", isOn: $settings.showWidget)
                Button("把小窗移到这块屏幕") { actions.revealWidget() }
                Toggle("小窗置顶（关掉则贴在桌面，会被窗口挡住）", isOn: $settings.widgetOnTop)
                Divider()
                Toggle("开机自动启动", isOn: Binding(
                    get: { settings.launchAtLogin },
                    set: { actions.setLaunchAtLogin($0) }
                ))
                Button("清空已关闭记录") { store.clearHistory() }
                Divider()
                Button("退出") { actions.quit() }
            } label: {
                Image(systemName: "gearshape")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("设置")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var summary: some View {
        let busy = store.live.filter { $0.status == .busy }.count
        let waiting = store.live.filter { $0.status == .waiting }.count
        let unread = store.unreadDone.count
        return HStack(spacing: 10) {
            CountLabel(color: .orange, n: waiting, label: "等待")
            CountLabel(color: .blue, n: busy, label: "运行")
            CountLabel(color: .green, n: unread, label: "新完成")
        }
    }
}

// MARK: - 组件

/// 可折叠分组的标题行（已读、今天已关闭）
struct DisclosureRow: View {
    let title: String
    let count: Int
    @Binding var expanded: Bool
    var body: some View {
        Button {
            expanded.toggle()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: expanded ? "chevron.down" : "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                Text(title)
                Spacer()
                Text("\(count)")
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct CountLabel: View {
    let color: Color
    let n: Int
    let label: String
    var body: some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text("\(label) \(n)")
        }
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
        .opacity(n == 0 ? 0.5 : 1)
    }
}

private struct SectionHeader: View {
    let title: String
    let icon: String?
    let count: Int
    var actionTitle: String? = nil
    var action: () -> Void = {}
    var body: some View {
        HStack(spacing: 5) {
            if let icon { Image(systemName: icon).font(.system(size: 10)) }
            Text(title)
            Spacer()
            if let actionTitle {
                Button(actionTitle, action: action)
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.accentColor)
                    .padding(.trailing, 6)
            }
            Text("\(count)")
        }
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 3)
    }
}

private struct SegmentToggle: View {
    let left: String
    let right: String
    @Binding var isRight: Bool

    var body: some View {
        HStack(spacing: 2) {
            seg(left, selected: !isRight) { isRight = false }
            seg(right, selected: isRight) { isRight = true }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.07)))
    }

    private func seg(_ t: String, selected: Bool, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            Text(t)
                .font(.system(size: 11))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(
                    RoundedRectangle(cornerRadius: 5)
                        .fill(selected ? Color(nsColor: .controlBackgroundColor) : Color.clear)
                        .shadow(color: .black.opacity(selected ? 0.12 : 0), radius: 0.5, y: 0.5)
                )
                .foregroundStyle(selected ? Color.primary : Color.secondary)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct StatusDot: View {
    let status: SessionStatus
    /// 运行中是否“呼吸”。常驻的桌面小窗关掉它，避免一直重绘耗电
    var animated = true

    private var color: Color {
        switch status {
        case .busy: return .blue
        case .waiting: return .orange
        case .idle: return .green
        case .closed: return .gray
        }
    }

    // 用系统符号脉冲效果做“呼吸”，只改透明度。
    // 不用 withAnimation(.repeatForever)：它会把同一时刻的布局变化也卷进无限循环，导致列表一直上下滑动。
    var body: some View {
        Image(systemName: "circle.fill")
            .font(.system(size: 8))
            .foregroundStyle(color)
            .symbolEffect(.pulse, options: .repeating, isActive: animated && status == .busy)
            .frame(width: 8, height: 8)
    }
}

private struct SessionRow: View {
    let session: Session
    let subtitle: String
    let hide: Bool
    let isNew: Bool
    let actions: PanelActions
    var animated = true
    @State private var hover = false

    var body: some View {
        HStack(spacing: 10) {
            StatusDot(status: session.status, animated: animated)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(Mask.apply(session.displayName, hide))
                        .font(.system(size: 13))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if session.isTerminal { Badge(text: "终端", color: .gray) }
                }
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 4)
            Image(systemName: "chevron.right")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.tertiary)
                .opacity(hover ? 1 : 0.4)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 6).fill(hover ? Color.primary.opacity(0.07) : .clear))
        .padding(.horizontal, 6)
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture { actions.open(session) }
        .help(session.isDesktop ? "在 Claude 桌面 App 中打开" : (session.status == .closed ? "在终端中恢复会话" : "切到运行它的终端"))
        .contextMenu {
            Button(session.isDesktop ? "在 Claude 中打开" : "切到终端") { actions.open(session) }
            Button("在访达中打开项目文件夹") { actions.reveal(session) }
            Button("复制会话 ID") { actions.copyId(session) }
            if isNew { Button("标为已读") { actions.markRead(session) } }
            if session.isTerminal && session.status == .closed && Navigator.canResume(session) {
                Button("在终端中恢复会话") { actions.resume(session) }
            }
        }
    }
}

struct Badge: View {
    let text: String
    let color: Color
    var body: some View {
        Text(text)
            .font(.system(size: 9, weight: .medium))
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .background(RoundedRectangle(cornerRadius: 3).fill(color.opacity(0.18)))
            .foregroundStyle(color == .gray ? Color.secondary : color)
    }
}
