import SwiftUI

struct Shortcut: Codable, Equatable {
    enum Kind: String, Codable { case app, file, folder, url, finn, tool }
    var kind: Kind
    var value: String

    static let documents: Set<String> = [
        "txt","md","rtf","pdf","csv","json","docx","xlsx","pptx","pages","numbers","key",
        "jpg","jpeg","png","gif","heic","webp","mp3","m4a","wav","mov","mp4"
    ]

    var valid: Bool {
        guard !value.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
              !value.contains("\0"), value.count <= 4096 else { return false }
        switch kind {
        case .tool: return Command.find(value) != nil
        case .app: return !value.contains("/")
        case .url:
            guard let url = URL(string:value), let host = url.host, !host.isEmpty else { return false }
            return ["http","https"].contains(url.scheme) && url.user == nil && url.password == nil
        case .file, .folder:
            return Preferences.absolute(value) && (kind == .folder || Self.documents.contains((value as NSString).pathExtension.lowercased()))
        case .finn:
            let request = value.trimmingCharacters(in:.whitespacesAndNewlines)
            return !request.hasPrefix("/") && !request.hasPrefix("-")
        }
    }

    // Resolve on use as well as display. Never interpret an arbitrary path as an app.
    func destination(_ index: [Search.Entry]) -> URL? {
        guard valid else { return nil }
        switch kind {
        case .finn, .tool: return nil
        case .url: return URL(string:value)
        case .app:
            return index.first { $0.hit.kind == .app && $0.hit.name.caseInsensitiveCompare(value) == .orderedSame }?.hit.url
        case .file, .folder:
            let url = Preferences.folder(value).resolvingSymlinksInPath()
            guard let info = try? url.resourceValues(forKeys:[.isDirectoryKey,.isPackageKey,.isRegularFileKey,.isAliasFileKey]),
                  info.isAliasFile != true else { return nil }
            if kind == .folder {
                return info.isDirectory == true && info.isPackage != true ? url : nil
            }
            guard info.isRegularFile == true, Self.documents.contains(url.pathExtension.lowercased()),
                  !FileManager.default.isExecutableFile(atPath:url.path) else { return nil }
            return url
        }
    }
}

struct Preferences: Codable, Equatable {
    static let hotkeys = ["option+space","control+space","control+option+space","command+space"]
    static let themes = ["system","light","dark"]
    static let positions = ["upper","center","lower"]
    static let types = ["math","apps","settings","folders","files"]
    var version = 1
    var clipboardHistory = false
    var includeOtherBrowsers = false
    var hotkey = hotkeys[0]
    var accent = "system"
    var width = 680
    var maxResults = 7
    var position = positions[0]
    var textSize = 16
    var appearance = themes[0]
    var results = types
    var include = ["~"]
    var skip = [String]()
    var terms = [String:String]()
    var shortcuts = [String:Shortcut]()

    var color: Color {
        guard accent.hasPrefix("#"), let hex = UInt32(accent.dropFirst(),radix:16) else { return .accentColor }
        return Color(red: Double(hex >> 16)/255, green:Double(hex >> 8 & 255)/255, blue:Double(hex & 255)/255)
    }
    var selectionTint: Color { accent == "system" ? .clear : color }
    var hotkeyLabel: String {
        hotkey.split(separator: "+").map { part in
            switch part {
            case "control": return "⌃"
            case "option": return "⌥"
            case "command": return "⌘"
            case "space": return " Space"
            default: return String(part)
            }
        }.joined()
    }
    static func absolute(_ path: String) -> Bool {
        (path == "~" || path.hasPrefix("~/") || path.hasPrefix("/")) && !path.hasPrefix("//") && !path.contains("\0")
    }
    static func folder(_ path: String) -> URL {
        URL(fileURLWithPath:(path as NSString).expandingTildeInPath).standardizedFileURL
    }
    func allows(_ url: URL) -> Bool {
        let parts = url.standardizedFileURL.pathComponents
        return include.contains { parts.starts(with: Self.folder($0).pathComponents) }
            && !skip.contains { parts.starts(with: Self.folder($0).pathComponents) }
    }

