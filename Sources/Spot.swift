import AppKit

// Optional, user-installed Spotify CLI. Keep the process boundary narrow:
// only enum commands and Spotify-issued device IDs, never a shell or a raw query.
struct Spot {
    struct Device: Decodable {
        let name: String
        let id: String?
        let restricted: Bool
        var target: String? {
            guard !restricted, let id, !id.isEmpty, !id.hasPrefix("-"), !id.contains("\0") else { return nil }
            return id
        }
    }
    struct Track: Decodable { let label: String }
    struct Failure: Decodable { let code: String }
    struct Response: Decodable {
        let ok: Bool
        let active: Bool?
        let isPlaying: Bool?
        let track: Track?
        let device: Device?
        let devices: [Device]?
        let error: Failure?
        let action: String?
    }
    enum Operation: String { case play, pause, next, previous }
    enum Request: Equatable {
        case now, devices
        case playback(Operation, String)
        var arguments: [String] {
            switch self {
            case .now: return ["--json", "now"]
            case .devices: return ["--json", "devices", "list"]
            case .playback(let operation, let id):
                return ["--json", "playback", operation.rawValue, "--device", id]
            }
        }
    }
    enum Outcome {
        case success(Response)
        case failure(String)
    }
    static func decode(_ data: Data, exit: Int32) -> Outcome {
        guard let value = try? JSONDecoder().decode(Response.self, from: data) else {
            return .failure("Spotify CLI didn’t respond. Try ⌘R.")
        }
        if value.ok && exit == 0 { return .success(value) }
        switch value.error?.code {
        case "AUTH_EXPIRED", "NOT_LOGGED_IN", "SCOPE_MISSING":
            return .failure("Sign in with spot auth login in Terminal, then press ⌘R.")
        case "DEVICE_NOT_FOUND", "NO_ACTIVE_DEVICE": return .failure("Device unavailable. Refresh with ⌘R.")
        case "PREMIUM_REQUIRED": return .failure("Spotify Premium is required for this control.")
        case "RATE_LIMITED", "QUOTA_EXCEEDED": return .failure("Spotify is limiting requests. Try again later.")
        default: return .failure("Couldn’t reach Spotify. Try ⌘R.")
        }
    }

    var run: (Request, @escaping (Outcome) -> Void) -> Void

    static func installed() -> Spot? {
        let paths = [NSHomeDirectory() + "/.local/bin/spot", "/opt/homebrew/bin/spot", "/usr/local/bin/spot"]
        guard let path = paths.first(where: FileManager.default.isExecutableFile) else { return nil }
        let url = URL(fileURLWithPath: path)
        let package = url.resolvingSymlinksInPath().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("package.json")
        guard let data = try? Data(contentsOf: package),
            let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            json["name"] as? String == "spotify-cli",
            let repository = json["repository"] as? [String: Any],
            let repo = repository["url"] as? String, repo.contains("github.com/tszaks/spotify-cli")
        else { return nil }
        return Spot { request, receive in
            DispatchQueue.global(qos: .userInitiated).async {
                let child = Process()
                let pipe = Pipe()
                child.executableURL = url
                child.arguments = request.arguments
                child.environment = [
                    "HOME": NSHomeDirectory(), "USER": NSUserName(), "LANG": "en_US.UTF-8",
                    "PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:" + NSHomeDirectory() + "/.local/bin",
                ]
                child.standardInput = FileHandle.nullDevice
                child.standardError = FileHandle.nullDevice
                child.standardOutput = pipe
                do {
                    try child.run()
                    let timer = DispatchWorkItem { if child.isRunning { child.terminate() } }
                    DispatchQueue.global().asyncAfter(deadline: .now() + 10, execute: timer)
                    defer { timer.cancel() }
                    let bytes = pipe.fileHandleForReading.readDataToEndOfFile()
                    child.waitUntilExit()
                    let outcome = decode(bytes, exit: child.terminationStatus)
                    DispatchQueue.main.async { receive(outcome) }
                } catch {
                    DispatchQueue.main.async { receive(.failure("Couldn’t start Spotify CLI.")) }
                }
            }
        }
    }
}

extension Model {
    func spotify(_ request: Spot.Request = .now) {
        guard let client = local.spot, tool != nil else { return }
        let token = UUID()
        tool?.id = token
        toolIndex = 0
        tool?.title = "Spotify Connect"
        tool?.message = "Checking Spotify…"
        tool?.items = []
        client.run(request) { [weak self] result in
            guard let self, self.tool?.id == token else { return }
            switch result {
            case .failure(let message):
                self.tool?.message = message
                self.tool?.items = [ToolItem(title: "Refresh", symbol: "arrow.clockwise") { $0.spotify() }]
            case .success(let value):
                switch request {
                case .playback:
                    self.tool?.message = "Updating…"
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
                        if self?.tool?.id == token { self?.spotify() }
                    }
                    return
                case .devices:
                    let devices = (value.devices ?? []).filter { $0.target != nil }
                    self.tool?.message =
                        devices.isEmpty
                        ? "Open Spotify on a device, then press ⌘R." : "Choose a device to resume playback."
                    self.tool?.items = devices.compactMap { device in
                        guard let id = device.target else { return nil }
                        return ToolItem(title: "Resume on " + device.name, symbol: "play.circle") {
                            $0.spotify(.playback(.play, id))
                        }
                    }
                case .now:
                    if value.active == false {
                        self.spotify(.devices)
                        return
                    }
                    guard value.active == true, let device = value.device, let playing = value.isPlaying else {
                        self.tool?.message = "Playback status unavailable. Press ⌘R."
                        return
                    }
                    self.tool?.message = [value.track?.label, device.name].compactMap { $0 }.joined(
                        separator: " · ")
                    if let id = device.target {
                        self.tool?.items = [
                            ToolItem(title: playing ? "Pause" : "Resume", symbol: playing ? "pause" : "play") {
                                $0.spotify(.playback(playing ? .pause : .play, id))
                            },
                            ToolItem(title: "Next track", symbol: "forward.end") {
                                $0.spotify(.playback(.next, id))
                            },
                            ToolItem(title: "Previous track", symbol: "backward.end") {
                                $0.spotify(.playback(.previous, id))
                            },
                        ]
                    } else {
                        self.tool?.message += " · Device controls unavailable"
                    }
                    self.tool?.items.append(
                        ToolItem(title: "Choose playback device", symbol: "hifispeaker") { $0.spotify(.devices) })
                }
            }
            if self.playback.installed(.apple) {
                self.tool?.items.append(
                    ToolItem(title: "Switch to Apple Music", symbol: "arrow.left.arrow.right") {
                        $0.openTool("apple music")
                    })
            }
        }
    }
}
