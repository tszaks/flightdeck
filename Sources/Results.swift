import AppKit

enum LocalAction: String, CaseIterable {
    case open = "Open", reveal = "Reveal in Finder", copy = "Copy path"
    case preview = "Quick Look", ask = "Ask Finn about this file"
}

enum Results {
    private static let detector = try? NSDataDetector(types:NSTextCheckingResult.CheckingType.link.rawValue)
    static func messageLinks(_ text:String) -> [(NSRange, URL)] {
        guard text.contains(".") else { return [] }
        return detector?.matches(in:text,range:NSRange(text.startIndex...,in:text)).compactMap { match in
            guard let url = match.url, let host = url.host, !host.isEmpty,
                  ["https","http"].contains(url.scheme?.lowercased()), url.user == nil, url.password == nil
            else { return nil }
            return (match.range,url)
        } ?? []
    }

    static func directLink(_ text:String) -> Hit? {
        let range = NSRange(text.startIndex..., in:text)
        let bare = !text.contains(":") && !text.contains("@") && text.contains(".") &&
            detector?.firstMatch(in:text,range:range)?.range == range
        let address = bare ? "https://" + text : text
        guard !text.contains(where:{$0.isWhitespace}),let link = URL(string:address),
              ["http","https"].contains(link.scheme?.lowercased()),
              let host = link.host,!host.isEmpty,link.user == nil,link.password == nil else { return nil }
        return Hit(name:text,kind:.link,url:link)
    }

    // Keep only explicit HTTP(S) destinations and local paths. Never fetch previews.
    static let pattern = try! NSRegularExpression(pattern:
        #"https?://[^\s<>\x22\x60]+|[\x60\x22](?:~/|/)[^\x60\x22\n]+[\x60\x22]|\]\((?:~/|/)[^)]+\)|(?<![\w:/])(?:~/|/(?!/))[^\s<>\x22\x60]+"#)
    static func destinationText(_ token: Substring) -> String {
        if token.hasPrefix("](") { return String(token.dropFirst(2).dropLast()) }
        if token.hasPrefix("`") || token.hasPrefix("\"") { return String(token.dropFirst().dropLast()) }
        var raw = token
        while let last = raw.last, ".,;!?]>".contains(last) { raw.removeLast() }
        var balance = raw.reduce(0) { $0 + ($1 == ")" ? 1 : $1 == "(" ? -1 : 0) }
        while balance > 0 && raw.last == ")" { raw.removeLast(); balance -= 1 }
        return String(raw)
    }

    static func rows(_ text: String) -> [Hit] {
        var result = [Hit]()
        var seen = Set<URL>()
        for match in pattern.matches(in: text, range: NSRange(text.startIndex...,in:text)) {
            guard let range = Range(match.range,in:text) else { continue }
            let raw = destinationText(text[range])
            let url: URL
            if raw.hasPrefix("/") || raw.hasPrefix("~/") {
                let path = (raw as NSString).expandingTildeInPath
                guard !path.hasPrefix("//"), FileManager.default.fileExists(atPath:path) else { continue }
                url = URL(fileURLWithPath:path)
            } else {
                guard let link = URL(string:raw), link.host != nil, link.user == nil, link.password == nil,
                      ["https","http"].contains(link.scheme) else { continue }
                url = link
            }
            if seen.insert(url).inserted {
                result.append(Hit(name:url.isFileURL ? url.path : url.absoluteString, kind:url.isFileURL ? .file : .link, url:url))
            }
        }
        return result
    }
}
