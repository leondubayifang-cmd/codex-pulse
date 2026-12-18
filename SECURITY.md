# Privacy and security

## What Pulse reads

- Local Codex journals can contain prompts, responses, file paths and tool output. Pulse processes them locally for usage events, timing, model and reasoning settings, session metadata and limits.
- Session titles come from `session_index.jsonl` and may be visible in the menu. The app reads `config.toml` for appearance. Preferences such as a pinned session ID are stored in macOS user defaults.

## Optional desktop integration

Pulse works from local logs with no telemetry or cloud sync. It can open the signed production ChatGPT app with a private debugging pipe after explicit confirmation. If the desktop is already running, a one-time request can wait up to two minutes for you to quit it. Pulse never terminates it. Standard desktop launches do not provide this connection.

The debugging protocol is privileged. Only use builds you trust. Pulse validates the desktop identity and its own packaged helper, starts a new process with anonymous local descriptors and opens no listening port. It selects main app pages, checks their location again before rendering, reads window title and focus, and uses the packaged Composer.js to display formatted metrics. It neither changes the installed desktop files nor forwards arbitrary commands from other apps.

Use **Show usage in composer** to hide the label and stop querying the window without closing the connection. PulseGuard holds duplicate descriptors until ChatGPT closes. It does not read or relay page data. Some desktop runtimes may quit if all pipe holders disappear, so do not force-stop both processes while working. Restarting Pulse cannot recover an existing pipe. To end the connection, quit the desktop normally.

## Optional compressed history

- Compressed history uses an optional local zstd executable from standard system or Homebrew locations. Pulse sends a regular file to the decoder over standard input, reads up to 128 MiB of decompressed output per archive, and skips compressed inputs over 32 MiB. No uncompressed copy is saved. Neither live readings nor quota data come from these archives.

## Report an issue safely

For vulnerabilities, use **Security → Report a vulnerability** on GitHub if available. If private reporting is unavailable, open an issue asking for a private contact channel without including vulnerability details.

For ordinary bugs, use a fictional session or a minimal synthetic example. Remove titles, usernames, home paths, account details and private code from screenshots. Never attach raw journals, configuration files, debugging targets, authentication data, crash dumps or the contents of your Codex home directory.
