# AI Quota Bar for Windows and Linux

[中文](README.md) · [Building and releasing](RELEASING.md) · [Port design](PORTING.md) · [Original macOS app](https://github.com/QiXinTan/ai-quota-bar)

This port brings QiXinTan’s tray-first layout to Windows and Linux. It retains provider tabs, two quota rings with reset times, a keyboard-accessible usage chart, and an optional four-slot floating widget.

| Light dashboard | Dark dashboard | Floating widget |
| --- | --- | --- |
| <img src="images/dashboard-light.png" alt="Light dashboard with dual quota rings and usage chart" width="260"> | <img src="images/dashboard-dark.png" alt="Dark dashboard with usage chart" width="260"> | <img src="images/widget.png" alt="Four configurable quota rings" width="170"> |

The screenshots use demo data. Open the Windows dashboard from the Start menu or left-click the notification-area icon. On Linux, use the application launcher or the tray menu when the session provides one. Wayland compositors manage window placement. Closing the dashboard or pressing Esc hides it. Use **退出应用** (Quit) in settings or the tray menu to exit.

Choose a provider at the top. For Codex, select a ring with a valid reset time to view local usage within that quota window. The date controls show the last 24 hours, 7 days, 30 days, or all available records. Hover over the chart, or use Tab and the arrow keys, to inspect a time bucket. Amounts are API-equivalent estimates from a limited local rate table. The chart counts tokens from unpriced events and labels those events separately.

Click **小窗** to open the widget and **设置** to change its slots, percentage convention, or always-on-top request. Drag the widget by its title and select a ring to reopen the corresponding provider.

## Preview builds and data sources

The first release targets **Windows 10/11 x64** (NSIS) and **Ubuntu 24.04 x86_64** (Debian package). After a preview is published, use the matching asset in [the fork releases](https://github.com/Nek0laos/ai-quota-bar/releases). Verify the SHA-256 checksum before installing. Run the setup executable on Windows. On Ubuntu run `sudo apt install ./ai-quota-bar-0.1.0-linux-x86_64.deb`. Use Windows Installed Apps or `sudo apt remove ai-quota-bar` to uninstall. The [release guide](RELEASING.md) lists build dependencies and the platform acceptance matrix.

- **Codex** reads quota and token records from `CODEX_HOME/sessions` or `~/.codex/sessions`.
- **Claude** reads local usage from `CLAUDE_CONFIG_DIR/projects` or `~/.claude/projects`. Provide quota snapshots with a Harness file using the ID `claude`.
- **Antigravity** accepts quota and budget snapshots from a Harness file using the ID `agy`.
- **External providers** can drop files in `%APPDATA%\ai-quota-bar\harnesses` (Windows) or under `$XDG_CONFIG_HOME/ai-quota-bar/harnesses` (Linux, default base `~/.config`). Set `AI_QUOTA_BAR_HARNESS_DIR` to override the location. See the [JSON example](README.md#配置-json-harness).

The preview reads local files on demand. It stores aggregate quota snapshots and preferences locally. An em dash denotes missing data, and **旧读数** marks stale data. The interface is currently in Simplified Chinese.

## Development

Install Node.js 22+, Rust and your platform dependencies, then run `npm ci` and `npm run dev` from `desktop/`. Run `npm run preview` for the browser demonstration at `http://127.0.0.1:4173`. The demo exercises the dashboard with synthetic data.

This is a community port of [QiXinTan/ai-quota-bar](https://github.com/QiXinTan/ai-quota-bar), developed with the original owner’s approval. Thanks to the upstream maintainers and contributors for the original UI, usage algorithms and extensibility format. The upstream repository hosts macOS releases. This fork hosts Windows and Linux port issues and releases. See the original [MIT License](../../LICENSE) and [third-party notices](../../THIRD_PARTY_NOTICES.md).
