# Third-party notices and acknowledgments

## Original project

The Windows/Linux edition is derived from [QiXinTan/ai-quota-bar](https://github.com/QiXinTan/ai-quota-bar). The reference revision is [ffeabe4](https://github.com/QiXinTan/ai-quota-bar/commit/ffeabe4e02ef9c35a4936e3d29581c2ab9fcb63d). The existing MIT copyright and license are in [LICENSE](LICENSE).

The desktop port adapts the upstream implementations in [QuotaSnapshot.swift](Sources/CodexQuotaCore/QuotaSnapshot.swift), [LocalUsageCostScanner.swift](Sources/CodexQuotaCore/LocalUsageCostScanner.swift), and the [Harness specification](docs/ADDING_PROVIDERS.md).

Upstream acknowledges [CodexBar](https://github.com/steipete/CodexBar), [ClaudeBar](https://github.com/tddworks/ClaudeBar), and [Codenotch](https://github.com/vinzdg/codenotch/tree/v1.27.0). The original macOS tree includes the [Codenotch MIT notice](Resources/Codenotch-LICENSE.txt) and [Zstandard license](Sources/Vendor/zstd/LICENSE).

## Desktop dependencies

The desktop application uses [Tauri](https://github.com/tauri-apps/tauri) and the [Tauri single-instance plugin](https://github.com/tauri-apps/plugins-workspace/tree/v2/plugins/single-instance). The package lockfiles identify the resolved dependencies. The release workflow includes a license notice for each platform derived from the locked Rust sources. Linux obtains system WebKitGTK through its package manager. Windows uses Microsoft Edge WebView2, installed or obtained by the installer bootstrapper.
