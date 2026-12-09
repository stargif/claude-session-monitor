import Foundation

enum SessionStatus: String, Codable {
    case busy, idle, waiting, closed

    var sortOrder: Int {
        switch self {
        case .waiting: return 0
        case .busy: return 1
        case .idle: return 2
        case .closed: return 3
        }
    }
}

/// 一个 Claude Code 会话，来自 ~/.claude/sessions/<pid>.json
struct Session: Identifiable, Equatable, Codable {
    var id: String
    var pid: Int32
    var sessionId: String?
    var hostSessionId: String?
    var customName: String?
    var cwd: String
    var entrypoint: String
    var kind: String
    var status: SessionStatus
    var waitingFor: String?
    var statusSince: Date
    var startedAt: Date?
    var closedAt: Date?

    /// 容错解析：字段缺失或类型不对都不让整条记录失败
    init?(json o: [String: Any]) {
        guard let pidN = o["pid"] as? NSNumber else { return nil }
        pid = pidN.int32Value
        sessionId = o["sessionId"] as? String
        id = sessionId ?? "pid-\(pid)"
        hostSessionId = o["hostSessionId"] as? String
        cwd = o["cwd"] as? String ?? ""
        entrypoint = o["entrypoint"] as? String ?? ""
        kind = o["kind"] as? String ?? ""
        let n = (o["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        customName = n.isEmpty ? nil : n
        // 刚启动、还没写状态的会话按空闲处理
        status = SessionStatus(rawValue: o["status"] as? String ?? "") ?? .idle
        if status == .closed { status = .idle }
        waitingFor = o["waitingFor"] as? String
        func ms(_ k: String) -> Date? {
            (o[k] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue / 1000) }
        }
        startedAt = ms("startedAt")
        statusSince = ms("statusUpdatedAt") ?? ms("updatedAt") ?? startedAt ?? Date()
        closedAt = nil
    }

    init(demoId: String, name: String, cwd: String, status: SessionStatus, since: Date,
         entrypoint: String = "claude-desktop", waitingFor: String? = nil) {
        id = demoId; pid = 0; sessionId = demoId; hostSessionId = nil
        customName = name; self.cwd = cwd; self.entrypoint = entrypoint; kind = "interactive"
        self.status = status; self.waitingFor = waitingFor; statusSince = since; startedAt = since
        closedAt = status == .closed ? since : nil
    }

    var isDesktop: Bool { entrypoint.hasPrefix("claude-desktop") || (hostSessionId?.hasPrefix("local_") ?? false) }
    var isTerminal: Bool { !isDesktop }

    var displayName: String { customName ?? Session.projectInfo(cwd).name }
    var project: (group: String, name: String) { Session.projectInfo(cwd) }

    /// group：用于“按项目”分组；name：显示用（worktree 会带上 worktree 名）
    static func projectInfo(_ cwd: String) -> (group: String, name: String) {
        if cwd.isEmpty { return ("未知", "未知") }
        if cwd.contains("/Claude/scratch-workspaces/") { return ("无文件夹", "无文件夹") }
        if let r = cwd.range(of: "/.claude/worktrees/") {
            let base = (String(cwd[..<r.lowerBound]) as NSString).lastPathComponent
            let wt = String(cwd[r.upperBound...]).split(separator: "/").first.map(String.init) ?? ""
            return (base, wt.isEmpty ? base : "\(base) · \(wt)")
        }
        if cwd == NSHomeDirectory() { return ("~", "~") }
        let last = (cwd as NSString).lastPathComponent
        return (last, last)
    }

    /// 等待原因的中文说明。hide=true 时不显示未知的原始文本（可能含命令内容）
    func waitingText(hide: Bool) -> String {
        guard let w = waitingFor?.trimmingCharacters(in: .whitespacesAndNewlines), !w.isEmpty else { return "等你处理" }
        let l = w.lowercased()
        switch l {
        case "input needed": return "需要你输入"
        case "worker request": return "子任务请求授权"
        case "sandbox request": return "沙箱请求授权"
        case "dialog open": return "有对话框未关闭"
        default: break
        }
        if l.contains("permission") || l.contains("approval") || l.contains("approve") { return "等待授权" }
        if l.contains("question") || l.contains("answer") { return "等你回答问题" }
        if l.contains("plan") { return "等你确认计划" }
        return hide ? "等你处理" : w
    }
}

enum Mask {
    /// 只保留前两个字（按字形计算，中文/emoji 都算一个字），后面统一用 4 个圆点，不暴露长度
    static func apply(_ s: String, _ enabled: Bool) -> String {
        guard enabled else { return s }
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return String(t.prefix(2)) + "••••"
    }
}

enum TimeText {
    static func dur(_ t: TimeInterval) -> String {
        let m = Int(max(0, t) / 60)
        if m < 1 { return "不到 1 分钟" }
        if m < 60 { return "\(m) 分钟" }
        let h = m / 60, mm = m % 60
        if h < 24 { return mm == 0 ? "\(h) 小时" : "\(h) 小时 \(mm) 分" }
        return "\(h / 24) 天"
    }

    static func ago(_ t: TimeInterval) -> String {
        t < 60 ? "刚刚" : dur(t) + "前"
    }
}
