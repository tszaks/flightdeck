# Contributing to Flightdeck

Start with a focused change and describe the behavior a Mac user should see. Include a regression test for a bug fix. For visible changes, share light and dark screenshots using sample content.

## Project map

- `Sources/Main.swift` and `Sources/Panel.swift` manage the menu bar, hotkey and launcher window.
- `Sources/Model.swift`, `Sources/Search.swift` and `Sources/Discovery.swift` coordinate input, ranking and results.
- `Sources/Commands.swift` and `Sources/Utilities.swift` define native tools.
- `Sources/Finn.swift` and `Sources/controls.py` integrate with a separately installed Hermes runtime.
- `Tests/` contains the offscreen Swift harness, Python gateway fixtures and seeded stress scenarios.

## Before opening a pull request

Use macOS 26+, Xcode 26+, and Python 3. Run these commands from the repository root.

```sh
bash scripts/test.sh
bash scripts/build.sh
```

For search, keyboard and concurrency changes, run `bash scripts/soak.sh`. It includes the normal test suite. Reports are written to `dist/proof/`. Counts include repeated assertions across scenarios.

Keep ordinary searches local. Tests should use injected services, temporary files and isolated clipboard fixtures. Never bypass approvals. Keep personal settings, credentials, production prompts, user filenames and unreviewed screenshots out of commits and issues.

See the [distribution guide](docs/Distribution.md) for the separate Developer ID signing and notarization workflow. Local builds and tests need no distribution credentials.
