import Foundation
import Combine
import Darwin
import AppKit

enum SessionEvent {
    case finished(Session, TimeInterval)
    case waiting(Session)
}

/// 读取 Claude 桌面 App 给每个会话存的元数据（只取“最后查看时间”和“最后一轮结束时间”）
final class DesktopMetaReader {
    struct Info { var lastFocusedAt: Date?; var lastTurnEdgeAt: Date? }
    let root: URL
    private var pathCache: [String: URL] = [:]
    private var cache: [String: (mtime: Date, info: Info)] = [:]

    init(root: URL? = nil) {
        self.root = root ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Claude/claude-code-sessions", isDirectory: true)
    }

    func info(host: String?) -> Info? {
        guard let host, host.range(of: #"^local_[A-Za-z0-9-]{1,64}$"#, options: .regularExpression) != nil else { return nil }
        guard let url = pathCache[host] ?? locate(host) else { return nil }
        let mtime = ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date) ?? .distantPast
        if let c = cache[host], c.mtime == mtime { return c.info }
        guard let data = try? Data(contentsOf: url),
              let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        func ms(_ k: String) -> Date? { (o[k] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue / 1000) } }
        let info = Info(lastFocusedAt: ms("lastFocusedAt"), lastTurnEdgeAt: ms("lastTurnEdgeAt"))
        cache[host] = (mtime, info)
        return info
    }

    /// 文件在 claude-code-sessions/<组织>/<用户>/<host>.json
    private func locate(_ host: String) -> URL? {
        let fm = FileManager.default
        guard let lvl1 = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return nil }
        for a in lvl1 {
            guard let lvl2 = try? fm.contentsOfDirectory(at: a, includingPropertiesForKeys: nil) else { continue }
            for b in lvl2 {
                let f = b.appendingPathComponent("\(host).json")
                if fm.fileExists(atPath: f.path) { pathCache[host] = f; return f }
            }
        }
        return nil
    }
}

/// 读取 ~/.claude/sessions，比较前后两次的状态，产生“跑完了 / 等你处理 / 已关闭”等变化
final class SessionStore: ObservableObject {
    @Published private(set) var live: [Session] = []
    @Published private(set) var closedToday: [Session] = []
    /// 跑完了但你还没看过的会话
    @Published private(set) var unreadDone: Set<String> = []
    @Published private(set) var now = Date()

    var onEvent: ((SessionEvent) -> Void)?
    var doneThreshold: () -> TimeInterval = { 30 }
    /// 会话跑完那一刻，你是不是正看着它（是的话直接算已读、不发通知）
    lazy var isWatching: (Session) -> Bool = { [weak self] s in self?.defaultIsWatching(s) ?? false }

    private var prev: [String: Session] = [:]
    /// 一轮工作的开始时间（busy ↔ waiting 之间来回不重置）
    private var runStart: [String: Date] = [:]
    /// 在本工具里明确读过的时间（点开、全部已读、跑完时正看着）
    private var readAt: [String: Date] = [:]
    /// 第一次看到时就已经是“完成”的会话及看到的时间（拿不到桌面 App 元数据时，这些算已读）
    private var firstSeen: [String: Date] = [:]
    private var baselined = false
    private var timer: Timer?
    private var history: [Session] = []
    private let persist: Bool
    let meta: DesktopMetaReader

    let sessionsDir: URL
    private let historyURL: URL
    private let readsURL: URL

    init(persistHistory: Bool = true, sessionsDir dirOverride: URL? = nil, metaRoot: URL? = nil) {
        self.persist = persistHistory
        let home = FileManager.default.homeDirectoryForCurrentUser
        sessionsDir = dirOverride ?? home.appendingPathComponent(".claude/sessions", isDirectory: true)
        meta = DesktopMetaReader(root: metaRoot)
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ClaudeSessionMonitor", isDirectory: true)
        historyURL = support.appendingPathComponent("history.json")
        readsURL = support.appendingPathComponent("reads.json")
        if persistHistory { loadHistory(); loadReads() }
    }

