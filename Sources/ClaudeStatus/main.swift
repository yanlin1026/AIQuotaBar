import Foundation

// 仅在独立的状态栏进程中收紧新建文件权限。
umask(0o077)
let path = URL(fileURLWithPath: CommandLine.arguments[0])
    .deletingLastPathComponent().appendingPathComponent("claude-usage.json")
let input = FileHandle.standardInput.readDataToEndOfFile()
let report = try? ClaudeUsage.capture(input, to: path)

if CommandLine.arguments.dropFirst().first == "--pipe" {
    // 即使快照无法写入，也让已有的状态栏命令收到完整的原始输入。
    FileHandle.standardOutput.write(input)
} else if let report {
    let segments = [("5h", report.fiveHour), ("7d", report.sevenDay)].compactMap { label, limit in
        limit.map { label + " " + String(format: "%.1f%%", $0.usedPercent) }
    }
    print("已用 " + segments.joined(separator: " · "))
}
