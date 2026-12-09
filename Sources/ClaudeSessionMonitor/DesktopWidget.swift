import AppKit
import SwiftUI
import Combine

// MARK: - 窗口

/// 无边框、不抢焦点的小窗：点它不会把当前正在用的 App 切走
final class WidgetPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// 第一次点击就响应（不需要先点一下激活窗口）
final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// 小窗被叫出来时短暂显示一圈高亮边框
final class WidgetFlash: ObservableObject {
    @Published var on = false
}

final class DesktopWidgetController {
    static let width: CGFloat = 288
    /// 让已在运行的实例把小窗叫到当前屏幕（调试命令 --reveal-widget 用）
    static let revealNotification = Notification.Name("local.tools.claude-session-monitor.revealWidget")
    private static let keyX = "widgetTopLeftX"
    private static let keyY = "widgetTopLeftY"

    private let store: SessionStore
    private let settings: AppSettings
    private let actions: PanelActions
    private var panel: WidgetPanel?
    private var lastSize: CGSize = .zero
    private var cancellables = Set<AnyCancellable>()
    private let flash = WidgetFlash()
    private var flashWork: DispatchWorkItem?
    private var started = false
    private var shown = false

    init(store: SessionStore, settings: AppSettings, actions: PanelActions) {
        self.store = store
        self.settings = settings
        self.actions = actions
        settings.$showWidget.combineLatest(settings.$widgetOnTop)
            .receive(on: RunLoop.main)
            .sink { [weak self] show, onTop in self?.apply(show: show, onTop: onTop) }
            .store(in: &cancellables)
        // 显示器插拔后，小窗跑到屏幕外就拉回来
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .sink { [weak self] _ in self?.ensureOnScreen() }
            .store(in: &cancellables)
        DistributedNotificationCenter.default().publisher(for: Self.revealNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.reveal() }
            .store(in: &cancellables)
    }

    var frame: NSRect? { panel?.isVisible == true ? panel?.frame : nil }

    private func apply(show: Bool, onTop: Bool) {
        defer { started = true }
        flashWork?.cancel()
        flash.on = false
        guard show else { panel?.orderOut(nil); shown = false; return }
        let p = panel ?? makePanel()
        setLevel(p, onTop: onTop)
        p.orderFrontRegardless()
        // 刚被你打开（不是启动时恢复）：移到你正在用的屏幕并亮一下
        if started && !shown { bringIntoView(p) }
        shown = true
    }

    private func setLevel(_ p: NSWindow, onTop: Bool) {
        if onTop {
            p.level = .floating
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        } else {
            // 桌面图标之上、所有普通窗口之下
            p.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
            p.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        }
    }

    /// 把小窗叫到鼠标所在的屏幕；没打开就先打开
    func reveal() {
        guard settings.showWidget, let p = panel else {
            settings.showWidget = true // apply 会接着调用 bringIntoView
            return
        }
        bringIntoView(p)
    }

