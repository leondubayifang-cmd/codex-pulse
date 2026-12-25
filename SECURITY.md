# Privacy and security

## What Pulse reads

- Local Codex journals can contain prompts, responses, file paths and tool output. Pulse processes them locally for usage events, timing, model and reasoning settings, session metadata and limits.
- Session titles come from `session_index.jsonl` and may be visible in the menu. The app reads `config.toml` for appearance. Preferences such as a pinned session ID and a Pulse-only appearance override are stored in macOS user defaults.

## Statistics and updates on both platforms

PulseStats reads regular rollout files in `sessions` and `archived_sessions`, including zstd archives. It reads selected columns of the local Codex state database in read-only mode and local project mappings from `.codex-global-state.json`. It never writes to these sources. The history decoder is built in, with a 128 MiB zstd window limit and a 2 GiB decompression limit per archive. A skipped or uncertain record can reduce coverage.

The helper stores a SQLite index under `~/Library/Application Support/Codex Pulse/profiles` on macOS or `%LOCALAPPDATA%\Codex Pulse\profiles` on Windows, separated by the local Codex home path. The index includes numeric events, timestamps, model and thread identifiers, task labels, workspace paths, manual assignments and preferences. It does not store prompt or response bodies. Titles may still contain private text. The database uses ordinary local filesystem protections. To remove the index, quit Pulse and remove the relevant profile folder. This also clears manual project assignments and the net display preference.

The native menu and local dashboard use private pipes to the bundled helper. No new listener is created. The dashboard uses the packaged document in a native web view, with external page loads blocked. On Windows, WebView2 maintains its own browser data.

By default the helper requests the latest stable release metadata from GitHub every 24 hours. Disable automatic checks in Settings. Manual checks still work. GitHub receives normal HTTP metadata, including the network address. No accounts, credentials, local records, project labels or usage are included. Update preferences and the most recent result, including release notes, are saved in `updates.json` beside the profiles directory.

Native confirmation is required before downloading and installing an update. The helper checks the fixed repository, platform, version, GitHub asset digests, SHA256SUMS.txt, ZIP contents and local executable layout before replacement. A failed startup triggers a rollback attempt. The checks rely on GitHub and the repository owner's release account. macOS packages are ad hoc signed and Windows builds are unsigned. No separate publisher certificate authenticates these builds. Do not install a package from an untrusted source. Exit private desktop sessions normally before changing the installed Pulse build.

### Inline speed estimation on both platforms

While the composer is enabled, a unique active session match can supply a numeric turn start time and speed thresholds to the renderer. In output mode the page can locally count characters in the latest recognized assistant reply. It excludes editable fields, user messages, hidden elements and recognized tool controls. The estimator keeps a weak reference to the reply node, timing and numeric samples in memory. It does not copy reply text into the label, send it to the native app, write it to disk or upload it. Disabling the composer removes this sampler along with the readout. The native menu, tray, usage totals, cache and historical comparisons do not use page estimates.

## Windows preview

The tray reads local uncompressed usage journals and the session index. The inline option is on by default. Disable it in the tray to remove the label and stop discovery. Windows checks the signed Store package identity, current user, session, executable, process creation time and loopback listener ownership. A local WMI query reads the verified process's launch arguments. For an explicitly requested dynamic port, Pulse checks the first line of a fresh local Chromium port file. Default locations include the integrated desktop's `Codex\web\Codex` profile and its MSIX mirror. Missing package identity can trigger a diagnostic but never authorizes a connection. No credentials or session titles are sent to the renderer.

**Optional Windows connection setup.** Only the tray's **Set up** button can request a one-time launch. Pulse checks for a registered Microsoft Store package and a closed desktop before and after a confirmation that defaults to No. Windows activates the package's fixed App entry with a random debugging port bound to 127.0.0.1. Normal discovery must still verify the connection. Pulse never edits shortcuts, closes the desktop or saves consent. Startup, retry and wake events only check existing connections.

Use this option only on a trusted device. Other local programs may be able to read conversations or control the desktop through the debugging port. **Fully quit ChatGPT / Codex to close the port.** Turning off the readout or quitting Pulse leaves the desktop listener running.

Settings are saved under the current user's `Software\CodexPulse` registry key. Login startup is opt-in and adds a Run entry for Pulse only. Turn it off before moving or deleting the portable executable.

## Optional desktop integration on macOS

The menu reads local logs with no telemetry or cloud sync. Composer display is on by default on clean installs. Right-click the waveform to disable automatic reuse of an existing local desktop connection. Explicit opt-outs are preserved. The debugging protocol is privileged. Only use builds you trust.

### Existing connections

Pulse checks the running desktop's production signature, executable path, user and process start time. It examines the desktop's launch arguments for an explicit debugging port and confirms that the same process owns a loopback listener. For an explicitly requested dynamic port, Pulse reads only the first line of a fresh DevToolsActivePort file in a local, user-owned profile. It still verifies the running desktop and listener ownership. Pulse never scans ports, reads a skin utility's configuration or enables a network listener. An existing listener belongs to the desktop. Disabling Pulse does not close that listener or prevent other local software from reaching it.

Discovery uses HTTP on 127.0.0.1 and accepts only matching page WebSocket addresses on the same port. Both connections refuse redirects and use ephemeral sessions without credentials or cookies. The discovery response can contain page metadata. Pulse filters it in memory, excludes detached and overlay pages and rechecks the document location before each display operation. It reads window title and focus to select a conversation and renders formatted metrics using the bundled Composer.js. It does not change the installed desktop files.

### Private connection

With explicit confirmation, Pulse verifies its packaged helper and opens the signed production ChatGPT app with a private debugging pipe. This advanced option is available only when the desktop is closed. Retry and wake events never start, stop or schedule a desktop launch.

A manually opened desktop session can keep one extra instance of the Pulse executable running in the background. It holds the private pipe until the desktop process ends. A local Unix socket in the user's private temporary directory carries bounded, typed messages for window selection, status, label updates and removal. Both peers verify the user and the running code's hash and executable path using the kernel's peer audit token. The local protocol has no operation to launch a desktop, relay scripts, or return raw desktop descriptors. It opens no IP listener and saves no titles or usage payloads to the socket path.

When the menu exits or disconnects, the session process detaches from the page. The same Pulse build at the same location can rejoin this session. Use **Show usage in composer** to hide the display and stop queries. Updates, a move to a different path, an unavailable session process or a lost pipe can require a new manual connection. Automatic retries never start or terminate the desktop.

PulseGuard separately holds duplicate descriptors until ChatGPT closes. It does not read or relay page data. Some desktop runtimes may quit if all pipe holders disappear. Avoid force-stopping these processes while working. To end the session, quit ChatGPT normally.

## Optional compressed history for the legacy seven-day speed comparison

- Compressed history uses an optional local zstd executable from standard system or Homebrew locations. Pulse sends a regular file to the decoder over standard input, reads up to 128 MiB of decompressed output per archive, and skips compressed inputs over 32 MiB. No uncompressed copy is saved. Neither live readings nor quota data come from these archives.

## Report an issue safely

For vulnerabilities, use **Security → Report a vulnerability** on GitHub if available. If private reporting is unavailable, open an issue asking for a private contact channel without including vulnerability details.

For ordinary bugs, use a fictional session or a minimal synthetic example. Remove titles, usernames, home paths, account details and private code from screenshots. Never attach raw journals, configuration files, debugging targets, authentication data, crash dumps or the contents of your Codex home directory.
