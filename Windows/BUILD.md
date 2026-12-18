# Windows local development

Use the .NET 10 SDK. Run the following commands from the repository root. The Windows app targets Windows 11 x64 and can be cross-compiled on a Mac. The core and its test harness run on either OS.

```sh
dotnet run --project Windows/Pulse.Tests -c Release
dotnet publish Windows/Pulse.Windows -c Release -r win-x64 --self-contained true -p:PublishSingleFile=true -p:IncludeNativeLibrariesForSelfExtract=true -p:EnableCompressionInSingleFile=true -p:DebugType=none -p:DebugSymbols=false -o .build/windows-x64
```

The output includes CodexPulse.exe, the MIT license and a Chinese user guide. This is an unsigned portable preview. The executable bundles its own runtime and extracts native libraries on first use. No administrator privileges or separate .NET installation are required.

With Node 22+, Google Chrome and the repository's npm dependencies installed, run `npm test -- --windows` to exercise the embedded display operations in a local HTML fixture at several zoom levels. The .NET tests create temporary journals and a synthetic loopback listener. They never use the real desktop or real Codex history.

## Windows device checks still required

- Verify the executable version and launch on a clean Windows 11 x64 account. Check both launch orders, with and without a compatible connection. With no endpoint, the tray should show a waiting state and continue to refresh.
- Use a supported, already authorized desktop connection. Confirm the label appears once between permissions and model, speed alone is graded, drafts and actions are untouched, and narrow layouts hide secondary values. Test both desktop appearances, multiple windows, a real page reload and 100–200% display scaling.
- With a uniquely matched active test session, check a long reply with sparse usage updates. The composer can show ≈ when assistant output grows. Pause and switch sessions to check that the estimate expires and never carries over. Confirm the tray stays log-based, and completion replaces the estimate with a neutral turn average when enough data is available.
- Check sleep, unlock, desktop updates, independent Pulse restarts and lost listeners. Reconnection must verify the new endpoint. Multiple Pulse instances must not duplicate the tray or label.
- Disable inline display during an update. Confirm the label is removed, the tray still works, and an abrupt exit leaves no permanent label. Verify login startup only after opting in, then turn it off and exit.
- Keep test data local. Never include real journals, account details or command lines in reports.