    private func bringIntoView(_ p: NSWindow) {
        let mouse = NSEvent.mouseLocation
        if let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }),
           !screen.visibleFrame.contains(p.frame) {
            let vf = screen.visibleFrame
            p.setFrameTopLeftPoint(NSPoint(x: vf.maxX - Self.width - 16, y: vf.maxY - 16))
            saveTopLeft(p)
        }
        // 贴桌面模式下会被窗口挡住，先浮上来几秒让你看到在哪
        flashWork?.cancel()
        p.level = .floating
        p.orderFrontRegardless()
        flash.on = true
        let work = DispatchWorkItem { [weak self] in
            guard let self, let p = self.panel else { return }
            self.flash.on = false
            self.setLevel(p, onTop: self.settings.widgetOnTop)
        }
        flashWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (settings.widgetOnTop ? 1.5 : 4), execute: work)
    }

    private func saveTopLeft(_ p: NSWindow) {
        UserDefaults.standard.set(Double(p.frame.minX), forKey: Self.keyX)
        UserDefaults.standard.set(Double(p.frame.maxY), forKey: Self.keyY)
    }

    private func makePanel() -> WidgetPanel {
        let p = WidgetPanel(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 120),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.isMovableByWindowBackground = true
        p.animationBehavior = .utilityWindow

        let view = DesktopWidgetView(store: store, settings: settings, actions: actions,
                                     onSize: { [weak self] size in self?.resize(to: size) }, flash: flash)
        let hv = FirstMouseHostingView(rootView: view)
        hv.sizingOptions = []
        p.contentView = hv

        UserDefaults.standard.removeObject(forKey: "NSWindow Frame ClaudeSessionMonitorWidget") // 旧版自动保存的残留
        if let topLeft = Self.savedTopLeft(), Self.isOnScreen(NSRect(x: topLeft.x, y: topLeft.y - 30, width: 120, height: 30)) {
            p.setFrame(NSRect(x: topLeft.x, y: topLeft.y - p.frame.height, width: Self.width, height: p.frame.height), display: true)
        } else {
            placeDefault(p)
        }
        // 拖动结束后记下左上角位置
        NotificationCenter.default.publisher(for: NSWindow.didMoveNotification, object: p)
            .sink { [weak self, weak p] _ in
                guard let self, let p else { return }
                self.saveTopLeft(p)
            }
            .store(in: &cancellables)
        panel = p
        // 视图在窗口登记前就可能报过尺寸，这里补一次
        if lastSize.height > 1 { resize(to: lastSize) }
        return p
    }

    /// 默认放在主屏右上角、菜单栏下面
    private func placeDefault(_ p: NSWindow) {
        guard let screen = NSScreen.screens.first else { return }
        let vf = screen.visibleFrame
        let h = max(p.frame.height, 60)
        p.setFrame(NSRect(x: vf.maxX - Self.width - 16, y: vf.maxY - 16 - h, width: Self.width, height: h), display: true)
    }

    private func resize(to size: CGSize) {
        if size.height > 1 { lastSize = size }
        guard let p = panel, size.height > 1 else { return }
        let h = ceil(size.height)
        var f = p.frame
        if abs(f.height - h) < 0.5 && abs(f.width - Self.width) < 0.5 { return }
        let top = f.maxY // 保持左上角不动，高度向下伸缩
        f.size = NSSize(width: Self.width, height: h)
        f.origin.y = top - h
        p.setFrame(f, display: true)
        p.invalidateShadow()
    }

    private func ensureOnScreen() {
        guard let p = panel, !Self.isOnScreen(p.frame) else { return }
        placeDefault(p)
    }

    private static func savedTopLeft() -> NSPoint? {
        let d = UserDefaults.standard
        guard d.object(forKey: keyX) != nil, d.object(forKey: keyY) != nil else { return nil }
        return NSPoint(x: d.double(forKey: keyX), y: d.double(forKey: keyY))
    }

    private static func isOnScreen(_ f: NSRect) -> Bool {
        NSScreen.screens.contains { $0.visibleFrame.insetBy(dx: 20, dy: 20).intersects(f) }
    }
}

// MARK: - 视图

private struct WidgetSizeKey: PreferenceKey {
    static var defaultValue: CGSize = .zero
    static func reduce(value: inout CGSize, nextValue: () -> CGSize) {
        let n = nextValue()
        value = CGSize(width: max(value.width, n.width), height: max(value.height, n.height))
    }
}

struct DesktopWidgetView: View {
    @ObservedObject var store: SessionStore
    @ObservedObject var settings: AppSettings
    var actions: PanelActions
    var onSize: (CGSize) -> Void = { _ in }
    @ObservedObject var flash: WidgetFlash = WidgetFlash()
    var solidBackground = false
    static let maxRows = 12

    var body: some View {
        card
            .background(GeometryReader { g in Color.clear.preference(key: WidgetSizeKey.self, value: g.size) })
            .onPreferenceChange(WidgetSizeKey.self) { onSize($0) }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var card: some View {
        VStack(spacing: 0) {
            header
            if !settings.widgetCollapsed {
                Divider().opacity(0.5)
                content
            }
        }
        .frame(width: DesktopWidgetController.width)
        .fixedSize(horizontal: false, vertical: true)
        .background(background)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(Color.accentColor, lineWidth: 2.5)
            .opacity(flash.on ? 1 : 0)
            .animation(.easeInOut(duration: 0.25), value: flash.on))
    }

    @ViewBuilder private var background: some View {
        if solidBackground { Color(nsColor: .windowBackgroundColor) } else { VisualEffectBackground() }
    }

    // MARK: 头部（可拖动）

