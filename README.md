# Codex Pulse

[简体中文](README.zh-CN.md) · [Contributing](CONTRIBUTING.md) · [Privacy and security](SECURITY.md) · [MIT](LICENSE)

See how fast Codex is responding, how many tokens a turn used, and how much input came from cache. Codex Pulse is an independent macOS menu bar app built with SwiftUI and AppKit. The interface is currently in Simplified Chinese.

<p align="center"><img src="docs/menu.png" width="396" alt="Menu showing 51.8 output tokens per second, 31,900 tokens used, a 93% cache hit rate and a seven-day comparison"></p>

The menu works on its own with local Codex session logs. The optional composer display needs a compatible Dream Skin session. Both previews use fictional data.

## Build and run

Use macOS 14 or later and a Swift 6 toolchain. Install Apple's Command Line Tools with `xcode-select --install` if needed. From the extracted source directory, run

```sh
./scripts/package.sh
open ".build/package/Codex Pulse.app"
```

The build produces an ad hoc signed app for local use. To keep it, quit Pulse and move the app from `.build/package` to your Applications folder. The app has no external Swift dependencies. Node.js is only needed for the browser tests.

1. Run a Codex task that writes local session logs. Click the waveform in the macOS menu bar.
2. Use **锁定** to pin a session. Without a window match, Pulse normally follows the most recently active local main session.
3. Right-click the waveform to choose a session (**跟踪会话**), change the rate metric (**速度指标**), toggle composer readings (**在输入栏显示用量**) or quit (**退出**).

## Read the numbers

| Metric | Orange | Green | Blue |
| --- | --- | --- | --- |
| Live output, default tok/s | Below 18 | 18 to under 30 | 30 or more |
| Tokens in this turn | 8M or more | 1M to under 8M | Below 1M |
| Cached share of session input | Below 90% | 90% to under 98% | 98% or more |

A turn can include multiple model calls. The cache percentage uses cumulative cached input divided by cumulative input. Low cache readings have a two-turn warm-up. A hollow dot marks an earlier rate. Live output changes color after three consecutive new samples in a different band.

**Was today slow?** Pulse compares median output across completed turns for the same model and reasoning effort. A verdict needs at least five qualifying turns across two sessions today and ten turns over the preceding seven calendar days. With enough history, the live thresholds can move up to 20%. Tool waits, workload and network conditions all affect observed speed. This is a personal baseline, independent of service availability.

**Quota** shows the latest local Codex report with its timestamp and reset time when available. Other activity may have changed the remaining allowance since then. Token counts cannot tell you the current account balance.

## Optional composer display

<img src="docs/composer.png" width="774" alt="Sample composer with blue output speed, neutral turn usage and a neutral cache percentage">

On first launch Pulse looks for an existing Dream Skin session. If available, it adds a temporary readout between the permission and model controls. Only the live output speed and its dot change color. As space shrinks, cache and turn usage disappear first. Pulse hides the readout if it would cover the editor. There is no floating window.

Dream Skin is a separate tool and is not bundled. This integration uses a privileged local debugging connection and depends on desktop markup. Use only with a trusted local setup. To stay in menu-only mode, turn off **在输入栏显示用量**. After a desktop update an old connection may be rejected. The menu remains usable with local logs.

## Local data and limitations

Pulse looks for uncompressed `sessions/**/rollout-*.jsonl` and `session_index.jsonl` in `~/.codex` or the launching process's `CODEX_HOME`. It reads the desktop theme from `config.toml`. Sessions without local usage events may have missing readings. Compressed archives are skipped. The app has no analytics or cloud upload. Review [data handling and troubleshooting](SECURITY.md) before sharing diagnostics.

Codex Pulse is a community project, unaffiliated with OpenAI. [MIT license](LICENSE).
