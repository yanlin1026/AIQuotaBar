import Foundation

@MainActor
func testMonitor() throws {
    let name = "AIQuotaBar.test.\(UUID())"
    let defaults = UserDefaults(suiteName: name)!
    let temp = FileManager.default.temporaryDirectory.appendingPathComponent(name)
    let integration = ClaudeIntegration(home: temp)
    let source = URL(fileURLWithPath: "build/claude-status-test")
    defer {
        defaults.removePersistentDomain(forName: name)
        try? FileManager.default.removeItem(at: temp)
    }
    func waitFor(_ ready: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(2)
        while !ready() && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        return ready()
    }

    var queries = 0
    let monitor = QuotaMonitor(defaults: defaults, claude: integration) {
        queries += 1
        if queries > 1 { throw APIError.http(500) }
        let primary = UsageWindow(title: "5 小时", usedPercent: 27, resetsAt: nil)
        return UsageSnapshot(primary: primary, secondary: nil, details: [], updatedAt: Date())
    }
    defer { monitor.stop() }
    check(monitor.displayed.isEmpty && monitor.remaining && monitor.interval == 300, "未连接时使用默认偏好")
    check(monitor.compact, "菜单栏默认使用紧凑布局")
    try monitor.connectClaude(source: source)
    check(monitor.states[.claude]?.message?.contains("首次回复") == true, "Claude 等待同步")
    monitor.connectCodex()
    monitor.refreshAll()
    check(waitFor { monitor.states[.codex]?.snapshot != nil } && queries == 1, "平台并行刷新、进行中的查询不重复")
    check(monitor.displayed == [.claude, .codex], "菜单栏默认并排展示")

    let input = Data(#"{"rate_limits":{"five_hour":{"used_percentage":51},"seven_day":{"used_percentage":6}}}"#.utf8)
    try ClaudeUsage.capture(input, to: integration.cache)
    check(waitFor { monitor.states[.claude]?.snapshot?.primary?.usedPercent == 51 }, "状态栏写入后自动刷新")
    monitor.pinned = .claude
    monitor.remaining = false
    monitor.compact = false
    monitor.interval = 900
    check(monitor.displayed == [.claude] && monitor.active == [.claude, .codex], "固定平台不停止其他平台")
    let restored = QuotaMonitor(defaults: defaults, claude: integration)
    check(restored.pinned == .claude && !restored.remaining && restored.interval == 900, "保持显示偏好")
    check(!restored.compact, "保留用户选择的完整菜单栏布局")
    restored.stop()
    monitor.refreshAll()
    check(waitFor { monitor.states[.codex]?.message != nil } && monitor.states[.codex]?.snapshot != nil, "Codex 刷新失败仍标记旧结果")
    check(monitor.states[.claude]?.message == nil && monitor.states[.claude]?.snapshot?.secondary?.usedPercent == 6, "错误隔离")
    let reset = Date().addingTimeInterval(0.5).timeIntervalSince1970
    try ClaudeUsage.capture(Data("{\"rate_limits\":{\"five_hour\":{\"used_percentage\":8,\"resets_at\":\(reset)}}}".utf8), to: integration.cache)
    check(waitFor { monitor.states[.claude]?.snapshot?.primary?.usedPercent == 8 }, "持续监听原子替换的文件")
    check(waitFor { monitor.states[.claude]?.snapshot == nil }, "到重置时间清除旧百分比")
    try monitor.disconnect(.claude)
    check(monitor.pinned == nil && monitor.displayed == [.codex], "断开固定平台后自动回退")
    monitor.refresh(.codex)
    try monitor.disconnect(.codex)
    RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    check(monitor.active.isEmpty && queries == 2, "取消未开始的请求，移除后不恢复旧状态")
}
