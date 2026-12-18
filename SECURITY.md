# Privacy and security

## What Pulse reads

- Local Codex journals can contain prompts, responses, file paths and tool output. Pulse processes them locally for usage events, timing, model and reasoning settings, session metadata and limits.
- Session titles come from `session_index.jsonl` and may be visible in the menu. The app reads `config.toml` for appearance. Preferences such as a pinned session ID and a Pulse-only appearance override are stored in macOS user defaults.

## Optional desktop integration

Pulse works from local logs with no telemetry or cloud sync. It can open the signed production ChatGPT app with a private debugging pipe after explicit confirmation. If the desktop is already running, a one-time request can wait up to two minutes for you to quit it. Pulse never terminates it. Standard desktop launches do not provide this connection.

The debugging protocol is privileged. Only use builds you trust. Pulse validates the desktop identity and its own packaged helper, starts a new process with anonymous local descriptors and opens no listening port. It selects main app pages, checks their location again before rendering, reads window title and focus, and uses the packaged Composer.js to display formatted metrics. It neither changes the installed desktop files nor forwards arbitrary commands from other apps.

A manually opened desktop session can keep one extra instance of the Pulse executable running in the background. It holds the private pipe until the desktop process ends. A local Unix socket in the user's private temporary directory carries bounded, typed messages for window selection, status, label updates and removal. Both peers verify the user and the running code's hash and executable path using the kernel's peer audit token. The local protocol has no operation to launch a desktop, relay scripts, or return raw desktop descriptors. It opens no IP listener and saves no titles or usage payloads to the socket path.

When the menu exits or disconnects, the session process detaches from the page. The same Pulse build at the same location can rejoin this session. Use **Show usage in composer** to hide the display and stop queries. Updates, a move to a different path, an unavailable session process or a lost pipe can require a new manual connection. Automatic retries never start or terminate the desktop.

PulseGuard separately holds duplicate descriptors until ChatGPT closes. It does not read or relay page data. Some desktop runtimes may quit if all pipe holders disappear. Avoid force-stopping these processes while working. To end the session, quit ChatGPT normally.

## Optional compressed history

- Compressed history uses an optional local zstd executable from standard system or Homebrew locations. Pulse sends a regular file to the decoder over standard input, reads up to 128 MiB of decompressed output per archive, and skips compressed inputs over 32 MiB. No uncompressed copy is saved. Neither live readings nor quota data come from these archives.

## Report an issue safely

For vulnerabilities, use **Security → Report a vulnerability** on GitHub if available. If private reporting is unavailable, open an issue asking for a private contact channel without including vulnerability details.

For ordinary bugs, use a fictional session or a minimal synthetic example. Remove titles, usernames, home paths, account details and private code from screenshots. Never attach raw journals, configuration files, debugging targets, authentication data, crash dumps or the contents of your Codex home directory.
