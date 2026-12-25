# Codex Pulse 1.9.0

[简体中文](README.zh-CN.md) · [Contributing](CONTRIBUTING.md) · [Privacy and security](SECURITY.md) · [MIT](LICENSE)

## Find your biggest conversations

Click the waveform for today's and this month's tokens and estimated USD. Open the usage card to explore the dashboard in a separate window on macOS or Windows. The inline readout stays unchanged.

<img src="docs/dashboard-en.png" width="900" alt="Sample usage dashboard with daily, monthly and yearly estimates, a trend, token breakdown and rankings">

- Compare periods and drill down from year to month to day in your local time zone. The first pass starts with recently modified journals. Partial coverage and unreadable records are marked.
- Open a project to see its most active conversations. Each conversation includes its subtasks once. Expand the row to see the parent and each task's share.
- Reassign one or many conversations locally, including their history. Reset a manual assignment to use local Codex project metadata and unambiguous directory matches. Uncertain items remain unassigned.
- Switch between all tokens and uncached input plus output. Input already includes cached tokens. Output already includes reasoning. Net mode also excludes the cached input charge.
- Cost analysis uses one [rate table](Engine/cost.go) based on [published Standard USD rates](https://help.openai.com/en/articles/20001415-chatgpt-rate-card-for-enterprise-usd-pricing) for the entire history. Unknown models appear as unpriced or partially priced. Figures are estimates for comparison only. Actual billing, subscription limits and other devices' activity can differ.

The shared engine reads local usage deltas in plain and compressed journals, including archived sessions. It reconciles split files and recognized copies. Unverifiable baselines are skipped. A report is assigned to the local calendar date of its timestamp.

In Settings, review update notes, check manually or disable the default 24-hour check for [stable releases](https://github.com/leondubayifang-cmd/codex-pulse/releases/latest). Download and installation require confirmation. Only Pulse restarts. Use the manual link if verification or installation is unavailable. Wait until a private desktop session ends before replacing Pulse.

## Reading the speed on macOS and Windows

| Composer | What it means |
| --- | --- |
| **23.4 tok/s** | A rolling rate from at least two consecutive usage intervals of up to 12 seconds each. The newest report is at most 8 seconds old. |
| **≈23.4 tok/s** | When reports are sparse, Pulse estimates the rate from visible reply growth. Otherwise it can use the most recent positive output interval, up to 30 seconds long and at most 12 seconds old. |
| **Waiting for output** | The turn is active but there is no fresh reading. This is common during tool calls or pauses. |
| **Avg** | Reported tokens for the turn divided by elapsed time, including tool waits, through completion or cancellation. A dash means there was no reliable average. |

The composer can estimate visible output only when the window title uniquely matches an active local session. Pinned sessions and Total mode use log readings only. Character counts are approximate and vary with language, code and rendering speed. Very short replies can finish between samples. Menu, tray and historical comparisons use local logs only. The page never sends reply text to Pulse.

## Windows 11 x64 preview

The [Windows build](Windows/BUILD.md) includes a bilingual tray menu, three local metrics and automatic reconnection. The tray works independently. The inline readout defaults to reusing a verified local connection. If a normal launch offers none, fully quit the desktop app and choose **Set up** in the tray. After confirmation, the Store app opens once with a random loopback debugging port. Use only on a trusted device and quit the desktop app to close the port. End-to-end Windows validation is pending. [Windows guide in Chinese](Windows/README.zh-CN.md)

## macOS

See how fast Codex is responding, how many tokens a turn used, and how much input came from cache. Codex Pulse is an independent macOS menu bar app built with SwiftUI and AppKit. Use English or Simplified Chinese. Right-click the waveform and choose **语言 · Language** to override the system language.

<p align="center"><img src="docs/menu-en.png" width="360" alt="Sample Mac menu with live metrics, a two-minute trend, today and month totals and estimated costs"></p>

The menu works on its own with local Codex session logs. The optional inline readout first checks for an existing local desktop connection. All previews use fictional data.

## Build and run on macOS

Use macOS 14 or later with Swift 6. The engine uses Go 1.26. If Go is missing, the packaging script downloads a temporary SDK from go.dev, checks its SHA-256 digest and removes the SDK after the build. Install Apple's Command Line Tools with `xcode-select --install` if needed. From the extracted source directory, run

```sh
./scripts/package.sh
open ".build/package/Codex Pulse.app"
```

The build produces an ad hoc signed app for local use. To keep it, quit Pulse and move the app from `.build/package` to your Applications folder. The app has no external Swift dependencies. Node.js is only needed for the browser tests.

1. Run a Codex task that writes local session logs. Click the waveform in the macOS menu bar.
2. Click **Details** for the seven-day comparison, speed bands and full token breakdown. Click the pin icon to follow one session. Without a window match, Pulse normally follows the most recently active local main session.
3. Right-click the waveform to choose a session (**Follow session**), change the rate metric (**Rate metric**), choose **Open at login** or quit (**Quit Codex Pulse**).

Click the sun or moon in the top right to switch the Pulse menu between light and dark. Pulse saves your choice locally without changing ChatGPT or macOS. To restore automatic appearance, right-click the waveform and select **Appearance → Follow Desktop**.

In **Details**, click a card heading to reveal its breakdown. Open **This turn** for exact token counts, **Today** for historical medians and sample counts, or **Usage limits** for reset times. Opening one card closes the previous one. Switching between **Output** and **Total** updates the speed reading, chart and optional inline readout together.

<p align="center"><img src="docs/details-en.png" width="360" alt="Output speed chart, turn usage, cache hit rate, daily medians and remaining limits shown as flat cards"></p>

## Read the numbers

| Metric | Orange | Green | Blue |
| --- | --- | --- | --- |
| Live output, default tok/s | Below 18 | 18 to under 30 | 30 or more |
| Tokens in this turn | 8M or more | 1M to under 8M | Below 1M |
| Cached share of session input | Below 90% | 90% to under 98% | 98% or more |

A turn can include multiple model calls. The cache percentage uses cumulative cached input divided by cumulative input. Low cache readings have a two-turn warm-up. A solid dot indicates a recent rolling rate. Its color changes after three consecutive new samples in a different band. Estimates use the current band immediately and do not count toward that change. Turn averages are neutral.

**Was today slow?** Pulse compares median output across completed turns for the same model and reasoning effort. A verdict needs at least five qualifying turns across two sessions today and ten turns over the preceding seven calendar days. With enough history, the live thresholds can move up to 20%. Tool waits, workload and network conditions all affect observed speed. This is a personal baseline, independent of service availability.

**Time to first token** is graded separately using the same sample minimums. A wait at or below 80% of its own seven-day median is faster. A wait above 120% is slower only if the last three waits also exceed that threshold. A long initial wait can coexist with fast output.

**Last reported limits** shows the latest local Codex report with its timestamp and reset time when available. Other activity may have changed the remaining allowance since then. Readings at least 15 minutes old are dimmed. A passed reset time or a clock mismatch is marked separately. Token counts cannot tell you the current account balance.

## Optional composer display

<img src="docs/composer.png" width="774" alt="Sample composer with blue output speed, neutral turn usage and a neutral cache percentage">

Pulse can place a temporary readout between permissions and the model picker without an overlay. Only output speed and its dot change color. The other two values keep the toolbar color. Readings collapse in narrow layouts and move out of the way of drafts.

### Open Codex directly

New installations enable **Show usage in composer** by default. Upgrades preserve explicit choices. Right-click the waveform and uncheck this option to remove the readout and stop composer queries. Choose **Open at login** to start Pulse at sign-in. Start Pulse and the desktop app in either order. If the signed desktop already provides a verified local connection, Pulse attaches without a restart. The menu shows **Composer connected · existing local link**.

For an installation in your personal Applications folder, run `"$HOME/Applications/Codex Pulse.app/Contents/MacOS/CodexPulse" --login-status` to check the login item. Use `--enable-login-item` to request registration explicitly. If the result is `approval-required`, review Login Items in System Settings. Normal launches leave this setting unchanged.

Pulse verifies the running app and its local listener directly. It needs no skin utility, scans no ports and never changes launch settings. A standard launch may provide no usable connection. In that case the menu keeps working while Pulse waits.

### When there is no existing connection

**Check composer again** only retries verification. Pulse never schedules a restart after you quit. When ChatGPT is closed, the separate **Advanced** menu still offers a manually confirmed private pipe. This mode opens no network port. Keep its session process and PulseGuard running until ChatGPT closes.

### Automatic recovery

- Pulse checks when the desktop launches, returns to the foreground or wakes. It remounts readings after page reloads and toolbar replacements. After eight consecutive toolbar misses, the menu shows a notice and keeps checking. Transient failures retry after 1, 2 and 4 seconds, then every 4 seconds. Automatic checks never start or quit the desktop app.
- Reopening Pulse rechecks the local listener. Rejoining a private pipe requires the same build at the same path and the original desktop and session processes. After an update or a lost pipe, a new manual connection may be needed.
- A sole desktop window stays ready while covered. With multiple windows, Pulse prefers the focused visible window. Drafts and narrow layouts can temporarily hide readings.

The layout and recovery paths were tested in an isolated Electron fixture. This integration is experimental and desktop builds can differ. See [security and compatibility](SECURITY.md).

## Local data and limitations

Pulse looks for uncompressed `sessions/**/rollout-*.jsonl` and `session_index.jsonl` in `~/.codex` or the launching process's `CODEX_HOME`. It reads the desktop theme from `config.toml`. Sessions without local usage events may have missing readings. For the legacy seven-day speed comparison, Pulse can read matching .jsonl.zst archives using an optional local zstd installation. The independent dashboard includes its own decoder. For the speed comparison, plain journals take precedence. Unavailable, damaged and oversized archives are skipped. The app has no analytics or cloud upload. Review [data handling and troubleshooting](SECURITY.md) before sharing diagnostics.

Codex Pulse is a community project, unaffiliated with OpenAI. [MIT license](LICENSE).
