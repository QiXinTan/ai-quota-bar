# Windows / Linux 部署与发布指南

[中文使用指南](README.md) · [English overview](README.en.md) · [移植规格](PORTING.md)

## 从源码构建

克隆 fork。在仓库根目录准备 [Node.js 24 LTS](https://nodejs.org/) 和 Rust 1.96.0。GitHub Actions 对 Windows 和 Ubuntu 使用相同的 Rust 版本及项目锁文件。

### Windows x64

安装 Visual Studio 2022 Build Tools，勾选 Desktop development with C++ 和 Windows SDK。使用 Rust MSVC 工具链和 Microsoft Edge WebView2 Evergreen。运行以下命令。NSIS 工具在首次打包时按需下载到构建目录。

```powershell
cd desktop
rustup toolchain install 1.96.0 --profile minimal --component rustfmt
rustup override set 1.96.0
npm ci
npm test
cargo test --locked --manifest-path src-tauri/Cargo.toml
npm run build -- --bundles nsis --ci -- --locked
```

查看 `desktop/src-tauri/target/release/bundle/nsis/` 下的安装程序。Windows 支持范围以发布说明中实际验证的版本为准。公开签名前的安装包可能出现 SmartScreen 发布者提示。发布说明应直接标明签名状态与 SHA-256 校验值。

### Ubuntu 24.04 x86_64

在目标发行版或同基线构建。如果需要支持更旧的发行版，先验证 glibc 和 WebKitGTK 4.1 基线。[Tauri Debian 打包文档](https://v2.tauri.app/distribute/debian/)

```bash
sudo apt update
sudo apt install build-essential pkg-config libwebkit2gtk-4.1-dev libayatana-appindicator3-dev librsvg2-dev
cd desktop
rustup toolchain install 1.96.0 --profile minimal --component rustfmt
rustup override set 1.96.0
npm ci
npm test
cargo test --locked --manifest-path src-tauri/Cargo.toml
npm run build -- --bundles deb --ci -- --locked
dpkg-deb --info src-tauri/target/release/bundle/deb/*.deb
```

双击软件包或使用 `sudo apt install ./文件名.deb`，在应用启动器搜索 AI Quota Bar。以有托盘和无托盘两种环境验证退出。使用 `sudo apt remove ai-quota-bar` 测试卸载。

## GitHub Releases

1. 在 fork 合并通过 CI 的版本。把 `desktop/package.json`、`desktop/src-tauri/tauri.conf.json`、`desktop/src-tauri/Cargo.toml` 更新至同一版本，并更新两个锁文件与 [变更日志](../../CHANGELOG.md)。
2. 在准备发布的提交创建形如 `desktop-v0.1.0` 的标记。推送标记后，[Desktop preview workflow](../../.github/workflows/desktop.yml) 并行测试和打包。两个平台都成功后生成预发布草稿。
3. 从草稿下载两个包，执行下方验收。核对两个平台的许可证文本、源码版本、校验值与签名状态。填写实际验证环境，补充已有功能、限制和升级注意事项。
4. 通过验收后，维护者在 GitHub 手动发布。发现回归时保留已有版本，用新版本和新标记发布修复。

| 资产 | 命名 |
| --- | --- |
| Windows NSIS | `ai-quota-bar-<version>-windows-x64-setup.exe` |
| Ubuntu Debian | `ai-quota-bar-<version>-linux-x86_64.deb` |
| 校验值 | `SHA256SUMS.txt` |
| 许可与致谢 | `LICENSES-windows-x64.txt`、`LICENSES-linux-x86_64.txt`、`THIRD_PARTY_NOTICES.md` |

`desktop/scripts/licenses.mjs` 从目标平台的 Cargo 依赖解析生成材料。出现 “Review license” 时，对照对应依赖版本上游的原许可证补齐，特别是仅在上游根目录提供许可文件的包。分发包和 Release 资产都应附带相应的许可文件。

## 发布验收

- Windows 10/11 x64：干净安装、更新覆盖安装、卸载、Windows 开始菜单、托盘左/右键、托盘溢出、两块不同缩放比例的屏幕、屏幕工作区内定位，关闭收起后重新打开。
- Ubuntu 24.04 x86_64：软件包安装、升级、卸载、应用启动器、关闭后恢复、彻底退出。用 GNOME Wayland 无托盘、高 DPI 和 KDE Plasma Wayland 有托盘检查入口；能提供 X11 会话时再记录托盘和窗口拖动情况。
- 两端：主题切换、缺数据、零余量和旧读数；键盘切换服务和柱条；显示并拖动小窗；小窗四格设置及重开后的持久化；本地 Codex、Claude Code 以及一个外部 JSON 文件。
- 使用公开合成数据实例；记录包版本、环境、实际完成的项目及可复现的限制。浏览器示例只能验证共享界面。
