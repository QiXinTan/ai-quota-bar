# ai额度计 for Windows and Linux

[English](README.en.md) · [部署与发布](RELEASING.md) · [移植与交互规格](PORTING.md) · [macOS 原项目](https://github.com/QiXinTan/ai-quota-bar)

ai额度计是一个从通知区域访问的 AI 用量面板。Windows 和 Linux 预览版沿用 QiXinTan 原版的服务切换、双额度圆环、用量图表和可选的 2×2 小窗。macOS 用户可从上游下载 Swift 原版。

## 界面示例

以下是桌面预览界面在示例数据下的实拍。正式启动时显示从本机读取的数据，空读数以“—”显示。

| 亮色面板 | 深色面板 | 2×2 小窗 |
| --- | --- | --- |
| <img src="images/dashboard-light.png" alt="亮色面板：Codex 的双额度环和本地用量图表" width="260"> | <img src="images/dashboard-dark.png" alt="深色面板：双额度环和选中当前周期的柱状图" width="260"> | <img src="images/widget.png" alt="四格小窗：Codex、Claude 和 Antigravity 的示例百分比" width="170"> |

- 用顶部标签选择服务。Codex 有有效重置时间时，点任一圆环可按该额度窗口查看本地用量。
- “今日”包含最近 24 小时，“一周”包含最近 7 天，“一月”包含最近 30 天。“全部”覆盖可读的本地会话。悬停柱条或用 Tab 进入图表、左右方向键换柱，可查看相应时段的金额、Token 和记录数。
- 点击底栏“小窗”打开四格视图。在“设置”中更换任一槽位、改用已用百分比或关闭置顶请求。拖动小窗标题移动，点击圆环回到对应服务。
- 圆环上的“旧读数”表示曾经读到额度，但读数已过期或来自上次缓存。没有数据、0% 剩余和旧读数分别显示。
- 金额是按内置参考费率计算的 API 等效估算。缺少费率的记录仍计入 Token 和记录数，并单独标记。费用估算适用于有限模型，订阅实付请查看服务商账单。

## 安装预览版

| 系统 | 计划分发格式 | 打开方式 |
| --- | --- | --- |
| Windows 10/11 x64 | NSIS 安装程序 | 开始菜单搜索 AI Quota Bar。通知区域左键打开或收起面板，右键打开菜单。图标可能收在任务栏溢出区域。 |
| Ubuntu 24.04 x86_64 | Debian 软件包 | 从应用启动器打开 AI Quota Bar。有托盘宿主时，也可以选择托盘菜单的“打开额度面板”。 |
| KDE Plasma、GNOME 与其他 Linux 会话 | 按发布说明列出已验证组合 | Wayland 窗口位置由合成器决定。没有托盘时仍可通过应用启动器打开已有窗口。 |

安装包发布后可从 [fork Releases](https://github.com/Nek0laos/ai-quota-bar/releases) 获取。本分支的发版流程生成预发布草稿。可在自己的机器上先从源码打包，或验证单独提供的测试安装包。

- Windows 双击安装程序。应用需要 Microsoft Edge WebView2 Evergreen，安装包会在缺失时启动 WebView2 下载引导。可用 “设置 → 应用 → 已安装的应用” 卸载。
- Ubuntu 进入下载目录，通过 `sudo apt install ./ai-quota-bar-0.1.0-linux-x86_64.deb` 安装。用 `sudo apt remove ai-quota-bar` 卸载。
- 核对下载与 Release 的 `SHA256SUMS.txt`。Windows 使用 `Get-FileHash .\ai-quota-bar-0.1.0-windows-x64-setup.exe -Algorithm SHA256`，Linux 使用 `sha256sum -c SHA256SUMS.txt --ignore-missing`。

Windows 和 Linux 的关闭按钮、以及面板内的 Esc 会收起面板。在托盘菜单或设置中选择退出，可停止整个应用。无托盘时从启动器再次打开应用即可恢复面板。

## 数据源和当前能力

| 服务 | 额度读取 | 本地用量 |
| --- | --- | --- |
| Codex | 本机会话中最近的有效 `rate_limits` 记录，按 300 / 10,080 分钟对应 5 小时 / 每周窗口 | 会话日志中的 Token、记录数和部分模型的参考费用 |
| Claude | JSON Harness，可用 `claude` 作为 ID | Claude Code 项目日志中的 Token、记录数和部分模型的参考费用 |
| Antigravity | JSON Harness，可用 `agy` 作为 ID | 额度文件可提供预算和花费快照 |
| 外部工具 | 上游兼容的 JSON Harness 文件 | 额度文件可提供预算和花费快照 |

Codex 读取 `CODEX_HOME/sessions`，默认位于用户目录下的 `.codex/sessions`。Claude 读取 `CLAUDE_CONFIG_DIR/projects`，默认位于 `.claude/projects`。面板打开时或点击刷新时读取这些来源。面板关闭后停止图表扫描。额度应用保存聚合快照和小窗偏好。应用代码没有遥测或网络数据读取。

### 配置 JSON Harness

1. 打开“设置 → 外部 JSON Harness”查看当前目录，若目录不存在则先创建。
2. 将以下文件保存为 `example.json`，返回面板点击刷新。随后可把该服务加入小窗槽位。
3. 编写定时更新脚本时，先写临时文件，再用改名替换目标 JSON，避免应用读到一半写入的内容。

```json
{
  "id": "example",
  "name": "Example Tool",
  "shortName": "Example",
  "accentHex": "#3880C4",
  "primaryLabel": "本月配额",
  "primaryRemainingPercent": 78,
  "primaryResetsAt": "2027-01-01T00:00:00Z",
  "spendUSD": 12.5,
  "budgetUSD": 20
}
```

Windows 默认为 `%APPDATA%\ai-quota-bar\harnesses`，Linux 默认为 `${XDG_CONFIG_HOME:-$HOME/.config}/ai-quota-bar/harnesses`。可用 `AI_QUOTA_BAR_HARNESS_DIR` 覆盖并重启应用。字段、上游示例与扩展背景请参见 [上游 Harness 指南](../ADDING_PROVIDERS.md)。Windows/Linux 接受上游的额度、重置、预算与时间字段。图标以桌面端内置样式绘制。图表读取内置日志来源。

## 从源码运行

在仓库根目录执行以下命令。Windows 开发环境需要 Rust MSVC、Visual Studio 的 “Desktop development with C++” 工作负载和 WebView2。Ubuntu 的构建依赖见发布指南。

```sh
cd desktop
npm ci
npm run dev
```

只体验 UI 时，运行 `npm run preview`，然后打开 `http://127.0.0.1:4173`。浏览器示例使用合成数据，可切换服务、统计区间和小窗设置。

## 上游、致谢与许可

本项目从 [QiXinTan/ai-quota-bar](https://github.com/QiXinTan/ai-quota-bar) fork，感谢 QiXinTan 和所有上游贡献者实现 macOS 版本、交互和用量解析。移植工作在得到原仓库所有者认可后开展。macOS 安装包及原项目维护由 [上游仓库](https://github.com/QiXinTan/ai-quota-bar/releases) 提供，Windows/Linux 移植问题提交至 [fork Issues](https://github.com/Nek0laos/ai-quota-bar/issues)。

代码采用 [MIT License](../../LICENSE)，保留原版权声明与提交历史。参见 [第三方组件和致谢](../../THIRD_PARTY_NOTICES.md)。
