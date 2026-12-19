import Foundation

func testClaudeIntegration() throws {
    let files = FileManager.default
    let home = files.temporaryDirectory.appendingPathComponent("Test user's home \(UUID())")
    defer { try? files.removeItem(at: home) }
    let link = ClaudeIntegration(home: home)
    let source = URL(fileURLWithPath: "build/claude-status-test")
    check(link.directory.lastPathComponent == "AIQuotaBar", "新接入使用 AIQuotaBar 目录")
    let input = Data(#"{"session_id":"private-id","rate_limits":{"five_hour":{"used_percentage":23.5}}}"#.utf8)

    func settings() throws -> NSDictionary {
        let data = try Data(contentsOf: link.settings)
        return try JSONSerialization.jsonObject(with: data) as! NSDictionary
    }
    func runStatusLine() throws -> Data {
        let line = try settings()["statusLine"] as! NSDictionary
        let shell = Process(), stdin = Pipe(), stdout = Pipe()
        shell.executableURL = URL(fileURLWithPath: "/bin/sh")
        shell.arguments = ["-c", line["command"] as! String]
        shell.environment = ["HOME": home.path, "PATH": "/usr/bin:/bin"]
        shell.currentDirectoryURL = home
        shell.standardInput = stdin
        shell.standardOutput = stdout
        try shell.run()
        try stdin.fileHandleForWriting.write(contentsOf: input)
        try stdin.fileHandleForWriting.close()
        let output = stdout.fileHandleForReading.readDataToEndOfFile()
        shell.waitUntilExit()
        check(shell.terminationStatus == 0, "状态栏命令执行成功")
        return output
    }

    try link.install(source: source)
    let installed = try settings()["statusLine"] as? [String: String]
    check(installed?["command"]?.contains("Application Support/AIQuotaBar/claude-status") == true, "状态栏命令使用应用专属路径")
    check(files.isExecutableFile(atPath: link.helper.path), "辅助工具已安装")
    let summary = String(decoding: try runStatusLine(), as: UTF8.self)
    check(summary.contains("23.5%") && !summary.contains("private-id"), "独立状态栏仅显示额度")
    try link.uninstall()
    let empty = try settings()
    check(empty["statusLine"] == nil, "移除自动添加的状态栏")
    check(!files.fileExists(atPath: link.helper.path) && !files.fileExists(atPath: link.cache.path), "断开后清理工具和缓存")

    let original = Data(#"{"env":{"MODE":"test"},"statusLine":{"type":"command","command":"printf 'ok:'; /bin/cat # 原命令","padding":2}}"#.utf8)
    try original.write(to: link.settings)
    let before = try settings()
    try link.install(source: source)
    let first = try settings()
    try link.install(source: source)
    let second = try settings()
    check(first == second, "重复接入不会叠加命令")
    check((second["statusLine"] as? NSDictionary)?["padding"] as? Int == 2, "保留状态栏选项")
    let expected = Data("ok:".utf8) + input
    let result = try runStatusLine()
    check(result == expected, "原命令收到完整输入，原样保留输出")
    let cache = try Data(contentsOf: link.cache)
    let usage = try ClaudeUsage.read(from: link.cache)
    check(usage.fiveHour?.usedPercent == 23.5 && !String(decoding: cache, as: UTF8.self).contains("private-id"), "仅缓存额度字段")
    try files.removeItem(at: link.helper)
    let fallback = try runStatusLine()
    check(fallback == expected, "辅助工具意外缺失不影响原命令")
    try link.uninstall()
    let restored = try settings()
    check(restored == before, "断开后完整还原设置")
    let restoredBytes = try Data(contentsOf: link.settings)
    check(restoredBytes == original, "保留命令外的配置格式")

    let nested = Data(#"""
    {
      "hooks": [{"command": "echo \"hello\""}],
      "env": { "VALUE": "x/y" },
      "statusLine": {"type": "command", "command": "echo \"hello\""}
    }
    """#.utf8)
    try nested.write(to: link.settings)
    try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: link.settings.path)
    try link.install(source: source)
    let permissions = try files.attributesOfItem(atPath: link.settings.path)[.posixPermissions] as? Int
    check(permissions == 0o600, "保持 Claude 设置文件的原有访问权限")
    let modified = try settings()
    check((modified["hooks"] as? [[String: String]])?.first?["command"] == "echo \"hello\"", "不误改相同的 hook 命令")
    try link.uninstall()
    let nestedAfter = try Data(contentsOf: link.settings)
    check(nestedAfter == nested, "保留多行 JSON 排版、引号转义及无关字段")

    let noCommand = Data("{\n  \"other\" : [1, 2, true]\n}\n".utf8)
    try noCommand.write(to: link.settings)
    try link.install(source: source)
    try link.uninstall()
    let standaloneAfter = try Data(contentsOf: link.settings)
    check(standaloneAfter == noCommand, "创建及删除独立状态栏不重排原有字段")

    try link.install(source: source)
    let replacement = Data(#"{"statusLine":{"type":"command","command":"echo new"}}"#.utf8)
    try replacement.write(to: link.settings)
    try link.uninstall()
    let after = try Data(contentsOf: link.settings)
    check(after == replacement, "断开时保留用户自行更换的命令")

    for invalid in ["{invalid", #"{"statusLine":{"type":"unknown"}}"#] {
        let data = Data(invalid.utf8)
        try data.write(to: link.settings)
        do {
            try link.install(source: source)
            fatalError("应拒绝不兼容的设置")
        } catch {
            let actual = try Data(contentsOf: link.settings)
            check(actual == data && !files.fileExists(atPath: link.helper.path), "配置无效时不写入")
        }
    }
}
