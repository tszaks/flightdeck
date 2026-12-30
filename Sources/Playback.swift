import AppKit

enum Player: String, CaseIterable {
    case spotify = "com.spotify.client"
    case apple = "com.apple.Music"

    var name: String { self == .spotify ? "Spotify" : "Music" }
    var label: String { self == .spotify ? "Spotify" : "Apple Music" }

    static func preferred(command: String, running: Set<Player>, installed: Set<Player>) -> Player {
        switch command {
        case "spotify": return .spotify
        case "apple music": return .apple
        default:
            return allCases.first(where: running.contains) ?? allCases.first(where: installed.contains) ?? .apple
        }
    }

    enum Action: String, CaseIterable {
        case toggle = "playpause"
        case next = "next track"
        case previous = "previous track"

        var title: String {
            switch self {
            case .toggle: return "Play or pause"
            case .next: return "Next track"
            case .previous: return "Previous track"
            }
        }
        var symbol: String {
            switch self {
            case .toggle: return "playpause"
            case .next: return "forward.end"
            case .previous: return "backward.end"
            }
        }
    }

    func script(_ action: Action?) -> String {
        let command =
            action?.rawValue ?? """
                set playback to player state as text
                try
                    return playback & " · " & (name of current track) & " — " & (artist of current track)
                on error
                    return playback
                end try
                """
        return """
            with timeout of 3 seconds
                tell application id "\(rawValue)"
                    \(command)
                end tell
            end timeout
            """
    }
}

struct Playback {
    var installed: (Player) -> Bool = {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0.rawValue) != nil
    }
    var running: (Player) -> Bool = {
        !NSRunningApplication.runningApplications(withBundleIdentifier: $0.rawValue).isEmpty
    }
    var send: (Player, Player.Action?) -> NSAppleEventDescriptor? = { AppleEvents.run($0.script($1)) }
}

extension Model {
    func music(_ key: String) {
        if local.spot != nil && key != "apple music" { spotify(); return }
        let player = Player.preferred(
            command: key, running: Set(Player.allCases.filter(playback.running)),
            installed: Set(Player.allCases.filter(playback.installed)))
        tool?.title = player.label
        tool?.items = []
        if !playback.installed(player) {
            tool?.message = "Install the \(player.label) desktop app to use its controls."
        } else if !playback.running(player) {
            tool?.message = "Open \(player.label) to connect."
            tool?.items = [
                ToolItem(title: "Open " + player.label, symbol: "music.note") { model in
                    if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: player.rawValue),
                        NSWorkspace.shared.open(url)
                    {
                        model.dismiss()
                    } else {
                        model.tool?.message = "Couldn’t open " + player.label
                    }
                }
            ]
        } else if let info = playback.send(player, nil)?.stringValue {
            tool?.message = info
            tool?.items = Player.Action.allCases.map { action in
                ToolItem(title: action.title, detail: player.label, symbol: action.symbol) { model in
                    guard model.playback.running(player) else {
                        model.music(player.label.lowercased())
                        return
                    }
                    guard model.playback.send(player, action) != nil else {
                        model.tool?.message = "Couldn’t control \(player.label). Check Automation access."
                        return
                    }
                    let id = model.tool?.id
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak model] in
                        guard let model, model.tool?.id == id, model.tool?.title == player.label,
                            model.playback.running(player)
                        else { return }
                        if let text = model.playback.send(player, nil)?.stringValue { model.tool?.message = text }
                    }
                }
            }
        } else {
            tool?.message = "Couldn’t read \(player.label). Check Automation access and try ⌘R."
            tool?.items = [ToolItem(title: "Permissions", symbol: "hand.raised") { $0.openTool("permissions") }]
        }
        let other: Player = player == .apple ? .spotify : .apple
        if playback.installed(other) {
            tool?.items.append(
                ToolItem(title: "Switch to " + other.label, symbol: "arrow.left.arrow.right") {
                    $0.openTool(other.label.lowercased())
                })
        }
    }
}
