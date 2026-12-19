import AppKit

enum StatusBarLabel {
    // 只去掉无意义的小数零，保留原有的百分比精度和金额单位。
    static func compactValue(_ text: String) -> String {
        if text.hasSuffix(".0%") { return String(text.dropLast(3)) + "%" }
        if text.contains("$") {
            if text.hasSuffix(".00") { return String(text.dropLast(3)) }
            if text.hasSuffix(".0K") || text.hasSuffix(".0M") {
                return String(text.dropLast(3)) + text.suffix(1)
            }
        }
        return text
    }

    /// 模板图像由菜单栏自动着色，兼容深浅色背景及菜单选中状态。
    static func combined(_ images: [NSImage], compact: Bool) -> NSImage {
        guard !images.isEmpty else {
            return NSImage(systemSymbolName: "chart.bar", accessibilityDescription: "配置订阅额度")!
        }
        if images.count == 1 { return images[0] }
        let padding: CGFloat = compact ? 3 : 6
        let gap = padding * 2 + 1
        let width = images.reduce(CGFloat(0)) { $0 + $1.size.width } + gap * CGFloat(images.count - 1)
        let result = NSImage(size: NSSize(width: width, height: 22), flipped: false) { _ in
            var x: CGFloat = 0
            for label in images {
                if x > 0 {
                    NSColor.black.withAlphaComponent(0.25).setFill()
                    NSRect(x: x + padding, y: 4, width: 1, height: 14).fill()
                    x += gap
                }
                label.draw(at: NSPoint(x: x, y: 0), from: .zero, operation: .sourceOver, fraction: 1)
                x += label.size.width
            }
            return true
        }
        result.isTemplate = true
        return result
    }

    static func image(badge: String, top: String, bottom: String, warning: Bool, compact: Bool) -> NSImage {
        // 金额行已有「今 / 月 / 余」和美元符号，等待数据或出错时仍保留平台标记。
        let hideBadge = compact && badge == "API" && top.contains("$") && bottom.contains("$") && !warning
        let logo = NSAttributedString(string: badge, attributes: [
            .font: NSFont.systemFont(ofSize: compact ? 10 : 13, weight: .semibold),
            .foregroundColor: NSColor.black
        ])
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .medium),
            .foregroundColor: NSColor.black
        ]
        let upper = NSAttributedString(string: compact ? compactValue(top) : top, attributes: attributes)
        let lower = NSAttributedString(string: compact ? compactValue(bottom) : bottom, attributes: attributes)
        let marker = NSAttributedString(string: "!", attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .bold),
            .foregroundColor: NSColor.black
        ])
        let textX: CGFloat = hideBadge ? 0 : ceil(logo.size().width) + (compact ? 2 : 6)
        let textWidth = ceil(max(upper.size().width, lower.size().width))
        let markerGap: CGFloat = compact ? 1 : 3
        let extra = warning ? markerGap + ceil(marker.size().width) + 1 : 0
        let size = NSSize(width: textX + textWidth + extra, height: 22)
        let image = NSImage(size: size, flipped: false) { _ in
            if !hideBadge {
                logo.draw(at: NSPoint(x: 0, y: floor((size.height - logo.size().height) / 2)))
            }
            upper.draw(at: NSPoint(x: textX, y: 11 + (11 - upper.size().height) / 2))
            lower.draw(at: NSPoint(x: textX, y: (11 - lower.size().height) / 2))
            if warning {
                marker.draw(at: NSPoint(x: textX + textWidth + markerGap, y: (22 - marker.size().height) / 2))
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}
