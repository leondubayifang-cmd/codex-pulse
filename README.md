# Codex Pulse 1.7.2

[简体中文](README.zh-CN.md) · [Contributing](CONTRIBUTING.md) · [Privacy and security](SECURITY.md) · [MIT](LICENSE)

See how fast Codex is responding, how many tokens a turn used, and how much input came from cache. Codex Pulse is an independent macOS menu bar app built with SwiftUI and AppKit. Use English or Simplified Chinese. Right-click the waveform and choose **语言 · Language** to override the system language.

<p align="center"><img src="docs/menu-en.png" width="360" alt="Menu showing 51.8 output tokens per second, 31,900 tokens used, a 93% cache hit rate and a two-minute trend"></p>

The menu works on its own with local Codex session logs. The optional inline readout uses a private connection for a desktop session you open through Pulse. All previews use fictional data.

## Build and run

Use macOS 14 or later and a Swift 6 toolchain. Install Apple's Command Line Tools with `xcode-select --install` if needed. From the extracted source directory, run

```sh
./scripts/package.sh
open ".build/package/Codex Pulse.app"
```

The build produces an ad hoc signed app for local use. To keep it, quit Pulse and move the app from `.build/package` to your Applications folder. The app has no external Swift dependencies. Node.js is only needed for the browser tests.

1. Run a Codex task that writes local session logs. Click the waveform in the macOS menu bar.
2. Click **Details** for the seven-day comparison, speed bands and full token breakdown. Click the pin icon to follow one session. Without a window match, Pulse normally follows the most recently active local main session.
3. Right-click the waveform to choose a session (**Follow session**), change the rate metric (**Rate metric**), open the desktop with the inline readout (**Open ChatGPT via Pulse…**) or quit (**Quit Codex Pulse**).

Click the sun or moon in the top right to switch the Pulse menu between light and dark. Pulse saves your choice locally without changing ChatGPT or macOS. To restore automatic appearance, right-click the waveform and select **Appearance → Follow Desktop**.

In **Details**, click a card heading to reveal its breakdown. Open **This turn** for exact token counts, **Today** for historical medians and sample counts, or **Usage limits** for reset times. Opening one card closes the previous one. Switching between **Output** and **Total** updates the speed reading, chart and optional inline readout together.

<p align="center"><img src="docs/details-en.png" width="360" alt="Output speed chart, turn usage, cache hit rate, daily medians and remaining limits shown as flat cards"></p>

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

Pulse can place a temporary readout between permissions and the model picker without an overlay. Only live output speed and its dot change color. The other two values keep the toolbar color. Readings collapse in narrow layouts and move out of the way of drafts.

### Connect for one desktop session

1. Finish active work and save any draft. Right-click the waveform and choose **Open ChatGPT via Pulse…**. If ChatGPT is closed, choose **Open and connect**.
2. If ChatGPT is already running, you can choose **Open once after quit** and quit ChatGPT yourself with ⌘Q within two minutes. Cancel the pending launch from the menu at any time. Pulse never closes the desktop app for you.
3. In a connected session, turn **Show usage in composer** off or on without restarting. To use the normal desktop launch, quit ChatGPT and open it directly.

### Reconnect to an existing session

The optional integration uses a private debugging pipe. It opens no network port. Pulse retries transient failures after 1, 2 and 4 seconds, then every 4 seconds. It checks the session after wake and can render again after a page reload. Space constraints and drafts may temporarily hide the label.

If Pulse closes or crashes, reopen the same build from the same location while the original desktop process is still running. A local session process lets the menu reconnect. The menu will respect a manually hidden readout. Keep the session process and PulseGuard running until ChatGPT closes.

A normal desktop launch has no Pulse connection. After quitting ChatGPT, moving or upgrading Pulse, or losing the underlying pipe, use the manual steps above. If the session process cannot start, Pulse can still use its direct pipe for this run, without restart recovery. Reconnection never starts or quits ChatGPT on its own.

The layout and recovery paths were tested in an isolated Electron fixture. This integration is experimental and desktop builds can differ. See [security and compatibility](SECURITY.md).

## Local data and limitations

Pulse looks for uncompressed `sessions/**/rollout-*.jsonl` and `session_index.jsonl` in `~/.codex` or the launching process's `CODEX_HOME`. It reads the desktop theme from `config.toml`. Sessions without local usage events may have missing readings. For the previous seven days only, Pulse can read matching .jsonl.zst archives using an optional local zstd installation. Plain journals take precedence. Unavailable, damaged and oversized archives are skipped. The app has no analytics or cloud upload. Review [data handling and troubleshooting](SECURITY.md) before sharing diagnostics.

Codex Pulse is a community project, unaffiliated with OpenAI. [MIT license](LICENSE).
