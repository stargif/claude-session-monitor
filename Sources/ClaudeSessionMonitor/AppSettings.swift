import Foundation
import ServiceManagement

final class AppSettings: ObservableObject {
    private let defaults: UserDefaults?

    @Published var hideContent: Bool { didSet { defaults?.set(hideContent, forKey: "hideContent") } }
    @Published var groupByProject: Bool { didSet { defaults?.set(groupByProject, forKey: "groupByProject") } }
    @Published var notifyDone: Bool { didSet { defaults?.set(notifyDone, forKey: "notifyDone") } }
    @Published var notifyWaiting: Bool { didSet { defaults?.set(notifyWaiting, forKey: "notifyWaiting") } }
    @Published var playSound: Bool { didSet { defaults?.set(playSound, forKey: "playSound") } }
    /// 一轮运行超过多少秒，跑完才提醒（避免一问一答时频繁打扰）
    @Published var doneThreshold: Int { didSet { defaults?.set(doneThreshold, forKey: "doneThreshold") } }
    /// 桌面小窗：是否显示、是否浮在所有窗口上方（否则贴在桌面、在窗口下方）、是否折叠
    @Published var showWidget: Bool { didSet { defaults?.set(showWidget, forKey: "showWidget") } }
    @Published var widgetOnTop: Bool { didSet { defaults?.set(widgetOnTop, forKey: "widgetOnTop") } }
    @Published var widgetCollapsed: Bool { didSet { defaults?.set(widgetCollapsed, forKey: "widgetCollapsed") } }

    /// persist=false 时只在内存里（截图模式用，不改动用户设置）
    init(persist: Bool = true) {
        let d: UserDefaults? = persist ? .standard : nil
        defaults = d
        d?.register(defaults: [
            "hideContent": false, "groupByProject": false, "notifyDone": true,
            "notifyWaiting": true, "playSound": true, "doneThreshold": 30,
            "showWidget": true, "widgetOnTop": true, "widgetCollapsed": false,
        ])
        hideContent = d?.bool(forKey: "hideContent") ?? false
        groupByProject = d?.bool(forKey: "groupByProject") ?? false
        notifyDone = d?.bool(forKey: "notifyDone") ?? true
        notifyWaiting = d?.bool(forKey: "notifyWaiting") ?? true
        playSound = d?.bool(forKey: "playSound") ?? true
        doneThreshold = d?.integer(forKey: "doneThreshold") ?? 30
        showWidget = d?.bool(forKey: "showWidget") ?? true
        widgetOnTop = d?.bool(forKey: "widgetOnTop") ?? true
        widgetCollapsed = d?.bool(forKey: "widgetCollapsed") ?? false
    }

    var launchAtLogin: Bool { SMAppService.mainApp.status == .enabled }

    @discardableResult
    func setLaunchAtLogin(_ on: Bool) -> String? {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            objectWillChange.send()
            return nil
        } catch {
            return error.localizedDescription
        }
    }
}