    static func decode(_ data: Data) throws -> Self {
        let invalid = CocoaError(.fileReadCorruptFile)
        guard data.count <= 262144,
              let raw = try JSONSerialization.jsonObject(with:data) as? [String:Any], raw["version"] != nil,
              var base = try JSONSerialization.jsonObject(with:JSONEncoder().encode(Self())) as? [String:Any],
              raw.keys.allSatisfy({ base[$0] != nil }) else { throw invalid }
        if let items = raw["shortcuts"] as? [String:Any] {
            for item in items.values {
                guard let fields = item as? [String:String], Set(fields.keys) == ["kind","value"] else { throw invalid }
            }
        }
        base.merge(raw) { _, new in new }
        let p = try JSONDecoder().decode(Self.self,from:JSONSerialization.data(withJSONObject:base))
        guard p.version == 1, hotkeys.contains(p.hotkey), themes.contains(p.appearance),
              positions.contains(p.position), (520...960).contains(p.width), (3...10).contains(p.maxResults),
              (13...22).contains(p.textSize), Set(p.results).isSubset(of:types),
              Set(p.results).count == p.results.count,
              p.accent == "system" || p.accent.range(of:"^#[0-9a-fA-F]{6}$", options:.regularExpression) != nil,
              (p.include+p.skip).allSatisfy(absolute),
              p.terms.count <= 100, p.terms.allSatisfy({Definition.valid($0.key,$0.value)}),
              p.shortcuts.allSatisfy({ key, item in
                  (1...32).contains(key.count) && key == key.lowercased() &&
                  key.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" } && item.valid
              }) else { throw invalid }
        return p
    }

    static func isCustomization(_ text: String) -> Bool {
        let q = text.lowercased().trimmingCharacters(in:.whitespacesAndNewlines)
        let patterns = [
            #"^(please |can you |could you )?(make|set|move|resize|change|customize|configure|adjust|reset|enlarge|shrink) (the |this |my )?(launcher|panel|search bar|search field|hotkey|accent color|result order|text size|font size|shortcut|theme|appearance)\b"#,
            #"^(please |can you |could you )?(make (it|this) (a (little|bit) )?(bigger|smaller|wider|narrower|darker|lighter|larger)|switch to (light|dark|system) mode)\s*[.!?]*$"#,
            #"\b(when(ever)? i type|if i type) [^ ,]+,? (open|launch|ask|send|show|run)\b"#,
            #"^(please )?(add|create|remove|delete|change|set up) (a |the |my )?(shortcut|alias|hotkey)\b"#,
            #"^(hide|show|exclude|include|skip|prioritize|reorder|search only) .*(in (the )?(launcher|search results)|from (my )?(search|results)|folders?|file results|app results)$"#
        ]
        let named = q.contains(product.lowercased()) && q.range(of:#"\b(make|change|set|move|resize|customize|configure|reset|use|hide|show|include|skip|exclude|add|remove|switch|bigger|smaller)\b"#,options:.regularExpression) != nil
        if named { return true }
        // Without a launcher name, a different destination makes the request ambiguous.
        if q.range(of:#"\b(in|inside|within|for|on) (?!the launcher\b|search results\b|the search results\b)\S+"#,
                   options:.regularExpression) != nil { return false }
        return patterns.contains { q.range(of:$0,options:.regularExpression) != nil }
    }
}

final class SettingsStore: ObservableObject {
    static var location: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/\(product)/settings.json")
    }
    let url: URL
    private(set) var createdDefaults = false
    @Published private(set) var value = Preferences()
    @Published private(set) var warning = ""
    var changed: (Preferences,String) -> Void = { _,_ in }
    private var directorySource: DispatchSourceFileSystemObject?
    private var fileSource: DispatchSourceFileSystemObject?
    private var pending: DispatchWorkItem?

    init(url: URL) { self.url = url }
    deinit { directorySource?.cancel(); fileSource?.cancel(); pending?.cancel() }

    func start(legacy: URL? = nil) {
        createdDefaults = false
        do {
            try FileManager.default.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
            if !FileManager.default.fileExists(atPath:url.path) {
                if let legacy, FileManager.default.fileExists(atPath:legacy.path) {
                    try FileManager.default.copyItem(at:legacy,to:url)
                } else {
                    try write(Preferences())
                    createdDefaults = true
                }
            }
            directorySource = watch(url.deletingLastPathComponent())
            reload()
        } catch { fail("Couldn’t open settings. Using defaults.") }
    }

