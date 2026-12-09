import Foundation

/// 菜单栏面板和桌面小窗共用的分组与文案
enum SessionGrouping {
    static let doneTitle = "新完成"

    /// 要显示的会话：已读过的“完成”不再显示
    static func visible(_ live: [Session], unread: Set<String>) -> [Session] {
        live.filter { $0.status != .idle || unread.contains($0.id) }
    }

    static func readIdle(_ live: [Session], unread: Set<String>) -> [Session] {
        live.filter { $0.status == .idle && !unread.contains($0.id) }
    }

    static func byStatus(_ live: [Session]) -> [(title: String, items: [Session])] {
        let defs: [(SessionStatus, String)] = [(.waiting, "等你处理"), (.busy, "运行中"), (.idle, doneTitle)]
        return defs.compactMap { st, title in
            let items = live.filter { $0.status == st }
            return items.isEmpty ? nil : (title, items)
        }
    }

    static func byProject(_ live: [Session]) -> [(name: String, items: [Session])] {
        let dict = Dictionary(grouping: live) { $0.project.group }
        return dict.map { (name: $0.key, items: $0.value.sorted { $0.status.sortOrder < $1.status.sortOrder }) }
            .sorted { a, b in
                let ra = a.items.map(\.status.sortOrder).min() ?? 9
                let rb = b.items.map(\.status.sortOrder).min() ?? 9
                return ra != rb ? ra < rb : a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
    }

    static func subtitle(_ s: Session, store: SessionStore, hide: Bool, showProject: Bool) -> String {
        let now = store.now
        let stateText: String
        switch s.status {
        case .busy:
            stateText = "已运行 " + TimeText.dur(now.timeIntervalSince(store.runStartDate(for: s)))
        case .waiting:
            stateText = s.waitingText(hide: hide) + " · 已等 " + TimeText.dur(now.timeIntervalSince(s.statusSince))
        case .idle:
            stateText = TimeText.ago(now.timeIntervalSince(store.finishedDate(for: s))) + "完成"
        case .closed:
            stateText = TimeText.ago(now.timeIntervalSince(s.closedAt ?? s.statusSince)) + "关闭"
        }
        return showProject ? "\(s.project.name) · \(stateText)" : stateText
    }
}
