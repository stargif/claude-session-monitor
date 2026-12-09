import AppKit

/// 生成应用图标：深色圆角底 + 三个状态点（等待 / 运行 / 完成）
enum IconMaker {
    static func writeIconset(to dir: String) {
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let specs: [(String, Int)] = [
            ("icon_16x16", 16), ("icon_16x16@2x", 32), ("icon_32x32", 32), ("icon_32x32@2x", 64),
            ("icon_128x128", 128), ("icon_128x128@2x", 256), ("icon_256x256", 256),
            ("icon_256x256@2x", 512), ("icon_512x512", 512), ("icon_512x512@2x", 1024),
        ]
        for (name, px) in specs {
            guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px,
                                             bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                             colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { continue }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            draw(size: CGFloat(px))
            NSGraphicsContext.restoreGraphicsState()
            if let data = rep.representation(using: .png, properties: [:]) {
                try? data.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
            }
        }
    }

    private static func draw(size s: CGFloat) {
        let inset = s * 0.09
        let rect = NSRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
        let bg = NSBezierPath(roundedRect: rect, xRadius: rect.width * 0.225, yRadius: rect.width * 0.225)
        NSColor(calibratedRed: 0.13, green: 0.13, blue: 0.15, alpha: 1).setFill()
        bg.fill()

        // 三行“会话”：状态点 + 横条
        let rows: [(NSColor, CGFloat)] = [
            (NSColor(calibratedRed: 1.0, green: 0.62, blue: 0.16, alpha: 1), 0.62),
            (NSColor(calibratedRed: 0.24, green: 0.56, blue: 1.0, alpha: 1), 0.48),
            (NSColor(calibratedRed: 0.26, green: 0.80, blue: 0.42, alpha: 1), 0.55),
        ]
        let dot = rect.width * 0.13
        let gap = rect.height * 0.085
        let total = dot * 3 + gap * 2
        var y = rect.midY + total / 2 - dot
        let x = rect.minX + rect.width * 0.17
        for (color, len) in rows {
            color.setFill()
            NSBezierPath(ovalIn: NSRect(x: x, y: y, width: dot, height: dot)).fill()
            let barX = x + dot + rect.width * 0.07
            let bar = NSRect(x: barX, y: y + dot * 0.3, width: rect.width * len * 0.95 - dot, height: dot * 0.4)
            NSColor(calibratedWhite: 1, alpha: 0.82).setFill()
            NSBezierPath(roundedRect: bar, xRadius: bar.height / 2, yRadius: bar.height / 2).fill()
            y -= dot + gap
        }
    }
}
