import Foundation

struct ClaudeLimit: Codable {
    let usedPercent: Double
    let resetsAt: Date?

    enum CodingKeys: String, CodingKey {
        case usedPercent = "used_percentage"
        case resetsAt = "resets_at"
    }

    fileprivate func current(at now: Date) -> ClaudeLimit? {
        if let resetsAt, resetsAt <= now { return nil }
        guard usedPercent >= 0 else { return nil }
        return ClaudeLimit(usedPercent: min(100, usedPercent), resetsAt: resetsAt)
    }
}

struct ClaudeUsage: Codable {
    let fiveHour: ClaudeLimit?
    let sevenDay: ClaudeLimit?
    let updatedAt: Date

    // Claude Code 同时传入项目路径、会话标识等字段，只解码订阅额度。
    private struct StatusLine: Decodable {
        let rate_limits: Windows?

        struct Windows: Decodable {
            let fiveHour: ClaudeLimit?
            let sevenDay: ClaudeLimit?

            enum CodingKeys: String, CodingKey { case five_hour, seven_day }

            init(from decoder: Decoder) throws {
                let fields = try decoder.container(keyedBy: CodingKeys.self)
                fiveHour = try? fields.decode(ClaudeLimit.self, forKey: .five_hour)
                sevenDay = try? fields.decode(ClaudeLimit.self, forKey: .seven_day)
            }
        }
    }

    private enum ReadError: LocalizedError {
        case missing, expired, invalid

        var errorDescription: String? {
            switch self {
            case .missing: return "请使用 claude.ai 订阅登录 Claude Code，首次回复后同步额度。"
            case .expired: return "Claude Code 额度窗口已过期，等待下一次回复同步。"
            case .invalid: return "无法读取 Claude Code 额度，请检查同步设置。"
            }
        }
    }

    private func current(at now: Date) -> ClaudeUsage? {
        let short = fiveHour?.current(at: now)
        let weekly = sevenDay?.current(at: now)
        guard short != nil || weekly != nil else { return nil }
        return ClaudeUsage(fiveHour: short, sevenDay: weekly, updatedAt: updatedAt)
    }

    @discardableResult
    static func capture(_ data: Data, to url: URL, now: Date = Date()) throws -> ClaudeUsage? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        guard let windows = try decoder.decode(StatusLine.self, from: data).rate_limits else { return nil }
        let report = ClaudeUsage(fiveHour: windows.fiveHour, sevenDay: windows.sevenDay, updatedAt: now)
        // 新会话首次回复前可能不含额度，此时保留其他会话最近同步的有效数据。
        guard let current = report.current(at: now) else { return nil }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        try encoder.encode(current).write(to: url, options: .atomic)
        return current
    }

    static func read(from url: URL, now: Date = Date()) throws -> ClaudeUsage {
        let report: ClaudeUsage
        do {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .secondsSince1970
            report = try decoder.decode(ClaudeUsage.self, from: Data(contentsOf: url))
        } catch CocoaError.fileReadNoSuchFile {
            throw ReadError.missing
        } catch {
            throw ReadError.invalid
        }
        guard let current = report.current(at: now) else { throw ReadError.expired }
        return current
    }
}