    private var header: some View {
        let live = store.live
        let waiting = live.filter { $0.status == .waiting }.count
        let busy = live.filter { $0.status == .busy }.count
        let unread = store.unreadDone.count
        return HStack(spacing: 6) {
            IconButton(symbol: settings.widgetCollapsed ? "chevron.right" : "chevron.down",
                       help: settings.widgetCollapsed ? "展开" : "折叠") { settings.widgetCollapsed.toggle() }
            Text("Claude 会话").font(.system(size: 12, weight: .semibold))
            HStack(spacing: 7) {
                MiniCount(color: .orange, n: waiting)
                MiniCount(color: .blue, n: busy)
                MiniCount(color: .green, n: unread)
            }
            .padding(.leading, 2)
            Spacer(minLength: 4)
            IconButton(symbol: settings.hideContent ? "eye.slash.fill" : "eye",
                       help: settings.hideContent ? "显示对话内容" : "隐藏对话内容（只显示前两个字）",
                       active: settings.hideContent) { settings.hideContent.toggle() }
            IconButton(symbol: settings.widgetOnTop ? "pin.fill" : "pin.slash",
                       help: settings.widgetOnTop ? "现在置顶。点一下改为贴在桌面（会被其他窗口挡住）" : "现在贴在桌面，会被其他窗口挡住。点一下改为置顶",
                       active: settings.widgetOnTop) { settings.widgetOnTop.toggle() }
            IconButton(symbol: "xmark", help: "关闭小窗（可在菜单栏图标的设置里重新打开）") { settings.showWidget = false }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(WindowDragArea())
    }

    // MARK: 列表

    private var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            let visible = SessionGrouping.visible(store.live, unread: store.unreadDone)
            if visible.isEmpty {
                Text(store.live.isEmpty ? "现在没有打开的 Claude 会话" : "都看过了，没有需要你关注的会话")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
            } else {
                let groups: [(String, String?, [Session])] = settings.groupByProject
                    ? SessionGrouping.byProject(visible).map { ($0.name, "folder", $0.items) }
                    : SessionGrouping.byStatus(visible).map { ($0.title, nil, $0.items) }
                let limited = Self.limit(groups, to: Self.maxRows)
                ForEach(limited.groups, id: \.0) { title, icon, items in
                    HStack(spacing: 4) {
                        if let icon { Image(systemName: icon).font(.system(size: 9)) }
                        Text(title)
                        Spacer()
                        if title == SessionGrouping.doneTitle && icon == nil {
                            Button("全部已读") { store.markAllRead() }
                                .buttonStyle(.plain)
                                .foregroundStyle(Color.accentColor)
                                .padding(.trailing, 4)
                        }
                        Text("\(items.count)")
                    }
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
                    .padding(.top, 7)
                    .padding(.bottom, 1)
                    ForEach(items) { s in
                        WidgetRow(session: s,
                                  subtitle: SessionGrouping.subtitle(s, store: store, hide: settings.hideContent,
                                                                     showProject: !settings.groupByProject),
                                  hide: settings.hideContent,
                                  isNew: store.unreadDone.contains(s.id),
                                  actions: actions)
                    }
                }
                if limited.hidden > 0 {
                    Text("还有 \(limited.hidden) 个会话，点菜单栏图标查看全部")
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 12)
                        .padding(.top, 4)
                }
            }
        }
        .padding(.bottom, 6)
    }

    private static func limit(_ groups: [(String, String?, [Session])], to max: Int)
        -> (groups: [(String, String?, [Session])], hidden: Int) {
        var left = max
        var out: [(String, String?, [Session])] = []
        var hidden = 0
        for (t, i, items) in groups {
            if left <= 0 { hidden += items.count; continue }
            let take = Array(items.prefix(left))
            hidden += items.count - take.count
            left -= take.count
            out.append((t, i, take))
        }
        return (out, hidden)
    }
}

private struct WidgetRow: View {
    let session: Session
    let subtitle: String
    let hide: Bool
    let isNew: Bool
    let actions: PanelActions
    @State private var hover = false

    var body: some View {
        HStack(spacing: 8) {
            StatusDot(status: session.status, animated: false)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text(Mask.apply(session.displayName, hide))
                        .font(.system(size: 12))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if session.isTerminal { Badge(text: "终端", color: .gray) }
                }
                Text(subtitle)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 6).fill(hover ? Color.primary.opacity(0.08) : .clear))
        .padding(.horizontal, 4)
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture { actions.open(session) }
        .help(session.isDesktop ? "在 Claude 桌面 App 中打开" : "切到运行它的终端")
        .contextMenu {
            Button(session.isDesktop ? "在 Claude 中打开" : "切到终端") { actions.open(session) }
            Button("在访达中打开项目文件夹") { actions.reveal(session) }
            Button("复制会话 ID") { actions.copyId(session) }
            if isNew { Button("标为已读") { actions.markRead(session) } }
        }
    }
}

private struct MiniCount: View {
    let color: Color
    let n: Int
    var body: some View {
        HStack(spacing: 3) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text("\(n)").font(.system(size: 11).monospacedDigit())
        }
        .foregroundStyle(.secondary)
        .opacity(n == 0 ? 0.45 : 1)
    }
}

private struct IconButton: View {
    let symbol: String
    let help: String
    var active = false
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10.5, weight: .medium))
                .frame(width: 20, height: 20)
                .foregroundStyle(active ? Color.accentColor : Color.secondary)
                .background(RoundedRectangle(cornerRadius: 5).fill(hover ? Color.primary.opacity(0.08) : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help(help)
    }
}

/// 毛玻璃背景（透出桌面 / 后面的窗口）
struct VisualEffectBackground: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .popover
        v.blendingMode = .behindWindow
        v.state = .active
        v.wantsLayer = true
        v.layer?.cornerRadius = 12
        v.layer?.cornerCurve = .continuous
        v.layer?.masksToBounds = true
        return v
    }
    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

/// 按住头部空白处拖动小窗
struct WindowDragArea: NSViewRepresentable {
    final class DragView: NSView {
        override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }
    func makeNSView(context: Context) -> NSView { DragView() }
    func updateNSView(_ nsView: NSView, context: Context) {}
}
