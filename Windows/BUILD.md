# Windows local development

Use the .NET 10 SDK, Bash and Go 1.26. Run the following commands from the repository root. The Windows app targets Windows 11 x64 and can be cross-compiled on a Mac. The core and its test harness run on either OS.

```sh
dotnet run --project Windows/Pulse.Tests -c Release
./scripts/package-windows.sh
```

These commands build a local development copy. Keep `PulseStats.exe` alongside `CodexPulse.exe`, the combined `LICENSE` and `README.zh-CN.md`. Only launch `CodexPulse.exe`. It starts the helper without arguments and exchanges UTF-8 JSON lines over private pipes. The helper inherits `CODEX_HOME`. Before testing, use a separate test account and an absolute path to synthetic journals.

The unsigned x64 host includes .NET, the WebView2 SDK assemblies and loader, and the embedded dashboard document. Native libraries extract on first use. The interactive dashboard additionally requires the Microsoft Edge WebView2 Runtime. A native fallback preserves update access when the runtime is unavailable. The host serves the single embedded page from memory, blocks navigation and external resources, and uses typed WebView messages. Only a manual request to open the releases page starts the default browser.

With Node 22+, Google Chrome and the repository's npm dependencies installed, run `npm test -- --windows` to exercise the embedded display operations in a local HTML fixture at several zoom levels. The .NET tests use temporary journals, a synthetic loopback listener and a child process fixture for UTF-8 pipe and exit behavior. They never use the real desktop or real Codex history.

## Windows device checks still required

- Check **Set up** with the Store app closed. Choose No first and confirm nothing launches. Reopen setup, choose Yes and verify one Store desktop with a random loopback port and a connected composer. Confirm that an already running desktop, including a direct EXE launch without package identity, only shows guidance. Repeat with the desktop starting during the prompt. Retry, sign-in and resume must never launch the desktop. Quit the desktop and check that the listener closes.
- Verify the executable version and launch on a clean Windows 11 x64 account. Check both launch orders, with and without a compatible connection. With no endpoint, the tray should show a waiting state and continue to refresh.
- Use a supported, already authorized desktop connection. Confirm the label appears once between permissions and model, speed alone is graded, drafts and actions are untouched, and narrow layouts hide secondary values. Test both desktop appearances, multiple windows, a real page reload and 100–200% display scaling.
- With a uniquely matched active test session, check a long reply with sparse usage updates. The composer can show ≈ when assistant output grows. Pause and switch sessions to check that the estimate expires and never carries over. Confirm the tray stays log-based, and completion replaces the estimate with a neutral turn average when enough data is available.
- Check sleep, unlock, desktop updates, independent Pulse restarts and lost listeners. Reconnection must verify the new endpoint. Multiple Pulse instances must not duplicate the tray or label.
- Disable inline display during an update. Confirm the label is removed, the tray still works, and an abrupt exit leaves no permanent label. Verify login startup only after opting in, then turn it off and exit.
- Confirm the tray shows day and month totals during indexing, with partial and unknown-price markers. Check both languages, themes, DPI scaling and the net toggle. Reopen the dashboard repeatedly, navigate to settings from the tray and check that only one window is present. Verify project overrides survive restart.
- Check the unavailable-helper state and the WebView2 fallback separately. Both should leave the composer and tray responsive. Test automatic checks off, update badge, canceling the native confirmation, manual recovery and a validated local update on a disposable test installation. Verify that only Pulse relaunches.
- Keep test data local. Never include real journals, account details or command lines in reports.
