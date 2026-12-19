import Foundation

func testBilling() throws {
    let organization = try BillingSettings(project: " ", monthlyBudget: "\n")
    check(organization.projectID == nil && organization.budget == nil, "留空时查询组织费用并使用官方上限")
    let project = try BillingSettings(project: " proj_Test-1_a\n", monthlyBudget: " 100.00 ")
    check(project.projectID == "proj_Test-1_a" && project.budget == 100, "去除项目和预算首尾空白")
    let cents = try BillingSettings(project: "", monthlyBudget: "0.01")
    check(cents.budget == Decimal(1) / 100, "允许一美分的预算")
    for invalid in ["proj_", "sk-test", "proj_bad/id", "proj_a?x=1", "proj_" + String(repeating: "a", count: 129)] {
        let settings = try? BillingSettings(project: invalid, monthlyBudget: "")
        check(settings == nil, "拒绝无效项目 ID")
    }
    for invalid in ["0", "-1", "0.001", "1e2", "1234567890123", "1,000", "12USD"] {
        let settings = try? BillingSettings(project: "", monthlyBudget: invalid)
        check(settings == nil, "拒绝无效月预算")
    }

    let orgRequest = APISpendLimit.request(key: "test-only", settings: organization)
    let projectRequest = APISpendLimit.request(key: "test-only", settings: project)
    check(orgRequest.url?.absoluteString == "https://api.openai.com/v1/organization/spend_limit", "读取组织硬上限")
    check(projectRequest.url?.absoluteString == "https://api.openai.com/v1/organization/projects/proj_Test-1_a/spend_limit", "读取项目硬上限")
    check(projectRequest.httpMethod == "GET" && projectRequest.value(forHTTPHeaderField: "Authorization") == "Bearer test-only", "只读管理认证")
    let fixture = #"{"threshold_amount":2501,"currency":"USD","interval":"month","enforcement":{"status":"inactive"}}"#
    let limit = APISpendLimit.decode(Data(fixture.utf8), status: 200)
    check(limit?.amount == Decimal(2501) / 100 && limit?.enforcing == false, "官方上限由美分转换为美元")
    let blocked = APISpendLimit.decode(Data(fixture.replacingOccurrences(of: "inactive", with: "enforcing").utf8), status: 200)
    check(blocked?.enforcing == true, "识别已触发的官方硬上限")
    for (field, value) in [("2501", "-1"), ("USD", "EUR"), ("month", "week")] {
        let invalid = Data(fixture.replacingOccurrences(of: field, with: value).utf8)
        check(APISpendLimit.decode(invalid, status: 200) == nil, "忽略不支持的上限")
    }
    check(APISpendLimit.decode(Data(fixture.utf8), status: 403) == nil, "忽略无权限的上限响应")
    check(APISpendLimit.decode(Data("{}".utf8), status: 200) == nil, "不完整的上限不能视为零")

    let spending = APISpending(today: 1, month: 20)
    let unknown = OpenAIBilling(spending: spending, settings: organization, limit: nil)
    check(unknown.available == nil && unknown.usedFraction == nil && !unknown.highSpend, "无上限时不推算余额")
    check(unknown.statusRows(remaining: true) == ("今$1.00", "月$20.00"), "未设置预算时退回本月支出")
    let official = OpenAIBilling(spending: spending, settings: organization, limit: limit)
    check(official.budgetName == "官方月度上限" && official.available == Decimal(501) / 100, "按官方上限计算剩余金额")
    check(official.statusRows(remaining: true).1 == "余$5.01" && official.summary.contains("5.01"), "剩余金额在状态栏和摘要一致")
    let local = OpenAIBilling(spending: spending, settings: project, limit: blocked)
    check(local.budgetName == "本地月预算" && local.available == 80 && local.usedFraction == 0.2, "手动预算优先于官方上限")
    check(local.highSpend && local.statusRows(remaining: false).1 == "月$20.00", "官方正在拦截时保留警告和实际支出")

    func bill(_ month: Decimal) -> OpenAIBilling {
        OpenAIBilling(spending: APISpending(today: Decimal(1) / 1000, month: month), settings: project, limit: nil)
    }
    check(!bill(Decimal(8999) / 100).highSpend && bill(90).highSpend, "达到预算的 90% 才警告")
    check(bill(100).available == 0 && bill(100).overage == nil, "恰好用完预算不算超支")
    check(bill(110).available == 0 && bill(110).overage == 10 && bill(110).usedFraction == 1, "超支金额与进度分开表示")
    check(bill(110).usageRatio == 1.1, "进度条封顶后仍显示超出预算的实际比例")
    let lowerCap = OpenAIBilling(spending: spending, settings: project, limit: APISpendLimit(amount: 21, enforcing: false))
    check(lowerCap.highSpend && lowerCap.available == 80, "官方限额低于本地预算时仍提前提醒")
    check(bill(1_000).statusRows(remaining: false) == ("今<$0.01", "月$1.0K"), "不足一美分和千美元的紧凑显示")
    check(bill(1_500_000).statusRows(remaining: false).1 == "月$1.5M", "百万美元的紧凑显示")
    check(OpenAIBilling.usd(Decimal(1) / 1000).hasSuffix("0.001"), "详情保留小额费用精度")
    let zero = OpenAIBilling(spending: spending, settings: organization, limit: APISpendLimit(amount: 0, enforcing: true))
    check(zero.usedFraction == nil && zero.available == 0 && zero.overage == 20, "零上限不计算比例")
}
