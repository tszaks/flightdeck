import ApplicationServices
import CoreBluetooth
import CoreLocation
import EventKit
import SwiftUI

enum Grant: String {
    case allowed = "Allowed"
    case request = "Request"
    case check = "Check"
    case settings = "Settings"
    case waiting = "Waiting…"
    case closed = "Open app"
    case restricted = "Restricted"

    static func automation(_ result: OSStatus) -> Grant {
        switch result {
        case noErr: return .allowed
        case OSStatus(errAEEventWouldRequireUserConsent): return .request
        case OSStatus(errAEEventNotPermitted): return .settings
        case OSStatus(procNotFound): return .closed
        default: return .check
        }
    }

    static func paste(_ behavior: NSPasteboard.AccessBehavior) -> Grant {
        switch behavior {
        case .alwaysAllow: return .allowed
        case .default: return .request
        default: return .settings
        }
    }
}

final class AccessCenter: NSObject, ObservableObject {
    @Published var grants: [String: Grant] = [:]
    let location = CLLocationManager()
    private let calendar = EKEventStore()
    private var bluetooth: CBCentralManager?
    private let spot = Spot.installed()
    @Published var includeOthers = false
    var targets: [(String,String)] { (TabRecord.sources(includeOthers:includeOthers) + [("Messages","com.apple.MobileSMS")] + Player.allCases.map { ($0.name,$0.rawValue) })
        .filter { (spot == nil || $0.1 != Player.spotify.rawValue) && NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0.1) != nil }
    }

    var usesSpotifyCLI: Bool { spot != nil }
    func refresh() {
        grants["Accessibility"] =
            AXIsProcessTrusted() ? .allowed : (grants["Accessibility"] == .settings ? .settings : .request)
        let messages = try? FileHandle(forReadingFrom:FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Messages/chat.db"))
        grants["Messages history"] = messages != nil ? .allowed : .settings
        try? messages?.close()
        grants["Clipboard"] = Grant.paste(NSPasteboard.general.accessBehavior)
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess: grants["Calendar"] = .allowed
        case .notDetermined, .writeOnly: grants["Calendar"] = .request
        case .restricted: grants["Calendar"] = .restricted
        default: grants["Calendar"] = .settings
        }
        switch location.authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse: grants["Location"] = .allowed
        case .notDetermined: grants["Location"] = .request
        case .restricted: grants["Location"] = .restricted
        default: grants["Location"] = .settings
        }
        switch CBManager.authorization {
        case .allowedAlways: grants["Bluetooth"] = .allowed
        case .notDetermined: grants["Bluetooth"] = .request
        case .restricted: grants["Bluetooth"] = .restricted
        default: grants["Bluetooth"] = .settings
        }
        for (name, id) in targets where grants[name] != .waiting {
            automation(name, id, ask: false)
        }
    }

    private var probes = [String:UUID]()
    func automation(_ name: String, _ id: String, ask: Bool) {
        guard !NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty else {
            grants[name] = .closed
            return
        }
        grants[name] = .waiting
        let token = UUID()
        probes[name] = token
        DispatchQueue.main.asyncAfter(deadline:.now()+(ask ? 45 : 3)) {
            guard self.probes[name] == token else { return }
            self.probes[name] = nil
            self.grants[name] = ask ? .settings : .request
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let target = NSAppleEventDescriptor(bundleIdentifier: id)
            let result = AEDeterminePermissionToAutomateTarget(target.aeDesc, typeWildCard, typeWildCard, ask)
            DispatchQueue.main.async {
                guard self.probes[name] == token else { return }
                self.probes[name] = nil
                self.grants[name] = Grant.automation(result)
            }
        }
    }

    func settings(_ anchor: String) {
        let target =
            anchor.isEmpty
            ? "com.apple.settings.PrivacySecurity.extension" : "com.apple.preference.security?Privacy_" + anchor
        if let url = URL(string: "x-apple.systempreferences:" + target) {
            NSWorkspace.shared.open(url)
        }
    }

    func request(_ name: String, pane: String) {
        if grants[name] == .settings {
            settings(pane)
            return
        }
        if grants[name] == .closed, let (_, id) = targets.first(where: { $0.0 == name }),
            let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
        {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = false
            grants[name] = .waiting
            NSWorkspace.shared.openApplication(at: url, configuration: config) { _, _ in
                DispatchQueue.main.async { self.automation(name, id, ask: false) }
            }
            return
        }
        switch name {
        case "Accessibility":
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
            grants[name] = .settings
        case "Clipboard":
            // Ask for paste access without retaining or displaying any content.
            _ = NSPasteboard.general.types
            grants[name] = Grant.paste(NSPasteboard.general.accessBehavior)
        case "Calendar":
            grants[name] = .waiting
            calendar.requestFullAccessToEvents { _, _ in DispatchQueue.main.async { self.refresh() } }
        case "Location": location.requestWhenInUseAuthorization()
        case "Bluetooth":
            bluetooth = CBCentralManager(
                delegate: nil, queue: .main, options: [CBCentralManagerOptionShowPowerAlertKey: false])
        case "Desktop", "Documents", "Downloads":
            let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(name)
            grants[name] = .waiting
            DispatchQueue.global(qos: .userInitiated).async {
                let directory = opendir(folder.path)
                let available = directory != nil
                if let directory { closedir(directory) }
                DispatchQueue.main.async { self.grants[name] = available ? .allowed : .settings }
            }
        default:
            if let (_, id) = targets.first(where: { $0.0 == name }) { automation(name, id, ask: true) }
        }
    }
}

