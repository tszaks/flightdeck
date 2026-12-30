import AppKit

let product = "Flightdeck"
let tagline = "Where everything takes off."

struct Hit: Equatable {
    enum Kind { case app, file, setting, math, link, shortcut, tool }
    let name: String
    let kind: Kind
    var url: URL? = nil
    var shortcut: Shortcut? = nil
    var command: Command? = nil
    var category: String {
        switch kind {
        case .app: return "apps"
        case .setting: return "settings"
        case .file: return url?.hasDirectoryPath == true ? "folders" : "files"
        case .math: return "math"
        default: return ""
        }
    }
    var id: String { url?.absoluteString ?? name }
}

enum Search {
    static let settings = [
        ("Displays", "Displays-Settings"),
        ("Sound", "Sound-Settings"), ("Keyboard", "Keyboard-Settings"),
        ("Trackpad", "Trackpad-Settings"), ("Mouse", "Mouse-Settings"),
        ("Accessibility", "Accessibility-Settings"), ("Appearance", "Appearance-Settings"),
        ("Privacy & Security", "settings.PrivacySecurity"), ("Network", "Network-Settings"),
        ("Notifications", "Notifications-Settings"), ("Wallpaper", "Wallpaper-Settings"),
        ("Battery", "Battery-Settings"),
        ("Desktop & Dock", "Desktop-Settings"), ("Control Center", "ControlCenter-Settings"),
        ("Printers & Scanners", "Print-Scan-Settings"), ("Users & Groups", "Users-Groups-Settings")
    ].map { Hit(name: $0.0, kind: .setting, url: URL(string: "x-apple.systempreferences:com.apple.\($0.1).extension")) }
    + [Hit(name: "Wi-Fi", kind: .setting, url: URL(string: "x-apple.systempreferences:com.apple.wifi-settings-extension")),
       Hit(name: "Bluetooth", kind: .setting, url: URL(string: "x-apple.systempreferences:com.apple.BluetoothSettings"))]

