import Foundation

struct APISpending: Equatable {
    let today: Decimal
    let month: Decimal
}

enum OpenAICosts {
    private enum Issue: LocalizedError {
        case http(Int), invalid, project, currency, transport, address

        var errorDescription: String? {
            switch self {
            case .http(401), .http(403): return "请检查组织 Admin API Key 及费用读取权限。"
            case .http(429): return "OpenAI API 请求过于频繁，请稍后刷新。"
            case .http(let code): return "OpenAI API 费用查询失败（HTTP \(code)）。"
            case .invalid: return "OpenAI API 费用数据格式异常，无法汇总。"
            case .project: return "无法核实 OpenAI API 费用所属的项目，请检查项目 ID。"
            case .currency: return "OpenAI API 返回了非美元费用，无法汇总。"
            case .transport: return "无法连接 OpenAI API，请检查网络后重试。"
            case .address: return "已阻止非官方地址或重定向请求。"
            }
        }
    }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        return URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
    }()

    static func allows(_ url: URL) -> Bool {
        url.scheme == "https" && url.host == "api.openai.com" && (url.port ?? 443) == 443 &&
            url.user == nil && url.password == nil
    }

    static func load(_ request: URLRequest) async throws -> (Data, Int) {
        guard let url = request.url, allows(url) else { throw Issue.address }
        let result: (Data, URLResponse)
        do { result = try await session.data(for: request) }
        catch {
            try Task.checkCancellation()
            throw Issue.transport
        }
        guard let response = result.1 as? HTTPURLResponse else { throw Issue.invalid }
        guard !(300..<400).contains(response.statusCode) else { throw Issue.address }
        return (result.0, response.statusCode)
    }

    private struct Page: Decodable {
        struct Amount: Decodable { let currency: String; let value: Decimal }
        struct Line: Decodable { let amount: Amount; let project_id: String? }
        struct Bucket: Decodable { let start_time: Int; let results: [Line] }
        let data: [Bucket]
        let has_more: Bool
        let next_page: String?
    }

    // 首次请求和后续分页共用同一 UTC 时间范围，避免跨天后重复或遗漏费用。
    struct Query {
        private let projectID: String?
        private let start, today, end: Int
        private var cursor: String?
        private var cursors = Set<String>()
        private var days = Set<Int>()
        private(set) var hasMore: Bool
        private(set) var spending = APISpending(today: 0, month: 0)

        init(projectID: String?, now: Date) {
            self.projectID = projectID
            var utc = Calendar(identifier: .gregorian)
            utc.timeZone = TimeZone(secondsFromGMT: 0)!
            start = Int(utc.dateInterval(of: .month, for: now)!.start.timeIntervalSince1970)
            today = Int(utc.startOfDay(for: now).timeIntervalSince1970)
            end = Int(now.timeIntervalSince1970)
            hasMore = start < end
        }

        func request(key: String) throws -> URLRequest {
            guard !key.isEmpty, key.utf8.allSatisfy({ (33...126).contains($0) }) else { throw Issue.http(401) }
            var url = URLComponents(string: "https://api.openai.com/v1/organization/costs")!
            var items = [
                URLQueryItem(name: "start_time", value: String(start)),
                URLQueryItem(name: "end_time", value: String(end)),
                URLQueryItem(name: "bucket_width", value: "1d"),
                URLQueryItem(name: "limit", value: "31")
            ]
            if let projectID {
                guard projectID.hasPrefix("proj_"), !projectID.contains(key) else { throw Issue.project }
                items.append(URLQueryItem(name: "project_ids", value: projectID))
                items.append(URLQueryItem(name: "group_by", value: "project_id"))
            }
            if let cursor {
                guard !cursor.contains(key) else { throw Issue.invalid }
                items.append(URLQueryItem(name: "page", value: cursor))
            }
            url.queryItems = items
            url.percentEncodedQuery = url.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
            guard let address = url.url else { throw Issue.address }
            var request = URLRequest(url: address, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
            request.httpMethod = "GET"
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            return request
        }

        mutating func receive(_ data: Data, status: Int) throws {
            guard status == 200 else { throw Issue.http(status) }
            guard let page = try? JSONDecoder().decode(Page.self, from: data) else { throw Issue.invalid }
            if page.has_more {
                guard let next = page.next_page, !next.isEmpty,
                      cursors.count < 30, cursors.insert(next).inserted else { throw Issue.invalid }
                cursor = next
            }
            var daily = spending.today, monthly = spending.month
            for bucket in page.data where (start..<end).contains(bucket.start_time) {
                guard days.insert(bucket.start_time).inserted else { throw Issue.invalid }
                for line in bucket.results {
                    if let projectID, line.project_id != projectID { throw Issue.project }
                    guard line.amount.currency.lowercased() == "usd" else { throw Issue.currency }
                    monthly += line.amount.value
                    if bucket.start_time >= today { daily += line.amount.value }
                }
            }
            spending = APISpending(today: daily, month: monthly)
            hasMore = page.has_more
        }
    }

    static func fetch(key: String, projectID: String?, now: Date = Date()) async throws -> APISpending {
        var query = Query(projectID: projectID, now: now)
        while query.hasMore {
            try Task.checkCancellation()
            let (data, status) = try await load(query.request(key: key))
            try query.receive(data, status: status)
        }
        return query.spending
    }
}
