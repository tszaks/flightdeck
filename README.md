<div align="center">
  <img src="Assets/AppIcon.png" alt="Flightdeck icon" width="116">
  <h1>FLIGHTDECK</h1>
  <p><strong>Where everything takes off.</strong></p>
  <p>A native macOS launcher for searching your Mac and working with an optional AI copilot.</p>
  <p><a href="#quick-start">Quick start</a> · <a href="docs/Guide.md">User guide</a> · <a href="Settings.md">Settings</a> · <a href="CONTRIBUTING.md">Contribute</a></p>
  <img src="docs/discovery-dark.png" alt="Flightdeck searching for Atlas across two example browser tabs" width="680">
</div>

## Quick start

[**Download Flightdeck 0.1.0 for Mac**](https://github.com/tszaks/flightdeck/releases/download/v0.1.0/Flightdeck-0.1.0.dmg) · [Release notes and checksum](https://github.com/tszaks/flightdeck/releases/tag/v0.1.0)

Requires **macOS 26 or later** on Apple silicon or Intel. Open the signed and notarized disk image, drag Flightdeck to Applications, and launch it from there. No developer tools or AI account are needed for local search.

Press **⌥ Space**. Try `act mon`, `15 km to mi`, or `timer 15m`. Type `tools` to explore. Flightdeck lives in the menu bar and leaves Spotlight’s ⌘ Space shortcut alone.

Hold your launcher modifier and tap Space twice to [message Finn](docs/Guide.md). If you configured a Photon home contact, this continues the same private conversation through Hermes.

### Build from source

Use Xcode 26 or later. The build uses SwiftUI and AppKit without third-party Swift packages.

```sh
git clone https://github.com/tszaks/flightdeck.git
cd flightdeck
bash scripts/build.sh
open dist/Flightdeck.app
```

## One field, two ways to work

**Search locally.** Launch apps, find files and folders, switch windows, preview a document, or browse your recent captures. The launcher learns from your picks. Typing a search stays on your Mac.

**Ask Finn.** With [Hermes Agent](https://github.com/NousResearch/hermes-agent) configured, press Tab to ask a question. When nothing matches, the field shows **Finn ↩** and Return submits. When a result is selected, Return opens it. Keep working while a request runs and come back to an answer, chart, checklist, or approval request.

<p align="center">
  <img src="docs/checklist-dark.png" width="48%" alt="Interactive launch checklist with progress">
  <img src="docs/okay-needed-light.png" width="48%" alt="Explicit approval request awaiting a typed response">
</p>

The screenshots use sample data. Actual results depend on the apps, permissions, and integrations available on your Mac.

| Shortcut | Action |
| --- | --- |
| ⌥ Space | Show or hide Flightdeck |
| ↑ ↓ · Return | Select and open a result |
| ⌘ K · ⌘ Y | File actions · Quick Look |
| ⌘ R | Message Finn from search |
| ⌘ M | Open the linked chat in Messages |
| ⇧ Return | Insert a line break in the linked chat |
| ⌘ F | Search apps, files, tabs and conversations |
| ⌘ J | Choose context to share with Finn |
| ⌘ N · ⌘ B | New task · Activity |
| ⌘ ⇧ V | Clipboard history, opt-in |
| Esc | Back or hide |

## Optional integrations

- **Finn** uses a local `hermes` executable and a profile named `finn`. Configure your own provider and tools. The app expects stream JSON, session resume, and a compatible local gateway for inline approvals. See [backend requirements](docs/Guide.md#backend-and-checks).
- **Browser tabs** use Aside by default. Enable **Include tabs outside Aside** in Settings for Safari, Chrome, Brave and Edge.
- **Music** uses [spot](https://github.com/tszaks/spotify-cli) for Spotify Connect when installed. Otherwise, it controls Spotify or Apple Music through macOS Automation. Type `spotify` or `apple music` to pick a player.
- **Tray** opens right in the search bar with ⌘J. Select screenshots and AirDrops to attach to your question. Flightdeck reads [Tray for Mac](https://github.com/zachpogrob/tray-mac) capture history on request. Tray is installed separately. The On Disk filter can also find older originals in your Mac’s screenshot folder without keeping another copy.
- **Settings** reload from `~/Library/Application Support/Flightdeck/settings.json`. See the [versioned settings reference](Settings.md) for shortcuts, appearance and search scopes.

## Privacy

Ordinary search requires no AI account. In [linked iMessage mode](docs/Guide.md), optional Full Disk Access lets Flightdeck read the verified chat from the Mac’s Messages database. It falls back to Hermes history without that permission. Microphone access is requested only when you choose Audio. Weather and currency tools contact their providers when invoked. Asking Finn can send questions and selected context to your configured provider. Avoid secrets in prompts and saved shortcuts. Clipboard history is off by default and kept in memory when enabled. Read the [permissions guide](docs/Guide.md#permissions) before enabling integrations.

## Development

Run `bash scripts/test.sh` for offline checks or `bash scripts/soak.sh` for the extended suite. See [Contributing](CONTRIBUTING.md) for the project layout and testing conventions.

[MIT license](LICENSE)
