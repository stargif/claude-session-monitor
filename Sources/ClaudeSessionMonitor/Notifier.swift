import Foundation
import UserNotifications

/// 系统通知。点击通知会跳到对应会话。
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    var onClick: ((String) -> Void)?
    /// 应用没签名等原因导致系统通知不可用时，改用 osascript 发通知
    private var useFallback = false

    func setup() {
        let c = UNUserNotificationCenter.current()
        c.delegate = self
        c.requestAuthorization(options: [.alert, .sound]) { [weak self] granted, error in
            Notifier.log("requestAuthorization granted=\(granted) error=\(error.map { "\($0)" } ?? "nil")")
            if error != nil { DispatchQueue.main.async { self?.useFallback = true } }
        }
    }

    func post(title: String, body: String, sessionId: String, sound: Bool) {
        if useFallback { postViaScript(title: title, body: body, sound: sound); return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        if sound { content.sound = .default }
        content.userInfo = ["sid": sessionId]
        content.threadIdentifier = sessionId
        let req = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req) { [weak self] error in
            if error != nil {
                DispatchQueue.main.async {
                    self?.useFallback = true
                    self?.postViaScript(title: title, body: body, sound: sound)
                }
            }
        }
    }

    static func log(_ msg: String) {
        let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/ClaudeSessionMonitor.log")
        let line = "\(Date()) \(msg)\n"
        if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); try? h.close() }
        else { try? line.write(to: url, atomically: true, encoding: .utf8) }
    }

    private func postViaScript(title: String, body: String, sound: Bool) {
        func q(_ s: String) -> String {
            "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
        }
        var script = "display notification \(q(body)) with title \(q(title))"
        if sound { script += " sound name \"Glass\"" }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", script]
        try? p.run()
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound, .list])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        if let sid = response.notification.request.content.userInfo["sid"] as? String {
            DispatchQueue.main.async { [weak self] in self?.onClick?(sid) }
        }
        completionHandler()
    }
}