struct PermissionView: View {
    @ObservedObject var center: AccessCenter
    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section("Choose the features you use") {
                    row("Accessibility", "Window switching, selected text and Messages actions", "Accessibility")
                    row("Clipboard", "Text history and copied screenshots", "Pasteboard")
                    row("Calendar", "Show today’s events and meeting links", "Calendars")
                    row("Location", "Show nearby Wi-Fi names", "LocationServices")
                    row("Bluetooth", "Paired devices and AirPods", "Bluetooth")
                }
                Section("Files and folders") {
                    row("Messages history","Full Disk Access for Finn’s iMessage history and receipts","AllFiles")
                    row("Desktop", "Screenshots and Tray originals", "FilesAndFolders")
                    row("Downloads", "Downloaded files and AirDrops", "FilesAndFolders")
                    row("Documents", "Search and open protected files", "FilesAndFolders")
                }
                if center.usesSpotifyCLI {
                    Section("Spotify Connect") {
                        Label("Uses your spot CLI sign-in. No Automation access needed.",systemImage:"hifispeaker")
                    }
                }
                Section("Automation · open each app before requesting") {
                    ForEach(center.targets, id: \.1) { name, id in
                        row(name, name == "Messages" ? "Text Finn from Flightdeck" : Player(rawValue:id) != nil ? "Playback controls" : "List and switch tabs", "Automation")
                    }
                }
            }.formStyle(.grouped)
            Divider()
            HStack {
                Button("Privacy & Security") { center.settings("") }
                Spacer()
                Button("Refresh") { center.refresh() }.keyboardShortcut("r")
            }.padding(16)
        }.frame(width: 520, height: 620)
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                center.refresh()
            }
    }

    func row(_ name: String, _ purpose: String, _ pane: String) -> some View {
        let status = center.grants[name] ?? .check
        return HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                Text(purpose).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if status == .allowed {
                Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            } else if [.restricted, .waiting].contains(status) {
                Text(status.rawValue).foregroundStyle(.secondary)
            } else {
                Button(status.rawValue) { center.request(name, pane: pane) }
            }
        }
    }
}

extension Notification.Name { static let showPermissions = Notification.Name("showPermissions") }
