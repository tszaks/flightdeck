import AppKit

extension Tests {
    static func spotTests() {
        let m = Model(index: [], backend: FakeFinn(), files: FakeFiles())
        m.playback = Playback(
            installed: { _ in false }, running: { _ in false },
            send: { _, _ in fatalError("Unexpected Automation request") })
        var requests = [Spot.Request]()
        var callbacks = [(Spot.Outcome) -> Void]()
        m.local.spot = Spot { request, receive in
            requests.append(request)
            callbacks.append(receive)
        }
        m.search("spotify")
        check(requests.isEmpty, "no network while typing")
        m.enter()
        check(requests == [.now], "read CLI before controlling")
        callbacks[0](
            Spot.decode(
                Data(#"{"ok":true,"active":false,"isPlaying":false,"track":null,"device":null}"#.utf8), exit: 0))
        check(requests == [.now, .devices], "idle fetches devices only")
        callbacks[1](
            Spot.decode(
                Data(
                    #"{"ok":true,"devices":[{"name":"Mac","id":"mac-id","restricted":false},{"name":"TV","id":"tv","restricted":true},{"name":"Other","id":null,"restricted":false}]}"#
                        .utf8), exit: 0))
        check(m.visibleItems.map(\.title) == ["Resume on Mac"], "exclude unavailable devices")
        m.enter()
        check(requests.last == .playback(.play, "mac-id"), "explicit device selected")
        m.back()
        callbacks[2](.failure("late"))
        check(m.tool == nil, "stale response ignored")
        m.openTool("music")
        callbacks.last?(
            Spot.decode(
                Data(
                    #"{"ok":true,"active":true,"isPlaying":true,"track":{"label":"Example"},"device":{"name":"Mac","id":"mac-id","restricted":false}}"#
                        .utf8), exit: 0))
        check(m.visibleItems.first?.title == "Pause", "active playback action")
        m.enter()
        check(requests.last?.arguments == ["--json", "playback", "pause", "--device", "mac-id"], "targeted pause")
        callbacks.last?(
            Spot.decode(
                Data(#"{"ok":false,"error":{"code":"AUTH_EXPIRED","message":"private detail"}}"#.utf8), exit: 3))
        check(
            m.tool?.message.contains("spot auth login") == true
                && m.tool?.message.contains("private detail") == false, "safe failed authorization")
        for code in ["PREMIUM_REQUIRED", "NETWORK", "NO_ACTIVE_DEVICE", "RATE_LIMITED"] {
            if case .success = Spot.decode(Data("{\"ok\":false,\"error\":{\"code\":\"\(code)\"}}".utf8), exit: 1) {
                check(false, "refusal " + code)
            }
        }
    }
}
