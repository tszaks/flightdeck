import ApplicationServices
import CoreLocation
import CoreWLAN
import EventKit
import IOBluetooth
import SwiftUI

extension Model {
    var visibleItems: [ToolItem] {
        let items = tool?.items ?? []
        if tool?.key == "find" { return items }
        return query.isEmpty
            ? items
            : items.filter {
                $0.title.localizedCaseInsensitiveContains(query)
                    || $0.detail.localizedCaseInsensitiveContains(query)
            }
    }
    func showClips() {
        let previous = visibleItems.indices.contains(toolIndex) ? visibleItems[toolIndex] : nil
        let on = local.monitor != nil
        tool?.message =
            on
            ? "Last 30 text clips · Return copies · Only in memory"
            : "Off. Private clipboard flags are respected, but unmarked secrets can appear."
        tool?.items = local.clips.map { text in
            ToolItem(title: text, symbol: "doc.on.doc") {
                $0.copy(text)
                $0.dismiss()
            }
        }
        tool?.items.append(
            ToolItem(title: "Tray captures", detail: "Screenshots & AirDrops", symbol: "square.stack") {
                $0.openTool("tray")
            })
        if on && !local.clips.isEmpty {
            tool?.items.append(
                ToolItem(title: "Clear history", symbol: "trash") {
                    $0.local.clips.removeAll()
                    $0.showClips()
                })
        }
        tool?.items.append(
            ToolItem(title: on ? "Stop and clear history" : "Enable clipboard history", symbol: "clipboard") {
                model in
                guard let store = model.settingsStore, store.warning.isEmpty else { return }
                var value = store.value
                value.clipboardHistory = !on
                store.save(value)
                model.showClips()
            })
        toolIndex = previous.flatMap { old in visibleItems.firstIndex { $0.title == old.title && $0.symbol == old.symbol } } ?? 0
    }
    func closeTool() {
        let draft = savedDraft
        savedDraft = ""
        tool = nil
        search(draft)
    }
    func openTool(_ key: String) {
        guard let command = Command.find(key) else { return }
        if tool == nil && key != "attach" {
            savedDraft = Command.find(query)?.key == key ? "" : query
        }
        if key != "tasks" && key != "clipboard" && key != "attach" {
            attachment?.remove()
            attachment = nil
            target = nil
        }
        tool = nil
        search("")
        toolIndex = 0
        if !["attach", "tasks", "tools"].contains(key) { lastTool = key }
        tool = Tool(key: key, title: command.title)
        resize()
        switch key {
        case "memory": showMemory()
        case "find": beginFind("")
        case "permissions":
            closeTool()
            NotificationCenter.default.post(name:.showPermissions,object:nil)
        case "tools":
            tool?.items = Command.names.filter { $0.0 != "tools" }.map { entry in
                ToolItem(title: entry.1, detail: entry.0, symbol: entry.2) { $0.openTool(entry.0) }
            }
        case "weather":
            tool?.message = "Enter a city and press Return to look up its forecast on Open-Meteo."
        case "timer":
            tool?.items = [300, 900, 1500, 3600].map { n in
                ToolItem(title: "\(n/60) minutes", symbol: "timer") { $0.openTool("timer \(n)s") }
            }
            if local.until != nil {
                tool?.items.insert(
                    ToolItem(title: "Clear timer", symbol: "xmark.circle") {
                        $0.local.countdown(nil)
                        $0.openTool("timer")
                    }, at: 0)
            }
        case "tasks": showTasks()
        case "attach": showAttachments()
        case "clipboard": showClips()
        case "tray":
            load {
                guard let data = TrayBridge.history() else { return [] }
                return try TrayBridge.items(data)
            }
        case "calendar": calendar()
        case "downloads", "screenshots", "recent": recent(key)
        case "windows": windows()
        case "tabs": tabs()
        case "wifi": networks()
        case "airpods": bluetooth()
        case "music": music()
        case "volume":
            tool?.items = [0, 10, 25, 50, 75, 100].map { n in
                ToolItem(title: n == 0 ? "Mute" : "\(n)%", symbol: "speaker.wave.2") { model in
                    model.tool?.message =
                        AppleEvents.run("set volume output volume \(n)") == nil
                        ? "Couldn’t set volume." : "Volume set to \(n)%"
                }
            }
        default:
            if let n = Command.duration(key) {
                local.countdown(n)
                openTool("timer")
                lastTool = key
            } else {
                remote(key)
            }
        }
        resize()
    }

