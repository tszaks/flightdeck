import Foundation

// A bounded set of recently returned paths. No file contents, raw queries,
// network access or disk persistence. Spotlight remains authoritative.
final class FileSuggestions {
    var index = NameIndex()
    private struct Entry {
        let hit: Hit
        let name: String
        let date: Date
    }
    private var entries = [Entry]()
    private let limit: Int
    init(limit: Int = 1200) { self.limit = limit }

    func reset() { entries.removeAll(); index = NameIndex() }

    func remember(_ hits: [Hit], at now: Date = Date()) {
        var seen = Set<URL>()
        let additions = hits.compactMap { hit -> Entry? in
            guard hit.kind == .file, let url = hit.url, url.isFileURL, seen.insert(url).inserted else { return nil }
            return Entry(hit: hit, name: Search.normalize(hit.name), date: now)
        }
        guard !additions.isEmpty else { return }
        entries = Array(
            (additions
                + entries.filter { item in
                    guard let url = item.hit.url else { return false }
                    return !seen.contains(url) && now.timeIntervalSince(item.date) < 180
                }).prefix(limit))
    }

    func results(_ text: String, preferences: Preferences, at now: Date = Date()) -> [Hit] {
        guard (!entries.isEmpty || index.count > 0), text.count >= 2, !preferences.include.isEmpty else { return [] }
        let terms = Search.normalize(text).split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard !terms.isEmpty else { return [] }
        var found = [Hit]()
        for item in entries where now.timeIntervalSince(item.date) < 180 {
            guard terms.allSatisfy({ item.name.contains($0) }), let url = item.hit.url,
                preferences.results.contains(item.hit.category), preferences.allows(url),
                FileManager.default.fileExists(atPath: url.path)
            else { continue }
            found.append(item.hit)
            if found.count == 12 { break }
        }
        if found.count < 12 {
            var seen = Set(found.compactMap(\.url))
            for hit in index.matches(terms,limit:32) {
                guard let url = hit.url, seen.insert(url).inserted,
                      preferences.results.contains(hit.category), preferences.allows(url),
                      FileManager.default.fileExists(atPath:url.path) else { continue }
                found.append(hit)
                if found.count == 12 { break }
            }
        }
        return found
    }
}
