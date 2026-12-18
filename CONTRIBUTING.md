# Contributing to Codex Pulse

Issues and pull requests are welcome in English or Chinese. Include reproducible steps, the macOS and desktop versions, and whether the issue affects the menu, composer or both. Follow [the privacy guidance](SECURITY.md) when preparing examples.

## Develop locally

Use macOS 14 or newer with Swift 6. For the optional composer tests, install Node.js 22 and Google Chrome. The npm lockfile pins Playwright for tests only.

```sh
./scripts/test.sh
npm ci --ignore-scripts --no-audit --no-fund
npm test
./scripts/package.sh
```

The Swift tests use local fixtures. Browser tests render a synthetic composer in headless Chrome and check layout, draft avoidance, accessibility labels, grade colors and cleanup. They need no Codex login or active debug session. The package script builds the icon, bundles the script and verifies the ad hoc signature.

## Where to make changes

- `Sources/PulseCore` contains event parsing, session selection, performance comparisons, quotas and endpoint validation.
- `Sources/CodexPulse` contains the menu bar UI, preferences and local desktop connection.
- `Resources/Composer.js` positions the inline label without moving toolbar controls.
- `Tests/PulseCoreTests` and `scripts/test-composer.cjs` contain regression tests.

Add a failing test for a bug before fixing it. Keep session data synthetic. For UI changes, check narrow layouts, light and dark appearance, and the disconnected state. Confirm that menu-only use still works. Run the checks above and describe any gaps in your pull request.
