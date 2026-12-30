# Flightdeck guide

**Option–Space** toggles the panel on the display under the pointer. Change the shortcut in the menu bar under Settings. Command–Space is opt-in. Free it in System Settings → Keyboard → Keyboard Shortcuts → Spotlight before selecting it. The app does not change macOS shortcuts. Launch with `--enable-login` once to register with macOS Login Items. Use ↑/↓ and Return to open, Command–Return to reveal an app or file, or Return to copy a calculation. Escape and clicking away hide the panel.

**Customize by asking Finn.** Type “make it bigger” or “when I type gym, open my miles log” and press Tab. Recognized customization requests include the path and [schema](../Settings.md). Name Flightdeck for clarity. Finn edits `~/Library/Application Support/Flightdeck/settings.json`, created on first launch. Existing Finnlight settings are copied on first launch without overwriting Flightdeck settings. Changes reload automatically. An invalid edit leaves the last working settings active for this run. The menu bar Settings window covers basics and Reset to defaults, which also clears custom shortcuts.

Type a shortcut word and press Return to open its destination or send its saved request. Shortcuts cannot contain executable actions. Saved requests are plain text in the file and go through the normal Finn approval flow.

**Tab** sends the current text to Finn. The empty launcher is a single field. When no strong local match remains, **Finn ↩** means Return will send. **Finn ⇥** means use Tab to send explicitly. No text is sent as you type. Type a follow-up and press Tab. Hiding preserves running work. Automatic session continuation expires after three minutes hidden, counted from completion for an active turn. Pending controls stay bound to the original session. Results remain in memory until cleared or quit. Stop terminates the local CLI. A gateway may continue accepted work. When Hermes requests input, type a listed approval choice (once or deny) or a clarification in the same field and press Return. The launcher rechecks the prompt against the session before replying. If verification fails, check Hermes directly. For ordinary answers, ⌘R keeps the answer visible while you type a reply.

Use ↑/↓ and Return on answer links and existing file paths. Copy preserves the full answer. On a file or app, ⌘K lists Open, Reveal, Copy path (⌥⌘C), Quick Look (⌘Y) and Ask Finn about this file. File questions send the path and your question only. Escape backs out of these views.

Apps are indexed at launch. File and folder search uses local Spotlight metadata in the configured folders (home by default) from two characters onward, subject to indexing and macOS privacy permissions. Ordinary search needs no Accessibility or Input Monitoring grant. Protected folders may prompt when opened. App, tool and settings pick counts persist outside the JSON file in launcher preferences. File picks are in memory. Explicit questions go in process arguments to the local Hermes CLI and are subject to its provider and history settings. Avoid including secrets.

## Inside the panel

Type `tools` and press Return for the directory. Search within a tool, use ↑/↓ and Return, ⌘R to refresh, and Escape to return. Nothing is fetched over the network as you type.

