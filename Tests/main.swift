import Foundation

var checks = 0
func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    guard condition() else { fatalError(message) }
    checks += 1
}
func expectFailure(_ data: Data, _ status: Int, _ expected: String) {
    do {
        _ = try SubscriptionAPI.decode(data, status: status)
        fatalError("应拒绝无效响应")
    } catch { check(error.localizedDescription.contains(expected), "错误分类不符：\(error)") }
}

let fixture = Data(#"""
{
  "success":true,
  "data":{
    "plan":{"tier":"pro","amount_usd":20,"expires_at":"2026-10-01T00:00:00.000Z"},
    "account_status":"healthy",
    "quota_5_hour":{"usage_percentage":0.25,"resets_at":null,"max_flows":100,"used_flows":25,"remaining_flows":75,"used_value_usd":2.5,"max_value_usd":10},
    "quota_7_day":{"usage_percentage":0.1,"resets_at":"2026-10-02T00:00:00Z","max_flows":1000,"used_flows":100,"remaining_flows":900,"used_value_usd":10,"max_value_usd":100},
    "quota_monthly":{"max_flows":3000,"max_value_usd":300}
  }
}
"""#.utf8)
let detail = try SubscriptionAPI.decode(fixture, status: 200)
check(detail.quota_5_hour.value(remaining: true, unit: .percent) == "75.0%", "剩余百分比")
check(detail.quota_5_hour.value(remaining: false, unit: .percent) == "25.0%", "已用百分比")
check(detail.quota_7_day.value(remaining: true, unit: .flows) == "900.0 F", "7 天窗口")
check(detail.quota_5_hour.value(remaining: true, unit: .usd) == "$7.50", "剩余美元")
check(detail.quota_5_hour.resets_at == nil, "支持未开始窗口")
check(detail.quota_monthly.max_flows == 3000, "月度仅提供上限")
check(parseDate(detail.plan.expires_at) != nil, "毫秒时间戳")
check(parseDate(detail.quota_7_day.resets_at) != nil, "无毫秒时间戳")
check(parseDate(nil) == nil && parseDate("invalid") == nil, "无效时间")
let over = Quota(usage_percentage: 1.1, resets_at: nil, max_flows: 1, used_flows: 2, remaining_flows: -1, used_value_usd: 2, max_value_usd: 1)
check(over.value(remaining: true, unit: .percent) == "0.0%", "超额百分比下限")
check(over.value(remaining: true, unit: .usd) == "$0.00", "超额金额下限")
expectFailure(fixture, 401, "认证失败")
expectFailure(fixture, 403, "认证失败")
expectFailure(fixture, 422, "请求过于频繁")
expectFailure(fixture, 429, "请求过于频繁")
expectFailure(fixture, 500, "HTTP 500")
expectFailure(Data("not json".utf8), 200, "数据格式")
expectFailure(Data(#"{"success":false,"data":null}"#.utf8), 200, "订阅信息")
expectFailure(Data(#"{"success":true,"data":null}"#.utf8), 200, "订阅信息")
let request = SubscriptionAPI.request(key: "test-only")
check(request.httpMethod == "GET", "请求方法")
check(request.url?.absoluteString == "https://zenmux.ai/api/v1/management/subscription/detail", "固定官方接口")
check(request.value(forHTTPHeaderField: "Authorization") == "Bearer test-only", "管理密钥认证")
check(request.timeoutInterval == 20, "请求超时")
let zen = detail.snapshot()
check(zen.primary?.text(remaining: true) == "75.0%" && zen.secondary?.text(remaining: false) == "10.0%", "统一窗口口径")
check(zen.details.contains { $0.contains("75.0 F") && $0.contains("$7.50") }, "保留 ZenMux 金额和 Flow")
let last = Date(timeIntervalSince1970: 1_799_999_000)
let claude = ClaudeUsage(fiveHour: nil, sevenDay: ClaudeLimit(usedPercent: 21.5, resetsAt: nil), updatedAt: last).snapshot
check(claude.primary == nil && claude.secondary?.text(remaining: true) == "78.5%", "缺失窗口不补满")
check(claude.updatedAt == last, "保留 Claude 同步时间")
var state = PlatformState(snapshot: zen, refreshing: true)
state.apply(.failure(APIError.http(429)), platform: .zenmux)
check(!state.refreshing && state.message != nil && state.snapshot?.updatedAt == zen.updatedAt, "网络异常保留旧数据")
state.apply(.success(claude), platform: .claude)
check(state.message == nil && state.snapshot?.updatedAt == last, "更新后清除错误提示")
state.apply(.failure(APIError.invalidResponse), platform: .claude)
check(state.snapshot == nil, "丢弃失效的 Claude 快照")
let appInfo = try Data(contentsOf: URL(fileURLWithPath: "Resources/Info.plist"))
let metadata = try PropertyListSerialization.propertyList(from: appInfo, format: nil) as? [String: Any]
check(metadata?["CFBundleIdentifier"] as? String == "local.AIQuotaBar", "应用标识独立于各平台")
check(Keychain.service == metadata?["CFBundleIdentifier"] as? String, "钥匙串和应用标识一致")
check(Keychain.zenmux.rawValue != Keychain.openAI.rawValue, "两个平台的密钥使用独立钥匙串条目")
try testClaude()
try testCodex()
try testOpenAICosts()
try testBilling()
testStatusBar()
try testClaudeIntegration()
try MainActor.assumeIsolated { try testMonitor() }
print("通过 \(checks) 项检查")
