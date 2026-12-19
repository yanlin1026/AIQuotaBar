import SwiftUI

extension Platform {
    var color: Color {
        switch self {
        case .zenmux: return .indigo
        case .claude: return Color(red: 0.83, green: 0.43, blue: 0.25)
        case .codex: return .teal
        case .openAI: return .green
        }
    }
}

struct PlatformBadge: View {
    let platform: Platform
    var body: some View {
        Text(platform.badge)
            .font(.system(size: 11, weight: .bold, design: .rounded))
            .foregroundStyle(platform.color)
            .frame(width: 29, height: 26)
            .background(platform.color.opacity(0.12), in: RoundedRectangle(cornerRadius: 7))
            .accessibilityHidden(true)
    }
}

struct Dashboard: View {
    @ObservedObject var monitor: QuotaMonitor
    let settings: () -> Void
    @State private var contentHeight: CGFloat = 150

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text("AIQuotaBar").font(.headline)
                Spacer()
                Picker("显示方式", selection: $monitor.remaining) {
                    Text("剩余").tag(true)
                    Text("已用").tag(false)
                }
                .labelsHidden().pickerStyle(.segmented).frame(width: 108)
                Button { monitor.refreshAll() } label: {
                    Image(systemName: "arrow.clockwise").frame(width: 18)
                }
                .buttonStyle(.plain).help("刷新所有平台")
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            Divider()
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(monitor.active, id: \.self) { platform in
                        if let state = monitor.states[platform] {
                            if platform != monitor.active.first { Divider().padding(.horizontal, 16) }
                            UsageSection(platform: platform, state: state, remaining: monitor.remaining) {
                                monitor.refresh(platform)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity)
                .background(GeometryReader { proxy in
                    Color.clear.onAppear { contentHeight = proxy.size.height }
                        .onChange(of: proxy.size.height) { contentHeight = $0 }
                })
            }
            .frame(height: min(contentHeight, 570, (NSScreen.main?.visibleFrame.height ?? 760) - 140))
            Divider()
            HStack(spacing: 12) {
                Button(action: settings) { Label("平台设置", systemImage: "gearshape") }
                    .buttonStyle(.plain)
                Spacer()
                if monitor.active.count > 1 {
                    Menu {
                        Picker("菜单栏显示", selection: $monitor.pinned) {
                            Text("全部平台").tag(Platform?.none)
                            ForEach(monitor.active, id: \.self) { platform in
                                Text(platform.name).tag(Optional(platform))
                            }
                        }.pickerStyle(.inline)
                    } label: {
                        Label(monitor.pinned?.name ?? "全部平台", systemImage: "menubar.rectangle")
                    }
                    .menuStyle(.borderlessButton).fixedSize().help("选择菜单栏显示的平台")
                }
                Button { NSApp.terminate(nil) } label: { Image(systemName: "power") }
                    .buttonStyle(.plain).help("退出 AIQuotaBar")
            }
            .foregroundStyle(.secondary).padding(.horizontal, 16).padding(.vertical, 12)
        }
        .frame(width: 368).fixedSize(horizontal: false, vertical: true)
    }
}