    static let applicationRoots = ["/Applications", NSHomeDirectory()+"/Applications", "/System/Applications", "/System/Cryptexes/App/System/Applications", "/System/Library/CoreServices/Applications"]
    static func applications(roots: [String] = applicationRoots) -> [Hit] {
        let manager = FileManager.default
        var hits = [Hit]()
        for root in roots {
            guard let walk = manager.enumerator(at: URL(fileURLWithPath: root),
                includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let url as URL in walk {
                if url.pathExtension == "app" {
                    let display = manager.displayName(atPath: url.path)
                    let name = display.hasSuffix(".app") ? String(display.dropLast(4)) : display
                    hits.append(Hit(name: name, kind: .app, url: url))
                    walk.skipDescendants()
                } else if walk.level >= 3 || !allowed(url) { walk.skipDescendants() }
            }
        }
        guard roots == applicationRoots else { return hits }
        // The default file manager and other foreground system apps may live
        // outside the application directories, alongside non-launchable agents.
        let workspace = NSWorkspace.shared
        var known = Set(hits.compactMap { $0.url?.standardizedFileURL })
        let systemApps = workspace.runningApplications.filter { $0.activationPolicy == .regular }.compactMap(\.bundleURL)
        let managerURL = workspace.urlForApplication(toOpen:manager.homeDirectoryForCurrentUser)
        for url in systemApps + [managerURL].compactMap({$0}) where url.path.hasPrefix("/System/Library/CoreServices/") {
            guard url.pathExtension == "app", known.insert(url.standardizedFileURL).inserted else { continue }
            hits.append(Hit(name:url.deletingPathExtension().lastPathComponent,kind:.app,url:url))
        }
        return hits
    }

    static let excluded: Set<String> = ["node_modules","deriveddata","caches","dist","__pycache__","venv","packages-cache"]
    static func allowed(_ url: URL) -> Bool {
        let library = NSHomeDirectory() + "/Library"
        return url.path != library && !url.path.hasPrefix(library + "/") && !url.pathComponents.contains { $0.hasPrefix(".") || excluded.contains($0.lowercased()) || $0.hasSuffix(".app") }
    }

    static func normalize(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .filter { $0.isLetter || $0.isNumber || $0.isWhitespace }
    }

    struct Entry {
        let hit: Hit
        let key: String
        let id: String
        let words: [[UInt8]]
        let initials:[UInt8]
        let compact:[UInt8]
        init(_ hit: Hit) {
            self.hit = hit
            key = normalize(hit.name)
            id = hit.id
            let tokens = hit.name.split { !$0.isNumber && !$0.isLetter }
            words = tokens.map { Array(normalize(String($0)).utf8) }
            initials = words.compactMap(\.first)
            compact = words.flatMap { $0 }
        }
    }

    // One insertion, deletion, substitution or adjacent transposition in a word prefix.
    static func near(_ q:[UInt8], _ word:[UInt8]) -> Bool {
        guard q.count >= 4, q.count <= 40, word.count >= q.count-1 else { return false }
        var i = 0
        while i < min(q.count,word.count), q[i] == word[i] { i += 1 }
        if i == q.count || i == word.count { return true }
        func matches(_ a:Int,_ b:Int) -> Bool {
            let count = q.count-a
            guard count >= 0, b+count <= word.count else { return false }
            for j in 0..<count where q[a+j] != word[b+j] { return false }
            return true
        }
        if i+1 < q.count && i+1 < word.count && q[i] == word[i+1] && q[i+1] == word[i] && matches(i+2,i+2) { return true }
        return matches(i+1,i+1) || matches(i+1,i) || matches(i,i+1)
    }

    struct Pattern {
        let key:String
        let parts:[[UInt8]]
        let joined:[UInt8]
        init(_ text:String) {
            key = normalize(text)
            parts = key.split(whereSeparator: { $0.isWhitespace }).map { Array($0.utf8) }
            joined = parts.flatMap { $0 }
        }

        // Consume whole query tokens in order, allowing skipped words and
        // compact initials such as "vs" in "vs code".
        func wordMatch(_ entry:Entry) -> Bool {
            guard joined.count >= 2 else { return false }
            if parts.count == 1 { return entry.initials.starts(with:joined) }
            if entry.compact.starts(with:joined) { return true }
            var cursor = 0
            for part in parts {
                guard cursor < entry.words.count else { return false }
                if let i = entry.words[cursor...].firstIndex(where:{ $0.starts(with:part) }) {
                    cursor = i+1
                } else if part.count >= 2 && entry.initials.dropFirst(cursor).starts(with:part) {
                    cursor += part.count
                } else { return false }
            }
            return true
        }

        func exactApp(_ entry: Entry) -> Bool {
            entry.hit.kind == .app && !joined.isEmpty && entry.compact == joined
        }

        func tier(_ entry:Entry) -> (Int,Int)? {
            guard !key.isEmpty else { return nil }
            if entry.key == key || exactApp(entry) { return (8,0) }
            if entry.hit.kind == .file, normalize((entry.hit.name as NSString).deletingPathExtension) == key { return (7,0) }
            if entry.key.hasPrefix(key) { return (6,0) }
            if let range = entry.key.range(of:" "+key) {
                return (5,entry.key.distance(from:entry.key.startIndex,to:range.upperBound)-key.count)
            }
            if wordMatch(entry) { return (4,0) }
            if parts.count == 1, joined.count >= 4, joined.allSatisfy({$0<128}),
               let word = entry.words.firstIndex(where:{ Search.near(joined,$0) }) { return (3,word) }
            if let range = entry.key.range(of:key) {
                return (1,entry.key.distance(from:entry.key.startIndex,to:range.lowerBound))
            }
            return nil
        }
    }

    static func ranked(_ query:String,in entries:[Entry],picks:[String:Int],preferences:Preferences = Preferences()) -> [Hit] {
        let pattern = Pattern(query)
        guard !pattern.key.isEmpty else { return [] }
        var scored = [(Int, Hit)]()
        for entry in entries {
            guard let (tier,offset) = pattern.tier(entry),
                  let order = preferences.results.firstIndex(of:entry.hit.category) else { continue }
            let rank = (tier == 8 && entry.hit.kind != .file ? 300000 : tier >= 4 ? 200000 : tier == 3 ? 100000 : 0)
            let usage = min(8,max(0,picks[entry.id] ?? 0))
            scored.append((rank-order*10000+tier*1000+usage*100-min(offset,49),entry.hit))
        }
        return scored.sorted { a,b in
            a.0 == b.0 ? a.1.name < b.1.name : a.0 > b.0
        }.prefix(preferences.maxResults).map(\.1)
    }

    static func strong(_ hit:Hit,_ query:String) -> Bool {
        hit.kind == .math || hit.kind == .tool || (Pattern(query).tier(Entry(hit))?.0 ?? 0) >= 3
    }

}

// A small arithmetic grammar. Never evaluate the input as code.
struct MathParser {
    private var input: ArraySlice<Character>
    static func solve(_ text: String) -> String? {
        guard text.count <= 256, text.contains(where: { "+-*/×÷^%".contains($0) }),
              text.range(of: #"^\s*(?:\d{4}[-/]\d{1,2}[-/]\d{1,2}|\d{1,2}[-/]\d{1,2}[-/](?:\d{2}|\d{4}))\s*$"#, options: .regularExpression) == nil else { return nil }
        let expression = text.replacingOccurrences(of: #"(?i)%\s+of\s+"#, with:"/100*", options:.regularExpression)
        var parser = MathParser(input: ArraySlice(expression))
        guard let value = parser.expression(), parser.peek == nil, value.isFinite else { return nil }
        return String(format: "%.12g", value)
    }
    private var peek: Character? {
        mutating get {
            while input.first?.isWhitespace == true { input.removeFirst() }
            return input.first
        }
    }
    private mutating func expression() -> Double? {
        guard var n = term() else { return nil }
        while let op = peek, op == "+" || op == "-" {
            input.removeFirst()
            guard var rhs = term() else { return nil }
            if peek == "%" {
                input.removeFirst()
                rhs = n * (rhs / 100)
            }
            n = op == "+" ? n + rhs : n - rhs
        }
        return n
    }
    private mutating func term() -> Double? {
        guard var n = atom() else { return nil }
        while let op = peek, "*/×÷".contains(op) {
            input.removeFirst()
            guard let rhs = atom() else { return nil }
            n = "*×".contains(op) ? n * rhs : n / rhs
        }
        return n
    }
    private mutating func atom() -> Double? {
        guard let first = peek else { return nil }
        if first == "-" || first == "+" {
            input.removeFirst()
            return atom().map { first == "-" ? -$0 : $0 }
        }
        guard let base = primary() else { return nil }
        if peek == "^" {
            input.removeFirst()
            guard let exponent = atom() else { return nil }
            return pow(base,exponent)
        }
        return base
    }
    private mutating func primary() -> Double? {
        if peek == "(" {
            input.removeFirst()
            guard let n = expression(), peek == ")" else { return nil }
            input.removeFirst()
            return n
        }
        let digits = input.prefix { $0.isNumber || $0 == "." }
        input = input.dropFirst(digits.count)
        return Double(String(digits))
    }
}

protocol Files {
    func cancel()
    func find(_ query: String, receive: @escaping ([Hit]) -> Void)
}

final class MetadataFiles: Files {
    var preferences = Preferences()
    private var pending: DispatchWorkItem?
    private var active: NSMetadataQuery?
    private var observer: NSObjectProtocol?
    func cancel() {
        pending?.cancel()
        if let observer { NotificationCenter.default.removeObserver(observer) }
        active?.stop()
        active = nil
        observer = nil
    }

    func find(_ query: String, receive: @escaping ([Hit]) -> Void) {
        guard query.count >= 2 else { cancel(); receive([]); return }
        gather(query, receive:receive)
    }

    typealias Fetch = (NSPredicate, String, @escaping ([String]) -> Void) -> Void
    var fetch: Fetch?
    private func fetchPaths(_ predicate: NSPredicate, _ sort: String, _ done: @escaping ([String]) -> Void) {
        (fetch ?? nativeFetch)(predicate, sort, done)
    }
    private func nativeFetch(_ predicate: NSPredicate, _ sort: String, _ done: @escaping ([String]) -> Void) {
        let search = NSMetadataQuery()
        active = search
        search.searchScopes = preferences.include.map { Preferences.folder($0).path }
        search.predicate = predicate
        search.sortDescriptors = [NSSortDescriptor(key:sort,ascending:false)]
        observer = NotificationCenter.default.addObserver(forName: .NSMetadataQueryDidFinishGathering,
            object: search, queue: .main) { [weak self, weak search] _ in
            guard let self, let search, self.active === search else { return }
            let paths = (0..<min(search.resultCount,500)).compactMap {
                (search.result(at:$0) as? NSMetadataItem)?.value(forAttribute:NSMetadataItemPathKey) as? String
            }
            self.cancel()
            done(paths)
        }
        if !search.start() { cancel(); done([]) }
    }

    func gather(_ query: String?, receive: @escaping ([Hit]) -> Void) {
        cancel()
        guard !preferences.include.isEmpty else { receive([]); return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let predicate: NSPredicate
            if let query {
                let predicates = query.split(whereSeparator: { $0.isWhitespace }).prefix(10).map {
                    NSPredicate(format: "%K CONTAINS[cd] %@", NSMetadataItemFSNameKey, String($0))
                }
                guard let first = predicates.first else { self.cancel(); receive([]); return }
                predicate = predicates.count == 1 ? first : NSCompoundPredicate(andPredicateWithSubpredicates:predicates)
            } else {
                predicate = NSPredicate(format:"%K >= %@",NSMetadataItemLastUsedDateKey,Date().addingTimeInterval(-90*86400) as NSDate)
            }
            let sort = query == nil ? NSMetadataItemLastUsedDateKey : NSMetadataItemFSContentChangeDateKey
            func finish(_ paths: [String]) {
                var seen = Set<String>()
                var hits = [Hit]()
                for path in paths where seen.insert(path).inserted {
                    let url = URL(fileURLWithPath: path)
                    if Search.allowed(url) && self.preferences.allows(url) && self.preferences.results.contains(url.hasDirectoryPath ? "folders" : "files") { hits.append(Hit(name: url.lastPathComponent, kind: .file, url: url)) }
                    if hits.count >= 60 { break }
                }
                receive(hits)
            }
            guard let query else { self.fetchPaths(predicate, sort, finish); return }
            // Ask Spotlight for exact names separately so recency cannot discard them.
            let exact = NSPredicate(format: "%K ==[cd] %@ OR %K BEGINSWITH[cd] %@",
                NSMetadataItemFSNameKey, query, NSMetadataItemFSNameKey, query + ".")
            self.fetchPaths(exact, sort) { paths in
                let names = paths.filter {
                    let name = ($0 as NSString).lastPathComponent
                    return [name,(name as NSString).deletingPathExtension].contains {
                        $0.compare(query,options:[.caseInsensitive,.diacriticInsensitive]) == .orderedSame
                    }
                }
                self.fetchPaths(predicate, sort) { finish(names + $0) }
            }
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now()+0.12, execute: work)
    }
}