- **⌘⇧V** opens clipboard history inside Flightdeck. When enabled, Flightdeck keeps the last 30 eligible text copies in memory and clears them at quit. It skips marked private items and some likely secrets. Unmarked sensitive text may still appear. Disable and clear in the tool or Settings.
- **tray** reads [Tray for Mac](https://github.com/zachpogrob/tray-mac) history.v1 on demand. Filter, mark with Space or Shift-click, copy with ⌘C, copy a batch, or drag thumbnails. ⌘K provides file actions. Originals stay in place. Missing or changed files are skipped. Permissions for the source folders apply to Flightdeck separately. The adapter may need updating if Tray changes its storage format.
- **⌘J** opens the paperclip menu without clearing the field. Choose selected text, the current window title, or the app name. Use **⌘O** to pick a file or folder, drop one onto the field, or paste a copied file or screenshot. Remove the chip with × or Escape to keep editing the question. Screenshot files are temporary and removed on cancellation or completion. Accessibility allows selection and individual window switching. Only share trusted, non-sensitive context.
- **⌘N** starts a fresh task. **⌘B** shows other tasks. The menu icon shows running, ready and waiting states. Ask for a chart, sortable table, calendar or form. Native cards accept data only. Review drafted replies before sending. Free-form responses remain plain text.
- **⌘S** starts naming the last tool or standalone request. Type a short word and press Return. “Remember this as my weekly review” saves `weekly-review`. Local tool shortcuts run without Finn. Saved Finn requests use configured integrations and may cost tokens.
- **timer 15m**, **15 km to mi**, **downloads**, **screenshots**, **recent**, **windows**, **tabs**, **calendar**, **music**, **volume**, **wifi**, **airpods**. Calendar, protected folders, Bluetooth, Automation and Location Services for network names may need permission. Tabs and ⌘F search Aside only by default. Turn on “Include tabs outside Aside” for Safari, Chrome, Brave and Edge. Grant Automation for Aside in Permissions. Web links use the macOS default browser. Type `spotify` or `apple music` for a specific player. With [spot](https://github.com/tszaks/spotify-cli) v2 installed in ~/.local/bin, /opt/homebrew/bin or /usr/local/bin and signed in, `spotify` and `music` use Spotify Connect. If nothing is playing, explicitly choose the device on which to resume. The CLI handles credentials and sends requests to Spotify. Without spot, the desktop controls use Automation. `music` prefers a running player, with Spotify first if both are open. Grant Automation access for each player you use. Return selects play/pause, next, or previous. ⌘R refreshes track information. Password entry for Wi-Fi stays in System Settings.
- **weather** asks for a city. **weather Boston** sends the city to [Open-Meteo](https://open-meteo.com/) after Return. **100 usd to eur** retrieves a dated reference rate from [Frankfurter](https://frankfurter.dev/) and converts locally. No query or amount is sent to Finn by these tools.

## Backend and checks

Finn requires a configured `finn` profile. The launcher looks for Hermes in ~/.local/bin, the local Hermes virtual environment, /opt/homebrew/bin and /usr/local/bin.

The first chat uses `--source launcher`. On the exact unsupported-source refusal before session creation, the launcher retries with `--source cli` and keeps that label for the session. The bundled controls.py helper uses Hermes’s existing Python environment at ~/.hermes/hermes-agent/venv/bin/python and its gateway client for detached prompts only. It never submits a new turn. Changes to the gateway protocol may require updating the helper.

Run `bash scripts/test.sh` for offline tests, timings and twenty-eight offscreen SwiftUI renders in `dist/proof/`. The renders use a solid backdrop because live glass needs the window compositor. Timings cover synchronous query handling through ranked results. Idle RSS includes the test harness and hidden panel, excluding a live status item. Live shortcut registration, focus, Spaces, Finder, Settings URLs and real Hermes require manual checks.

For a live window check after the tests, run `.build/tests --live-proof` in a logged-in macOS session with screen capture access. It orders a non-key Flightdeck panel below the desktop and captures only its own window ID. It checks shadow falloff in all four corners and saves `dist/proof/live-*.png`. This opt-in check uses synthetic Finn replies and does not register shortcuts or read your settings.

## Permissions

Type `permissions` and press Return, or choose Permissions from the menu bar. Request only the features you use. macOS controls approval. Calendar requires full calendar access to read events. Accessibility is powerful and only needed for selected text and individual windows. For background clipboard history, set Flightdeck to Always Allow under Privacy & Security → Paste from Other Apps if macOS asks each time. Automation is per target app. Open the target first. Check the folders you use and press Refresh after changing access. Full Disk Access, Input Monitoring and Screen Recording are unnecessary.

## Search and context

- Press ⌘F in Flightdeck or type `find Atlas` and Return. Local results combine indexed apps, files and settings, tab titles from running supported browsers, vocabulary, and this run’s Finn history. ⌘R refreshes tabs. Titles are read through macOS Automation only when opening the search or refreshing.
- Inside that view, Tab explicitly asks Finn to search connected sources in a fresh session. Prefix a term with `mail:`, `messages:`, `slack:`, `linear:` or `chats:` to narrow the request. Coverage and links depend on Finn’s authenticated integrations. Typing never starts a connected search.
- Type `remember Atlas means my design project` and Return. The definition is stored in settings. Visible matching notes accompany the next ordinary Ask Finn request. Click a note to omit it. Type `memory` to inspect or forget terms. Never store secrets here.
- ⌘⇧J attaches the current selection from the previous app for review. It requires Accessibility and a text control that exposes the selection. An explicit question is still required.
- Corrections to app/file picks, foreground-app preferences and repeated-question hints stay in memory. Built-in tool frequency counts persist alongside app pick counts. ⌘B includes the last 20 superseded results, including checklist progress. Quitting discards history.
- Ask for a checklist, comparison, report or dashboard. Rendering depends on Finn returning a valid structured block. Unsupported responses stay plain text. Source links only open on selection.

For local installs, set `FLIGHTDECK_SIGNING_IDENTITY` to your Apple Development signing identity for the first build. Later builds reuse the installed development identity. A fresh build without an identity uses ad hoc signing, which can invalidate privacy approvals every time the binary changes. Switching from ad hoc to development signing can require one more approval round. No signing key or certificate is stored in this repository.

## Reliability checks

Run `bash scripts/soak.sh` to build and test, then replay the stress suite across twelve fixed seeds. To repeat one run use `SOAK_SEED=171 .build/tests --soak-only`. Reports in `dist/proof/soak-*.txt` count assertions across generated scenarios. The keyboard tests pass synthetic events directly to an offscreen panel. File races, approvals, tab replies, and clipboard changes use fixtures. No real queries or user clipboard contents are used.

Search understands abbreviated words, initials, accent folding and one-edit typos. For example, try `act mon` or `vsc`. While waiting for matching files, Return cannot send a default fallback to Finn. Press Tab to ask explicitly. Path-like text, sensitive-looking strings and incomplete calculations also require explicit selection or Tab. These checks cannot identify every secret.

Task switching retains drafts in memory. A new approval always starts with a blank reply. A separate draft holds anything that was already being typed. Quitting clears those drafts. Settings changes from two writers are merged when they touch different fields. Conflicting changes need a retry.

The source app icon is in Assets/AppIcon.png. Building generates ten sizes with sips and iconutil. The monochrome menu bar mark is drawn by AppKit, with progress and approval states taking priority.

File searches reuse up to 1,200 recently returned paths in memory for three minutes. Typing a refinement can show matches before the fresh Spotlight query finishes. Changing search folders or categories clears these suggestions. Flightdeck never stores the file index on disk.

## First searches and suggestions

The field opens empty. Press ↓ before typing to show up to three familiar apps, settings or tools. Escape collapses the list. When you choose different results for the same abbreviation in different foreground apps, Flightdeck remembers those corrections separately until quit. No window titles or text selections are collected for ranking.

Flightdeck warms an in-memory index from up to 20,000 recently modified Spotlight entries (180 days, refreshed every five minutes). For a home-directory search it uses Desktop, Documents and Downloads. Explicit folder scopes are included, with skip rules applied. The index holds paths and normalized filenames, never file contents. Each full search still checks Spotlight. Files outside this snapshot can take longer to appear. If a selected file disappears, choose another result with the arrows before pressing Return.

Type `slack: launch plan`, `linear: login`, `mail: invoice`, `messages: dinner` or `chats: design` directly in the field. Return previews local matches. Tab sends an explicit search to Finn, scoped to the named source. A blank term sends nothing. Read-only behavior is requested in the prompt and depends on the connected agent and its tool permissions.
