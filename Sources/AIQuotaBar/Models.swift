import Foundation

struct SubscriptionResponse: Decodable {
    let success: Bool
    let data: Subscription?
}
struct Subscription: Decodable {
    let plan: Plan
    let account_status: String
    let quota_5_hour: Quota
    let quota_7_day: Quota
    let quota_monthly: MonthlyQuota
}
struct Plan: Decodable {
    let tier: String
    let amount_usd: Double
    let expires_at: String?
}
struct MonthlyQuota: Decodable {
    let max_flows: Double
    let max_value_usd: Double
}
struct Quota: Decodable {
    let usage_percentage: Double
    let resets_at: String?
    let max_flows: Double
    let used_flows: Double
    let remaining_flows: Double
    let used_value_usd: Double
    let max_value_usd: Double

    func value(remaining: Bool, unit: DisplayUnit) -> String {
        switch unit {
        case .percent:
            let fraction = min(1, max(0, usage_percentage))
            return String(format: "%.1f%%", (remaining ? 1 - fraction : fraction) * 100)
        case .flows:
            return String(format: "%.1f F", max(0, remaining ? remaining_flows : used_flows))
        case .usd:
            return String(format: "$%.2f", max(0, remaining ? max_value_usd - used_value_usd : used_value_usd))
        }
    }
}
enum DisplayUnit: Int, CaseIterable {
    case percent, flows, usd
    var title: String { ["百分比", "Flow", "美元价值"][rawValue] }
}
enum APIError: LocalizedError {
    case http(Int), invalidResponse, rejected
    var errorDescription: String? {
        switch self {
        case .http(401), .http(403): return "认证失败，请检查 Management API Key。"
        case .http(422), .http(429): return "请求过于频繁，请稍后重试或延长刷新间隔。"
        case .http(let status): return "服务请求失败（HTTP \(status)）。"
        case .invalidResponse: return "服务返回的数据格式不符合预期。"
        case .rejected: return "服务未返回订阅信息，请检查账户订阅状态。"
        }
    }
}
enum SubscriptionAPI {
    static func request(key: String) -> URLRequest {
        var request = URLRequest(url: URL(string: "https://zenmux.ai/api/v1/management/subscription/detail")!)
        request.httpMethod = "GET"
        request.timeoutInterval = 20
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }
    static func decode(_ data: Data, status: Int) throws -> Subscription {
        guard (200..<300).contains(status) else { throw APIError.http(status) }
        guard let response = try? JSONDecoder().decode(SubscriptionResponse.self, from: data) else {
            throw APIError.invalidResponse
        }
        guard response.success, let subscription = response.data else { throw APIError.rejected }
        return subscription
    }
}
func parseDate(_ string: String?) -> Date? {
    guard let string else { return nil }
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let date = formatter.date(from: string) { return date }
    formatter.formatOptions = [.withInternetDateTime]
    return formatter.date(from: string)
}

enum Platform: String, CaseIterable {
    case zenmux, claude, codex, openAI

    var name: String {
        switch self {
        case .zenmux: return "ZenMux"
        case .claude: return "Claude Code"
        case .codex: return "Codex 订阅"
        case .openAI: return "OpenAI API"
        }
    }

    var badge: String {
        switch self {
        case .zenmux: return "ZM"
        case .claude: return "CC"
        case .codex: return "CX"
        case .openAI: return "API"
        }
    }

    var console: URL {
        switch self {
        case .zenmux: return URL(string: "https://zenmux.ai/platform/management")!
        case .claude: return URL(string: "https://claude.ai/settings/usage")!
        case .codex: return URL(string: "https://chatgpt.com/codex/settings/usage")!
        case .openAI: return URL(string: "https://platform.openai.com/usage")!
        }
    }
}

struct UsageWindow {
    let title: String
    let usedPercent: Double
    let resetsAt: Date?

    func percent(remaining: Bool) -> Double {
        let used = min(100, max(0, usedPercent))
        return remaining ? 100 - used : used
    }

    func text(remaining: Bool) -> String {
        String(format: "%.1f%%", percent(remaining: remaining))
    }
}

struct UsageSnapshot {
    let primary: UsageWindow?
    let secondary: UsageWindow?
    let details: [String]
    let updatedAt: Date
    var billing: OpenAIBilling? = nil

    var windows: [UsageWindow] { [primary, secondary].compactMap { $0 } }
}

extension Subscription {
    func snapshot(now: Date = Date()) -> UsageSnapshot {
        let windows = [("5 小时", quota_5_hour), ("7 天", quota_7_day)]
        let statuses = ["healthy": "正常", "monitored": "监控中", "abusive": "已限制",
                        "suspended": "已暂停", "banned": "已封禁"]
        let expiry = parseDate(plan.expires_at).map {
            DateFormatter.localizedString(from: $0, dateStyle: .short, timeStyle: .short)
        } ?? "暂无"
        var lines = [
            "\(plan.tier.uppercased()) · $\(String(format: "%.2f", plan.amount_usd))/月 · \(statuses[account_status] ?? account_status)",
            "订阅到期 \(expiry)"
        ]
        for (label, quota) in windows {
            lines.append("\(label)已用 \(quota.value(remaining: false, unit: .flows)) / \(String(format: "%.1f", quota.max_flows)) F")
            lines.append("剩余 \(quota.value(remaining: true, unit: .flows)) · 价值 \(quota.value(remaining: true, unit: .usd))")
        }
        lines.append("月度上限 \(String(format: "%.1f", quota_monthly.max_flows)) F · $\(String(format: "%.2f", quota_monthly.max_value_usd))")
        lines.append("月度接口不提供实时用量")
        let values = windows.map { label, quota in
            UsageWindow(title: label, usedPercent: quota.usage_percentage * 100, resetsAt: parseDate(quota.resets_at))
        }
        return UsageSnapshot(primary: values[0], secondary: values[1], details: lines, updatedAt: now)
    }
}

extension ClaudeUsage {
    var snapshot: UsageSnapshot {
        UsageSnapshot(
            primary: fiveHour.map { UsageWindow(title: "5 小时", usedPercent: $0.usedPercent, resetsAt: $0.resetsAt) },
            secondary: sevenDay.map { UsageWindow(title: "7 天", usedPercent: $0.usedPercent, resetsAt: $0.resetsAt) },
            details: ["来自 Claude Code 状态栏，随会话同步"], updatedAt: updatedAt
        )
    }
}