    func start() {
        refresh()
        let t = Timer(timeInterval: 1.5, repeats: true) { [weak self] _ in self?.refresh() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func runStartDate(for s: Session) -> Date { runStart[s.id] ?? s.statusSince }

    func markRead(_ id: String) {
        readAt[id] = readMark(id)
        saveReads()
        if unreadDone.contains(id) { unreadDone.remove(id) }
    }

    func markAllRead() {
        for id in unreadDone { readAt[id] = readMark(id) }
        saveReads()
        unreadDone.removeAll()
    }

    /// 已读记到“现在”，若会话结束时间更晚（时钟偏差）就记到结束时间
    private func readMark(_ id: String) -> Date {
        guard let s = live.first(where: { $0.id == id }) else { return Date() }
        let info = s.isDesktop ? meta.info(host: s.hostSessionId) : nil
        return max(Date(), finishedAt(s, info))
    }

    func clearHistory() {
        history.removeAll()
        closedToday = []
        saveHistory()
    }

    func session(withId id: String) -> Session? {
        live.first { $0.id == id } ?? history.first { $0.id == id }
    }

    // MARK: - 已读判断

    private func finishedAt(_ s: Session, _ info: DesktopMetaReader.Info?) -> Date {
        // 只采用不晚于当前状态开始时间的结束时间（运行中时 lastTurnEdgeAt 是本轮开始时间）
        guard let edge = info?.lastTurnEdgeAt, edge <= s.statusSince.addingTimeInterval(5) else { return s.statusSince }
        return edge
    }

    /// 完成会话的结束时间（桌面会话以 Claude App 记录的最后一轮结束为准）
    func finishedDate(for s: Session) -> Date {
        finishedAt(s, s.isDesktop ? meta.info(host: s.hostSessionId) : nil)
    }

    private func isUnread(_ s: Session) -> Bool {
        guard s.status == .idle else { return false }
        let info = s.isDesktop ? meta.info(host: s.hostSessionId) : nil
        var read = readAt[s.id] ?? .distantPast
        if let info {
            if let f = info.lastFocusedAt { read = max(read, f) } // 在 Claude App 里点开看过
        } else if let fs = firstSeen[s.id] {
            read = max(read, fs)
        }
        return finishedAt(s, info).timeIntervalSince(read) > 1
    }

    /// Claude 在前台、且这个会话是你最近点开的那个；终端会话则看运行它的终端是否在前台
    private func defaultIsWatching(_ s: Session) -> Bool {
        guard let front = NSWorkspace.shared.frontmostApplication else { return false }
        if s.isDesktop {
            guard front.bundleIdentifier == Navigator.claudeBundleId,
                  let mine = meta.info(host: s.hostSessionId)?.lastFocusedAt else { return false }
            let latest = live.filter(\.isDesktop).compactMap { meta.info(host: $0.hostSessionId)?.lastFocusedAt }.max()
            return mine >= (latest ?? mine)
        }
        return Navigator.hostingApp(of: s.pid)?.processIdentifier == front.processIdentifier
    }

    // MARK: - 刷新

    func refresh() {
        let nowD = Date()
        let current = Self.readLiveSessions(dir: sessionsDir)
        var cur: [String: Session] = [:]
        for s in current {
            if let existing = cur[s.id], existing.statusSince > s.statusSince { continue }
            cur[s.id] = s
        }
        for (id, s) in cur where prev[id] == nil && s.status == .idle && firstSeen[id] == nil { firstSeen[id] = nowD }

        var historyChanged = false
        var readsChanged = false
        if baselined {
            let threshold = doneThreshold()
            for (id, s) in cur {
                let old = prev[id]
                switch s.status {
                case .busy:
                    if old == nil || old?.status == .idle { runStart[id] = s.statusSince }
                case .waiting:
                    if old?.status != .waiting { onEvent?(.waiting(s)) }
                    if runStart[id] == nil { runStart[id] = s.statusSince }
                case .idle:
                    // 只算 busy → idle；waiting → idle 多半是你自己按了中断，不必提醒
                    if let old, old.status == .busy {
                        if isWatching(s) {
                            readAt[id] = max(nowD, s.statusSince)
                            readsChanged = true
                        } else {
                            let started = runStart[id] ?? old.statusSince
                            let duration = s.statusSince.timeIntervalSince(started)
                            if duration >= threshold { onEvent?(.finished(s, duration)) }
                        }
                    }
                    runStart[id] = nil
                case .closed:
                    break
                }
            }
            // 消失的会话 → 已关闭
            for (id, old) in prev where cur[id] == nil {
                var c = old
                c.closedAt = nowD
                history.removeAll { $0.id == id }
                history.insert(c, at: 0)
                runStart[id] = nil
                firstSeen[id] = nil
                historyChanged = true
            }
        } else {
            for (id, s) in cur where s.status != .idle { runStart[id] = s.statusSince }
            baselined = true
        }
        if readsChanged { saveReads() }

        // 被恢复的会话从“已关闭”里拿掉
        let before = history.count
        history.removeAll { cur[$0.id] != nil }
        if history.count != before { historyChanged = true }
        if historyChanged { trimHistory(); saveHistory() }

        prev = cur
        let sorted = cur.values.sorted {
            if $0.status.sortOrder != $1.status.sortOrder { return $0.status.sortOrder < $1.status.sortOrder }
            return $0.statusSince > $1.statusSince
        }
        if sorted != live { live = sorted }
        let unread = Set(cur.values.filter { isUnread($0) }.map(\.id))
        if unread != unreadDone { unreadDone = unread }
        let today = history.filter { Calendar.current.isDateInToday($0.closedAt ?? .distantPast) }
        if today != closedToday { closedToday = today }
        now = nowD
    }

    static func readLiveSessions(dir: URL) -> [Session] {
        guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return [] }
        var out: [Session] = []
        for f in files where f.pathExtension == "json" {
            guard let data = try? Data(contentsOf: f),
                  let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let s = Session(json: obj) else { continue }
            // 桌面 App 预热的备用进程，还没成为真正的会话
            if let spare = obj["spare"], !(spare is NSNull) {
                if let b = spare as? Bool, b == false {} else { continue }
            }
            guard isAlive(s.pid) else { continue } // 进程已退出但文件残留
            out.append(s)
        }
        return out
    }

    static func isAlive(_ pid: Int32) -> Bool {
        guard pid > 0 else { return false }
        if kill(pid, 0) == 0 { return true }
        return errno == EPERM
    }

    // MARK: - 已关闭记录

    private func trimHistory() {
        let cutoff = Date().addingTimeInterval(-3 * 86400)
        history = Array(history.filter { ($0.closedAt ?? .distantPast) > cutoff }.prefix(200))
    }

    private func loadHistory() {
        guard let data = try? Data(contentsOf: historyURL),
              let list = try? JSONDecoder().decode([Session].self, from: data) else { return }
        history = list
        trimHistory()
        closedToday = history.filter { Calendar.current.isDateInToday($0.closedAt ?? .distantPast) }
    }

    private func saveHistory() {
        guard persist else { return }
        try? FileManager.default.createDirectory(at: historyURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(history) { try? data.write(to: historyURL, options: .atomic) }
    }

    private func loadReads() {
        guard let data = try? Data(contentsOf: readsURL),
              let dict = try? JSONDecoder().decode([String: Double].self, from: data) else { return }
        readAt = dict.mapValues { Date(timeIntervalSince1970: $0) }
    }

    private func saveReads() {
        guard persist else { return }
        let cutoff = Date().addingTimeInterval(-7 * 86400)
        readAt = readAt.filter { $0.value > cutoff }
        try? FileManager.default.createDirectory(at: readsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(readAt.mapValues { $0.timeIntervalSince1970 }) {
            try? data.write(to: readsURL, options: .atomic)
        }
    }

    // MARK: - 调试 / 演示

    func injectDemo() {
        let n = Date()
        if let firstIdle = live.first(where: { $0.status == .idle }) { unreadDone.insert(firstIdle.id) }
        var l = live
        l.insert(Session(demoId: "demo-wait", name: "演示：等待授权的会话", cwd: "/Users/demo/my-project",
                         status: .waiting, since: n.addingTimeInterval(-130), waitingFor: "permission"), at: 0)
        l.append(Session(demoId: "demo-cli", name: "演示：终端里的会话", cwd: "/Users/demo/api-server",
                         status: .busy, since: n.addingTimeInterval(-540), entrypoint: "cli"))
        live = l.sorted {
            if $0.status.sortOrder != $1.status.sortOrder { return $0.status.sortOrder < $1.status.sortOrder }
            return $0.statusSince > $1.statusSince
        }
        closedToday = [
            Session(demoId: "demo-closed-1", name: "演示：已关闭的会话", cwd: "/Users/demo/my-project",
                    status: .closed, since: n.addingTimeInterval(-3600)),
        ]
    }

    /// 全部用虚构数据的演示（README 截图用，不含任何真实会话）
    func injectFullDemo() {
        let n = Date()
        func d(_ id: String, _ name: String, _ cwd: String, _ st: SessionStatus, _ ago: Double,
               cli: Bool = false, wait: String? = nil) -> Session {
            Session(demoId: id, name: name, cwd: "/Users/demo/" + cwd, status: st, since: n.addingTimeInterval(-ago),
                    entrypoint: cli ? "cli" : "claude-desktop", waitingFor: wait)
        }
        live = [
            d("w1", "重构登录模块", "web-app", .waiting, 130, wait: "permission"),
            d("b1", "给订单接口补单元测试", "api-server", .busy, 380),
            d("b2", "迁移旧数据到新表", "data-pipeline", .busy, 1420, cli: true),
            d("i1", "修复首页白屏问题", "web-app", .idle, 260),
            d("i2", "整理本周发布说明", "docs", .idle, 3900),
        ]
        unreadDone = ["i1"]
        closedToday = [d("c1", "调研图表库选型", "web-app", .closed, 3000)]
    }

    static func dump() {
        let store = SessionStore()
        store.refresh()
        let list = store.live
        let now = Date()
        for s in list {
            let since = TimeText.dur(now.timeIntervalSince(s.status == .idle ? store.finishedDate(for: s) : s.statusSince))
            let read = s.status == .idle ? (store.unreadDone.contains(s.id) ? "未读" : "已读") : "-"
            print([s.status.rawValue, read, "pid=\(s.pid)", s.isDesktop ? "桌面" : "终端", s.project.name,
                   s.displayName, "masked=\(Mask.apply(s.displayName, true))", "状态持续 \(since)",
                   s.waitingFor.map { "waitingFor=\($0)" } ?? ""].joined(separator: " | "))
        }
        if list.isEmpty { print("（没有活动会话）") }
    }

    /// 用临时目录模拟会话文件的变化，检查状态切换判断是否正确
    static func selfTest() -> Bool {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("csm-selftest-\(getpid())")
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let pid = getpid()
        func write(_ id: String, _ status: String, agoSec: Double, extra: String = "") {
            let ms = (Date().timeIntervalSince1970 - agoSec) * 1000
            let json = "{\"pid\":\(pid),\"sessionId\":\"\(id)\",\"cwd\":\"/tmp/proj-\(id)\",\"name\":\"会话\(id)\",\"entrypoint\":\"cli\",\"status\":\"\(status)\",\"statusUpdatedAt\":\(ms)\(extra)}"
            try? json.data(using: .utf8)!.write(to: dir.appendingPathComponent("\(id).json"))
        }
        let metaDir = dir.appendingPathComponent("meta/org/user", isDirectory: true)
        try? FileManager.default.createDirectory(at: metaDir, withIntermediateDirectories: true)
        func writeDesktop(_ id: String, _ status: String, agoSec: Double) {
            let ms = (Date().timeIntervalSince1970 - agoSec) * 1000
            let json = "{\"pid\":\(pid),\"sessionId\":\"\(id)\",\"cwd\":\"/tmp/d-\(id)\",\"name\":\"桌面\(id)\",\"entrypoint\":\"claude-desktop\",\"hostSessionId\":\"local_\(id)\",\"status\":\"\(status)\",\"statusUpdatedAt\":\(ms)}"
            try? json.data(using: .utf8)!.write(to: dir.appendingPathComponent("\(id).json"))
        }
        func writeMeta(_ id: String, focusedAgo: Double, turnEdgeAgo: Double) {
            let n = Date().timeIntervalSince1970
            let json = "{\"lastFocusedAt\":\((n - focusedAgo) * 1000),\"lastTurnEdgeAt\":\((n - turnEdgeAgo) * 1000)}"
            try? json.data(using: .utf8)!.write(to: metaDir.appendingPathComponent("local_\(id).json"))
        }

        let store = SessionStore(persistHistory: false, sessionsDir: dir, metaRoot: dir.appendingPathComponent("meta"))
        var watching: Set<String> = []
        store.isWatching = { watching.contains($0.id) }
        var events: [String] = []
        store.onEvent = { e in
            switch e {
            case let .finished(s, d): events.append("finished:\(s.id):\(Int(d))")
            case let .waiting(s): events.append("waiting:\(s.id):\(s.waitingText(hide: false))")
            }
        }
        var ok = true
        func check(_ name: String, _ cond: Bool) { print((cond ? "PASS " : "FAIL ") + name); if !cond { ok = false } }

        write("a", "busy", agoSec: 120); write("q", "busy", agoSec: 5)
        write("old", "idle", agoSec: 600)
        write("spare1", "idle", agoSec: 1, extra: ",\"spare\":true")
        writeDesktop("d1", "idle", agoSec: 300); writeMeta("d1", focusedAgo: 600, turnEdgeAgo: 300)
        writeDesktop("d2", "idle", agoSec: 300); writeMeta("d2", focusedAgo: 100, turnEdgeAgo: 300)
        store.refresh()
        check("首次读取不产生事件", events.isEmpty)
        check("备用进程被过滤", store.live.count == 5)
        check("启动前就结束的终端会话算已读", !store.unreadDone.contains("old"))
        check("桌面会话：App 里还没看过 → 未读", store.unreadDone.contains("d1"))
        check("桌面会话：App 里看过 → 已读", !store.unreadDone.contains("d2"))

        writeMeta("d1", focusedAgo: 0, turnEdgeAgo: 300); store.refresh()
        check("在 Claude App 里点开后自动变已读", !store.unreadDone.contains("d1"))

        write("a", "idle", agoSec: 0); write("q", "idle", agoSec: 0)
        store.refresh()
        check("busy→idle 超过阈值触发通知", events.contains { $0.hasPrefix("finished:a:1") })
        check("运行太短的不通知", !events.contains { $0.hasPrefix("finished:q") })
        check("跑完未看 → 未读", store.unreadDone == ["a", "q"])

        store.markRead("q")
        store.refresh()
        check("标为已读后不再显示", store.unreadDone == ["a"])
        check("只显示需要关注的", SessionGrouping.visible(store.live, unread: store.unreadDone).map(\.id).sorted() == ["a"])

        write("q", "busy", agoSec: 0); store.refresh()
        write("q", "idle", agoSec: -3); store.refresh()
        check("读过后又跑完一轮 → 重新未读", store.unreadDone.contains("q"))

        events.removeAll()
        watching = ["w"]
        write("w", "busy", agoSec: 0); store.refresh()
        write("w", "idle", agoSec: 0); store.refresh()
        check("跑完时正看着 → 直接已读且不通知", !store.unreadDone.contains("w") && events.isEmpty)

        store.markAllRead(); store.refresh()
        check("全部已读", store.unreadDone.isEmpty)

        events.removeAll()
        write("b", "busy", agoSec: 0); store.refresh()
        write("b", "waiting", agoSec: 0, extra: ",\"waitingFor\":\"input needed\""); store.refresh()
        check("进入等待触发提醒", events == ["waiting:b:需要你输入"])
        write("b", "busy", agoSec: 0); store.refresh()
        check("等待中再次运行不重复提醒", events.count == 1)

        write("a", "busy", agoSec: 0); store.refresh()
        write("a", "idle", agoSec: -6); store.refresh()
        check("关闭前是未读", store.unreadDone.contains("a"))
        try? FileManager.default.removeItem(at: dir.appendingPathComponent("a.json"))
        store.refresh()
        check("文件消失记为已关闭", store.closedToday.map(\.id) == ["a"] && !store.live.contains { $0.id == "a" })
        check("关闭后不算未读", !store.unreadDone.contains("a"))

        write("a", "idle", agoSec: 0); store.refresh()
        check("恢复的会话从已关闭中移除", store.closedToday.isEmpty)

        write("dead", "busy", agoSec: 0)
        let deadJson = "{\"pid\":999999,\"sessionId\":\"dead\",\"status\":\"busy\"}"
        try? deadJson.data(using: .utf8)!.write(to: dir.appendingPathComponent("dead.json"))
        store.refresh()
        check("进程已退出的残留文件被忽略", !store.live.contains { $0.id == "dead" })

        check("打码：中文", Mask.apply("微信防撤回提示内容", true) == "微信••••")
        check("打码：英文", Mask.apply("Hello world", true) == "He••••")
        check("打码：单字也不暴露长度", Mask.apply("A", true) == "A••••")
        check("打码关闭时原样显示", Mask.apply("微信防撤回", false) == "微信防撤回")
        return ok
    }
}
