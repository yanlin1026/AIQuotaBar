import AppKit

func testStatusBar() {
    for (input, expected) in [
        ("100.0%", "100%"), ("68.2%", "68.2%"), ("0.0%", "0%"), ("—", "—"),
        ("今$0.00", "今$0"), ("月$22.00", "月$22"), ("余$1.20", "余$1.20"),
        ("今<$0.01", "今<$0.01"), ("月$1.0K", "月$1K"), ("月$1.5M", "月$1.5M")
    ] {
        check(StatusBarLabel.compactValue(input) == expected, "紧凑格式错误：\(input)")
    }
    func sample(_ compact: Bool) -> NSImage {
        let values = [("ZM", "100.0%", "68.2%"), ("CX", "80.0%", "—"), ("API", "今$0.00", "月$22.00")]
        let images = values.map {
            StatusBarLabel.image(badge: $0.0, top: $0.1, bottom: $0.2, warning: false, compact: compact)
        }
        return StatusBarLabel.combined(images, compact: compact)
    }
    let small = sample(true), full = sample(false)
    check(small.size.width <= full.size.width * 0.7, "三平台示例至少节省三成宽度")
    check(small.size.height == 22 && small.isTemplate, "保留两行菜单栏高度与模板着色")
    let pending = StatusBarLabel.image(badge: "API", top: "—", bottom: "—", warning: false, compact: true)
    let warning = StatusBarLabel.image(badge: "API", top: "—", bottom: "—", warning: true, compact: true)
    check(pending.size.width > 20 && warning.size.width > pending.size.width, "无费用数据时保留平台和警告标记")
}
