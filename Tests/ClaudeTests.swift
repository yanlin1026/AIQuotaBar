import Foundation

func testClaude() throws {
    let directory = URL(fileURLWithPath: "build").appendingPathComponent(UUID().uuidString)
    let file = directory.appendingPathComponent("claude-usage.json")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func expectReadError(at date: Date, containing message: String) {
        do {
            _ = try ClaudeUsage.read(from: file, now: date)
            fatalError("应拒绝无效的 Claude Code 快照")
        } catch {
            check(error.localizedDescription.contains(message), "Claude Code 提示有误：\(error)")
        }
    }

    expectReadError(at: now, containing: "首次回复")
    let payload = Data(#"""
    {
      "session_id": "private-session",
      "transcript_path": "/private-session/test.jsonl",
      "context_window": {"used_percentage": 90},
      "rate_limits": {
        "five_hour": {"used_percentage": 23.5, "resets_at": 1800000010},
        "seven_day": {"used_percentage": 0, "resets_at": 1800000020},
        "spend_limit": {"used_percentage": 50}
      }
    }
    """#.utf8)
    try ClaudeUsage.capture(payload, to: file, now: now)
    let json = try Data(contentsOf: file)
    let snapshot = String(decoding: json, as: UTF8.self)
    check(!snapshot.contains("private-session") && !snapshot.contains("spend_limit") &&
          !snapshot.contains("context_window"), "Claude 快照只保留窗口数据")
    let usage = try ClaudeUsage.read(from: file, now: now)
    check(usage.fiveHour?.usedPercent == 23.5, "Claude 使用 0 到 100 的百分比")
    check(usage.sevenDay?.usedPercent == 0, "Claude 已用零额度有效")
    check(usage.fiveHour?.resetsAt == now.addingTimeInterval(10), "Claude 重置时间按秒解析")

    for input in [#"{}"#, #"{"rate_limits":{}}"#, #"{"rate_limits":{"five_hour":null}}"#,
                  #"{"rate_limits":{"five_hour":{"used_percentage":2,"resets_at":1799999999}}}"#] {
        try ClaudeUsage.capture(Data(input.utf8), to: file, now: now.addingTimeInterval(1))
    }
    let previous = try Data(contentsOf: file)
    check(previous == json, "未收到有效 Claude 额度时保留已有快照")
    let weekly = try ClaudeUsage.read(from: file, now: now.addingTimeInterval(10))
    check(weekly.updatedAt == now, "读取 Claude 快照不改变同步时间")
    check(weekly.fiveHour == nil && weekly.sevenDay != nil, "独立过滤 Claude 到期窗口")
    expectReadError(at: now.addingTimeInterval(20), containing: "已过期")

    let partial = Data(#"{"rate_limits":{"five_hour":{"used_percentage":108},"seven_day":{}}}"#.utf8)
    try ClaudeUsage.capture(partial, to: file, now: now)
    let limited = try ClaudeUsage.read(from: file, now: now)
    check(limited.fiveHour?.usedPercent == 100 && limited.sevenDay == nil, "Claude 单个窗口可用且处理超额")
    check(limited.fiveHour?.resetsAt == nil, "Claude 缺失重置时间")
    try Data("broken".utf8).write(to: file)
    expectReadError(at: now, containing: "无法读取")
}
