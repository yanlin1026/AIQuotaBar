import Foundation
import Darwin

/// 仅通过官方 CLI 读取当前登录的 ChatGPT 订阅，不读取登录令牌或对话文件。
enum CodexProvider {
    private enum Failure: String, LocalizedError {
        case missing = "未找到 Codex CLI，请安装 Codex CLI 或桌面应用。"
        case unavailable = "Codex CLI 未能响应，请检查安装或更新 CLI。"
        case timeout = "查询 Codex 额度超时，请稍后重试。"
        case login = "请运行 codex login，使用 ChatGPT 账户登录。"
        case apiMode = "Codex 当前使用 API Key，请在「平台设置」添加「OpenAI API」查询费用。"
        case request = "Codex 额度查询失败，请检查网络和 ChatGPT 登录状态。"
        case empty = "未返回 Codex 订阅额度，请检查当前登录方式及模型提供商。"
        case invalid = "无法解析 Codex 额度，请检查 CLI 版本。"
        var errorDescription: String? { rawValue }
    }

    static func isAPIModeError(_ error: Error) -> Bool {
        (error as? Failure) == .apiMode
    }

    static func executableURL() -> URL? {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path
        let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
        // Finder 启动时一般不包含 Homebrew、npm 及桌面应用内置的 CLI。
        var dirs = path.split(separator: ":").map(String.init).filter { $0.hasPrefix("/") }
        dirs += ["/opt/homebrew/bin", "/usr/local/bin", "\(home)/.local/bin",
                 "\(home)/.npm-global/bin", "\(home)/.volta/bin", "\(home)/.bun/bin"]
        for root in ["/Applications", "\(home)/Applications"] {
            dirs += ["\(root)/Codex.app/Contents/Resources",
                     "\(root)/ChatGPT.app/Contents/Resources/codex-cli/bin"]
        }
        let nvm = "\(home)/.nvm/versions/node"
        if let versions = try? fm.contentsOfDirectory(atPath: nvm) {
            dirs += versions.sorted { $0.localizedStandardCompare($1) == .orderedDescending }
                .map { "\(nvm)/\($0)/bin" }
        }
        return dirs.lazy.map { URL(fileURLWithPath: $0).appendingPathComponent("codex") }
            .first { fm.isExecutableFile(atPath: $0.path) && !$0.hasDirectoryPath }
    }

