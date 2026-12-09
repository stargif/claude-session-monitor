import AppKit
import SwiftUI
import Combine
import UserNotifications

final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private let args: [String]
    private var store: SessionStore!
    private var settings: AppSettings!
    private let notifier = Notifier()
    private var statusItem: NSStatusItem!
    private let popover = NSPopover()
    private var cancellables = Set<AnyCancellable>()
    private var widget: DesktopWidgetController?

    init(args: [String]) {
        self.args = args
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count {
            snapshot(to: args[i + 1])
            return
        }

        store = SessionStore()
        settings = AppSettings()

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.autosaveName = "ClaudeSessionMonitorStatusItem"
        if let b = statusItem.button {
            let img = NSImage(systemSymbolName: "sparkle", accessibilityDescription: "Claude 会话")
            img?.isTemplate = true
            b.image = img
            b.imagePosition = .imageLeading
            b.target = self
            b.action = #selector(statusItemClicked(_:))
            b.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }

        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
        let host = NSHostingController(rootView: PanelView(store: store, settings: settings, actions: makeActions()))
        host.sizingOptions = .preferredContentSize
        popover.contentViewController = host

        store.doneThreshold = { [weak self] in TimeInterval(self?.settings.doneThreshold ?? 30) }
        store.onEvent = { [weak self] e in self?.handle(e) }
        store.$live.combineLatest(store.$unreadDone)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.updateStatusTitle() }
            .store(in: &cancellables)

        notifier.onClick = { [weak self] sid in
            guard let self, let s = self.store.session(withId: sid) else { return }
            self.open(s)
        }
        notifier.setup()
        store.start()
        widget = DesktopWidgetController(store: store, settings: settings, actions: makeActions())
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.writeDiagnostics() }
    }

    /// 启动诊断写到 ~/Library/Logs/ClaudeSessionMonitor.log（图标是否可见、在哪个位置）
    private func writeDiagnostics() {
        let b = statusItem.button
        let w = b?.window
        let frame = w.map { NSStringFromRect($0.frame) } ?? "nil"
        let occluded = w.map { $0.occlusionState.contains(.visible) ? "visible" : "occluded" } ?? "nil"
        let screens = NSScreen.screens.map { NSStringFromRect($0.frame) }.joined(separator: " ")
        let line = "\(Date()) statusItem.isVisible=\(statusItem.isVisible) window.frame=\(frame) occlusion=\(occluded) "
            + "title=\(b?.attributedTitle.string ?? "") screens=\(screens) live=\(store.live.count)\n"
        let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/ClaudeSessionMonitor.log")
        UNUserNotificationCenter.current().getNotificationSettings { st in
            let names = [0: "notDetermined", 1: "denied", 2: "authorized", 3: "provisional", 4: "ephemeral"]
            let extra = "\(Date()) notification.authorization=\(names[st.authorizationStatus.rawValue] ?? "?")\n"
            if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(extra.data(using: .utf8)!); try? h.close() }
        }
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); try? h.close()
        } else {
            try? line.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    // MARK: - 菜单栏

    private func updateStatusTitle() {
        guard let b = statusItem?.button else { return }
        let live = store.live
        let waiting = live.filter { $0.status == .waiting }.count
        let busy = live.filter { $0.status == .busy }.count
        let newDone = store.unreadDone.count
        let t = NSMutableAttributedString()
        let numFont = NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .regular)
        func add(_ n: Int, _ color: NSColor) {
            guard n > 0 else { return }
            t.append(NSAttributedString(string: " ●", attributes: [
                .foregroundColor: color, .font: NSFont.systemFont(ofSize: 8.5), .baselineOffset: 1.5,
            ]))
            t.append(NSAttributedString(string: "\(n)", attributes: [.font: numFont]))
        }
        add(waiting, .systemOrange)
        add(busy, .systemBlue)
        add(newDone, .systemGreen)
        b.attributedTitle = t
        var tips: [String] = []
        if waiting > 0 { tips.append("\(waiting) 个等你处理") }
        if busy > 0 { tips.append("\(busy) 个运行中") }
        if newDone > 0 { tips.append("\(newDone) 个新完成") }
        b.toolTip = tips.isEmpty ? "Claude 会话：没有运行中的任务" : "Claude 会话：" + tips.joined(separator: "，")
    }

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        if NSApp.currentEvent?.type == .rightMouseUp {
            showQuickMenu()
            return
        }
        if popover.isShown {
            popover.performClose(sender)
        } else {
            store.refresh()
            NSApp.activate(ignoringOtherApps: true)
            popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    private func showQuickMenu() {
        let menu = NSMenu()
        let hide = NSMenuItem(title: "隐藏对话内容", action: #selector(toggleHide), keyEquivalent: "")
        hide.target = self
        hide.state = settings.hideContent ? .on : .off
        menu.addItem(hide)
        let w = NSMenuItem(title: "显示桌面小窗", action: #selector(toggleWidget), keyEquivalent: "")
        w.target = self
        w.state = settings.showWidget ? .on : .off
        menu.addItem(w)
        let here = NSMenuItem(title: "把小窗移到这块屏幕", action: #selector(revealWidget), keyEquivalent: "")
        here.target = self
        menu.addItem(here)
        let top = NSMenuItem(title: "小窗置顶（关掉则贴在桌面，会被窗口挡住）", action: #selector(toggleWidgetOnTop), keyEquivalent: "")
        top.target = self
        top.state = settings.widgetOnTop ? .on : .off
        menu.addItem(top)
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "退出", action: #selector(quit), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    @objc private func toggleHide() { settings.hideContent.toggle() }
    @objc private func toggleWidget() { settings.showWidget.toggle() }
    @objc private func toggleWidgetOnTop() { settings.widgetOnTop.toggle() }
    @objc private func revealWidget() { widget?.reveal() }
    @objc private func quit() { NSApp.terminate(nil) }

    func popoverDidClose(_ notification: Notification) {}

    // MARK: - 动作

    private func makeActions() -> PanelActions {
        PanelActions(
            open: { [weak self] s in self?.open(s) },
            reveal: { [weak self] s in self?.popover.performClose(nil); Navigator.revealProject(s) },
            copyId: { s in Navigator.copyId(s) },
            resume: { [weak self] s in self?.popover.performClose(nil); Navigator.resumeInTerminal(s) },
            setLaunchAtLogin: { [weak self] on in
                if let err = self?.settings.setLaunchAtLogin(on) {
                    let alert = NSAlert()
                    alert.messageText = "没能设置开机启动"
                    alert.informativeText = err
                    alert.runModal()
                }
            },
            testNotify: { [weak self] in
                guard let self else { return }
                self.notifier.post(title: "Claude 会话监控", body: "测试通知：会话跑完或需要你处理时会这样提醒",
                                   sessionId: "", sound: self.settings.playSound)
            },
            markRead: { [weak self] s in self?.store.markRead(s.id) },
            revealWidget: { [weak self] in self?.popover.performClose(nil); self?.widget?.reveal() },
            quit: { NSApp.terminate(nil) }
        )
    }

    private func open(_ s: Session) {
        store.markRead(s.id)
        popover.performClose(nil)
        Navigator.open(s)
    }

    private func handle(_ e: SessionEvent) {
        let hide = settings.hideContent
        switch e {
        case let .finished(s, duration):
            guard settings.notifyDone else { return }
            notifier.post(
                title: "本轮已完成 · \(s.project.name)",
                body: "\(Mask.apply(s.displayName, hide))，用时 \(TimeText.dur(duration))",
                sessionId: s.id, sound: settings.playSound)
        case let .waiting(s):
            guard settings.notifyWaiting else { return }
            notifier.post(
                title: "等你处理 · \(s.project.name)",
                body: "\(Mask.apply(s.displayName, hide))：\(s.waitingText(hide: hide))",
                sessionId: s.id, sound: settings.playSound)
        }
    }

    // MARK: - 截图（用于自检，不显示在屏幕上）

    private func snapshot(to path: String) {
        let demoOnly = args.contains("--demo-only")
        let emptyDir = FileManager.default.temporaryDirectory.appendingPathComponent("csm-empty-\(getpid())")
        let s = demoOnly ? SessionStore(persistHistory: false, sessionsDir: emptyDir, metaRoot: emptyDir)
                         : SessionStore(persistHistory: false)
        let st = AppSettings(persist: false)
        st.hideContent = args.contains("--hide")
        st.groupByProject = args.contains("--project")
        s.refresh()
        if demoOnly { s.injectFullDemo() } else if args.contains("--demo") { s.injectDemo() }
        let root: AnyView
        if args.contains("--widget") {
            st.widgetCollapsed = args.contains("--collapsed")
            root = AnyView(DesktopWidgetView(store: s, settings: st, actions: PanelActions(), solidBackground: true)
                .fixedSize())
        } else {
            root = AnyView(PanelView(store: s, settings: st, actions: PanelActions(), forSnapshot: !args.contains("--scroll"),
                                     showClosed: args.contains("--demo") || args.contains("--expand-closed"))
                .background(Color(nsColor: .windowBackgroundColor)))
        }
        let hv = NSHostingView(rootView: root)
        hv.frame = NSRect(origin: .zero, size: hv.fittingSize)
        let win = NSWindow(contentRect: NSRect(x: -30000, y: -30000, width: hv.frame.width, height: hv.frame.height),
                           styleMask: .borderless, backing: .buffered, defer: false)
        if args.contains("--dark") { win.appearance = NSAppearance(named: .darkAqua) }
        else { win.appearance = NSAppearance(named: .aqua) }
        win.contentView = hv
        win.orderFrontRegardless()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            hv.layoutSubtreeIfNeeded()
            if self.args.contains("--scroll") {
                let fit = hv.fittingSize
                hv.frame = NSRect(origin: .zero, size: fit)
                win.setContentSize(fit)
                hv.layoutSubtreeIfNeeded()
            }
            guard let rep = hv.bitmapImageRepForCachingDisplay(in: hv.bounds) else { exit(1) }
            hv.cacheDisplay(in: hv.bounds, to: rep)
            if let png = rep.representation(using: .png, properties: [:]) {
                try? png.write(to: URL(fileURLWithPath: path))
                print("snapshot written: \(path) \(Int(hv.bounds.width))x\(Int(hv.bounds.height))")
            }
            exit(0)
        }
    }
}
