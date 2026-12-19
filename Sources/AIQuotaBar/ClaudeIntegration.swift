import Foundation

/// 只在用户点击接入或断开时修改 Claude Code 的用户级状态栏设置。
struct ClaudeIntegration {
    let home: URL
    private let folder = "AIQuotaBar"
    init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.home = home
    }

    var directory: URL { home.appendingPathComponent("Library/Application Support/\(folder)") }
    var cache: URL { directory.appendingPathComponent("claude-usage.json") }
    var settings: URL { home.appendingPathComponent(".claude/settings.json") }
    var helper: URL { directory.appendingPathComponent("claude-status") }

    // 原命令保留在同一配置中。辅助工具丢失时仍向原命令传递完整标准输入。
    private var tool: String { #""$HOME/Library/Application Support/\#(folder)/claude-status""# }
    private var standalone: String { "if [ -x \(tool) ]; then \(tool); fi" }
    private var prefix: String { "(if [ -x \(tool) ]; then \(tool) --pipe; else /bin/cat; fi) | (\n" }
    private static let suffix = "\n)"

    enum Issue: LocalizedError {
        case invalidSettings, conflict, changed, missingTool
        var errorDescription: String? {
            switch self {
            case .invalidSettings: return "无法安全修改 ~/.claude/settings.json，请检查 JSON 格式和文件类型。"
            case .conflict: return "已有状态栏配置无法自动合并，请检查 settings.json 的 statusLine。"
            case .changed: return "Claude Code 设置刚刚发生变化，请重试。"
            case .missingTool: return "找不到状态栏辅助工具，请重新构建应用。"
            }
        }
    }

    func install(source: URL?) throws {
        let manager = FileManager.default
        guard let source, manager.isExecutableFile(atPath: source.path) else { throw Issue.missingTool }
        try updateSettings(connect: true) {
            try manager.createDirectory(at: directory, withIntermediateDirectories: true,
                                        attributes: [.posixPermissions: 0o700])
            // 使用固定路径，避免移动应用后 Claude Code 的命令失效。
            let staged = directory.appendingPathComponent(UUID().uuidString)
            try manager.copyItem(at: source, to: staged)
            defer { try? manager.removeItem(at: staged) }
            try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: staged.path)
            if manager.fileExists(atPath: helper.path) {
                _ = try manager.replaceItemAt(helper, withItemAt: staged, options: .usingNewMetadataOnly)
            } else {
                try manager.moveItem(at: staged, to: helper)
            }
        }
    }

    func uninstall() throws {
        try updateSettings(connect: false) {}
        for file in [helper, cache] where FileManager.default.fileExists(atPath: file.path) {
            try FileManager.default.removeItem(at: file)
        }
    }

    private func readSettings() throws -> Data? {
        let attributes: [FileAttributeKey: Any]
        do { attributes = try FileManager.default.attributesOfItem(atPath: settings.path) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
        guard attributes[.type] as? FileAttributeType == .typeRegular else { throw Issue.invalidSettings }
        return try Data(contentsOf: settings)
    }

    private func updateSettings(connect: Bool, prepare: () throws -> Void) throws {
        let original = try readSettings()
        guard var root = (try? JSONSerialization.jsonObject(with: original ?? Data("{}".utf8))) as? [String: Any]
        else { throw Issue.invalidSettings }
        let adding = root["statusLine"] == nil
        if adding {
            if !connect { return }
            root["statusLine"] = ["type": "command", "command": standalone]
        } else {
            guard var line = root["statusLine"] as? [String: Any], line["type"] as? String == "command",
                  let command = line["command"] as? String, !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { throw Issue.conflict }
            let wrapped = command.hasPrefix(prefix) && command.hasSuffix(Self.suffix)
            if command == standalone || wrapped {
                if connect { try prepare(); return }
                if wrapped {
                    line["command"] = String(command.dropFirst(prefix.count).dropLast(Self.suffix.count))
                    root["statusLine"] = line
                } else {
                    guard line.count == 2 else { throw Issue.conflict }
                    root.removeValue(forKey: "statusLine")
                }
            } else {
                if !connect { return } // 用户已经换用了另一个命令
                guard !command.contains("/claude-status\" --pipe; else /bin/cat; fi)"),
                      !command.contains("/claude-status\"; fi"),
                      !command.contains(tool) else { throw Issue.conflict }
                line["command"] = prefix + command + Self.suffix
                root["statusLine"] = line
            }
        }
        let output = try Self.patch(original, to: root, adding: adding)
        try prepare()
        try FileManager.default.createDirectory(at: settings.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        guard try readSettings() == original else { throw Issue.changed }
        try output.write(to: settings, options: .atomic)
    }

    // 仅替换命令字符串或添加 / 移除本工具的 statusLine，避免重新排版整个用户配置。
    // 候选文本必须能解码成预期的完整对象，防止误改 hooks 中的同名字段。
    private static func patch(_ original: Data?, to target: [String: Any], adding: Bool) throws -> Data {
        guard let text = String(data: original ?? Data("{}".utf8), encoding: .utf8),
              let opening = text.firstIndex(of: "{") else { throw Issue.invalidSettings }
        func checked(_ candidate: String) -> Data? {
            let data = Data(candidate.utf8)
            guard let object = (try? JSONSerialization.jsonObject(with: data)) as? NSDictionary,
                  object.isEqual(to: target) else { return nil }
            return data
        }
        let line = target["statusLine"] as? [String: Any]
        if adding, let line {
            let data = try JSONSerialization.data(withJSONObject: line, options: [.sortedKeys, .withoutEscapingSlashes])
            let field = "\n  \"statusLine\": " + String(decoding: data, as: UTF8.self)
            var candidate = text
            candidate.insert(contentsOf: field + (target.count > 1 ? "," : ""), at: text.index(after: opening))
            guard let result = checked(candidate) else { throw Issue.invalidSettings }
            return result
        }

        let pattern: String
        let replacement: String
        if let command = line?["command"] as? String {
            pattern = #""command"\s*:\s*("(?:[^"\\]|\\.)*")"#
            let data = try JSONSerialization.data(withJSONObject: command, options: [.fragmentsAllowed, .withoutEscapingSlashes])
            replacement = String(decoding: data, as: UTF8.self)
        } else {
            // 仅当 statusLine 完全由本应用创建时才会移除这两个字段。
            pattern = #"(\s*"statusLine"\s*:\s*\{(?:[^{}"\\]|"(?:[^"\\]|\\.)*")*\}\s*,?)"#
            replacement = ""
        }
        let expression = try NSRegularExpression(pattern: pattern)
        for match in expression.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard var range = Range(match.range(at: 1), in: text) else { continue }
            if line == nil, !text[range].hasSuffix(","), text[..<range.lowerBound].last == "," {
                range = text.index(before: range.lowerBound)..<range.upperBound
            }
            if let result = checked(text.replacingCharacters(in: range, with: replacement)) { return result }
        }
        throw Issue.conflict
    }
}
