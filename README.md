# AIQuotaBar

在 macOS 菜单栏同时查看 ZenMux、Claude Code 和 Codex 的订阅额度，以及 OpenAI API 的今日费用和月度预算。用 Swift、AppKit 和 SwiftUI 构建，无第三方库依赖。

<img src="docs/preview.png" width="412" alt="AIQuotaBar 菜单栏和详情面板，使用模拟数据">

## 快速开始

需要 macOS 13 或更新版本，以及带有 Swift 编译器的 Xcode Command Line Tools。可使用 `xcode-select --install` 安装命令行工具。

```bash
git clone https://github.com/yanlin1026/AIQuotaBar.git
cd AIQuotaBar
bash scripts/build.sh
open build/AIQuotaBar.app
```

首次启动会打开「平台设置」。只需连接想要监控的平台。点击菜单栏数字可查看详情、切换显示方式或修改设置。

| 菜单栏 | 平台 | 接入步骤 | 更新方式 |
| --- | --- | --- | --- |
| ZM | ZenMux | 在 [ZenMux 控制台](https://zenmux.ai/platform/management) 创建 Management API Key，粘贴后点「保存并连接」 | 请求订阅详情接口 |
| CC | Claude Code | 使用 claude.ai 订阅登录终端版 Claude Code，点「接入状态栏…」并确认，进入可信任的项目使用 Claude Code | 收到回复后，通过状态栏同步最新额度 |
| CX | Codex | 在终端运行 `codex login` 并使用 ChatGPT 登录，点「连接 Codex」 | 调用本机 Codex CLI 查询当前订阅 |
| API | OpenAI API | 在「OpenAI API」填写组织 Admin API Key，可选填专用项目 ID 和本地月预算 | 查询官方费用和月度上限 |

### 查看额度

- 菜单栏默认并排显示所有已接入平台。点击后，在底部「全部平台」菜单中可以固定一个平台。其他平台继续更新。
- 默认启用「紧凑菜单栏」，保留两行数据，去掉多余的小数零。费用以「今」「月」或「余」和美元符号标识。可在「平台设置」取消勾选，恢复完整显示。
- 订阅的上、下两行分别为主、次额度窗口，通常是 5 小时和 7 天。具体时长和重置时间见详情。缺失的窗口显示为「—」。API 的两行显示美元金额。
- 默认显示剩余百分比，点击「已用」可以统一切换。橙色表示该窗口已用至少 90%。「!」表示查询失败或等待同步。
- 默认每 5 分钟刷新，可在设置中选择 1、5、15、30 分钟。唤醒后自动刷新，也可以手动刷新全部或单个平台。网络请求失败时会保留上次成功的结果并提示。
- 在「平台设置」中可单独断开平台。断开 ZenMux 会删除钥匙串内的管理密钥。断开 Codex 会停止查询并保留 CLI 登录。断开 Claude Code 会移除已接入的命令、辅助工具和额度缓存。

## 各平台说明

### ZenMux

普通 API Key 无法查询订阅。管理密钥仅存于 macOS 钥匙串。展开「订阅详情」可看到套餐、到期时间、Flow、美元价值及月度上限。[订阅详情接口](https://zenmux.ai/docs/zh/api/platform/subscription-detail.html)没有提供月度实时用量。美元数值表示配额价值。

### Claude Code

接入后会向 `~/.claude/settings.json` 的 `statusLine` 添加本地辅助命令。有原命令时，辅助工具将原始输入传给它，保持原来的输出。没有原命令时，终端状态栏会显示已用额度。无法安全修改配置时，应用会提示错误。应用不会读取 Claude 的 OAuth 令牌或会话文件。

工具和缓存位于 `~/Library/Application Support/AIQuotaBar/`。缓存 `claude-usage.json` 仅含两个窗口的百分比、重置时间和同步时间。退出菜单栏应用后，已接入的状态栏命令仍会在 Claude Code 中运行。卸载应用前可先在设置中断开。

[Claude Code 的状态栏数据](https://code.claude.com/docs/en/statusline#rate-limit-usage)在支持的 claude.ai 订阅会话首次收到回复后提供。手动刷新只会重新读取本机快照，不触发模型调用。过期窗口会自动隐藏。若一直等待同步，请检查以下几项。

- 当前使用支持该字段的 Claude Code 和 claude.ai 订阅登录。普通 API Key 或第三方中转通常不会返回订阅窗口。
- 在可信任的项目启动终端版 Claude Code，确认项目配置未覆盖用户级 `statusLine`，组织策略允许使用状态栏。必要时重启 Claude Code。
- 当前支持默认用户配置目录。若配置了其他 `CLAUDE_CONFIG_DIR`，请检查是否正在使用 `~/.claude/settings.json`。

### Codex

应用在 PATH、常用 Homebrew、npm、nvm 路径以及 Codex 和 ChatGPT 桌面应用中查找 `codex`。每次刷新通过 [Codex App Server](https://developers.openai.com/codex/app-server/#6-rate-limits-chatgpt) 的标准输入输出调用 `account/read` 识别登录方式。订阅账户通过 `account/rateLimits/read` 读取主额度，按返回的时长标记窗口。检测到 API Key 时，会清除上次的订阅百分比并提示接入 OpenAI API。应用不直接读取 CLI 凭据、不创建对话，也不发送提示词。

若提示未登录，请确认本机 CLI 已使用 ChatGPT 登录。仅配置 API Key 或其他网关时可能无法查询 ChatGPT 订阅。若在终端设置了专用的 `CODEX_HOME`，从 Finder 启动的应用可能使用另一套默认登录状态。

### OpenAI 官方 API 费用与预算

1. 在平台设置的「OpenAI API」填写 [组织 Admin API Key](https://platform.openai.com/settings/organization/admin-keys)。需要组织管理权限，普通推理密钥无法读取组织费用。密钥单独保存在 macOS 钥匙串。仅使用 API 时无需连接「Codex 订阅」。
2. 项目 ID 留空统计整个组织。要单独跟踪 Codex，请为它使用独立的 OpenAI 项目，并填入对应的 `proj_…`。与其他应用共用项目时，费用也会包含这些应用的调用。
3. 月预算留空时，应用尝试读取[组织或项目月度支出上限](https://developers.openai.com/api/docs/guides/spend-limits)。也可以填入自己的本地预算，单位为美元，最多两位小数。本地预算只用于显示和提醒。应用只发送 GET 请求，不创建或更改官方上限，也不会主动中止 API 调用。

[Costs API](https://developers.openai.com/api/reference/resources/admin/subresources/organization/subresources/usage/methods/costs) 按 UTC 自然日和自然月汇总已入账的实际费用，账单可能有延迟。菜单栏上行「今」显示今日费用。下行在「剩余」模式下显示本月预算剩余，在「已用」模式或未获取到预算时显示本月费用。预算剩余仅是预算减去当月费用，不能代表预付余额。使用达到预算的 90% 或官方已阻止请求时，菜单栏显示「!」。

更新项目 ID 或预算时可留空密钥以保留现有凭据。断开会删除本机 Admin API Key、项目筛选和本地预算，保留 OpenAI 平台的设置。

## 构建和验证

需要 macOS 13+ 和包含 Swift 的 Xcode Command Line Tools，无第三方库依赖。仅监控 ZenMux 或 OpenAI API 时无需安装其他 CLI。

```bash
bash scripts/test.sh
bash scripts/build.sh
open build/AIQuotaBar.app
```

测试使用模拟响应、临时配置目录和模拟 Codex CLI，覆盖接口解析、命令透传、断开还原、窗口过期、多平台刷新、错误隔离及偏好设置。真实账户需分别接入验证。

应用图标可用 `bash scripts/make-icon.sh` 重新生成。构建脚本会通过项目内的 VFS overlay 处理某些 CLT 版本重复定义 SwiftBridging 的问题。

构建产物对应当前 Mac 架构，使用本地 ad-hoc 签名，未做 Developer ID 签名或公证。重新构建后系统可能再次询问钥匙串访问权限。

## 隐私和反馈

AIQuotaBar 使用 macOS 钥匙串保存管理密钥，服务名称为 `local.AIQuotaBar`。查询费用时会向对应服务发送认证请求。应用没有独立的后端或使用统计服务。提交问题时，请先遮盖密钥、账户信息、项目 ID 和真实账单，避免上传个人配置文件或会话日志。

欢迎提交 Issue 或 Pull Request。修改代码后请运行 `bash scripts/test.sh` 和 `bash scripts/build.sh`。新增平台请提供脱敏或模拟的响应样例。

## 许可证

本项目采用 [MIT 许可证](LICENSE)。项目独立开发，与所列平台无隶属关系。