    static func fetch() async throws -> UsageSnapshot {
        let progress = Progress(totalUnitCount: 1)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .utility).async {
                    continuation.resume(with: Result {
                        guard let url = executableURL() else { throw Failure.missing }
                        return try query(executable: url, cancelled: { progress.isCancelled })
                    })
                }
            }
        } onCancel: { progress.cancel() }
    }

    static func query(executable: URL, timeout: TimeInterval = 20,
                      cancelled: () -> Bool = { false }) throws -> UsageSnapshot {
        if cancelled() { throw CancellationError() }
        let process = Process()
        let input = Pipe(), output = Pipe()
        process.executableURL = executable
        process.arguments = ["app-server"]
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        var env = ProcessInfo.processInfo.environment
        // npm 的入口脚本通过 /usr/bin/env 查找 node。
        env["PATH"] = executable.deletingLastPathComponent().path + ":/opt/homebrew/bin:/usr/local/bin:" +
            (env["PATH"] ?? "/usr/bin:/bin")
        process.environment = env
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let writer = input.fileHandleForWriting, reader = output.fileHandleForReading
        // 对端可能在初始化期间退出，避免写入已关闭的管道引发 SIGPIPE。
        _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
        do { try process.run() } catch { throw Failure.unavailable }
        defer {
            try? writer.close()
            try? reader.close()
            if process.isRunning {
                process.terminate()
                DispatchQueue.global().asyncAfter(deadline: .now() + 1) {
                    if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                }
            }
        }
        func send(_ line: String) throws {
            do { try writer.write(contentsOf: Data((line + "\n").utf8)) }
            catch { throw Failure.unavailable }
        }

        try send(#"{"method":"initialize","id":0,"params":{"clientInfo":{"name":"ai_quota_bar","title":"AIQuotaBar","version":"2.1.2"}}}"#)
        var expectedID = 0
        var buffer = Data()
        var bytes = [UInt8](repeating: 0, count: 8192)
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        var fd = pollfd(fd: reader.fileDescriptor, events: Int16(POLLIN), revents: 0)
        while ProcessInfo.processInfo.systemUptime < deadline {
            if cancelled() { throw CancellationError() }
            // app-server 返回结果后仍会等待后续指令，不能一直读到 EOF。
            let ready = poll(&fd, 1, 100)
            if ready == 0 || (ready < 0 && errno == EINTR) { continue }
            guard ready > 0 else { throw Failure.unavailable }
            // Darwin 上 FileHandle.read(upToCount:) 可能等待缓冲区填满，直接做单次 read。
            let count = Darwin.read(fd.fd, &bytes, bytes.count)
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { throw Failure.unavailable }
            buffer.append(contentsOf: bytes.prefix(count))
            guard buffer.count <= 2_097_152 else { throw Failure.invalid }
            while let end = buffer.firstIndex(of: 10) {
                let line = buffer[..<end]
                buffer.removeSubrange(...end)
                // 跳过无关的异步通知及服务端请求。
                guard let message = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                      message["method"] == nil, message["id"] as? Int == expectedID else { continue }
                if expectedID == 1 {
                    // 只看登录类型。旧版不支持 account/read 时仍尝试原有订阅查询。
                    let result = message["result"] as? [String: Any]
                    let account = result?["account"] as? [String: Any]
                    if (account?["type"] as? String)?.lowercased() == "apikey" { throw Failure.apiMode }
                    try send(#"{"method":"account/rateLimits/read","id":2}"#)
                    expectedID = 2
                    continue
                }
                if let error = message["error"] as? [String: Any] {
                    let text = error["message"] as? String ?? ""
                    if text.localizedCaseInsensitiveContains("authentication required") { throw Failure.login }
                    if error["code"] as? Int == -32601 || expectedID == 0 { throw Failure.unavailable }
                    throw Failure.request
                }
                guard message["result"] is [String: Any] else { throw Failure.invalid }
                if expectedID == 2 { return try decode(line) }
                try send(#"{"method":"initialized","params":{}}"#)
                try send(#"{"method":"account/read","id":1,"params":{"refreshToken":false}}"#)
                expectedID = 1
            }
        }
        throw Failure.timeout
    }

    private struct Reply: Decodable {
        struct Payload: Decodable {
            struct Buckets: Decodable { let codex: Limits? }
            let rateLimits: Limits?
            let rateLimitsByLimitId: Buckets?
        }
        let result: Payload
    }

    private struct Limits: Decodable {
        let limitId: String?
        let planType: String?
        let primary: Window?
        let secondary: Window?
    }

    private struct Window: Decodable {
        let usedPercent: Double
        let windowDurationMins: Int?
        let resetsAt: TimeInterval?

        func usage(_ fallback: String) -> UsageWindow {
            let title: String
            if let minutes = windowDurationMins, minutes > 0 {
                if minutes % 1440 == 0 { title = "\(minutes / 1440) 天" }
                else if minutes % 60 == 0 { title = "\(minutes / 60) 小时" }
                else { title = "\(minutes) 分钟" }
            } else { title = fallback }
            return UsageWindow(title: title, usedPercent: min(100, max(0, usedPercent)),
                               resetsAt: resetsAt.map(Date.init(timeIntervalSince1970:)))
        }
    }

    static func decode(_ data: Data) throws -> UsageSnapshot {
        guard let payload = try? JSONDecoder().decode(Reply.self, from: data).result else {
            throw Failure.invalid
        }
        guard let bucket = payload.rateLimitsByLimitId?.codex ?? payload.rateLimits,
              bucket.limitId == nil || bucket.limitId == "codex",
              bucket.primary != nil || bucket.secondary != nil else { throw Failure.empty }
        let details = bucket.planType.map { ["ChatGPT · \($0.uppercased())"] } ?? []
        return UsageSnapshot(primary: bucket.primary?.usage("主窗口"), secondary: bucket.secondary?.usage("次窗口"),
                             details: details, updatedAt: Date())
    }
}
