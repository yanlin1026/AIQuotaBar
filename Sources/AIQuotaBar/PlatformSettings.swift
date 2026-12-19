import SwiftUI

struct PlatformSettings: View {
    @ObservedObject var monitor: QuotaMonitor
    @State private var key = ""
    @State private var adminKey = ""
    @State private var project = ""
    @State private var budget = ""
    @State private var panelsHeight: CGFloat = 480
    @State private var error: String?
    @State private var removing: Platform?
    @State private var installing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                Text("额度与费用").font(.title2.weight(.semibold))
                Spacer()
                Text("已接入 \(monitor.active.count) / \(Platform.allCases.count)")
                    .foregroundStyle(.secondary)
            }
            ScrollView {
                VStack(spacing: 12) {
                    ForEach(Platform.allCases, id: \.self) { platform in
                        panel(platform)
                    }
                }
                .background(GeometryReader { proxy in
                    Color.clear.onAppear { panelsHeight = proxy.size.height }
                        .onChange(of: proxy.size.height) { panelsHeight = $0 }
                })
            }
            .frame(height: min(panelsHeight, (NSScreen.main?.visibleFrame.height ?? 750) - 175))
            HStack {
                Picker("自动刷新", selection: $monitor.interval) {
                    ForEach([60, 300, 900, 1800], id: \.self) { seconds in
                        Text("每 \(seconds / 60) 分钟").tag(seconds)
                    }
                }.fixedSize()
                Toggle("紧凑菜单栏", isOn: $monitor.compact)
                    .help("缩小平台标记和间距，隐藏多余小数零及金额旁的 API 标记")
                Spacer()
                Button("退出应用") { NSApp.terminate(nil) }
                Button("完成") { NSApp.keyWindow?.close() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22).frame(width: 534)
        .textFieldStyle(.roundedBorder)
        .onAppear {
            project = monitor.billingProject
            budget = monitor.monthlyBudget
        }
        .alert("接入 Claude Code 状态栏？", isPresented: $installing) {
            Button("取消", role: .cancel) {}
            Button("接入") { perform { try monitor.connectClaude() } }
        } message: {
            Text("将更新 ~/.claude/settings.json 中的 statusLine，并在本机安装额度采集工具。现有命令会继续运行，只缓存额度和时间。断开时会移除本工具并还原原命令。")
        }
        .alert("断开\(removing?.name ?? "")？", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), presenting: removing) { platform in
            Button("取消", role: .cancel) {}
            Button("断开", role: .destructive) {
                perform {
                    try monitor.disconnect(platform)
                    if platform == .zenmux { key = "" }
                    if platform == .openAI { adminKey = ""; project = ""; budget = "" }
                }
            }
        } message: { platform in
            switch platform {
            case .zenmux: Text("将从 macOS 钥匙串删除已保存的管理密钥。")
            case .claude: Text("将移除本工具添加的状态栏命令和本地额度缓存，保留原有的 Claude Code 配置。")
            case .codex: Text("停止查询 Codex 额度，CLI 会保持登录。")
            case .openAI: Text("删除钥匙串中的 Admin API Key 和本地预算设置。OpenAI 平台上的密钥和支出上限不会更改。")
            }
        }
        .alert("操作未完成", isPresented: Binding(
            get: { error != nil }, set: { if !$0 { error = nil } }
        )) { Button("好", role: .cancel) {} } message: { Text(error ?? "") }
    }

    private func panel(_ platform: Platform) -> some View {
        let state = monitor.states[platform]
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 9) {
                PlatformBadge(platform: platform)
                Text(platform.name).font(.headline)
                if state?.refreshing == true {
                    ProgressView().controlSize(.small)
                } else if state?.snapshot != nil && state?.message == nil {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                }
                Spacer()
                Link("控制台 ↗", destination: platform.console).font(.callout)
                if state != nil {
                    Button("断开…") { removing = platform }
                } else if platform == .codex {
                    Button("连接 Codex") { monitor.connectCodex() }
                } else if platform == .claude {
                    Button("接入状态栏…") { installing = true }
                }
            }
            switch platform {
            case .zenmux:
                Text("使用 Management API Key 查询订阅。密钥仅保存于 macOS 钥匙串。")
                    .font(.callout).foregroundStyle(.secondary)
                HStack {
                    SecureField(state == nil ? "输入管理密钥" : "输入新密钥以替换原密钥", text: $key)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { if !key.isEmpty { saveKey() } }
                    Button(state == nil ? "保存并连接" : "更新密钥", action: saveKey)
                        .disabled(key.isEmpty)
                }
            case .claude:
                Text("用 claude.ai 订阅登录。终端收到回复后，Claude Code 状态栏会同步额度。")
                    .font(.callout).foregroundStyle(.secondary)
            case .codex:
                Text("通过 Codex CLI 查询 ChatGPT 订阅。按量付费请连接下方的 OpenAI API。")
                    .font(.callout).foregroundStyle(.secondary)
            case .openAI:
                Text("按 UTC 统计组织费用。只看 Codex 时，请填专用项目 ID。密钥保存在钥匙串。")
                    .font(.callout).foregroundStyle(.secondary)
                HStack {
                    SecureField(state == nil ? "组织 Admin API Key" : "留空保留现有 Admin API Key", text: $adminKey)
                    Link("管理密钥 ↗", destination: URL(string: "https://platform.openai.com/settings/organization/admin-keys")!)
                        .font(.callout)
                }
                HStack {
                    TextField("项目 ID（可选）", text: $project)
                        .help("填入 proj_ 开头的项目 ID，留空统计整个组织")
                    TextField("月预算 USD（可选）", text: $budget)
                        .help("只在本地计算预算，不修改官方上限")
                    Button(state == nil ? "保存并连接" : "更新设置") {
                        perform {
                            try monitor.connectBilling(key: adminKey, project: project, monthlyBudget: budget)
                            adminKey = ""
                            project = monitor.billingProject
                            budget = monitor.monthlyBudget
                        }
                    }
                    .disabled(state == nil && adminKey.isEmpty)
                }
                Text("预算留空时读取官方月度上限。填写后仅在本地比较，不改变平台限额。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let message = state?.message {
                HStack {
                    Text(message).font(.callout).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    if platform == .claude {
                        Button("重新接入…") { installing = true }
                    } else {
                        Button("重试") { monitor.refresh(platform) }.disabled(state?.refreshing == true)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(14)
        .background(.background, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.quaternary))
    }

    private func saveKey() {
        perform {
            try monitor.connectZenMux(key)
            key = ""
        }
    }

    private func perform(_ action: () throws -> Void) {
        do { try action() } catch { self.error = error.localizedDescription }
    }
}
