import Foundation
import Combine

struct PlatformState {
    var snapshot: UsageSnapshot?
    var message: String?
    var refreshing = false

    mutating func apply(_ result: Result<UsageSnapshot, Error>, platform: Platform) {
        refreshing = false
        switch result {
        case .success(let data):
            snapshot = data
            message = nil
        case .failure(let error):
            // Claude 状态栏没有有效窗口时，不能继续显示已经重置的旧百分比。
            if platform == .claude || (platform == .codex && CodexProvider.isAPIModeError(error)) {
                snapshot = nil
            }
            message = error.localizedDescription
        }
    }
}

@MainActor
final class QuotaMonitor: ObservableObject {
    @Published private(set) var states = [Platform: PlatformState]()
    @Published var compact: Bool { didSet { defaults.set(compact, forKey: "compactMenuBar") } }
    @Published var remaining: Bool { didSet { defaults.set(remaining, forKey: "remaining") } }
    @Published var interval: Int {
        didSet {
            defaults.set(interval, forKey: "refreshInterval")
            restartTimer()
        }
    }
    @Published var pinned: Platform? { didSet { defaults.set(pinned?.rawValue, forKey: "pinnedPlatform") } }

    private let defaults: UserDefaults
    private let claude: ClaudeIntegration
    private let fetchCodex: () async throws -> UsageSnapshot
    private var directoryWatcher: DispatchSourceFileSystemObject?
    private var claudeExpiry: Timer?
    private var timer: Timer?
    private var tasks = [Platform: Task<Void, Never>]()
    private var zenmuxKey: String?
    private var adminKey: String?
    var billingProject: String { defaults.string(forKey: "billingProject") ?? "" }
    var monthlyBudget: String { defaults.string(forKey: "monthlyBudget") ?? "" }
    private let session = URLSession(configuration: .ephemeral)

    init(defaults: UserDefaults = .standard, claude: ClaudeIntegration = ClaudeIntegration(),
         fetchCodex: @escaping () async throws -> UsageSnapshot = CodexProvider.fetch) {
        self.defaults = defaults
        self.claude = claude
        self.fetchCodex = fetchCodex
        defaults.register(defaults: ["remaining": true, "refreshInterval": 300, "compactMenuBar": true])
        remaining = defaults.bool(forKey: "remaining")
        compact = defaults.bool(forKey: "compactMenuBar")
        interval = defaults.integer(forKey: "refreshInterval")
        pinned = defaults.string(forKey: "pinnedPlatform").flatMap(Platform.init(rawValue:))
    }

    var active: [Platform] { Platform.allCases.filter { states[$0] != nil } }
    var displayed: [Platform] {
        if let pinned, states[pinned] != nil { return [pinned] }
        return active
    }

    func start() {
        do {
            zenmuxKey = try Keychain.zenmux.read()
            if zenmuxKey != nil { states[.zenmux] = PlatformState() }
        } catch {
            states[.zenmux] = PlatformState(message: error.localizedDescription)
        }
        if defaults.bool(forKey: "codexEnabled") { states[.codex] = PlatformState() }
        if defaults.bool(forKey: "billingEnabled") { states[.openAI] = PlatformState() }
        if defaults.bool(forKey: "claudeEnabled") {
            states[.claude] = PlatformState()
            watchClaude()
        }
        if let platform = pinned, states[platform] == nil { pinned = nil }
        restartTimer()
        for platform in active where platform != .zenmux || zenmuxKey != nil { refresh(platform) }
    }

    func stop() {
        timer?.invalidate()
        claudeExpiry?.invalidate()
        directoryWatcher?.cancel()
        tasks.values.forEach { $0.cancel() }
        session.invalidateAndCancel()
    }

