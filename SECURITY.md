# Privacy and security

## What Pulse reads

- Local Codex journals can contain prompts, responses, file paths and tool output. Pulse processes them locally for usage events, timing, model and reasoning settings, session metadata and limits.
- Session titles come from `session_index.jsonl` and may be visible in the menu. The app reads `config.toml` for appearance. Preferences such as a pinned session ID are stored in macOS user defaults.
- The optional composer bridge reads `~/Library/Application Support/CodexDreamSkinStudio/state.json`. It checks the active session, host process ID, port range, target type, page URL and loopback WebSocket address. These checks limit accidental connections. A local debugging endpoint remains privileged.

## What leaves the process

The app has no telemetry, remote account API or cloud sync. With composer display enabled, Pulse uses HTTP and WebSocket on `127.0.0.1` to reuse a running Dream Skin connection. It queries the page title and focus for session selection, then runs the bundled `Resources/Composer.js` with formatted metrics and display flags. The script checks layout and inserts a temporary label. Pulse does not start a debugger, modify the desktop app bundle or change skin files.

Disable **Show usage in composer** in the waveform menu to disconnect. The label also expires after roughly eight seconds without updates. The menu works from local logs. If the wrong session appears, choose it under **Follow session** and pin it. If an update makes the connection stale, use the menu until a trusted, compatible Dream Skin session is available. Avoid exposing any debugging port to the network.

## Optional integrations in 1.6

- New installations use the menu bar by default. Pulse retries existing connections only when the composer option is on. A stale process or a mismatched desktop version prevents connection. The menu continues to use local logs.
- **Retry only** does not launch Dream Skin. **Use Dream Skin…** is a separate user action. For a verified 1.5.26 bundle in /Applications, Pulse checks the code hashes and sealed resources, then requests Dream Skin’s interactive menu action. Dream Skin can reapply a theme and ask to restart ChatGPT. Save active work before confirming. Other builds must use their own menu. Pulse never passes an automatic restart option.
- Compressed history uses an optional local zstd executable from standard system or Homebrew locations. Pulse sends a regular file to the decoder over standard input, reads up to 128 MiB of decompressed output per archive, and skips compressed inputs over 32 MiB. No uncompressed copy is saved. Neither live readings nor quota data come from these archives.

## Report an issue safely

For vulnerabilities, use **Security → Report a vulnerability** on GitHub if available. If private reporting is unavailable, open an issue asking for a private contact channel without including vulnerability details.

For ordinary bugs, use a fictional session or a minimal synthetic example. Remove titles, usernames, home paths, account details and private code from screenshots. Never attach raw journals, configuration files, debugging targets, authentication data, crash dumps or the contents of your Codex home directory.