private struct UsageSection: View {
    let platform: Platform
    let state: PlatformState
    let remaining: Bool
    let refresh: () -> Void
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                PlatformBadge(platform: platform)
                Text(platform.name).fontWeight(.semibold)
                Spacer()
                if state.refreshing {
                    ProgressView().controlSize(.small)
                } else if let time = state.snapshot?.updatedAt {
                    Text(time, format: .dateTime.month().day().hour().minute())
                        .font(.caption).foregroundStyle(.secondary)
                        .help(platform == .claude ? "最近一次状态栏同步" : "上次成功刷新")
                }
                Button(action: refresh) { Image(systemName: "arrow.clockwise") }
                    .disabled(state.refreshing).help(platform == .claude ? "读取最近同步的额度" : "刷新\(platform.name)")
                Link(destination: platform.console) { Image(systemName: "arrow.up.right.square") }
                    .help("打开\(platform.name)控制台")
            }
            .buttonStyle(.plain)
            if let message = state.message {
                Text((state.snapshot == nil ? "" : "当前为上次成功结果。") + message)
                    .font(.callout).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let data = state.snapshot {
                if let billing = data.billing { BillingSection(billing: billing) }
                ForEach(Array(data.windows.enumerated()), id: \.offset) { _, window in
                    HStack(spacing: 9) {
                        Text(window.title).frame(minWidth: 43, alignment: .leading)
                        GeometryReader { bar in
                            let width = bar.size.width * window.percent(remaining: remaining) / 100
                            Capsule().fill(.quaternary)
                                .overlay(alignment: .leading) {
                                    Capsule().fill(window.usedPercent >= 90 ? Color.orange : platform.color)
                                        .frame(width: width)
                                }
                        }
                            .frame(height: 6)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(window.title + (remaining ? "剩余" : "已用"))
                            .accessibilityValue(window.text(remaining: remaining))
                        Text(window.text(remaining: remaining))
                            .font(.system(size: 12, weight: .semibold).monospacedDigit())
                            .foregroundStyle(window.usedPercent >= 90 ? Color.orange : Color.primary)
                            .frame(width: 52, alignment: .trailing)
                        Text(resetText(window.resetsAt))
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            .frame(width: 98, alignment: .trailing)
                    }.font(.callout)
                }
                if data.details.count > 1 {
                    DisclosureGroup("订阅详情", isExpanded: $expanded) {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(data.details.indices, id: \.self) { i in Text(data.details[i]) }
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(.top, 5)
                    }.font(.callout).foregroundStyle(.secondary)
                } else if let detail = data.details.first {
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 13)
    }

    private func resetText(_ date: Date?) -> String {
        guard let date else { return "重置时间未知" }
        let formatter = DateFormatter()
        formatter.dateFormat = Calendar.current.isDateInToday(date) ? "HH:mm" : "M/d HH:mm"
        return formatter.string(from: date) + " 重置"
    }
}

private struct BillingSection: View {
    let billing: OpenAIBilling
    private func amount(_ label: String, _ value: Decimal) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(OpenAIBilling.usd(value))
                .font(.system(size: 15, weight: .semibold).monospacedDigit())
                .lineLimit(1).minimumScaleFactor(0.75)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                amount("今日费用", billing.spending.today)
                amount("本月费用", billing.spending.month)
                if let extra = billing.overage {
                    amount("超出预算", extra).foregroundStyle(.orange)
                } else if let available = billing.available {
                    amount("预算剩余", available)
                }
            }
            if let budget = billing.budget {
                HStack {
                    Text("\(billing.budgetName)  \(OpenAIBilling.usd(budget))")
                    Spacer()
                    if let ratio = billing.usageRatio {
                        Text(String(format: "已用 %.1f%%", ratio * 100)).monospacedDigit()
                    }
                }
                .font(.callout)
                if let fraction = billing.usedFraction {
                    GeometryReader { bar in
                        Capsule().fill(.quaternary).overlay(alignment: .leading) {
                            Capsule().fill(billing.highSpend ? Color.orange : Color.green)
                                .frame(width: bar.size.width * fraction)
                        }
                    }.frame(height: 6)
                }
            }
            if let limit = billing.limit {
                if limit.enforcing {
                    Text("已触发官方支出上限，API 请求受限。").font(.callout).foregroundStyle(.orange)
                } else if billing.settings.budget != nil {
                    Text("官方月度上限  \(OpenAIBilling.usd(limit.amount))").font(.caption).foregroundStyle(.secondary)
                }
            } else {
                Text(billing.settings.budget == nil ? "未获取到官方月度上限，可在平台设置中填写本地预算。" : "未获取到官方月度上限，当前显示本地预算。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text((billing.settings.projectID ?? "整个组织") + " · UTC 自然月")
                .lineLimit(1).truncationMode(.middle).font(.caption).foregroundStyle(.secondary)
        }
    }
}
