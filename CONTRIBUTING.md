# Contributing

Thanks for improving AI Quota Bar. This community fork maintains Windows and Linux under [desktop/](desktop/). The [macOS upstream](https://github.com/QiXinTan/ai-quota-bar) is the home for upstream releases and macOS issue reports.

For desktop bugs, open an [issue in this fork](https://github.com/Nek0laos/ai-quota-bar/issues). Include the desktop version, architecture, OS version, Linux session and desktop environment when applicable, the steps to reproduce, and the expected and observed behavior. Use synthetic samples of session records or Harness files. Remove account information, home-directory details, and conversation content from diagnostics.

Build and test with the commands in the [release guide](docs/desktop/RELEASING.md). For a UI pull request, attach a before/after screenshot from the demo and describe the native interaction that was checked. For a provider change, include the source format, a redacted fixture, what is persisted, and the behavior when the input is absent or stale. Preserve existing source notices when adapting upstream code.

Keep review focused on the change and communicate respectfully. Report security-sensitive issues using [SECURITY.md](SECURITY.md).
