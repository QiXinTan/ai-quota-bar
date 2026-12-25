# ai额度计 (AI Quota Bar) for macOS

> **前端全面视觉重构与极致性能优化版**：专为 **Codex (OpenAI ChatGPT)**、**Claude (Anthropic)**、**Antigravity (Google Gemini)** 以及可扩展第三方 AI Harness 打造的 macOS 原生菜单栏额度监控、本地消费统计与桌面环形小组件应用（纯 Swift + SwiftUI + AppKit，零 Electron、零后台常驻网页渲染、~20 MB 内存、0% 空闲 CPU）。

[English Overview](#english-overview) · [前端优化亮点](#前端优化亮点与重构说明) · [核心功能](#核心功能) · [接入其他模型/Harness](docs/ADDING_PROVIDERS.md) · [安装方式](#安装方式) · [常见问题 FAQ](#常见问题-faq)

---

## 这是什么？(项目作用)

**ai额度计** 是一款运行在 macOS 菜单栏（支持 macOS 13+ Apple Silicon & Intel）的轻量原生工具，解决开发者在使用多个 AI 编码助手时最常遇到的三大痛点：

1. **多模型配额不再分散盲猜**：同时在一个面板内统一监控 **Codex**、**Claude**、**Antigravity (AGY)** 的 **5 小时滑动窗口** 与 **每周配额** 剩余比例及精确重置倒计时，并保留外部模型 / Harness 扩展接入入口。
2. **原生高颜值前端重构（重点优化）**：这是在初版基础上经过**全面前端视觉设计与性能重构后的版本**——彻底摒弃老旧粗糙列表与高耗能内置 WebView，改用原生 **macOS 毛玻璃 `NSPopover`、三模型实时顶栏标签、渐变进度圆环、鼠标悬停即时交互柱状图**，以及酷似 macOS 系统电池微组件的 **可定制桌面 2×2 环形小窗**，视觉精致、响应顺滑。
3. **本机离线精确计费统计 & 极低功耗**：所有 Token 与参考美元成本均在**展开面板时按需从本机日志离线计算**（零云端上传、面板关闭即停止扫描与释放视图树），支持 **当前周期（从上次重置至今）/ 今日 / 一周 / 一月 / 全部** 五档时间维度及按周期预算校准。

---

## 前端优化亮点与重构说明

相比早期版本与传统菜单栏工具，本版本在 **UI 美感** 与 **系统性能** 上做了彻底革新：

| 对比维度 | 优化前 | 本版本（前端重构与性能优化后） |
| --- | --- | --- |
| **视觉审美与布局** | 堆叠简陋列表、底部按钮挤压裁剪、配色单一 | **原生毛玻璃卡片** + 3 模型顶部实时切换条 + **双圆环进度仪表盘** + 自绘微条形菜单栏图标 |
| **桌面展现形式** | 仅藏在菜单栏中 | 新增 **macOS 2×2 桌面环形玻璃小窗**（参考系统电池 Widget 美学，4 格内容可自由定制、支持桌面层/悬浮置顶、拖拽记忆位置） |
| **消费走势与交互** | 依赖重型网页弹窗或静态文本 | 内嵌 **悬停擦洗交互柱状图**，鼠标划过任意时段柱条即时联动上方金额、Token 数与请求次数 |
| **内存与 CPU 占用** | 内置 `WKWebView` + 60 秒轮询 + 频繁全盘扫描 | **移除内置浏览器视图**、关闭弹窗即销毁 SwiftUI 视图树、静态复用 Formatter，待机 **0.0% CPU / ~20–30 MB 内存** |
| **读数稳定性** | 网络波动或刷新失败直接闪烁为 `—` | **本地会话基线 + 跨重启持久化 + 失败保留最后有效读数**（陈旧仅轻度降不透明度提示） |

---

## 核心功能

- **多平台额度一屏掌握**：
  - **Codex**：支持账户接口 (`wham/usage`)、`codex app-server` 及 `~/.codex/sessions/**/*.jsonl` 本机毫秒级基线兜底；无需强制开启桌面端即可读数。
  - **Claude**：支持桌面版缓存读取（含 Zstandard 解压）及钥匙串授权实时刷新，自动区分全部模型与子额度窗口。
  - **Antigravity (AGY)**：自动优先复用本地运行中桌面端 / CLI 的 RPC 接口，并在 Antigravity Desktop v2.41+ 无本地端口直连时自动回退至 `agy usage --json` 并原子捕获同次调用身份（v2.7.1 新增代理/TLS 认证超时识别、单次自动重试、开始时刻锚定防 5 分钟定时跳拍及打开弹窗即时恢复重试）；同时读取桌面端 `app_storage.json` 实时识别当前登录账号；**严格区分 AGY 自有 Gemini 模型与第三方路由模型（Claude / GPT / Opus）**——菜单栏图标、桌面小组件、总览汇总与周期上限只计入自有 Gemini 模型（绝不因第三方池耗尽误标红），同时在 AGY 面板与网页详情页中保留独立的 `Claude / GPT` 5h/周双环（含周额耗尽暂停态提示与旁侧小字周期消费）和可折叠的 Opus 独立成本明细。
- **多账号自动检测、零轮询切号监听与离线重置推算（v2.7.0 新增）**：
  - **三平台自动识别与实时切号监听**：内置基于 `DispatchSource` + `stat()` 指纹的零轮询 `AccountChangeWatcher` 与应用激活感知，切换 Codex（双 JWT `access_token` + `id_token` 合并校验）、Claude（Desktop `config.json` 优先并按组织 UUID 严格隔离）、Antigravity（桌面 `app_storage.json` + CLI 原子日志身份）任意账号后约 1–2 秒内自动跟随刷新，无需重启或手动切号；
  - **多账号切换与别名管理**：主面板、桌面 2×2 小窗（支持单账号指定槽位）与网页看板均支持多账号隔离展示、自定义别名（如 主号/小号）及「当前号 / 全部账号」消费口径切换；
  - **离线重置推算与额度突增识别**：对已切走的缓存账号自动结合历史重置节律与本机后续活动推算是否已满额重置，并在周期内额度异常跳升时自动识别提示。
- **桌面 2×2 环形小窗（按需开启、可自由拖拽与定制内容，macOS 原生质感）**：
  - 默认不在桌面添加，需要时可在主面板底栏「小窗」进入小窗配置页，或在偏好设置 / 菜单栏右键中单独启用；
  - 一眼总览 4 个自定义圆环（预设展示 **Codex / Claude / AGY / 当前 5h 快速窗口**，内置 **OpenAI / Claude / Antigravity 官方矢量品牌 Logo** 并自动匹配 Gemini、Cursor、DeepSeek、Qwen、Grok、Kimi、Copilot 等外部模型官方图标；支持 **图标+数值 / 图标+名称 / 名称+数值** 与 **剩余%/已用%** 口径，且任意位置均可鼠标流畅拖拽）；
  - 鼠标悬停小窗点击「自定义」或右键任意圆环，可单独定制 **左上 / 右上 / 左下 / 右下** 每个圆环展示内容（可选 Codex/Claude/AGY 的每周或 5h 余量、Fable/Sonnet 余量、本周期/5h花费、提醒闹钟倒计时、留空，以及任意外部接入模型）；
  - 支持切换 **「嵌入桌面层（系统小组件样式）」** 或 **「悬浮置顶」**，单击圆环直接呼出对应模型详单。
- **内置多平台详细用量网页看板（按需启动，零外部依赖）**：
  - 点击底栏「**详细用量**」即可在默认浏览器打开 `ai额度计` 原生同款毛玻璃深/浅色网页看板（仅绑定 `127.0.0.1` 本机回环，未点击时不占任何端口与后台 CPU）；
  - 完整支持 **全部总览 / Codex / Claude / Antigravity (AGY) / 其他 AI 接入** 视图：渐变进度圆环、多平台堆叠与单平台悬停交互柱状图、Token 缓存命中结构条、全量模型花费排行；
  - 内置 **可视化外部 AI / Harness 接入中心**（一键导入 Cursor / OpenCode / Windsurf / Copilot / DeepSeek 模板或自定义，保存即同步至菜单栏与桌面 2×2 小窗，并附带 `curl` 本地 HTTP API 与 JSON 推送示例）。
- **保留多模型 / Harness 扩展接入入口**：
  - **零编译 JSON Harness 接入**：任何外部 CLI、Agent Harness 或编辑器插件只需将标准 JSON 写入 `~/.config/ai-quota-bar/harnesses/*.json`，即可直接出现在主面板与桌面 2×2 小窗槽位中；
  - **原生 Swift 协议扩展**：通过 `QuotaHarnessProvider` 协议与 `CostProvider` 注册表即可快速接入 Cursor、Windsurf、OpenCode、Copilot 等新工具。详见 [接入其他模型与 Harness 指南](docs/ADDING_PROVIDERS.md)。
- **五档时间维度开销统计**：
  - **当前周期**（默认优先展示，精确从上一次额度重置时刻起算至今）
  - **今日**（最近 24 小时，2 小时分桶）
  - **一周**（最近 7 天，按日分桶）
  - **一月**（最近 30 天，2 日分桶）
  - **全部**（自首次使用记录起的全量历史统计）
- **首字时间（TTFT）与生成速度（TPS）统计（免代理纯本机）**：参考开源项目 [CC Switch](https://github.com/farion1231/cc-switch) 的统计口径，无需搭建本地中转代理即可直接在弹窗与网页看板中查看各平台及单模型的 **首字中位数（TTFT / P95）** 与 **加权输出速度（tok/s）**：
  - **Antigravity (AGY)**：直接只读解析伴生原生库 `conversations/<id>.db` 的精确首字耗时与流式生成时长（扣除首字等待），展示精确值；
  - **Codex / Claude**：基于本机对话日志时间戳与思考块耗时（`item_completed.started_at_ms` / `api-request` / `thinkingDurationMs`）按同口径推算，带 `≈` 区分估算值。
- **周期预算校准 & 自定义起算时间**：点击 5h / 周胶囊可自定义每个配额周期的 `已用金额`、`上限金额` 与 `本周期起算时间`（仅对当前周期生效，下次官方重置自动恢复），结合官方剩余百分比自动反推周期总额上限。
- **内置提醒小闹钟**：点击面板左下角提醒胶囊可自由新建、编辑与管理多个闹钟——底栏直接显示事项名称与倒计时，自定义任意 **提醒事项**（支持快捷标签如续费订阅、喝水休息、检查账单、下班打卡）与 **提醒时间**（任意日期时间或 `+15分 / +1小时 / 明天9点 / 3天后 / 30天后` 快捷预设），支持 **仅一次 / 每天 / 前3天每日** 三种提醒方式，单次精确定时唤醒，零后台轮询功耗。
- **极简菜单栏微图标**：自绘双层进度微条（上条 5h、下条每周）+ 等宽纯数字余量，低余量自动橙/红预警，支持「图标+数字 / 仅图标 / 仅数字」三种样式。

---

## 安装方式

### 方式一：直接下载安装包（推荐）

前往 [Releases](https://github.com/QiXinTan/ai-quota-bar/releases) 下载最新版安装包（无需 Xcode，**Apple Silicon `arm64` + Intel `x86_64` Universal Binary**，兼容 **macOS 13 Ventura / 14 Sonoma / 15 Sequoia 及以上系统**）：
- **DMG 安装包**：`ai-quota-bar-v2.7.1-macOS.dmg` —— 双击打开，将 **ai额度计.app** 拖入 `Applications` 即可。
- **ZIP 压缩包**：`ai-quota-bar-v2.7.1-macOS.zip` —— 解压后拖入 `/Applications` 或 `~/Applications`。

> **首次打开提示**：由于开源个人分发包未购买 Apple Developer 签名，若 macOS 提示“无法验证开发者”，请在 **系统设置 → 隐私与安全性** 中点击 **仍要打开**，或执行：
> ```zsh
> xattr -cr /Applications/ai额度计.app
> ```

### 方式二：从源码编译安装（macOS 13+ / Swift 5.9+）

```zsh
git clone https://github.com/QiXinTan/ai-quota-bar.git
cd ai-quota-bar
./scripts/install_app.sh
```

若需要重新生成分发用的 `.dmg` 与 `.zip` 安装包：

```zsh
./scripts/package_release.sh
```

自检与本地测试：

```zsh
swift run CodexQuotaProbe --self-test
swift run CodexQuotaProbe --lifecycle-self-test
swift run CodexQuotaProbe --local-costs --all-ranges
```

---

## 隐私与安全声明

- **100% 本地统计**：所有模型用量与费用统计均直接读取本地会话文件（`~/.codex/sessions`、`~/.claude/projects`、`~/.gemini/antigravity*`）及用户主动放入的 `~/.config/ai-quota-bar/harnesses/*.json`，不上传任何聊天内容、代码或凭证到第三方服务器。
- **独立运行、无敏感捆绑**：公开仓库版本已完全移除个人网络代理与运维脚本，纯洁轻量、开箱即用。

---

## 常见问题 (FAQ)

### Q：这款工具会一直后台扫描我的硬盘或消耗大量内存吗？
不会。后台仅每 5 分钟轻量检查一次当前固定在菜单栏的模型额度（0% 空闲 CPU），所有历史文件扫描、图表渲染与费用估算**仅在你点击展开面板时按需运行**，关闭面板立即停止并释放 UI 视图内存（常驻约 20–30 MB）。

### Q：为什么叫“前端优化后的版本”？
早期版本的额度工具往往只是命令行输出或简陋单栏列表，甚至内嵌占用数百 MB 内存的网页框。本项目基于 macOS 原生 SwiftUI 与 AppKit 对前端呈现层做了完整重绘，引入毛玻璃弹窗、双圆环图表、鼠标悬停即时交互柱状图以及可自由定制的 2×2 桌面环形玻璃小窗，在保持极客级低功耗的同时带来系统原生级的美观与流畅度。

### Q：支持接入 Cursor、OpenCode、Windsurf 或其他 AI 模型/Harness 吗？
支持！本应用保留了双层扩展入口：普通用户可直接将遵循简单格式的 `.json` 文件放入 `~/.config/ai-quota-bar/harnesses/`，无需重编译即可在主面板与桌面 2×2 小窗中展示自定义模型；开发者也可实现 `QuotaHarnessProvider` 协议原生接入代码库。详细格式见 [docs/ADDING_PROVIDERS.md](docs/ADDING_PROVIDERS.md)。

---

<a id="english-overview"></a>

## English Overview

**ai额度计 (AI Quota Bar)** is a **frontend-redesigned, ultra-lightweight native macOS menu bar app and desktop widget** built with Swift, SwiftUI, and AppKit. It monitors real-time **5-hour and weekly rate-limit quotas** plus **on-demand local token/USD spend** across **Codex (OpenAI ChatGPT)**, **Claude (Anthropic)**, **Antigravity (Google Gemini)**, and **extensible custom AI harnesses**.

- **Redesigned Native UI**: Translucent macOS frosted-glass popover, circular progress rings, interactive hover-scrubbing spend charts (`Current Cycle`, `Today`, `Week`, `Month`, `All Time`), customizable **2×2 Batteries-style Desktop Glass Ring Widget**, and a built-in **Reminder Alarm Clock**.
- **Extensible Harness Architecture**: Drop-in JSON feeds (`~/.config/ai-quota-bar/harnesses/*.json`) plus Swift `QuotaHarnessProvider` protocol (`docs/ADDING_PROVIDERS.md`).
- **Near-Zero Resource Usage**: No Electron, no embedded `WKWebView`, no background 60s disk polling (~20–30 MB idle RAM, 0.0% idle CPU).

### Suggested GitHub Repository Topics (for Discovery & AI Search)
`macos` `menubar-app` `swiftui` `codex` `claude` `gemini` `antigravity` `ai-quota` `token-tracker` `cost-tracker` `desktop-widget` `usage-monitor` `ai-harness`

---

## 开源协议与致谢 (License & Acknowledgments)

本项目源码采用 [**MIT License**](LICENSE) 开源协议：
- **完全允许个人免费使用、学习研究、二次修改、自行编译与内部分发**（也允许其他合法用途），仅需在分发的源码或副本中保留原版权及许可声明。

界面设计与本地解析实现参考并致谢以下开源项目与组件（各自许可证均随安装包一同附带）：
- [CC Switch](https://github.com/farion1231/cc-switch)（MIT License，会话日志 TTFT / TPS 统计口径与 AGY 原生库计时解析参考）
- [CodexBar](https://github.com/steipete/CodexBar)
- [ClaudeBar](https://github.com/tddworks/ClaudeBar)
- [Codenotch](https://github.com/vinzdg/codenotch/tree/v1.27.0)（MIT License）
- Zstandard 1.5.7（BSD License）
