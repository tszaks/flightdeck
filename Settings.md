# Launcher settings v1

Edit the existing JSON object. Keep version 1. Omitted fields use defaults. Unknown keys invalidate the file.

- hotkey is option+space (default), command+space (requires freeing Spotlight first), control+space or control+option+space.
- appearance is system (default), light or dark. accent is system (default) or #RRGGBB.
- width is 520–960 points (680). maxResults is 3–10 (7). textSize is 13–22 points (16). position is upper (default), center or lower.
- results is an ordered subset of ["math","apps","settings","folders","files"]. Strong matches precede weak ones. Ask Finn stays available.
- include and skip are folder arrays using absolute paths, ~ or ~/ paths. Defaults are ["~"] and []. Skip wins. These affect indexed file and folder search.
- shortcuts maps lowercase words (1–32 letters, digits, underscores or hyphens) to objects with exactly kind and value. Kinds are app (indexed name without .app), folder (path), file (non-executable document path), url (HTTP or HTTPS), finn (plain saved request). File extensions are txt md rtf pdf csv json docx xlsx pptx pages numbers key jpg jpeg png gif heic webp mp3 m4a wav mov mp4. No commands, flags, scripts, credentials or approval rules. Example fragment {"shortcuts":{"gym":{"kind":"file","value":"~/Documents/Miles.csv"}}}. Confirm ambiguous targets with the user before editing.
- clipboardHistory enables future text clips in memory only. Never enable it without an explicit request.
- A shortcut of kind tool opens a native tool such as calendar, weather Boston, timer 15m, tray, clipboard, downloads, screenshots, recent, wifi, airpods, tabs, windows, music, spotify, apple music or volume. Prefer this for deterministic tasks. For a custom briefing combining sources, use kind finn and save a plain request describing the required data and layout. Never save private answers or secrets.
- terms is a map of up to 100 lowercase names (1–60 characters) to short definitions (1–300 characters). Definitions are visible before ordinary Finn requests. Only store explicitly requested, non-sensitive notes.
- includeOtherBrowsers defaults to false. Search Aside alone unless the user opts into additional browsers.
