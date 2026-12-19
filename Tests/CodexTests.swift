import Foundation

func testCodex() throws {
    let reply = #"""
    {"id":2,"result":{"rateLimits":{"limitId":"other","primary":{"usedPercent":90}},
      "rateLimitsByLimitId":{"codex":{"limitId":"codex","planType":"plus",
        "primary":{"usedPercent":25,"windowDurationMins":300,"resetsAt":1800000000},
        "secondary":{"usedPercent":4,"windowDurationMins":10080,"resetsAt":null}},
        "other":{"primary":{}}}}}
    """#.replacingOccurrences(of: "\n", with: "")
    let snapshot = try CodexProvider.decode(Data(reply.utf8))
    check(snapshot.primary?.title == "5 小时" && snapshot.primary?.usedPercent == 25, "Codex 优先选取 codex 桶")
    check(snapshot.primary?.resetsAt == Date(timeIntervalSince1970: 1_800_000_000), "Codex 以秒为时间单位")
    check(snapshot.secondary?.title == "7 天" && snapshot.secondary?.resetsAt == nil, "Codex 周额度可无重置时间")
    check(snapshot.details.joined().contains("PLUS"), "Codex 订阅套餐")

    let single = try CodexProvider.decode(Data(#"{"result":{"rateLimits":{"primary":{"usedPercent":3,"windowDurationMins":15}}}}"#.utf8))
    check(single.primary?.title == "15 分钟" && single.secondary == nil, "Codex 兼容单窗口及非标准时长")
    let secondary = try CodexProvider.decode(Data(#"{"result":{"rateLimits":{"secondary":{"usedPercent":101}}}}"#.utf8))
    check(secondary.primary == nil && secondary.secondary?.usedPercent == 100, "Codex 缺失主窗口，已用比例有上限")
    for invalid in [#"{"primary":null,"secondary":null}"#, #"{"limitId":"other","primary":{"usedPercent":4}}"#, #"{"primary":{}}"#] {
        do {
            _ = try CodexProvider.decode(Data(#"{"result":{"rateLimits":\#(invalid)}}"#.utf8))
            fatalError("不能把缺失数据或其他模型额度当作 Codex 订阅")
        } catch { check(error.localizedDescription.contains("Codex"), "Codex 错误提示") }
    }

    // 只运行临时模拟程序，测试实际的 stdio 握手，不触碰本机账户。
    let fm = FileManager.default
    let cli = fm.temporaryDirectory.appendingPathComponent("mock-codex-\(UUID().uuidString)")
    defer { try? fm.removeItem(at: cli) }
    func simulate(_ last: String, account: String = #"{"id":1,"result":{"account":{"type":"chatgpt"}}}"#,
                  timeout: TimeInterval = 3, cancelled: () -> Bool = { false }) throws -> UsageSnapshot {
        let script = #"""
        #!/bin/sh
        set -eu
        test "$1" = app-server
        read -r line
        case "$line" in *'"method":"initialize"'*'"title":"AIQuotaBar"'*'"version":"2.1.2"'*) ;; *) exit 1 ;; esac
        echo '{"id":0,"result":{}}'
        read -r line
        case "$line" in *'"method":"initialized"'*) ;; *) exit 1 ;; esac
        read -r line
        case "$line" in *'"method":"account/read"'*'"refreshToken":false'*) ;; *) exit 1 ;; esac
        echo '\#(account)'
        read -r line
        case "$line" in *'"method":"account/rateLimits/read"'*) ;; *) exit 1 ;; esac
        echo '{"method":"account/rateLimits/updated","params":{}}'
        \#(last)
        read -r line
        """#
        try script.write(to: cli, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path)
        return try CodexProvider.query(executable: cli, timeout: timeout, cancelled: cancelled)
    }
    let connected = try simulate("echo '\(reply)'")
    check(connected.secondary?.usedPercent == 4, "Codex stdio 握手及异步通知")
    let legacy = try simulate("echo '\(reply)'", account: #"{"id":1,"error":{"code":-32601}}"#)
    check(legacy.primary?.usedPercent == 25, "Codex 兼容旧版账户接口")
    do {
        _ = try simulate("echo '\(reply)'", account: #"{"id":1,"result":{"account":{"type":"apiKey"},"requiresOpenaiAuth":true}}"#)
        fatalError("API Key 模式不应显示订阅额度")
    } catch {
        check(CodexProvider.isAPIModeError(error), "Codex API 模式可由界面单独识别")
        var state = PlatformState(snapshot: connected, refreshing: true)
        state.apply(.failure(error), platform: .codex)
        check(state.snapshot == nil && !state.refreshing, "切换为 API 模式后不显示旧订阅百分比")
        check(error.localizedDescription.contains("平台设置") && error.localizedDescription.contains("OpenAI API"), "API 费用入口提示")
    }
    do {
        _ = try simulate(#"echo '{"id":2,"error":{"code":-32600,"message":"codex account authentication required (private)"}}'"#,
                         account: #"{"id":1,"result":{"account":null,"requiresOpenaiAuth":true}}"#)
        fatalError("需拒绝未登录响应")
    } catch {
        check(!CodexProvider.isAPIModeError(error), "Codex 未登录与 API Key 模式有区别")
        check(error.localizedDescription.contains("登录") && !error.localizedDescription.contains("private"), "Codex 登录提示不泄露原文")
    }
    do {
        _ = try simulate(":", timeout: 0.15)
        fatalError("无返回时应超时")
    } catch { check(error.localizedDescription.contains("超时"), "Codex 超时") }
    var polls = 0
    do {
        _ = try simulate(":") { polls += 1; return polls > 2 }
        fatalError("Codex 取消后不应返回结果")
    } catch is CancellationError { check(polls > 2, "Codex 轮询过程中可取消") }
}
