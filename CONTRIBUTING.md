# Contributing to Codex Pulse

Issues and pull requests are welcome in English or Chinese. Include reproducible steps, the macOS and desktop versions, and whether the issue affects the menu, composer or both. Follow [the privacy guidance](SECURITY.md) when preparing examples.

## Develop locally

Use macOS 14 or newer with Swift 6 and Go 1.26. Windows builds also require the .NET 10 SDK. For the optional composer tests, install Node.js 22 and Google Chrome. The npm lockfile pins Playwright for tests only.

```sh
./scripts/test.sh
./scripts/test-launch.sh
npm ci --ignore-scripts --no-audit --no-fund
npm test
node scripts/test-dashboard.cjs
(cd Engine && go test ./... && go vet ./...)
dotnet run --project Windows/Pulse.Tests -c Release
./scripts/package-windows.sh
./scripts/package.sh
```

The Swift tests use local fixtures. The launcher test runs a mock desktop and checks descriptor handling and process lifetime. Browser tests render a synthetic composer in headless Chrome and check layout, draft avoidance, accessibility labels, grade colors and cleanup. They need no Codex login or active debug session. The package script builds the icon, bundles the script and verifies the ad hoc signature.

## Where to make changes

- `Sources/PulseCore` contains event parsing, session selection, performance comparisons, quotas and desktop validation.
- `Sources/CodexPulse` contains the menu bar UI, preferences and local desktop connection.
- `Sources/PulseLaunch` and `Sources/PulseGuard` manage private descriptors and their lifetime.
- `Engine` owns shared accounting and the local SQLite index. `Engine/updates` owns version checks and confirmed installation. Go dependencies are locked via `go.sum`.
- `Resources/Dashboard.html` is the offline dashboard used by both native hosts. `scripts/test-dashboard.cjs` uses synthetic data.
- `Windows` contains the notification area app, WebView2 host and .NET tests.
- `Resources/Composer.js` positions the inline label without moving toolbar controls.
- `Tests/PulseCoreTests` and `scripts/test-composer.cjs` contain regression tests.

Add a failing test for a bug before fixing it. Keep session data synthetic. For UI changes, check narrow layouts, light and dark appearance, and the disconnected state. Confirm that menu-only use still works. Run the checks above and describe any gaps in your pull request.