    func connectZenMux(_ input: String) throws {
        let key = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, !key.contains(where: { $0.isWhitespace || $0.isNewline }) else {
            throw NSError(domain: "AIQuotaBar", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "请输入管理密钥，密钥中不能包含空格或换行。"
            ])
        }
        try Keychain.zenmux.save(key)
        zenmuxKey = key
        enable(.zenmux)
    }

    func connectCodex() {
        defaults.set(true, forKey: "codexEnabled")
        enable(.codex)
    }

    func connectBilling(key: String, project: String, monthlyBudget: String) throws {
        let settings = try BillingSettings(project: project, monthlyBudget: monthlyBudget)
        let clean = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if !clean.isEmpty {
            guard !clean.contains(where: { $0.isWhitespace || $0.isNewline }) else { throw BillingSettings.Issue.key }
            try Keychain.openAI.save(clean)
            adminKey = clean
        } else if states[.openAI] == nil {
            throw BillingSettings.Issue.key
        }
        defaults.set(settings.projectID, forKey: "billingProject")
        defaults.set(settings.budget.map { NSDecimalNumber(decimal: $0).stringValue }, forKey: "monthlyBudget")
        defaults.set(true, forKey: "billingEnabled")
        enable(.openAI)
    }

    func connectClaude(source: URL? = Bundle.main.url(forAuxiliaryExecutable: "claude-status")) throws {
        try claude.install(source: source)
        defaults.set(true, forKey: "claudeEnabled")
        watchClaude()
        enable(.claude)
    }

    private func enable(_ platform: Platform) {
        tasks.removeValue(forKey: platform)?.cancel()
        states[platform] = PlatformState()
        refresh(platform)
    }

    func disconnect(_ platform: Platform) throws {
        switch platform {
        case .zenmux:
            try Keychain.zenmux.delete()
            zenmuxKey = nil
        case .openAI:
            try Keychain.openAI.delete()
            adminKey = nil
            for key in ["billingEnabled", "billingProject", "monthlyBudget"] { defaults.removeObject(forKey: key) }
        case .codex:
            defaults.set(false, forKey: "codexEnabled")
        case .claude:
            try claude.uninstall()
            claudeExpiry?.invalidate()
            directoryWatcher?.cancel()
            directoryWatcher = nil
            defaults.set(false, forKey: "claudeEnabled")
        }
        tasks.removeValue(forKey: platform)?.cancel()
        states.removeValue(forKey: platform)
        if pinned == platform { pinned = nil }
    }

    private func restartTimer() {
        timer?.invalidate()
        let scheduled = Timer(timeInterval: TimeInterval(max(60, interval)), repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshAll() }
        }
        scheduled.tolerance = 5
        RunLoop.main.add(scheduled, forMode: .common)
        timer = scheduled
    }

    // 辅助工具原子替换文件，监视目录才能连续接收后续更新。
    private func watchClaude() {
        directoryWatcher?.cancel()
        let fd = open(claude.directory.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .main)
        source.setEventHandler { [weak self] in self?.refresh(.claude) }
        source.setCancelHandler { close(fd) }
        directoryWatcher = source
        source.resume()
    }

    func refreshAll() { active.forEach { refresh($0) } }

    func refresh(_ platform: Platform) {
        guard states[platform] != nil, tasks[platform] == nil else { return }
        if platform == .claude {
            states[platform]?.apply(Result { try ClaudeUsage.read(from: claude.cache).snapshot }, platform: platform)
            claudeExpiry?.invalidate()
            if let reset = states[platform]?.snapshot?.windows.compactMap(\.resetsAt).min() {
                let expiry = Timer(fire: reset, interval: 0, repeats: false) { [weak self] _ in
                    Task { @MainActor in self?.refresh(.claude) }
                }
                RunLoop.main.add(expiry, forMode: .common)
                claudeExpiry = expiry
            }
            return
        }
        states[platform]?.refreshing = true
        tasks[platform] = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            let result: Result<UsageSnapshot, Error>
            do {
                let data: UsageSnapshot
                switch platform {
                case .openAI: data = try await self.fetchBilling()
                case .codex: data = try await self.fetchCodex()
                case .zenmux: data = try await self.fetchZenMux()
                case .claude: return // 本地状态栏快照已同步读取
                }
                result = .success(data)
            } catch {
                result = .failure(error)
            }
            guard !Task.isCancelled else { return }
            self.tasks[platform] = nil
            self.states[platform]?.apply(result, platform: platform)
        }
    }

    private func fetchZenMux() async throws -> UsageSnapshot {
        if zenmuxKey == nil { zenmuxKey = try Keychain.zenmux.read() }
        guard let key = zenmuxKey else { throw APIError.http(401) }
        let (data, response) = try await session.data(for: SubscriptionAPI.request(key: key))
        guard let http = response as? HTTPURLResponse else { throw APIError.invalidResponse }
        return try SubscriptionAPI.decode(data, status: http.statusCode).snapshot()
    }

    private func fetchBilling() async throws -> UsageSnapshot {
        if adminKey == nil { adminKey = try Keychain.openAI.read() }
        guard let key = adminKey else { throw BillingSettings.Issue.key }
        let settings = try BillingSettings(project: billingProject, monthlyBudget: monthlyBudget)
        return try await OpenAIBilling.fetch(key: key, settings: settings)
    }
}
