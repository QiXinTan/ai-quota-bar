# 接入其他 AI 模型与 Harness 指南 (Extending AI Models & Harnesses)

**ai额度计 (AI Quota Bar)** 为开发者和高级用户保留了两套低耦合的模型 / Agent Harness 接入入口，无论你是想零编译直接接入 **Cursor、Windsurf、OpenCode、Cline、GitHub Copilot、Kimi CLI、DeepSeek**，还是想在 Swift 源码中新增内置模型，都能快速完成集成。

---

## 方式一：零编译 JSON Harness 接入（推荐，开箱即用）

无需 Xcode 或重新编译 App！任何外部脚本、Agent Harness、Cron 任务或编辑器插件，只需把状态 JSON 写入以下目录即可：

```text
~/.config/ai-quota-bar/harnesses/<provider-id>.json
```

> 在 **ai额度计** 的 **「偏好设置」→「外部模型 / Harness 接入」** 点击 **「打开接入目录」**，会自动创建该目录并生成示例模板 `example-cursor.json.disabled`（把后缀 `.disabled` 去掉改名为 `cursor.json` 即可生效）。

### JSON 字段规范

```json
{
  "id": "cursor",
  "name": "Cursor",
  "shortName": "Cursor",
  "symbol": "cursorarrow.rays",
  "accentHex": "#38BDF8",
  "primaryLabel": "本月快问",
  "primaryRemainingPercent": 78,
  "primaryResetsAt": "2026-12-31T00:00:00Z",
  "secondaryLabel": "慢速池",
  "secondaryRemainingPercent": 95,
  "spendUSD": 12.5,
  "budgetUSD": 20.0,
  "note": "任意来源备注",
  "updatedAt": "2026-12-03T09:00:00Z"
}
```

- `id` *(string)*：唯一标识（省略时取文件名）。
- `name` / `shortName` *(string)*：完整名称与小窗短标签。
- `symbol` *(string, 可选)*：SF Symbols 图标名称（如 `terminal`、`sparkles`、`cpu`、`bolt.fill`）。
- `accentHex` *(string, 可选)*：6 位十六进制颜色，用于桌面 2×2 环形小窗圆环颜色。
- `primaryRemainingPercent` / `secondaryRemainingPercent` *(number, 0–100, 可选)*：主/副窗口剩余百分比。
- `spendUSD` / `budgetUSD` *(number, 可选)*：当工具按美元计费而非百分比时使用；桌面小窗会自动按 `1 - spendUSD / budgetUSD` 渲染圆环比例。

### 显示效果与桌面小窗联动
- 只要目录下存在有效 `.json` 文件，展开菜单栏弹窗时底部会自动出现 **「外部模型接入」** 卡片；
- 右键桌面 2×2 环形小窗 → **「自定义显示内容…」**，即可把外部模型直接放到桌面四个圆环的任意位置。
- 读取完全按需触发（展开面板或 5 分钟低频刷新时读取），保持后台零轮询开销。

---

## 方式二：Swift 原生扩展接入（新增内置 Provider / Harness）

如果你想把某个新模型或命令行 Harness 作为一等内置标签页（含 5h/周圆环与本地日志成本扫描）贡献到代码库，只需按以下步骤扩展：

1. **实现读取客户端（`Sources/CodexQuotaCore/`）**
   - 可直接遵守 [`QuotaHarnessProvider`](../Sources/CodexQuotaCore/CustomHarness.swift) 协议返回标准化快照，或参考：
     - `CodexQuotaClient.swift`（API + CLI app-server + 本地 JSONL 基线三层兜底）
     - `ClaudeDesktopUsageClient.swift`（缓存与授权刷新）
     - `AntigravityQuotaClient.swift`（本地运行态 RPC + CLI 查询）
2. **注册消费扫描器（`Sources/CodexQuotaCore/LocalUsageCostScanner.swift`）**
   - 在 `CostProvider` 新增枚举项；
   - 在 `ratesForModel(_:)` 补充模型官方参考单价；
   - 实现增量 POSIX `(mtime, size)` 扫描逻辑以支持 `当前周期 / 今日 / 一周 / 一月 / 全部`。
3. **接入状态存储与桌面小窗选项**
   - 在 `Sources/CodexQuotaCore/DesktopWidgetConfig.swift` 的 `DesktopWidgetBuiltinSlot` 添加可选槽位；
   - 在 `Sources/CodexQuotaBar/QuotaStore.swift` 添加快照缓存、刷新方法及 `UsageProvider` 枚举分支；
   - 在 `Sources/CodexQuotaBar/DesktopWidgetPanel.swift` 的 `resolveSlot(_:now:)` 添加对应圆环解析即可。
4. **添加自检用例并打包验证**
   - 在 `Sources/CodexQuotaProbe/CodexQuotaProbe.swift` 添加解析与费用计算单元测试；
   - 运行 `swift run CodexQuotaProbe --self-test` 与 `./scripts/package_release.sh`。
