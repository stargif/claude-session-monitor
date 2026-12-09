import AppKit

let args = CommandLine.arguments

if args.contains("--dump") {
    SessionStore.dump()
    exit(0)
}

if args.contains("--selftest") {
    exit(SessionStore.selfTest() ? 0 : 1)
}

if args.contains("--reveal-widget") {
    // 让正在运行的实例把小窗叫到鼠标所在的屏幕
    DistributedNotificationCenter.default().postNotificationName(DesktopWidgetController.revealNotification,
                                                                 object: nil, userInfo: nil, deliverImmediately: true)
    exit(0)
}

if let i = args.firstIndex(of: "--make-icon"), i + 1 < args.count {
    IconMaker.writeIconset(to: args[i + 1])
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate(args: args)
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
