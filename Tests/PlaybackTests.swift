import AppKit

extension Tests {
    static func playbackTests() {
        let both = Set(Player.allCases)
        check(Player.preferred(command: "music", running: both, installed: both) == .spotify, "Spotify default")
        check(Player.preferred(command: "music", running: [.apple], installed: both) == .apple, "running Music")
        let fake = FakeFinn()
        let m = Model(index: [Hit(name: "Spotify", kind: .app)], backend: fake, files: FakeFiles())
        var sent = [String]()
        var available = both
        var allowed = true
        m.playback = Playback(installed: { _ in true }, running: { available.contains($0) }) { player, action in
            sent.append(player.name + " " + (action?.rawValue ?? "read"))
            return allowed ? NSAppleEventDescriptor(string: "Paused · Sample") : nil
        }
        m.search("spotify")
        check(sent.isEmpty && m.selected?.kind == .app, "Spotify app opens first")
        m.move(1)
        check(sent.isEmpty && m.selected?.command?.key == "spotify", "typing never controls player")
        m.enter()
        check(sent == ["Spotify read"] && m.tool?.message == "Paused · Sample", "read only on entry")
        m.enter()
        m.move(1)
        m.enter()
        m.move(1)
        m.enter()
        check(
            sent == ["Spotify read", "Spotify playpause", "Spotify next track", "Spotify previous track"],
            "Spotify playback routing")
        m.move(1)
        m.enter()
        check(sent.last == "Music read" && m.tool?.title == "Apple Music", "switch players")
        allowed = false
        m.openTool("spotify")
        check(m.visibleItems.first?.title == "Permissions" && sent.last == "Spotify read", "refused Automation")
        let count = sent.count
        available.remove(.spotify)
        m.openTool("spotify")
        check(
            m.visibleItems.first?.title == "Open Spotify" && sent.count == count,
            "closed player is never launched implicitly")
        m.playback.installed = { _ in false }
        m.openTool("spotify")
        check(m.visibleItems.isEmpty && sent.count == count && fake.questions.isEmpty, "missing player stays local")
    }
}
