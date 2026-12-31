import SwiftUI
import ServiceManagement
import Carbon.HIToolbox

@main
final class Launcher: NSObject, NSApplicationDelegate {
    static func main() {
        if CommandLine.arguments.contains("--pick-file") {
            FilePicker.helper()
            return
        }
        if CommandLine.arguments.contains("--snapshot-tabs") {
            TabRecord.helper()
            return
        }
        let app = NSApplication.shared
        let delegate = Launcher()
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    private var item: NSStatusItem!
    private var panel: LauncherPanel!
    private var desk: Desk!
    private var appRefresh: Timer?
    private var warmup: FileWarmup!
    private var gesture = LauncherGesture()
    private var hotKey: EventHotKeyRef?
    private let settings = SettingsStore(url:SettingsStore.location)
    private var window: NSWindow?
    private var accessWindow: NSWindow?
    private lazy var access = AccessCenter()
    private var activeKey: String?
    func applicationDidFinishLaunching(_ notification: Notification) {
        panel = LauncherPanel(Model(index: Search.applications()+Search.settings, defaults: .standard))
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = Brand.mark
        item.button?.toolTip = product+" — "+tagline
        desk = Desk(panel.model)
        appRefresh = desk.watchApplications()
        desk.local.trayReader = TrayBridge.history
        let profile = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".hermes/profiles/finn")
        if FileManager.default.fileExists(atPath:profile.appendingPathComponent("state.db").path) {
            desk.local.messagesReader = MessagesExchange.read
        }
        let avatar = SettingsStore.location.deletingLastPathComponent().appendingPathComponent("ChatAvatar.png")
        if let cg = ThumbnailLoader.load(avatar,fit:false) {
            desk.local.chatAvatar = NSImage(cgImage:cg,size:.zero)
        }
        warmup = FileWarmup(desk.local.suggestions)
        desk.local.spot = Spot.installed()
        if CommandLine.arguments.contains("--check-spot") {
            if let spot = desk.local.spot {
                spot.run(.now) { result in
                    if case .success(let status) = result, status.active != nil {
                        print("Spotify CLI status verified")
                    } else { print("Spotify CLI unavailable") }
                    fflush(stdout)
                }
            } else { print("Spotify CLI not installed") }
        }
        desk.display = { [weak self] in self?.panel.bind($0) }
        desk.indicator = { [weak self] symbol, hint in
            self?.item.button?.image = symbol == "magnifyingglass" ? Brand.mark : NSImage(systemSymbolName:symbol,accessibilityDescription:product)
            self?.item.button?.toolTip = symbol == "magnifyingglass" ? product+" — "+tagline : hint
        }
        let menu = NSMenu()
        menu.addItem(withTitle: "Show "+product, action: #selector(toggle), keyEquivalent: "").target = self
        menu.addItem(withTitle:"Finn activity",action:#selector(showTasks),keyEquivalent:"").target = self
        menu.addItem(withTitle:"All tools",action:#selector(showTools),keyEquivalent:"").target = self
        menu.addItem(withTitle:"Permissions…",action:#selector(showPermissions),keyEquivalent:"").target = self
        NotificationCenter.default.addObserver(self,selector:#selector(showPermissions),name:.showPermissions,object:nil)
        menu.addItem(withTitle:"Settings…", action:#selector(showSettings), keyEquivalent:",").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit "+product, action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.menu = menu
        var specs = [kEventHotKeyPressed, kEventHotKeyReleased].map {
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32($0))
        }
        InstallEventHandler(GetApplicationEventTarget(), { _,event,context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            let app = Unmanaged<Launcher>.fromOpaque(context).takeUnretainedValue()
            let pressed = GetEventKind(event) == UInt32(kEventHotKeyPressed)
            if let action = app.gesture.event(pressed: pressed, at: GetEventTime(event)) {
                if action == .message { app.panel.messageFinn() }
                else { app.toggle() }
            }
            return noErr
        }, 2, &specs, Unmanaged.passUnretained(self).toOpaque(), nil)
        panel.model.settingsStore = settings
        settings.changed = { [weak self] preferences,warning in
            guard let self else { return }
            self.register(preferences.hotkey)
            self.access.includeOthers = preferences.includeOtherBrowsers
            self.desk.local.history(preferences.clipboardHistory)
            if self.panel.model.tool?.key == "clipboard" { self.panel.model.showClips() }
            if CommandLine.arguments.contains("--report-hotkey") {
                print("Clipboard history monitoring: \(self.desk.local.monitor != nil)")
                fflush(stdout)
            }
            for model in self.desk.models { model.apply(preferences,warning:warning) }
            self.warmup.configure(preferences)
        }
        settings.start(legacy:SettingsStore.location.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Finnlight/settings.json"))
        if settings.createdDefaults && CommandLine.arguments.count == 1 {
            panel.model.showFirstLaunchHints()
            panel.showPanel()
        }
        if CommandLine.arguments.contains("--check-messages-link") {
            let service = Hermes()
            service.history("") { result in
                print("Native Messages history available: \(result?.nativeChat != nil)")
                print("Linked history available: \(result?.imessage == true)")
                fflush(stdout)
                if result?.imessage == true { service.checkMessagesLink() }
            }
        }
        if CommandLine.arguments.contains("--check-aside") {
            TabRecord.read(includeOthers:false) { rows in
                print("Aside tabs returned: \(rows.filter{$0.detail == "Aside"}.count)")
                fflush(stdout)
            }
        }
        if CommandLine.arguments.contains("--check-access") {
            access.refresh()
            DispatchQueue.main.asyncAfter(deadline:.now()+2) {
                for key in self.access.grants.keys.sorted() {
                    print("Access \(key): \(self.access.grants[key]!.rawValue)")
                }
                fflush(stdout)
            }
        }
        if CommandLine.arguments.contains("--permissions") {
            presentAccess(activate:false)
            DispatchQueue.main.asyncAfter(deadline:.now()+1) {
                print("Permissions window visible: \(self.accessWindow?.isVisible == true)")
                for key in ["Accessibility","Clipboard","Location","Bluetooth","Calendar"] {
                    print("\(key): \(self.access.grants[key]?.rawValue ?? "unknown")")
                }
                fflush(stdout)
            }
        }
        if CommandLine.arguments.contains("--enable-login") {
            let service = SMAppService.mainApp
            if service.status == .notRegistered || service.status == .notFound {
                do { try service.register() }
                catch { print("Login registration failed: \(error.localizedDescription)") }
            }
            print("Login enabled: \(service.status == .enabled), status: \(service.status.rawValue)")
            fflush(stdout)
        }
    }

    @objc func showTasks() { if !panel.isVisible { panel.showPanel() }; panel.model.openTool("tasks") }
    @objc func showTools() { if !panel.isVisible { panel.showPanel() }; panel.model.openTool("tools") }
    @objc func showPermissions() { presentAccess(activate:true) }

    func presentAccess(activate:Bool) {
        panel.hidePanel()
        if accessWindow == nil {
            let window = NSWindow(contentViewController:NSHostingController(rootView:PermissionView(center:access)))
            window.title = product + " Permissions"
            window.styleMask = [.titled,.closable]
            window.isReleasedWhenClosed = false
            window.center()
            accessWindow = window
        }
        access.refresh()
        if activate { NSApp.activate(); accessWindow?.makeKeyAndOrderFront(nil) }
        else { accessWindow?.orderFront(nil) }
    }

    @objc func showSettings() {
        panel.hidePanel()
        if window == nil {
            let controller = NSHostingController(rootView:Basics(store:settings))
            let settingsWindow = NSWindow(contentViewController:controller)
            settingsWindow.title = product+" Settings"
            settingsWindow.styleMask = [.titled,.closable]
            settingsWindow.isReleasedWhenClosed = false
            settingsWindow.center()
            window = settingsWindow
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    private func register(_ key: String) {
        panel.model.keyWarning = ""
        guard key != activeKey else { return }
        let modifiers: Int
        switch key {
        case "command+space": modifiers = cmdKey
        case "option+space": modifiers = optionKey
        case "control+space": modifiers = controlKey
        case "control+option+space": modifiers = controlKey | optionKey
        default: return
        }
        var next: EventHotKeyRef?
        let result = RegisterEventHotKey(UInt32(kVK_Space), UInt32(modifiers),
            EventHotKeyID(signature: 0x46494E4C, id: 1), GetApplicationEventTarget(),
            key == "command+space" ? UInt32(kEventHotKeyExclusive) : 0, &next)
        if CommandLine.arguments.contains("--report-hotkey") {
            print("Hotkey \(key) registration: \(result)")
            fflush(stdout)
        }
        guard result == noErr else {
            panel.model.keyWarning = "Hotkey unavailable. Choose another in Settings."
            return
        }
        if let hotKey { UnregisterEventHotKey(hotKey) }
        gesture = LauncherGesture()
        hotKey = next
        activeKey = key
    }
    @objc func toggle() { if panel.isVisible { panel.hidePanel() } else { panel.showPanel() } }
    func applicationWillTerminate(_ notification: Notification) {
        panel.filePicker.cancel()
        desk.thread?.saveReadingPosition()
        for model in desk.models { model.stop(); model.removeContext() }
    }
}
