# Codex Pulse 1.6

[简体中文](README.zh-CN.md) · [Contributing](CONTRIBUTING.md) · [Privacy and security](SECURITY.md) · [MIT](LICENSE)

See how fast Codex is responding, how many tokens a turn used, and how much input came from cache. Codex Pulse is an independent macOS menu bar app built with SwiftUI and AppKit. Use English or Simplified Chinese. Right-click the waveform and choose **语言 · Language** to override the system language.

<p align="center"><img src="docs/menu-en.png" width="396" alt="Menu showing 51.8 output tokens per second, 31,900 tokens used, a 93% cache hit rate and a seven-day comparison"></p>

The menu works on its own with local Codex session logs. The optional composer display needs a compatible Dream Skin session. Both previews use fictional data.

## Build and run

Use macOS 14 or later and a Swift 6 toolchain. Install Apple's Command Line Tools with `xcode-select --install` if needed. From the extracted source directory, run

```sh
./scripts/package.sh
open ".build/package/Codex Pulse.app"
```

The build produces an ad hoc signed app for local use. To keep it, quit Pulse and move the app from `.build/package` to your Applications folder. The app has no external Swift dependencies. Node.js is only needed for the browser tests.

1. Run a Codex task that writes local session logs. Click the waveform in the macOS menu bar.
2. Use **Pin** to pin a session. Without a window match, Pulse normally follows the most recently active local main session.
3. Right-click the waveform to choose a session (**Follow session**), change the rate metric (**Rate metric**), toggle composer readings (**Show usage in composer**) or quit (**Quit Codex Pulse**).

## Read the numbers

| Metric | Orange | Green | Blue |
| --- | --- | --- | --- |
| Live output, default tok/s | Below 18 | 18 to under 30 | 30 or more |
| Tokens in this turn | 8M or more | 1M to under 8M | Below 1M |
| Cached share of session input | Below 90% | 90% to under 98% | 98% or more |

A turn can include multiple model calls. The cache percentage uses cumulative cached input divided by cumulative input. Low cache readings have a two-turn warm-up. A hollow dot marks an earlier rate. Live output changes color after three consecutive new samples in a different band.

**Was today slow?** Pulse compares median output across completed turns for the same model and reasoning effort. A verdict needs at least five qualifying turns across two sessions today and ten turns over the preceding seven calendar days. With enough history, the live thresholds can move up to 20%. Tool waits, workload and network conditions all affect observed speed. This is a personal baseline, independent of service availability.

**Time to first token** is graded separately using the same sample minimums. A wait at or below 80% of its own seven-day median is faster. A wait above 120% is slower only if the last three waits also exceed that threshold. A long initial wait can coexist with fast output.

**Last reported limits** shows the latest local Codex report with its timestamp and reset time when available. Other activity may have changed the remaining allowance since then. Readings at least 15 minutes old are dimmed. A passed reset time or a clock mismatch is marked separately. Token counts cannot tell you the current account balance.

## Optional composer display

<img src="docs/composer.png" width="774" alt="Sample composer with blue output speed, neutral turn usage and a neutral cache percentage">

New installations start in menu-only mode. Right-click the waveform and enable **Show usage in composer** to use an existing Dream Skin session. Pulse keeps an explicit setting from an earlier version. With a verified connection, it adds a temporary readout between the permission and model controls. Only the live output speed and its dot change color. As space shrinks, cache and turn usage disappear first. Pulse hides the readout if it would cover the editor. There is no floating window.

Dream Skin is a separate tool and is not bundled. This integration uses a privileged local debugging connection and depends on desktop markup. Use only with a trusted local setup. To disconnect, turn off **Show usage in composer**.

### Recover after a desktop update

1. Click **Reconnect…**. **Retry only** checks the existing connection without opening another app.
2. If the old process is gone, save drafts and finish active tasks. **Use Dream Skin…** invokes the interactive apply action on a verified Dream Skin 1.5.26 installation. Confirm any restart in Dream Skin only when ready. For other builds, use the Dream Skin menu to reapply the skin.
3. Pulse reconnects when a valid local session becomes available. During dictation, editing or a narrow layout, it can hide the label while keeping the connection.

The composer has been checked against synthetic layouts, including hidden controls and stacked rows. A real desktop connection still depends on the host version and the local Dream Skin session.

## Local data and limitations

Pulse looks for uncompressed `sessions/**/rollout-*.jsonl` and `session_index.jsonl` in `~/.codex` or the launching process's `CODEX_HOME`. It reads the desktop theme from `config.toml`. Sessions without local usage events may have missing readings. For the previous seven days only, Pulse can read matching .jsonl.zst archives using an optional local zstd installation. Plain journals take precedence. Unavailable, damaged and oversized archives are skipped. The app has no analytics or cloud upload. Review [data handling and troubleshooting](SECURITY.md) before sharing diagnostics.

Codex Pulse is a community project, unaffiliated with OpenAI. [MIT license](LICENSE).
