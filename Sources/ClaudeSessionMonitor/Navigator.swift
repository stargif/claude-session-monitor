import AppKit
import Darwin

/// 点击会话后跳到它所在的地方
enum Navigator {
    static let claudeBundleId = "com.anthropic.claudefordesktop"

    static func open(_ s: Session) {
        if s.isDesktop {
            if let host = s.hostSessionId, host.range(of: #"^local_[A-Za-z0-9-]{1,64}$"#, options: .regularExpression) != nil,
               let url = URL(string: "claude://code/continue?session=\(host)") {
                NSWorkspace.shared.open(url)
            } else {
                activateClaude()
            }
            return
        }
        // 终端会话：把运行它的终端 / 编辑器窗口提到前面
        if s.status != .closed, let app = hostingApp(of: s.pid) {
            app.activate()
            return
        }
        if s.status == .closed { resumeInTerminal(s); return }
        if let term = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Terminal").first {
            term.activate()
        }
    }

    static func activateClaude() {
        if let app = NSRunningApplication.runningApplications(withBundleIdentifier: claudeBundleId).first {
            app.activate()
        } else if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: claudeBundleId) {
            NSWorkspace.shared.openApplication(at: url, configuration: .init())
        }
    }

    static func revealProject(_ s: Session) {
        guard !s.cwd.isEmpty else { return }
        NSWorkspace.shared.open(URL(fileURLWithPath: s.cwd, isDirectory: true))
    }

    static func copyId(_ s: Session) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s.sessionId ?? s.id, forType: .string)
    }

    static func canResume(_ s: Session) -> Bool {
        guard let id = s.sessionId else { return false }
        return id.range(of: #"^[A-Za-z0-9-]{8,64}$"#, options: .regularExpression) != nil && !s.cwd.isEmpty
    }

    /// 在“终端”里 cd 到项目并 claude --resume
    static func resumeInTerminal(_ s: Session) {
        guard canResume(s), let id = s.sessionId else { return }
        let quotedCwd = "'" + s.cwd.replacingOccurrences(of: "'", with: "'\\''") + "'"
        let cmd = "cd \(quotedCwd) && claude --resume \(id)"
        let esc = cmd.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let src = "tell application \"Terminal\"\nactivate\ndo script \"\(esc)\"\nend tell"
        var err: NSDictionary?
        NSAppleScript(source: src)?.executeAndReturnError(&err)
    }

    // MARK: - 进程树

    static func parentPid(_ pid: pid_t) -> pid_t? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let pp = info.kp_eproc.e_ppid
        return pp > 1 ? pp : nil
    }

    static func hostingApp(of pid: pid_t) -> NSRunningApplication? {
        var p: pid_t? = pid
        var hops = 0
        while let cur = p, hops < 30 {
            if let app = NSRunningApplication(processIdentifier: cur), app.activationPolicy == .regular {
                return app
            }
            p = parentPid(cur)
            hops += 1
        }
        return nil
    }
}
