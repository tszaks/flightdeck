import Foundation

// Messages marks which words are a date. The day depends on when the message
// was sent, so "tomorrow" in an old message is not tomorrow today. Anything
// that can't be placed with certainty stays plain text.
struct MessageEvent: Equatable {
    let start: Date
    let end: Date
    let allDay: Bool

    private static let detector = try? NSDataDetector(types:NSTextCheckingResult.CheckingType.date.rawValue)
    private static let weekdays = ["sunday","monday","tuesday","wednesday","thursday","friday","saturday"]
    private static let months = "jan(uary)?|feb(ruary)?|mar(ch)?|apr(il)?|may|june?|july?|aug(ust)?|sept?(ember)?|oct(ober)?|nov(ember)?|dec(ember)?"

    private static func has(_ pattern:String, _ text:String) -> Bool {
        text.range(of:pattern,options:.regularExpression) != nil
    }

    static func resolve(_ text:String, sent:Date, calendar:Calendar = .current) -> MessageEvent? {
        let words = text.lowercased()
        guard text.count <= 120, !has(#"\b(next|last|past|previous|ago|in|week|weeks|month|months|year|years|every|or)\b"#,words),
              let match = detector?.firstMatch(in:text,range:NSRange(text.startIndex...,in:text)),
              let found = match.date else { return nil }
        let timed = has(#"\d\s*(am|pm|a\.m|p\.m)\b|\d:\d\d|\b(noon|midnight)\b|\bat \d"#,words)
        let today = calendar.startOfDay(for:sent)
        let day: Date
        if has("\\b(" + months + #")\.?\s+\d|\b\d{1,2}(st|nd|rd|th)?\s+(of\s+)?("# + months + #")\b|\b\d{1,4}[/-]\d{1,2}\b"#,words) {
            var parts = calendar.dateComponents([.year,.month,.day],from:found)
            if !has(#"\b\d{4}\b|\d[/-]\d{1,2}[/-]\d{2}\b"#,words) {
                // No year was written. Use the one closest to the message.
                let year = calendar.component(.year,from:sent)
                let choices = (year-1...year+1).compactMap { value -> Date? in
                    parts.year = value
                    guard let date = calendar.date(from:parts),
                          calendar.component(.day,from:date) == parts.day else { return nil }
                    return date
                }
                guard let nearest = choices.min(by:{ abs($0.timeIntervalSince(sent)) < abs($1.timeIntervalSince(sent)) }) else { return nil }
                day = nearest
            } else {
                guard let date = calendar.date(from:parts) else { return nil }
                day = date
            }
        } else if let index = weekdays.firstIndex(where:{ has("\\b" + $0 + "\\b",words) }) {
            let ahead = (index + 1 - calendar.component(.weekday,from:sent) + 7) % 7
            day = calendar.date(byAdding:.day,value:ahead,to:today)!
        } else {
            let offset = has(#"\btomorrow\b"#,words) ? 1 : has(#"\byesterday\b"#,words) ? -1 : 0
            guard offset != 0 || timed || has(#"\b(today|tonight|this (morning|afternoon|evening))\b"#,words) else { return nil }
            day = calendar.date(byAdding:.day,value:offset,to:today)!
        }
        guard timed else {
            return MessageEvent(start:day,end:calendar.date(byAdding:.day,value:1,to:day)!,allDay:true)
        }
        let clock = calendar.dateComponents([.hour,.minute],from:found)
        guard let start = calendar.date(bySettingHour:clock.hour ?? 0,minute:clock.minute ?? 0,second:0,of:day) else { return nil }
        return MessageEvent(start:start,end:start.addingTimeInterval(match.duration > 0 ? match.duration : 3600),allDay:false)
    }

    var label: String {
        allDay ? start.formatted(date:.complete,time:.omitted) : start.formatted(date:.complete,time:.shortened)
    }

    // Calendar asks before adding an opened event. Nothing is saved from here.
    func calendarFile(_ title:String, calendar:Calendar = .current) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier:"en_US_POSIX")
        format.calendar = Calendar(identifier:.gregorian)
        func stamp(_ date:Date,_ day:Bool) -> String {
            format.timeZone = day ? calendar.timeZone : TimeZone(identifier:"UTC")
            format.dateFormat = day ? "yyyyMMdd" : "yyyyMMdd'T'HHmmss'Z'"
            return (day ? ";VALUE=DATE:" : ":") + format.string(from:date)
        }
        // One line of text, so message content can't add calendar properties.
        let summary = title.components(separatedBy:.newlines).joined(separator:" ").prefix(60)
            .replacingOccurrences(of:"\\",with:"\\\\").replacingOccurrences(of:",",with:"\\,")
            .replacingOccurrences(of:";",with:"\\;")
        return ["BEGIN:VCALENDAR","VERSION:2.0","PRODID:-//Flightdeck//EN","BEGIN:VEVENT","UID:" + UUID().uuidString,
                "DTSTAMP" + stamp(Date(),false),"DTSTART" + stamp(start,allDay),"DTEND" + stamp(end,allDay),
                "SUMMARY:" + summary,"END:VEVENT","END:VCALENDAR",""].joined(separator:"\r\n")
    }
}

extension ConversationTurn {
    // Contact details and links first, then the dates Messages marked.
    var messageLinks: [Results.MessageLink] {
        guard let native else { return [] }
        let text = native.outgoing ? question : displayText
        let links = Results.messageLinks(text)
        guard let stamp = native.date, let styles = native.styles else { return links }
        let source = text as NSString
        let dates = styles.compactMap { style -> Results.MessageLink? in
            guard style.count == 3, style[2] & 16 != 0, style[0] >= 0, style[1] > 0,
                  style[0] <= source.length, style[1] <= source.length-style[0] else { return nil }
            let range = NSRange(location:style[0],length:style[1])
            guard !links.contains(where:{ NSIntersectionRange($0.range,range).length > 0 }) else { return nil }
            let label = source.substring(with:range)
            guard let event = MessageEvent.resolve(label,sent:Date(timeIntervalSince1970:stamp)),
                  let url = URL(string:"flightdeck-date:\(style[0])") else { return nil }
            return .init(kind:.date,range:range,label:label,url:url,event:event)
        }
        return (links + dates).sorted { $0.range.location < $1.range.location }
    }
}

extension Model {
    func openMessageEvent(_ link:Results.MessageLink, in turn:ConversationTurn) {
        guard !hidden, viaMessages, nativeChat != nil, let event = link.event, let native = turn.native,
              let current = (replies?.items ?? (transcript + [currentExchange])).first(where:{ $0.id == turn.id }),
              current.native?.id == native.id, current.native?.retracted != true,
              current.messageLinks.contains(link) else { return }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("Flightdeck-" + UUID().uuidString + ".ics")
        let text = Data(event.calendarFile(native.outgoing ? current.question : current.displayText).utf8)
        guard FileManager.default.createFile(atPath:file.path,contents:text,attributes:[.posixPermissions:0o600]) else {
            attachmentError("Couldn’t create this event.")
            return
        }
        if !openDestination(file) { attachmentError("Couldn’t open Calendar.") }
        DispatchQueue.main.asyncAfter(deadline:.now()+60) { try? FileManager.default.removeItem(at:file) }
    }
}