    private func watch(_ path: URL) -> DispatchSourceFileSystemObject? {
        let descriptor = open(path.path,O_EVTONLY)
        guard descriptor >= 0 else { return nil }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor:descriptor,
            eventMask:[.write,.delete,.rename,.extend,.attrib],queue:.main)
        source.setCancelHandler { close(descriptor) }
        source.setEventHandler { [weak self] in
            guard let self else { return }
            self.pending?.cancel()
            let job = DispatchWorkItem { [weak self] in self?.reload() }
            self.pending = job
            DispatchQueue.main.asyncAfter(deadline:.now()+0.12,execute:job)
        }
        source.resume()
        return source
    }

    func reload() {
        fileSource?.cancel()
        fileSource = watch(url)
        do {
            let next = try Preferences.decode(Data(contentsOf:url))
            value = next
            warning = ""
            changed(next,"")
        } catch { fail("Couldn’t read settings. Keeping your last settings.") }
    }

    private func fail(_ message: String) {
        warning = message
        changed(value,message)
    }

    private func write(_ settings: Preferences) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted,.sortedKeys,.withoutEscapingSlashes]
        let data = try encoder.encode(settings)
        _ = try Preferences.decode(data)
        try data.write(to:url,options:.atomic)
    }

    // A user edit can arrive before the file watcher has delivered Finn's edit.
    // Merge disjoint changes, and never replace an unreadable file implicitly.
    private func merging(_ edit: Preferences, disk: Preferences) throws -> Preferences {
        guard disk != value else { return edit }
        func object(_ prefs: Preferences) throws -> [String:NSObject] {
            guard let result = try JSONSerialization.jsonObject(with:JSONEncoder().encode(prefs)) as? [String:NSObject] else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return result
        }
        func merge(_ base:[String:NSObject], _ next:[String:NSObject], _ other:[String:NSObject]) throws -> [String:NSObject] {
            var result = other
            for key in Set(base.keys).union(next.keys) where base[key] != next[key] {
                if let a = base[key] as? [String:NSObject],let b = next[key] as? [String:NSObject],let c = other[key] as? [String:NSObject] {
                    result[key] = try merge(a,b,c) as NSDictionary
                } else {
                    guard other[key] == base[key] || other[key] == next[key] else {
                        throw CocoaError(.fileWriteFileExists)
                    }
                    result[key] = next[key]
                }
            }
            return result
        }
        let combined = try merge(object(value),object(edit),object(disk))
        return try Preferences.decode(JSONSerialization.data(withJSONObject:combined))
    }
    func save(_ settings: Preferences) {
        do {
            let disk = try Preferences.decode(Data(contentsOf:url))
            try write(merging(settings,disk:disk))
            reload()
        } catch CocoaError.fileWriteFileExists {
            reload()
            fail("Settings changed elsewhere. Try your edit again.")
        } catch { fail("Couldn’t save settings. Keeping your last settings.") }
    }
    func reset() {
        do { try write(Preferences()); reload() }
        catch { fail("Couldn’t reset settings.") }
    }

    func context(for text: String) -> String {
        guard Preferences.isCustomization(text) else { return text }
        guard let doc = Bundle.main.url(forResource:"Settings",withExtension:"md"),
              let schema = try? String(contentsOf:doc,encoding:.utf8) else { return text }
        return """
        \(text)

        This is a \(product) customization. Edit only \(url.path), preserving unrelated settings. It reloads automatically. Ask if the target is ambiguous. Do not run shortcut actions.
        \(schema)
        """
    }
}

struct Basics: View {
    @ObservedObject var store: SettingsStore

    func binding<T>(_ key: WritableKeyPath<Preferences,T>) -> Binding<T> {
        Binding(get:{ store.value[keyPath:key] }, set:{ value in
            var next = store.value
            next[keyPath:key] = value
            store.save(next)
        })
    }

    var body: some View {
        VStack(spacing:0) {
            VStack(spacing:3) {
                Image(nsImage:NSApp.applicationIconImage).resizable().frame(width:64,height:64)
                Text(product.uppercased()).font(.headline).tracking(2.4)
                Text(tagline).font(.callout).foregroundStyle(.secondary)
            }.padding(.top,12)
            options
        }.frame(width:410,height:570)
    }

    private var options: some View {
        Form {
            Picker("Hotkey",selection:binding(\.hotkey)) {
                ForEach(Preferences.hotkeys,id:\.self) { key in
                    Text(key.replacingOccurrences(of:"+",with:" + ").capitalized).tag(key)
                }
            }
            Picker("Appearance",selection:binding(\.appearance)) {
                ForEach(Preferences.themes,id:\.self) { Text($0.capitalized).tag($0) }
            }
            Picker("Position",selection:binding(\.position)) {
                ForEach(Preferences.positions,id:\.self) { Text($0.capitalized).tag($0) }
            }
            Toggle("Include tabs outside Aside",isOn:binding(\.includeOtherBrowsers))
            Toggle("Clipboard history",isOn:binding(\.clipboardHistory))
            Stepper("Width  \(store.value.width) pt",value:binding(\.width),in:520...960,step:20)
            Stepper("Text  \(store.value.textSize) pt",value:binding(\.textSize),in:13...22)
            if !store.warning.isEmpty { Text(store.warning).foregroundStyle(.secondary) }
            Text("For more options, ask Finn to customize \(product).").foregroundStyle(.secondary)
            Button("Reset to defaults") { store.reset() }
        }.formStyle(.grouped)
    }
}
