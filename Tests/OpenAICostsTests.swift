import Foundation

func testOpenAICosts() throws {
    let now = Date(timeIntervalSince1970: 1_709_168_400) // 2024-02-29 01:00 UTC
    let key = "test-admin-key"
    var query = OpenAICosts.Query(projectID: "proj_demo", now: now)
    let request = try query.request(key: key)
    func parameters(_ request: URLRequest) -> [String: String] {
        let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!
        return Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
    }
    let params = parameters(request)
    check(request.httpMethod == "GET" && OpenAICosts.allows(request.url!) &&
          request.url?.path == "/v1/organization/costs", "使用 OpenAI 官方费用接口")
    check(request.value(forHTTPHeaderField: "Authorization") == "Bearer \(key)" &&
          !request.url!.absoluteString.contains(key), "OpenAI 管理密钥仅用于认证头")
    check(params["start_time"] == "1706745600" && params["end_time"] == "1709168400" &&
          params["bucket_width"] == "1d" && params["limit"] == "31", "UTC 闰月月初至查询时间")
    check(params["project_ids"] == "proj_demo" && params["group_by"] == "project_id", "按项目筛选并分组")
    for address in ["http://api.openai.com", "https://api.openai.com.example.org",
                    "https://api.openai.com:8443", "https://name@api.openai.com"] {
        check(!OpenAICosts.allows(URL(string: address)!), "拒绝非官方 API 来源")
    }

    let first = #"""
    {"data":[{"start_time":1706745600,"results":[
      {"project_id":"proj_demo","amount":{"value":0.1,"currency":"usd"},"list_amount":{"value":10,"currency":"usd"}}
    ]}],"has_more":true,"next_page":"a+b/c==&x=2"}
    """#
    try query.receive(Data(first.utf8), status: 200)
    let second = try query.request(key: key)
    var nextParams = parameters(second)
    check(query.hasMore && nextParams.removeValue(forKey: "page") == "a+b/c==&x=2" &&
          nextParams == params && second.url!.absoluteString.contains("%2B"), "翻页保留筛选条件及原始游标")
    let last = #"""
    {"data":[{"start_time":1709164800,"results":[
      {"project_id":"proj_demo","amount":{"value":0.2,"currency":"USD"}},
      {"project_id":"proj_demo","amount":{"value":-0.000001,"currency":"usd"}}
    ]}],"has_more":false,"next_page":null}
    """#
    try query.receive(Data(last.utf8), status: 200)
    check(!query.hasMore && query.spending == APISpending(today: Decimal(199999)/1000000, month: Decimal(299999)/1000000),
          "跨页按实际金额汇总，保留负调整和小额精度")

    var org = OpenAICosts.Query(projectID: nil, now: now)
    let orgParams = parameters(try org.request(key: key))
    check(orgParams["project_ids"] == nil && orgParams["group_by"] == nil, "组织费用不按项目筛选")
    try org.receive(Data(#"{"data":[],"has_more":false}"#.utf8), status: 200)
    check(org.spending == APISpending(today: 0, month: 0), "空费用页")
    let boundary = OpenAICosts.Query(projectID: nil, now: Date(timeIntervalSince1970: 1_709_251_200))
    check(!boundary.hasMore, "UTC 月初不发起空区间查询")

    func reject(_ json: String, _ hint: String, status: Int = 200, twice: Bool = false) {
        var test = OpenAICosts.Query(projectID: "proj_demo", now: now)
        do {
            try test.receive(Data(json.utf8), status: status)
            if twice { try test.receive(Data(json.utf8), status: status) }
            fatalError("应拒绝无效的 OpenAI 费用响应")
        } catch {
            check(error.localizedDescription.contains(hint) && !error.localizedDescription.contains(key),
                  "OpenAI 错误分类且不回显密钥")
        }
    }
    reject(first, "格式", twice: true)
    reject(#"{"has_more":true,"data":[]}"#, "格式")
    reject(last.replacingOccurrences(of: "proj_demo", with: "proj_other"), "项目")
    reject(last.replacingOccurrences(of: "USD", with: "EUR"), "美元")
    reject(key, "格式")
    for code in [401, 403] { reject(key, "Admin API Key", status: code) }
    reject(key, "频繁", status: 429)
    reject(key, "HTTP 500", status: 500)
}
