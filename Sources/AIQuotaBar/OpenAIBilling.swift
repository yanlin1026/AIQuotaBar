import Foundation

struct BillingSettings: Equatable {
    let projectID: String?
    let budget: Decimal?

    enum Issue: String, LocalizedError {
        case key = "请输入组织 Admin API Key。仅查询费用，无需填写 Codex 的调用密钥。"
        case project = "项目 ID 应以 proj_ 开头。请勿填写 API 密钥或地址。"
        case budget = "月预算应为正数，最多两位小数。留空可使用官方月度上限。"
        var errorDescription: String? { rawValue }
    }

    init(project: String, monthlyBudget: String) throws {
        let project = project.trimmingCharacters(in: .whitespacesAndNewlines)
        let input = monthlyBudget.trimmingCharacters(in: .whitespacesAndNewlines)
        guard project.isEmpty || project.range(of: #"^proj_[A-Za-z0-9_-]{1,128}$"#, options: .regularExpression) != nil
        else { throw Issue.project }
        projectID = project.isEmpty ? nil : project
        if input.isEmpty {
            budget = nil
        } else {
            guard input.range(of: #"^[0-9]{1,12}(\.[0-9]{1,2})?$"#, options: .regularExpression) != nil,
                  let amount = Decimal(string: input, locale: Locale(identifier: "en_US_POSIX")), amount > 0
            else { throw Issue.budget }
            budget = amount
        }
    }
}

struct APISpendLimit {
    let amount: Decimal
    let enforcing: Bool

    static func request(key: String, settings: BillingSettings) -> URLRequest {
        let scope = settings.projectID.map { "/projects/\($0)" } ?? ""
        let url = URL(string: "https://api.openai.com/v1/organization\(scope)/spend_limit")!
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.httpMethod = "GET"
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    static func decode(_ data: Data, status: Int) -> Self? {
        struct Response: Decodable {
            struct Enforcement: Decodable { let status: String }
            let threshold_amount: Int64
            let currency: String
            let interval: String
            let enforcement: Enforcement
        }
        guard status == 200, let limit = try? JSONDecoder().decode(Response.self, from: data),
              limit.currency.uppercased() == "USD", limit.interval == "month", limit.threshold_amount >= 0
        else { return nil }
        // 上限为美分，Costs API 的 amount.value 为美元。
        return Self(amount: Decimal(limit.threshold_amount) / 100, enforcing: limit.enforcement.status == "enforcing")
    }

    static func fetch(key: String, settings: BillingSettings) async -> Self? {
        guard let (data, status) = try? await OpenAICosts.load(request(key: key, settings: settings)) else { return nil }
        return decode(data, status: status)
    }
}

struct OpenAIBilling {
    let spending: APISpending
    let settings: BillingSettings
    let limit: APISpendLimit?

    var budget: Decimal? { settings.budget ?? limit?.amount }
    var budgetName: String { settings.budget == nil ? "官方月度上限" : "本地月预算" }
    var available: Decimal? { budget.map { max(0, $0 - spending.month) } }
    var overage: Decimal? { budget.flatMap { spending.month > $0 ? spending.month - $0 : nil } }
    var highSpend: Bool {
        limit?.enforcing == true || [settings.budget, limit?.amount].compactMap { $0 }
            .contains { spending.month >= $0 * 0.9 }
    }
    var usageRatio: Double? {
        guard let budget, budget > 0 else { return nil }
        return max(0, NSDecimalNumber(decimal: spending.month / budget).doubleValue)
    }
    var usedFraction: Double? { usageRatio.map { min(1, $0) } }

    static func usd(_ amount: Decimal) -> String {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.numberStyle = .currency
        formatter.currencyCode = "USD"
        formatter.minimumFractionDigits = 2
        formatter.maximumFractionDigits = amount != 0 && abs(amount) < 0.01 ? 6 : 2
        return formatter.string(from: NSDecimalNumber(decimal: amount)) ?? "$\(amount)"
    }

    func statusRows(remaining: Bool) -> (String, String) {
        func compact(_ amount: Decimal) -> String {
            let number = NSDecimalNumber(decimal: amount).doubleValue
            if abs(number) >= 1_000_000 { return String(format: "$%.1fM", number / 1_000_000) }
            if abs(number) >= 1_000 { return String(format: "$%.1fK", number / 1_000) }
            if amount > 0 && amount < 0.01 { return "<$0.01" }
            return String(format: "$%.2f", number)
        }
        let second = remaining ? available.map { "余" + compact($0) } : nil
        return ("今" + compact(spending.today), second ?? ("月" + compact(spending.month)))
    }

    var summary: String {
        var text = "今日 \(Self.usd(spending.today)) · 本月 \(Self.usd(spending.month))"
        if let available { text += " · 预算剩余 \(Self.usd(available))" }
        return text
    }

    static func fetch(key: String, settings: BillingSettings) async throws -> UsageSnapshot {
        let now = Date()
        let spending = try await OpenAICosts.fetch(key: key, projectID: settings.projectID, now: now)
        try Task.checkCancellation()
        let limit = await APISpendLimit.fetch(key: key, settings: settings)
        let billing = OpenAIBilling(spending: spending, settings: settings, limit: limit)
        return UsageSnapshot(primary: nil, secondary: nil, details: [], updatedAt: now, billing: billing)
    }
}
