import AppKit

enum LocalAction: String, CaseIterable {
    case open = "Open", reveal = "Reveal in Finder", copy = "Copy path"
    case preview = "Quick Look", ask = "Ask Finn about this file"
}

enum Results {
    private static let detector = try? NSDataDetector(types:NSTextCheckingResult.CheckingType.link.rawValue)
    struct MessageLink: Identifiable, Equatable {
        enum Kind { case web, phone, email, address, date }
        let kind: Kind
        let range: NSRange
        let label: String
        let url: URL
        var event: MessageEvent? = nil
        var id: Int { range.location }
        var copyTitle: String {
            switch kind {
            case .web: return "Copy Link"
            case .phone: return "Copy Number"
            case .email: return "Copy Email Address"
            case .address: return "Copy Address"
            case .date: return "Copy Date"
            }
        }
        var messageURL: URL? {
            guard kind == .phone else { return nil }
            return URL(string:"sms:" + url.path)
        }
    }

    private static let chatDetector = try? NSDataDetector(types:
        NSTextCheckingResult.CheckingType([.link,.phoneNumber,.address]).rawValue)

    static func messageLinks(_ text:String) -> [MessageLink] {
        guard text.contains(".") || text.contains(where: { $0.isNumber }) else { return [] }
        return chatDetector?.matches(in:text,range:NSRange(text.startIndex...,in:text)).compactMap { match in
            guard let range = Range(match.range,in:text) else { return nil }
            let raw = String(text[range])
            switch match.resultType {
            case .phoneNumber:
                // Never convert extensions, pauses, USSD sequences or short
                // codes into dial instructions. Build only from visible digits.
                guard raw.allSatisfy({ "0123456789+ ().-\u{00a0}\u{202f}‑".contains($0) }),
                      !raw.dropFirst().contains("+") else { return nil }
                let digits = raw.filter(\.isNumber)
                let international = raw.first == "+"
                guard international ? ((8...15).contains(digits.count) && digits.first != "0")
                                    : (digits.count == 10 || (digits.count == 11 && digits.first == "1")),
                      let url = URL(string:"tel:" + (international ? "+" : "") + digits) else { return nil }
                return MessageLink(kind:.phone,range:match.range,label:raw,url:url)
            case .address:
                guard match.addressComponents?[.street] != nil else { return nil }
                var components = URLComponents()
                components.scheme = "maps"
                components.host = ""
                components.queryItems = [URLQueryItem(name:"q",value:raw)]
                guard let url = components.url else { return nil }
                return MessageLink(kind:.address,range:match.range,label:raw,url:url)
            case .link:
                guard let detected = match.url, let scheme = detected.scheme?.lowercased() else { return nil }
                if scheme == "mailto" {
                    // Never carry hidden headers, recipients or a prefilled body.
                    let address = raw.lowercased().hasPrefix("mailto:") ? String(raw.dropFirst(7)) : raw
                    guard address.range(of:#"^[A-Za-z0-9._+'-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$"#,
                                        options:.regularExpression) != nil,
                          let url = URL(string:"mailto:" + address) else { return nil }
                    return MessageLink(kind:.email,range:match.range,label:address,url:url)
                }
                guard ["http","https"].contains(scheme), let host = detected.host, !host.isEmpty,
                      detected.user == nil, detected.password == nil else { return nil }
                return MessageLink(kind:.web,range:match.range,label:raw,url:detected)
            default: return nil
            }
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

extension Model {
    func openMessageContact(_ link:Results.MessageLink, in turn:ConversationTurn, message:Bool = false) {
        guard !hidden, viaMessages, nativeChat != nil, let native = turn.native, native.id > 0,
              let current = (replies?.items ?? (transcript + [currentExchange])).first(where:{ $0.id == turn.id }),
              current.native?.id == native.id, current.native?.retracted != true,
              current.native?.outgoing == native.outgoing, link.kind != .web,
              Results.messageLinks(native.outgoing ? current.question : current.displayText).contains(link),
              let url = message ? link.messageURL : link.url else { return }
        if !openDestination(url) { attachmentError("Couldn’t open this contact detail.") }
    }
}
