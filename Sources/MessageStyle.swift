import SwiftUI

// How Apple Messages presents a bubble. Pure formatting, with no message
// access and no network requests.
enum MessageStyle {
    static func apply(_ styles:[[Int]], to value:NSMutableAttributedString) {
        for style in styles where style.count == 3 {
            let range = NSRange(location:style[0],length:style[1])
            guard style[0] >= 0, style[1] > 0, style[0] <= value.length, style[1] <= value.length-style[0] else { continue }
            var intent: InlinePresentationIntent = []
            if style[2] & 1 != 0 { intent.insert(.stronglyEmphasized) }
            if style[2] & 2 != 0 { intent.insert(.emphasized) }
            if style[2] & 8 != 0 { intent.insert(.strikethrough) }
            if !intent.isEmpty {
                value.addAttribute(.inlinePresentationIntent,value:NSNumber(value:intent.rawValue),range:range)
            }
            if style[2] & 4 != 0 {
                value.addAttribute(.underlineStyle,value:NSUnderlineStyle.single.rawValue,range:range)
            }
        }
    }

    // Up to three emoji on their own are large and have no bubble.
    static func jumbo(_ text:String) -> Bool {
        (1...3).contains(text.count) && text.allSatisfy { character in
            guard let first = character.unicodeScalars.first else { return false }
            return first.properties.isEmojiPresentation ||
                (first.properties.isEmoji && character.unicodeScalars.contains { $0.value == 0xFE0F })
        }
    }
}

enum MessageTime {
    // A new time appears after an hour of quiet.
    static func header(_ date:TimeInterval?, after previous:TimeInterval?) -> TimeInterval? {
        guard let date else { return nil }
        guard let previous else { return date }
        return date-previous >= 3600 ? date : nil
    }

    static func day(_ date:Date, now:Date, calendar:Calendar) -> String {
        let days = calendar.dateComponents([.day],from:calendar.startOfDay(for:date),to:calendar.startOfDay(for:now)).day ?? 0
        switch days {
        case 0: return "Today"
        case 1: return "Yesterday"
        case 2..<7: return date.formatted(.dateTime.weekday(.wide))
        default:
            return calendar.isDate(date,equalTo:now,toGranularity:.year)
                ? date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
                : date.formatted(.dateTime.month(.abbreviated).day().year())
        }
    }

    static func receipt(_ stamp:TimeInterval, now:Date = Date(), calendar:Calendar = .current) -> String {
        let date = Date(timeIntervalSince1970:stamp)
        if calendar.isDate(date,inSameDayAs:now) { return date.formatted(date:.omitted,time:.shortened) }
        return day(date,now:now,calendar:calendar)
    }
}

struct TimeHeader: View {
    let stamp: TimeInterval
    var body: some View {
        let date = Date(timeIntervalSince1970:stamp)
        (Text(verbatim:MessageTime.day(date,now:Date(),calendar:.current)).fontWeight(.semibold)
            + Text(verbatim:" " + date.formatted(date:.omitted,time:.shortened)))
            .font(.caption).foregroundStyle(.secondary)
            .frame(maxWidth:.infinity).frame(height:14).padding(.vertical,8)
    }
}

struct LinkCard: View {
    let link: NativeMessage.Link
    let host: String

    var body: some View {
        VStack(alignment:.leading,spacing:0) {
            if let image = link.image {
                Thumbnail(url:image.url,large:true).frame(width:290,height:152).clipped()
            }
            HStack(spacing:10) {
                VStack(alignment:.leading,spacing:2) {
                    Text(verbatim:link.title).font(.callout.weight(.semibold)).lineLimit(2)
                    Text(verbatim:host.hasPrefix("www.") ? String(host.dropFirst(4)) : host)
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength:0)
                if link.image == nil {
                    if let icon = link.icon {
                        Thumbnail(url:icon.url).frame(width:32,height:32).clipShape(RoundedRectangle(cornerRadius:7))
                    } else { Image(systemName:"safari").font(.title2).foregroundStyle(.secondary) }
                }
            }.padding(.horizontal,12).padding(.vertical,9)
        }
        .frame(width:290,alignment:.leading)
        .background(.primary.opacity(0.09))
        .clipShape(RoundedRectangle(cornerRadius:16,style:.continuous))
        .contentShape(Rectangle())
    }
}

extension NativeMessage.Part {
    func isVideo(in turn:ConversationTurn) -> Bool {
        guard let file, let files = turn.native?.files, files.indices.contains(file) else { return false }
        return files[file].mime.hasPrefix("video/")
    }
}

extension ConversationTurn {
    // Only replace a message that is nothing but its link.
    var linkCard: (link:NativeMessage.Link,url:URL)? {
        guard let native, let link = native.link, native.files.isEmpty, images.isEmpty else { return nil }
        let text = (native.outgoing ? question : answer).trimmingCharacters(in:.whitespacesAndNewlines)
        let found = Results.messageLinks(text)
        guard found.count == 1, found[0].kind == .web, found[0].range.length == (text as NSString).length else { return nil }
        return (link,found[0].url)
    }

    func piece(_ segment:NativeMessage.Segment, last:Bool) -> ConversationTurn? {
        guard let text = segment.text, var item = native else { return nil }
        item.styles = segment.styles
        item.myTapback = nil
        item.layout = nil
        item.link = nil
        item.badges = segment.badges ?? ""
        return ConversationTurn(id:id,question:item.outgoing ? text : "",answer:item.outgoing ? "" : text,
            displayText:item.outgoing ? "" : text,card:nil,checked:[],links:[],height:0,images:images,native:item,
            grouped:grouped || !last)
    }
}