    func load(_ operation: @escaping () throws -> [ToolItem]) {
        let token = tool?.id
        tool?.message = "Loading…"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result { try operation() }
            DispatchQueue.main.async {
                guard let self, self.tool?.id == token else { return }
                switch result {
                case .success(let items):
                    self.tool?.items = items
                    self.tool?.message = items.isEmpty ? "Nothing available." : ""
                case .failure:
                    self.tool?.message = "Couldn’t load this. Check access in System Settings."
                    if self.tool?.key == "wifi" {
                        self.tool?.items = [Self.networkSettings]
                        self.tool?.message =
                            "Couldn’t connect or scan. Use Wi-Fi settings for passwords and access."
                    }
                }
            }
        }
    }

    private func recent(_ key: String) {
        let prefs = preferences
        if key == "recent", let metadata = files as? MetadataFiles {
            let id = tool?.id
            tool?.message = "Finding recent files…"
            metadata.gather(nil) { [weak self] hits in
                guard let self, self.tool?.id == id else { return }
                self.tool?.message = hits.isEmpty ? "No recent indexed files." : "Last opened"
                self.tool?.items = hits.map { hit in
                    ToolItem(
                        title: hit.name, detail: hit.url?.deletingLastPathComponent().lastPathComponent ?? "",
                        url: hit.url
                    ) {
                        $0.choose(hit)
                    }
                }
            }
            return
        }
        load {
            let manager = FileManager.default
            var directories = [manager.homeDirectoryForCurrentUser.appendingPathComponent("Downloads")]
            let desktop = manager.homeDirectoryForCurrentUser.appendingPathComponent("Desktop")
            if key == "screenshots" {
                let path = UserDefaults(suiteName: "com.apple.screencapture")?.string(forKey: "location")
                directories = [path.map(Preferences.folder) ?? desktop]
            }
            var entries = [(URL, Date)]()
            for folder in Set(directories) where prefs.allows(folder) {
                let urls = try manager.contentsOfDirectory(
                    at: folder, includingPropertiesForKeys: [.contentModificationDateKey],
                    options: .skipsHiddenFiles)
                for url in urls where Search.allowed(url) && prefs.allows(url) {
                    if key == "screenshots"
                        && !["png", "jpeg", "jpg", "heic"].contains(url.pathExtension.lowercased())
                    {
                        continue
                    }
                    let date = try? url.resourceValues(forKeys: [.contentModificationDateKey])
                        .contentModificationDate
                    entries.append((url, date ?? .distantPast))
                }
            }
            return entries.sorted { $0.1 > $1.1 }.prefix(40).map { url, date in
                ToolItem(
                    title: url.lastPathComponent, detail: date.formatted(.relative(presentation: .numeric)),
                    symbol: "doc", url: url
                ) { model in
                    model.choose(Hit(name: url.lastPathComponent, kind: .file, url: url))
                }
            }
        }
    }

    private func calendar() {
        let store = EKEventStore()
        let id = tool?.id
        tool?.message = "Checking calendar access…"
        store.requestFullAccessToEvents { [weak self] granted, _ in
            let today = Calendar.current.startOfDay(for: Date())
            let end = Calendar.current.date(byAdding: .day, value: 1, to: today)!
            let events =
                granted
                ? store.events(matching: store.predicateForEvents(withStart: today, end: end, calendars: nil))
                    .sorted { $0.startDate < $1.startDate } : []
            let items = events.map { event in
                let text = [event.url?.absoluteString, event.location, event.notes].compactMap { $0 }.joined(
                    separator: " ")
                let meeting = Results.rows(text).compactMap(\.url).first { url in
                    guard url.scheme == "https", let host = url.host else { return false }
                    return ["meet.google.com", "zoom.us", "teams.microsoft.com", "teams.live.com", "webex.com"]
                        .contains { host == $0 || host.hasSuffix("." + $0) }
                }
                let time = event.isAllDay ? "All day" : event.startDate.formatted(date: .omitted, time: .shortened)
                let target = meeting ?? URL(string: "calshow:\(event.startDate.timeIntervalSinceReferenceDate)")!
                return ToolItem(
                    title: event.title ?? "Event", detail: time + (meeting == nil ? "" : " · Join"),
                    symbol: meeting == nil ? "calendar" : "video"
                ) { model in
                    if NSWorkspace.shared.open(target) { model.dismiss() }
                }
            }
            DispatchQueue.main.async {
                guard let self, self.tool?.id == id else { return }
                self.tool?.items = items
                self.tool?.message =
                    granted
                    ? (items.isEmpty ? "No events today." : "") : "Allow Calendar access in Privacy & Security."
            }
        }
    }

    private func windows() {
        let trusted = AXIsProcessTrusted()
        let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
        if !trusted { tool?.message = "Showing apps. Allow Accessibility for individual windows." }
        tool?.items = apps.flatMap { app -> [ToolItem] in
            let name = app.localizedName ?? "Application"
            let element = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(element, 0.08)
            let windows = trusted ? Accessibility.value(element, kAXWindowsAttribute) as? [AXUIElement] ?? [] : []
            if windows.isEmpty {
                return [
                    ToolItem(title: name, symbol: "macwindow") { model in
                        model.dismiss()
                        app.activate()
                    }
                ]
            }
            return windows.map { window in
                let title = Accessibility.value(window, kAXTitleAttribute) as? String ?? ""
                return ToolItem(title: title.isEmpty ? name : title, detail: name, symbol: "macwindow") { model in
                    model.dismiss()
                    app.activate()
                    AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
                    AXUIElementPerformAction(window, kAXRaiseAction as CFString)
                }
            }
        }
    }

    func tabs() {
        guard let token = tool?.id else { return }
        tool?.message = "Looking for tabs…"
        tabReader(preferences.includeOtherBrowsers) { [weak self] items in
            guard let self,self.tool?.id == token else { return }
            self.tool?.message = items.isEmpty ? (self.preferences.includeOtherBrowsers ? "Open a browser or check Automation access." : "Open Aside or check its Automation access.") : ""
            if self.findMode {
                self.tabSnapshot = items
                self.tool?.items.append(contentsOf: self.matchingTabs(self.query))
            } else {
                self.tool?.items = items
            }
            self.resize()
        }
    }

    private func music() {
        let id = "com.apple.Music"
        guard !NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty else {
            tool?.items = [
                ToolItem(title: "Open Music", symbol: "music.note") { model in
                    if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
                        NSWorkspace.shared.open(url)
                        model.dismiss()
                    }
                }
            ]
            return
        }
        let prefix = "tell application id \"com.apple.Music\" to "
        tool?.message =
            AppleEvents.run(prefix + "get (name of current track) & \" — \" & (artist of current track)")?
            .stringValue ?? "No track available. Check Automation access."
        tool?.items = [
            ("Play or pause", "playpause", "playpause"), ("Next", "forward.end", "next track"),
            ("Previous", "backward.end", "previous track"),
        ].map { label, symbol, command in
            ToolItem(title: label, symbol: symbol) { model in
                if AppleEvents.run(prefix + command) == nil {
                    model.tool?.message = "Couldn’t control Music."
                } else {
                    model.music()
                }
            }
        }
    }

    private func networks() {
        if local.location == nil { local.location = CLLocationManager() }
        if local.location?.authorizationStatus == .notDetermined {
            tool?.message =
                "macOS needs Location Services to show Wi-Fi names. \(product) doesn’t request coordinates."
            tool?.items = [
                ToolItem(title: "Request access, then refresh with ⌘R", symbol: "wifi") { model in
                    model.local.location?.requestWhenInUseAuthorization()
                }, Self.networkSettings,
            ]
            return
        }
        load {
            guard let wifi = CWWiFiClient.shared().interface() else { throw CocoaError(.fileReadUnknown) }
            let current = wifi.ssid()
            var seen = Set<String>()
            let networks = try wifi.scanForNetworks(withName: nil).sorted { $0.rssiValue > $1.rssiValue }
            var items = networks.compactMap { network -> ToolItem? in
                guard let ssid = network.ssid, seen.insert(ssid).inserted else { return nil }
                return ToolItem(title: ssid, detail: ssid == current ? "Connected" : "Join", symbol: "wifi") {
                    model in
                    guard ssid != current else { return }
                    model.tool?.message = "Joining \(ssid)…"
                    model.load {
                        try wifi.associate(to: network, password: nil)
                        return [ToolItem(title: ssid, detail: "Connected", symbol: "wifi")]
                    }
                }
            }
            items.append(Self.networkSettings)
            return items
        }
    }

    private static var networkSettings: ToolItem {
        ToolItem(title: "Wi-Fi settings", detail: "Passwords & access", symbol: "gearshape") { model in
            if let hit = Search.settings.first(where: { $0.name == "Wi-Fi" }) { model.choose(hit) }
        }
    }

    private func bluetooth() {
        load {
            let devices = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] ?? []
            let report = Process()
            let output = Pipe()
            report.executableURL = URL(fileURLWithPath: "/usr/sbin/system_profiler")
            report.arguments = ["SPBluetoothDataType", "-json"]
            report.standardOutput = output
            report.standardError = FileHandle.nullDevice
            try report.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            let root = try? JSONSerialization.jsonObject(with: data) as? [String: [[String: Any]]]
            let connected =
                root?["SPBluetoothDataType"]?.first?["device_connected"] as? [[String: [String: Any]]] ?? []
            return devices.map { device in
                let title = device.name ?? "Bluetooth device"
                let info = connected.compactMap { $0[title] }.first ?? [:]
                let battery = info.keys.sorted().filter { $0.contains("battery") }.compactMap { k -> String? in
                    guard let value = info[k] as? String else { return nil }
                    return (k.split(separator: "_").last.map(String.init) ?? "") + " " + value
                }.joined(separator: " · ")
                let action = device.isConnected() ? "Disconnect" : "Connect"
                return ToolItem(
                    title: title, detail: [battery, action].filter { !$0.isEmpty }.joined(separator: " · "),
                    symbol: "airpodspro"
                ) { model in
                    model.load {
                        let status = action == "Connect" ? device.openConnection() : device.closeConnection()
                        guard status == 0 else { throw CocoaError(.fileReadUnknown) }
                        return [
                            ToolItem(
                                title: title, detail: device.isConnected() ? "Connected" : "Disconnected",
                                symbol: "airpodspro"
                            ) { $0.openTool("airpods") }
                        ]
                    }
                }
            }
        }
    }
}

enum AppleEvents {
    static func run(_ source: String) -> NSAppleEventDescriptor? {
        var error: NSDictionary?
        let result = NSAppleScript(source: source)?.executeAndReturnError(&error)
        return error == nil ? result : nil
    }
}
enum Accessibility {
    static func value(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var output: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &output) == .success else { return nil }
        return output
    }
}
