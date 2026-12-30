import Foundation

// An immutable filename snapshot built away from the input thread. The shortest
// posting list narrows a lookup before we compare the actual Unicode strings.
struct NameIndex {
    private struct Entry {
        let path: String
        let key: String
        let directory: Bool
    }
    private var rows = [Entry]()
    private var grams = [UInt32: [Int]]()
    private static func tokens(_ word: String) -> Set<UInt32> {
        var set = Set<UInt32>()
        var rolling: UInt32 = 0
        for (i, byte) in word.utf8.enumerated() {
            rolling = ((rolling << 8) | UInt32(byte)) & 0xffffff
            if i > 0 { set.insert(rolling & 0xffff) }
            if i > 1 { set.insert(rolling | 0x1000000) }
        }
        return set
    }
    mutating func insert(path: String, directory: Bool) {
        let name = (path as NSString).lastPathComponent
        let key = Search.normalize(name)
        guard !key.isEmpty else { return }
        for gram in Self.tokens(key) { grams[gram, default: []].append(rows.count) }
        rows.append(Entry(path: path, key: key, directory: directory))
    }
    var count: Int { rows.count }
    func matches(_ terms: [String], limit: Int) -> [Hit] {
        guard limit > 0 else { return [] }
        var ids: [Int]?
        for term in terms {
            for gram in Self.tokens(term) {
                guard let group = grams[gram] else { return [] }
                if group.count < (ids?.count ?? Int.max) { ids = group }
            }
        }
        guard let ids else { return [] }
        var hits = [Hit]()
        for id in ids {
            let row = rows[id]
            guard terms.allSatisfy({ row.key.contains($0) }) else { continue }
            let url = URL(fileURLWithPath: row.path, isDirectory: row.directory)
            hits.append(Hit(name: url.lastPathComponent, kind: .file, url: url))
            if hits.count == limit { break }
        }
        return hits
    }
}

final class FileWarmup {
    private let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .utility
        return queue
    }()
    private var query: NSMetadataQuery?
    private var observer: NSObjectProtocol?
    private var refresh: DispatchWorkItem?
    private var token = UUID()
    private var scope: [String]?
    private(set) var finished = false
    weak var destination: FileSuggestions?
    init(_ destination: FileSuggestions) { self.destination = destination }

    static func roots(_ prefs: Preferences) -> [URL] {
        guard prefs.results.contains("files") || prefs.results.contains("folders") else { return [] }
        let home = FileManager.default.homeDirectoryForCurrentUser
        return prefs.include.flatMap { path -> [URL] in
            let root = Preferences.folder(path)
            if root.path == home.path {
                return ["Desktop", "Documents", "Downloads"].map {
                    home.appendingPathComponent($0, isDirectory: true)
                }
            }
            return root.path == "/" ? [] : [root]
        }.filter { prefs.allows($0) }
    }

    func configure(_ prefs: Preferences, force: Bool = false) {
        let signature = prefs.include + [""] + prefs.skip + [""] + prefs.results
        if !force && scope == signature { return }
        if scope != signature { destination?.index = NameIndex() }
        scope = signature
        refresh?.cancel()
        stop()
        let roots = Self.roots(prefs)
        guard !roots.isEmpty else { return }
        finished = false
        let serial = UUID()
        token = serial
        let search = NSMetadataQuery()
        query = search
        search.operationQueue = queue
        search.searchScopes = roots.map(\.path)
        search.predicate = NSPredicate(
            format: "%K >= %@", NSMetadataItemFSContentChangeDateKey,
            Date().addingTimeInterval(-180 * 86400) as NSDate)
        search.sortDescriptors = [NSSortDescriptor(key: NSMetadataItemFSContentChangeDateKey, ascending: false)]
        let skips = prefs.skip.map { Preferences.folder($0).path }
        let categories = prefs.results
        observer = NotificationCenter.default.addObserver(
            forName: .NSMetadataQueryDidFinishGathering, object: search, queue: queue
        ) { [weak self, weak search] _ in
            guard let search else { return }
            search.disableUpdates()
            defer { search.stop() }
            var snapshot = NameIndex()
            for i in 0..<min(20000, search.resultCount) {
                guard let item = search.result(at: i) as? NSMetadataItem,
                    let path = item.value(forAttribute: NSMetadataItemPathKey) as? String,
                    !skips.contains(where: { path == $0 || path.hasPrefix($0 + "/") }),
                    Search.allowed(URL(fileURLWithPath: path, isDirectory: false))
                else { continue }
                let directory = item.value(forAttribute: NSMetadataItemContentTypeKey) as? String == "public.folder"
                guard categories.contains(directory ? "folders" : "files") else { continue }
                snapshot.insert(path: path, directory: directory)
            }
            let ready = snapshot
            DispatchQueue.main.async { [weak self] in
                guard let self, self.token == serial else { return }
                self.finished = true
                self.destination?.index = ready
                self.stop()
            }
        }
        if !search.start() { stop() }
        var settings = Preferences()
        settings.include = prefs.include
        settings.skip = prefs.skip
        settings.results = prefs.results
        let next = DispatchWorkItem { [weak self] in self?.configure(settings, force: true) }
        refresh = next
        DispatchQueue.main.asyncAfter(deadline: .now() + 300, execute: next)
    }

    func stop() {
        token = UUID()
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        query?.stop()
        query = nil
    }
    deinit {
        refresh?.cancel()
        stop()
    }
}
