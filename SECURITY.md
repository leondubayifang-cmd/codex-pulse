# Privacy and security

## What Pulse reads

- Local Codex journals can contain prompts, responses, file paths and tool output. Pulse processes them locally for usage events, timing, model and reasoning settings, session metadata and limits.
- Session titles come from `session_index.jsonl` and may be visible in the menu. The app reads `config.toml` for appearance. Preferences such as a pinned session ID are stored in macOS user defaults.
- The optional composer bridge reads `~/Library/Application Support/CodexDreamSkinStudio/state.json`. It checks the active session, host process ID, port range, target type, page URL and loopback WebSocket address. These checks limit accidental connections. A local debugging endpoint remains privileged.

## What leaves the process

The app has no telemetry, remote account API or cloud sync. With composer display enabled, Pulse uses HTTP and WebSocket on `127.0.0.1` to reuse a running Dream Skin connection. It queries the page title and focus for session selection, then runs the bundled `Resources/Composer.js` with formatted metrics and display flags. The script checks layout and inserts a temporary label. Pulse does not start a debugger, modify the desktop app bundle or change skin files.

Disable **在输入栏显示用量** in the waveform menu to disconnect. The label also expires after roughly eight seconds without updates. The menu works from local logs. If the wrong session appears, choose it under **跟踪会话** and pin it. If an update makes the connection stale, use the menu until a trusted, compatible Dream Skin session is available. Avoid exposing any debugging port to the network.

## Report an issue safely

For vulnerabilities, use **Security → Report a vulnerability** on GitHub if available. If private reporting is unavailable, open an issue asking for a private contact channel without including vulnerability details.

For ordinary bugs, use a fictional session or a minimal synthetic example. Remove titles, usernames, home paths, account details and private code from screenshots. Never attach raw journals, configuration files, debugging targets, authentication data, crash dumps or the contents of your Codex home directory.
