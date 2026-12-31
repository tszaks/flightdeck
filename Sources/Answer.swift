import Charts
import LinkPresentation
import SwiftUI
import Translation
import UniformTypeIdentifiers

struct ReadingPane<Content: View>: View {
    @Binding var offset: CGFloat
    @State private var position = ScrollPosition(edge: .top)
    @ViewBuilder var content: () -> Content
    init(offset: Binding<CGFloat> = .constant(0), @ViewBuilder content: @escaping () -> Content) {
        _offset = offset
        self.content = content
    }
    @State private var edges = [false, false]
    var body: some View {
        ScrollView {
            content().padding(.vertical, 4)
        }
        .scrollPosition($position)
        .onAppear { if offset > 0 { position.scrollTo(y: offset) } }
        .onScrollGeometryChange(for: CGFloat.self) { geometry in
            max(0, geometry.visibleRect.minY)
        } action: { _, y in
            offset = y
        }
        .onScrollGeometryChange(for: [Bool].self) { geometry in
            [geometry.visibleRect.minY > 1, geometry.visibleRect.maxY < geometry.contentSize.height - 1]
        } action: { _, flags in
            edges = flags
        }
        .mask {
            GeometryReader { geo in
                let fade = min(0.28, 22 / max(1, geo.size.height))
                LinearGradient(
                    stops: [
                        .init(color: edges[0] ? .clear : .black, location: 0),
                        .init(color: .black, location: fade),
                        .init(color: .black, location: 1 - fade),
                        .init(color: edges[1] ? .clear : .black, location: 1),
                    ], startPoint: .top, endPoint: .bottom)
            }
        }
    }
}

// Render only a small data vocabulary. No executable actions in model output.
struct Card: Decodable, Equatable {
    enum Kind: String, Decodable {
        case list, table, chart, calendar, form, progress, preview, checklist, comparison, dashboard, report
    }
    let kind: Kind
    let title: String
    let columns: [String]
    let rows: [[String]]
    static let fences = ["```" + product.lowercased(), "```finnlight"]
    static let instruction = """
        When the user needs structured data, optionally finish with one fenced \(product.lowercased()) block containing only JSON:
        {"kind":"table","title":"Title","columns":["Name","Count"],"rows":[["Label","2"]]}.
        Use only actual data. All cells are strings. Choose list, checklist, comparison, report, dashboard (metric, numeric value), sortable table, chart (label and numeric value), calendar (time and item), form (field name and default value), progress (label and percent), or preview. At most 6 columns and 80 rows. Never represent approvals as cards. Plain answers need no block.
        """
    static func parse(_ message: String) -> (String, Card?) {
        guard
            let marker = fences.compactMap({ message.range(of: $0 + "\n", options: .backwards) }).max(by: {
                $0.lowerBound < $1.lowerBound
            }),
            let end = message[marker.upperBound...].range(of: "```"),
            message[end.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return (message, nil) }
        let data = Data(message[marker.upperBound..<end.lowerBound].utf8)
        guard data.count < 65536, let card = try? JSONDecoder().decode(Card.self, from: data),
            (1...6).contains(card.columns.count), (1...80).contains(card.rows.count),
            card.rows.allSatisfy({ $0.count == card.columns.count }),
            ![.form, .progress, .chart, .dashboard].contains(card.kind) || card.columns.count == 2,
            ![.progress, .chart, .dashboard].contains(card.kind)
                || card.rows.allSatisfy({ Double($0[1])?.isFinite == true })
        else { return (message, nil) }
        let caption = message[..<marker.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        return (caption.isEmpty ? card.title : caption, card)
    }
    var links: [Hit] {
        rows.compactMap { row in
            guard
                let url = row.compactMap({ URL(string: $0) }).first(where: {
                    ["https", "http"].contains($0.scheme) && $0.host != nil && $0.user == nil
                        && $0.password == nil
                })
            else { return nil }
            return Hit(
                name: row.filter { $0 != url.absoluteString }.prefix(2).joined(separator: " · ") + " — "
                    + (url.host ?? ""), kind: .link, url: url)
        }
    }
    var plain: String { ([columns] + rows).map { $0.joined(separator: "\t") }.joined(separator: "\n") }
    func sorted(_ column: Int?, ascending: Bool) -> [[String]] {
        guard let column else { return rows }
        return rows.sorted { a, b in
            if let x = Double(a[column]), let y = Double(b[column]) { return ascending ? x < y : x > y }
            return a[column].localizedStandardCompare(b[column])
                == (ascending ? .orderedAscending : .orderedDescending)
        }
    }
}

struct CardView: View {
    let card: Card
    let draft: (String) -> Void
    @Binding var checked: Set<Int>
    init(card: Card, checked: Binding<Set<Int>> = .constant([]), draft: @escaping (String) -> Void) {
        self.card = card
        self._checked = checked
        self.draft = draft
    }
    @State private var sort: Int?
    @State private var ascending = true
    @State private var fields = [Int: String]()
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if card.kind == .checklist {
                ProgressView(value: Double(checked.count), total: Double(card.rows.count))
                Text("\(checked.count) of \(card.rows.count) complete").foregroundStyle(.secondary)
                ForEach(card.rows.indices, id: \.self) { i in
                    Toggle(
                        isOn: Binding(
                            get: { checked.contains(i) },
                            set: { on in
                                if on { checked.insert(i) } else { checked.remove(i) }
                            })
                    ) {
                        Text(verbatim: card.rows[i].joined(separator: " · ")).strikethrough(
                            checked.contains(i))
                    }
                    .toggleStyle(.checkbox)
                }
            }
            if card.kind == .chart || card.kind == .dashboard {
                Chart(Array(card.rows.enumerated()), id: \.offset) { _, row in
                    if let number = Double(row[1]), number.isFinite {
                        BarMark(x: .value(card.columns[0], row[0]), y: .value(card.columns[1], number))
                            .cornerRadius(4)
                    }
                }.frame(height: 130)
            }
            if card.kind == .form {
                ForEach(card.rows.indices, id: \.self) { i in
                    HStack {
                        Text(verbatim: card.rows[i][0])
                        TextField(
                            "Value",
                            text: Binding(get: { fields[i] ?? card.rows[i][1] }, set: { fields[i] = $0 }))
                    }
                }
                Button("Review reply") {
                    draft(
                        card.rows.indices.map { card.rows[$0][0] + " — " + (fields[$0] ?? card.rows[$0][1]) }
                            .joined(separator: ", "))
                }
            } else if card.kind != .checklist {
                HStack {
                    ForEach(card.columns.indices, id: \.self) { i in
                        Button {
                            ascending = sort == i ? !ascending : true
                            sort = i
                        } label: {
                            Text(verbatim: card.columns[i] + (sort == i ? (ascending ? " ↑" : " ↓") : ""))
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }.buttonStyle(.plain).foregroundStyle(.secondary)
                    }
                }
                ForEach(Array(card.sorted(sort, ascending: ascending).enumerated()), id: \.offset) { _, row in
                    Divider()
                    HStack {
                        ForEach(row.indices, id: \.self) { i in
                            Text(verbatim: row[i]).textSelection(.enabled).frame(
                                maxWidth: .infinity, alignment: .leading)
                        }
                        if card.kind == .calendar || card.kind == .list {
                            Button("Use") { draft(row.joined(separator: " ")) }
                        }
                    }
                    if card.kind == .progress, let n = Double(row[1]), n.isFinite {
                        ProgressView(value: max(0, min(n, 100)), total: 100)
                    }
                }
            }
        }.padding(.vertical, 8)
    }
}

// A single quiet pulse moves across the three dots. There is no timer when
// the panel is hidden or Reduce Motion is enabled.
struct TypingBubble: View {
    let active: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    @State private var start = Date()

    static func intensity(_ index: Int, elapsed: TimeInterval) -> Double {
        let t = elapsed.truncatingRemainder(dividingBy: 1.35) - Double(index) * 0.17
        guard (0...0.72).contains(t) else { return 0 }
        return (1 - cos(t * 2 * .pi / 0.72)) / 2
    }

    private func dots(_ elapsed: TimeInterval?) -> some View {
        HStack(spacing: 4) {
            ForEach(0..<3, id: \.self) { index in
                let phase = elapsed.map { Self.intensity(index, elapsed: $0) } ?? 0.25
                Circle().fill(.primary.opacity(0.31 + 0.48 * phase))
                    .frame(width: 6, height: 6)
                    .scaleEffect(1 + phase * 0.13)
                    .offset(y: -phase * 1.3)
            }
        }
    }

    var body: some View {
        let fill = Color.primary.opacity(scheme == .dark ? 0.13 : 0.085)
        Group {
            if active && !reduceMotion {
                TimelineView(.animation(minimumInterval: 1.0 / 30)) { tick in
                    dots(tick.date.timeIntervalSince(start))
                }
            } else {
                dots(nil)
            }
        }
        .frame(width: 48, height: 28)
        .background(fill, in: Bubble(outgoing: false))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Finn is typing")
    }
}

struct FinnAvatar: View {
    let image: NSImage?
    var size: CGFloat = 30

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().scaledToFill()
            } else {
                Image(nsImage: Brand.mark).resizable().scaledToFit()
                    .padding(size * 0.19).foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size).clipShape(Circle())
        .accessibilityLabel("Finn")
    }
}

private struct Bubble: Shape {
    let outgoing: Bool
    var grouped = false

    func path(in rect: CGRect) -> Path {
        let r = min(18, min(rect.width, rect.height) / 2)
        if grouped { return Path(roundedRect:rect, cornerRadius:r) }
        let w = rect.width
        let h = rect.height
        var p = Path()
        p.move(to: CGPoint(x: r, y: 0))
        p.addLine(to: CGPoint(x: w - r, y: 0))
        p.addArc(
            center: CGPoint(x: w - r, y: r), radius: r, startAngle: .degrees(-90), endAngle: .zero,
            clockwise: false)
        p.addLine(to: CGPoint(x: w, y: h - r))
        p.addArc(
            center: CGPoint(x: w - r, y: h - r), radius: r, startAngle: .zero, endAngle: .degrees(90),
            clockwise: false)
        p.addLine(to: CGPoint(x: r, y: h))
        p.addQuadCurve(to: CGPoint(x: 6, y: h - 3), control: CGPoint(x: 10, y: h))
        p.addQuadCurve(to: CGPoint(x: -5, y: h), control: CGPoint(x: 2, y: h))
        p.addQuadCurve(to: CGPoint(x: 0, y: h - r), control: CGPoint(x: 1, y: h - 4))
        p.addLine(to: CGPoint(x: 0, y: r))
        p.addArc(
            center: CGPoint(x: r, y: r), radius: r, startAngle: .degrees(180), endAngle: .degrees(270),
            clockwise: false)
        p.closeSubpath()
        return outgoing ? p.applying(CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: w, ty: 0)) : p
    }
}

struct TapbackPicker: View {
    let selected: String?
    let choose: (String) -> Void
    let more: (() -> Void)?

    static func title(_ glyph:String, selected:String?) -> String {
        let label = MessageAction.native[glyph] ?? glyph
        return selected == glyph ? "Remove " + label : label
    }

    var body: some View {
        HStack(spacing:3) {
            ForEach(Model.tapbacks,id:\.self) { glyph in
                Button { choose(glyph) } label: {
                    Text(glyph).font(.system(size:20)).frame(width:36,height:36)
                        .background(selected == glyph ? Color.blue.opacity(0.24) : .clear,in:Circle())
                        .overlay { if selected == glyph { Circle().stroke(.blue,lineWidth:1.5) } }
                }.buttonStyle(.plain)
                    .accessibilityLabel(Self.title(glyph,selected:selected))
                    .accessibilityAddTraits(selected == glyph ? .isSelected : [])
                    .help(Self.title(glyph,selected:selected))
            }
            if let more {
                let custom = selected.flatMap { Model.tapbacks.contains($0) ? nil : $0 }
                Button(action:more) {
                    Group {
                        if let custom { Text(verbatim:custom).font(.system(size:20)) }
                        else { Image(systemName:"face.smiling") }
                    }.frame(width:36,height:36)
                        .background(custom == nil ? .clear : Color.blue.opacity(0.24),in:Circle())
                        .overlay { if custom != nil { Circle().stroke(.blue,lineWidth:1.5) } }
                }.buttonStyle(.plain).help("More Emoji in Messages")
                    .accessibilityLabel(custom.map { "Your reaction " + $0 + ". More Emoji in Messages" } ?? "More Emoji in Messages")
            }
        }.padding(6)
    }
}

private struct TapbackBadge: View {
    let glyphs: String
    var body: some View {
        Text(verbatim:glyphs).font(.system(size:14)).lineLimit(1)
            .padding(.horizontal,5).frame(height:23)
            .background(.regularMaterial,in:Capsule())
            .shadow(color:.black.opacity(0.12),radius:2,y:1)
            .accessibilityLabel("Reactions: " + glyphs)
    }
}

private struct AttachmentExport: ViewModifier {
    let model: Model
    let turn: ConversationTurn
    let part: NativeMessage.Part
    let copyLabel: String
    let copy: () -> Void
    let dragFromLabel: Bool

    @ViewBuilder func body(content: Content) -> some View {
        if part.asset != nil && !dragFromLabel {
            content.onDrag { model.dragMessageAsset(turn,part:part) }
                .accessibilityAction(named:Text(copyLabel),copy)
        } else { content }
    }
}

private struct MessageAttachment: View {
    @ObservedObject var model: Model
    let turn: ConversationTurn
    let part: NativeMessage.Part
    @State private var choosing = false

    @State private var copied: UUID?
    private var url: URL? { turn.attachmentURL(part) }
    private var copyLabel: String { part.photo == nil ? "Copy File" : "Copy Image" }
    private var audio: MessageAudio.Clip? {
        guard let index = part.file, let files = turn.native?.files, files.indices.contains(index),
              let asset = part.asset, let url, asset.url.path == url.path,
              files[index].mime.hasPrefix("audio/") || ["m4a","caf","wav","mp3","aac","aiff"].contains(url.pathExtension.lowercased())
        else { return nil }
        return MessageAudio.Clip(turn:turn.id,asset:asset)
    }
    private func copyMedia() {
        model.copyMessageAsset(turn,part:part) { success in
            guard success else { return }
            let token = UUID()
            copied = token
            DispatchQueue.main.asyncAfter(deadline:.now()+1.2) {
                if copied == token { copied = nil }
            }
        }
    }
    private var canReact: Bool {
        guard let url, model.canOpenMessages, !model.sendingReaction.contains(turn.id), !model.performingNativeAction else { return false }
        return BubbleIdentity(attachment:url,turn:turn) != nil
    }
    private func preview() {
        guard let url else { return }
        if part.asset != nil {
            model.previewMessageAttachment(turn,part:part)
            return
        }
        model.messageAudio.stop()
        model.preview = url
        model.resize()
    }
    private func react(_ action:MessageAction) {
        choosing = false
        guard canReact, let url else { return }
        model.nativeAction(action,turn:turn,attachmentURL:url)
    }

    // Messages keeps the transcript after the recording expires.
    @ViewBuilder private var transcript: some View {
        if let index = part.file, let files = turn.native?.files, files.indices.contains(index),
           let text = files[index].transcript {
            Text(verbatim:text).font(.callout).foregroundStyle(.secondary)
                .textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
                .frame(maxWidth:280,alignment:turn.native?.outgoing == false ? .leading : .trailing)
                .accessibilityLabel("Transcript: " + text)
        }
    }

    @ViewBuilder private var thumbnail: some View {
        if part.photo != nil {
            if let url { Thumbnail(url:url,fit:true,radius:16).accessibilityLabel("Photo") }
            else { Label("Photo unavailable",systemImage:"photo").foregroundStyle(.secondary) }
        } else if part.isVideo(in:turn), let url {
            Thumbnail(url:url,fit:true,radius:16)
                .overlay {
                    Image(systemName:"play.circle.fill").font(.system(size:40))
                        .symbolRenderingMode(.palette).foregroundStyle(.white,.black.opacity(0.45))
                }.accessibilityElement(children:.ignore).accessibilityLabel("Video")
        } else if let index = part.file, let files = turn.native?.files, files.indices.contains(index) {
            let file = files[index]
            let type = file.transcript != nil ? .audio : UTType(filenameExtension:(file.name as NSString).pathExtension) ?? .data
            let detail = url == nil ? "Not on this Mac" : type.localizedDescription
            HStack(spacing:10) {
                Image(nsImage:NSWorkspace.shared.icon(for:type)).resizable().frame(width:28,height:28)
                VStack(alignment:.leading,spacing:1) {
                    Text(verbatim:file.transcript != nil && url == nil ? "Audio Message" : file.name).lineLimit(1).truncationMode(.middle)
                    Text(verbatim:[detail,part.asset.map {
                        ByteCountFormatter.string(fromByteCount:$0.size,countStyle:.file)
                    }].compactMap { $0 }.joined(separator:" · "))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .padding(.horizontal,12).frame(height:46)
            .background(.primary.opacity(0.09),in:RoundedRectangle(cornerRadius:15))
        }
    }

    var body: some View {
        let incoming = turn.native?.outgoing == false
        Group {
            if let audio {
                VStack(alignment:incoming ? .leading : .trailing,spacing:4) {
                    AudioBubble(playback:model.messageAudio,clip:audio,outgoing:!incoming,
                        valid:{ model.voice == nil && model.messageAsset(turn,part:part) == audio.asset },
                        failed:{ model.attachmentError("Couldn’t play this recording. Try Quick Look.") },
                        drag:{ model.dragMessageAsset(turn,part:part) })
                        .accessibilityAction(named:Text(copyLabel),copyMedia)
                    transcript
                }
            } else if canReact {
                thumbnail.contentShape(Rectangle())
                    .gesture(TapGesture(count:2).exclusively(before:TapGesture()).onEnded { tap in
                        switch tap {
                        case .first: choosing = true
                        case .second: preview()
                        }
                    })
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { preview() }
                    .accessibilityAction(named:"Tapback") { choosing = true }
            } else {
                VStack(alignment:incoming ? .leading : .trailing,spacing:4) {
                    Button { if url == nil { model.openMessages() } else { preview() } } label: { thumbnail }
                        .buttonStyle(.plain).disabled(url == nil && !model.canOpenMessages)
                        .help(url == nil ? "Open in Messages to download" : "Quick Look")
                    transcript
                }
            }
        }
        .overlay(alignment:incoming ? .topTrailing : .topLeading) {
            if !part.badges.isEmpty {
                Button {
                    if canReact { choosing = true } else { model.openMessages() }
                } label: { TapbackBadge(glyphs:part.badges) }
                .buttonStyle(.plain).offset(x:incoming ? 6 : -6,y:-12)
                .help(canReact ? "Tapback" : "View reactions in Messages")
            }
        }
        .overlay {
            let mine = turn.mediaParts.firstIndex(of:part)
            let placed = turn.native?.stickers?.filter { $0.part != nil && $0.part == mine } ?? []
            if !placed.isEmpty { StickerLayer(stickers:placed) }
        }
        .overlay(alignment:.bottomTrailing) {
            if copied != nil {
                Image(systemName:"checkmark").font(.caption.bold()).padding(5)
                    .background(.regularMaterial,in:Circle()).padding(5)
                    .accessibilityLabel("Copied").allowsHitTesting(false)
            }
        }
        .modifier(AttachmentExport(model:model,turn:turn,part:part,copyLabel:copyLabel,copy:copyMedia,dragFromLabel:audio != nil))
        .contextMenu {
            if part.asset != nil { Button(copyLabel,action:copyMedia) }
            if url != nil { Button("Quick Look",action:preview) }
            if canReact {
                Menu("Tapback") {
                    ForEach(Model.tapbacks,id:\.self) { glyph in
                        Button(part.myTapback == glyph ? "Remove " + glyph : glyph) { react(.tapback(glyph)) }
                    }
                    Button("More Emoji in Messages…") { react(.emoji) }
                }
                if !part.badges.isEmpty { Button("Tapback Details…") { react(.tapbackDetails) } }
                Button("Attach Sticker…") { react(.sticker) }
                Button("Forward…") { react(.forward) }
                Button("Delete…",role:.destructive) { react(.delete) }
            }
            if model.canOpenMessages { Button("Open Conversation in Messages") { model.openMessages() } }
        }
        .popover(isPresented:$choosing,arrowEdge:.top) {
            TapbackPicker(selected:part.myTapback,choose:{ react(.tapback($0)) },more:{ react(.emoji) })
        }
    }
}

private struct BubbleText: View {
    let turn: ConversationTurn
    let outgoing: Bool
    let model: Model
    let receipt: MessageReceipt?
    let canReact: Bool
    let width: CGFloat
    let fontSize: CGFloat

    init(turn: ConversationTurn, outgoing: Bool, model: Model) {
        self.turn = turn
        self.outgoing = outgoing
        self.model = model
        messageLinks = turn.messageLinks
        let pair = model.receipts[turn.id]
        receipt = outgoing ? pair?.outgoing : pair?.incoming
        canReact = (pair != nil || (model.canOpenMessages && BubbleIdentity(turn) != nil))
            && model.session != nil && !model.sendingReaction.contains(turn.id)
        width = model.bubbleWidth
        fontSize = CGFloat(model.preferences.textSize)
    }

    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var hovering = false
    @State private var revealed = false
    @State private var translating = false
    @State private var plays = 0
    @State private var choosing = false
    @State private var confirmingUndo = false
    @State private var previewLink: URL?
    @State private var contact: Results.MessageLink?
    private let messageLinks: [Results.MessageLink]
    private var formatted: AttributedString {
        if turn.native == nil { return outgoing ? AttributedString(text) : turn.richAnswer }
        let value = NSMutableAttributedString(string:text)
        for link in messageLinks {
            value.addAttribute(.link,value:link.url,range:link.range)
            value.addAttribute(.underlineStyle,value:NSUnderlineStyle.single.rawValue,range:link.range)
        }
        MessageStyle.apply(turn.native?.styles ?? [],to:value)
        return AttributedString(value)
    }
    @State private var copied: UUID?

    private var text: String { outgoing ? turn.question : turn.displayText }
    private var original: String {
        outgoing ? turn.question : turn.answer + (turn.card.map { "\n" + $0.plain } ?? "")
    }
    private var myTapback: String? { turn.native == nil ? receipt?.user : turn.native?.myTapback }
    private var badges: String { turn.native?.badges ?? [receipt?.agent, receipt?.user].compactMap { $0 }.joined() }

    private func copy() {
        guard model.copy(original) else { return }
        let token = UUID()
        copied = token
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.3) {
            if copied == token { copied = nil }
        }
    }
    private func react(_ glyph: String) {
        choosing = false
        if turn.native != nil { model.nativeAction(.tapback(glyph),turn:turn) }
        else { model.syncMessages(turn, reactingTo: outgoing, emoji: glyph) }
    }
    @ViewBuilder private func contactButtons(_ link:Results.MessageLink) -> some View {
        if link.kind == .phone {
            Button("Call") { openContact(link) }
            Button("Message") { openContact(link,message:true) }
        } else if link.kind == .email {
            Button("Compose Email") { openContact(link) }
        } else if link.kind == .address {
            Button("Open in Maps") { openContact(link) }
        } else if let event = link.event {
            Button("Create Event…") {
                contact = nil
                model.openMessageEvent(link,in:turn)
            }.help(event.label)
        }
        Button(link.copyTitle) {
            contact = nil
            _ = model.copy(link.label)
        }
    }

    private func openContact(_ link:Results.MessageLink,message:Bool = false) {
        contact = nil
        model.openMessageContact(link,in:turn,message:message)
    }

    private var copyControl: some View {
        Button(action: copy) {
            Image(systemName: copied == nil ? "doc.on.doc" : "checkmark")
                .font(.system(size: 13, weight: .medium)).frame(width: 26, height: 30).contentShape(
                    Rectangle())
        }
        .buttonStyle(.plain).foregroundStyle(.secondary)
        .opacity(hovering ? 1 : 0).allowsHitTesting(hovering)
        .animation(reduced ? nil : .easeOut(duration: 0.12), value: hovering)
        .accessibilityLabel(copied == nil ? "Copy message" : "Copied")
        .help("Copy message")
    }
    private var fill: Color {
        guard outgoing else { return Color.primary.opacity(scheme == .dark ? 0.13 : 0.085) }
        if turn.native?.service != nil { return Color(red:0.09,green:contrast == .increased ? 0.38 : 0.52,blue:0.2) }
        return Color(red:0.02,green:contrast == .increased ? 0.31 : 0.42,blue:0.87)
    }
    private var concealed: Bool { turn.native?.effect == "Invisible Ink" && !revealed }

    @ViewBuilder private var content: some View {
        if concealed {
            Button { revealed = true } label: {
                Label("Invisible Ink",systemImage:"sparkles").font(.system(size:fontSize))
                    .foregroundStyle(outgoing ? Color.white : Color.primary)
                    .padding(.horizontal,14).padding(.vertical,8)
                    .background(fill,in:Bubble(outgoing:outgoing,grouped:turn.grouped))
            }.buttonStyle(.plain).help("Show message")
        } else if let card = turn.linkCard {
            LinkCard(link:card.link,host:card.url.host ?? "")
                .gesture(TapGesture(count:2).exclusively(before:TapGesture()).onEnded { tap in
                    switch tap {
                    case .first: if canReact { choosing = true }
                    case .second: _ = model.openDestination(card.url)
                    }
                })
                .help(card.url.absoluteString)
                .accessibilityAddTraits(.isLink)
                .accessibilityAction { _ = model.openDestination(card.url) }
        } else if turn.native != nil && MessageStyle.jumbo(text) {
            Text(verbatim:text).font(.system(size:fontSize*3)).fixedSize()
        } else { prose }
    }
    private var prose: some View {
        Text(formatted)
            .tint(outgoing ? .white : Color(nsColor: .linkColor))
            .environment(
                \.openURL,
                OpenURLAction { url in
                    if let link = messageLinks.first(where:{ $0.url == url }) {
                        if link.kind != .web {
                            contact = link
                            return .handled
                        }
                        return model.openDestination(url) ? .handled : .discarded
                    }
                    guard !outgoing, let hit = turn.links.first(where: { $0.kind == .link && $0.url == url })
                    else { return .discarded }
                    model.choose(hit)
                    return .handled
                }
            )
            .help(
                !outgoing && !turn.webLinks.isEmpty ? turn.webLinks.map(\.name).joined(separator: "\n") : ""
            )
            .textSelection(.enabled)
            .font(.system(size: fontSize))
            .lineSpacing(2)
            .foregroundStyle(outgoing ? Color.white : Color.primary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(fill,in:Bubble(outgoing:outgoing,grouped:turn.grouped))
    }
    private func playEffect() {
        guard !reduced, let effect = turn.native?.effect else { return }
        if ScreenEffect.names.contains(effect) { model.play(effect,text:text) } else { plays += 1 }
    }
    private var message: some View {
        content
            .modifier(BubbleEffect(name:turn.native?.effect,plays:plays))
            .overlay {
                let placed = turn.native?.stickers?.filter { $0.part == nil } ?? []
                if !placed.isEmpty { StickerLayer(stickers:placed) }
            }
            .onAppear {
                // Play once as it arrives. Older messages wait for Replay.
                if turn.native?.outgoing == false, let sent = turn.native?.date,
                   (0..<10).contains(Date().timeIntervalSince1970-sent) { playEffect() }
            }
            .translationPresentation(isPresented:$translating,text:text)
            .overlay(alignment: outgoing ? .topLeading : .topTrailing) {
                if !badges.isEmpty {
                    Button {
                        if canReact { choosing = true }
                        else if turn.native != nil { model.openMessages() }
                    } label: {
                        TapbackBadge(glyphs:badges)
                    }.buttonStyle(.plain).offset(x: outgoing ? -6 : 6, y: -13)
                }
            }
            .contentShape(Rectangle())
            .simultaneousGesture(TapGesture(count: 2).onEnded { if canReact && turn.linkCard == nil { choosing = true } })
            .contextMenu {
                Button("Copy", action: copy)
                if turn.native != nil && !concealed && turn.linkCard == nil { Button("Translate") { translating = true } }
                if let effect = turn.native?.effect, effect != "Invisible Ink", !reduced { Button("Replay " + effect,action:playEffect) }
                if !outgoing, turn.webLinks.count == 1, let url = turn.webLinks.first?.url {
                    Button("Copy link") { model.copy(url.absoluteString) }
                }
                if canReact, let native = turn.native {
                    if !badges.isEmpty {
                        Button("Tapback Details…") { model.nativeAction(.tapbackDetails,turn:turn) }
                    }
                    if model.replies == nil {
                        Button("Reply…") { model.showReplies(turn) }
                    }
                    Button("Reply in Messages…") { model.nativeAction(.reply,turn:turn) }
                    if MessageAction.edit.allowed(on:native,now:Date()) {
                        if model.replies == nil {
                            Button("Edit…") { model.beginEdit(turn) }
                        }
                        Button("Edit in Messages…") { model.nativeAction(.edit,turn:turn) }
                    }
                    if MessageAction.undoSend.allowed(on:native,now:Date()) {
                        Button("Undo Send…",role:.destructive) { confirmingUndo = true }
                    }
                }
                if canReact {
                    Menu("Tapback") {
                        ForEach(Model.tapbacks, id: \.self) { glyph in
                            Button(myTapback == glyph ? "Remove " + glyph : glyph) { react(glyph) }
                        }
                        if turn.native != nil {
                            Button("More Emoji in Messages…") { model.nativeAction(.emoji,turn:turn) }
                        }
                    }
                    if turn.native != nil {
                        Button("Attach Sticker…") { model.nativeAction(.sticker,turn:turn) }
                        Button("Forward…") { model.nativeAction(.forward,turn:turn) }
                        Button("Delete…",role:.destructive) { model.nativeAction(.delete,turn:turn) }
                    }
                }
                if outgoing && model.suggestSave && turn.id == model.answerID && model.query.isEmpty {
                    Button("Save shortcut") { model.search("save this as ") }
                }
                ForEach(messageLinks) { link in
                    if messageLinks.count == 1 && link.kind == .web {
                        Button("Preview Link") { previewLink = link.url }
                        Button("Copy Link") { _ = model.copy(link.url.absoluteString) }
                    } else {
                        Menu(String(link.label.prefix(54))) {
                            if link.kind == .web {
                                Button("Preview Link") { previewLink = link.url }
                                Button("Copy Link") { _ = model.copy(link.url.absoluteString) }
                            } else {
                                contactButtons(link)
                            }
                        }
                    }
                }
                if let stamp = turn.native?.date {
                    Text(Date(timeIntervalSince1970:stamp).formatted(date:.abbreviated,time:.shortened))
                }
                if model.canOpenMessages {
                    Button("Open Conversation in Messages") { model.openMessages() }
                }
                if model.desk != nil { Button("New search") { model.desk?.newTask() } }
            }
            .accessibilityLabel(Text(verbatim: (outgoing ? "You, " : "Finn, ") + (concealed ? "Invisible Ink" : text)))
            .accessibilityAction(named: "Copy", copy)
            .accessibilityActions {
                ForEach(messageLinks.filter { $0.kind != .web }) { link in
                    Button("Actions for " + link.label) { contact = link }
                }
            }
            .confirmationDialog("Undo this iMessage to Finn?", isPresented:$confirmingUndo) {
                Button("Undo Send",role:.destructive) { model.nativeAction(.undoSend,turn:turn) }
                Button("Cancel",role:.cancel) {}
            } message: {
                Text(verbatim:String(text.prefix(100)))
            }
            .popover(item:$contact) { link in
                VStack(alignment:.leading,spacing:10) {
                    Text(verbatim:link.event?.label ?? link.label).fontWeight(.medium).lineLimit(3)
                    Divider()
                    contactButtons(link)
                }.buttonStyle(.link).padding(14).frame(width:260)
            }
            .onChange(of:text) { _,_ in contact = nil }
            .popover(isPresented: Binding(get: { previewLink != nil },set: { if !$0 { previewLink = nil } })) {
                if let url = previewLink { MessageLinkPreview(url:url).frame(width:310,height:180).padding(8) }
            }
            .popover(isPresented: $choosing, arrowEdge: .top) {
                TapbackPicker(selected:myTapback,choose:react,more:turn.native == nil ? nil : {
                    choosing = false
                    model.nativeAction(.emoji,turn:turn)
                })
            }
    }
    var body: some View {
        HStack(spacing: 6) {
            if outgoing { copyControl }
            message
            if !outgoing { copyControl }
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .padding(.top, badges.isEmpty ? 0 : 10)
        .frame(maxWidth: width + 32, alignment: outgoing ? .trailing : .leading)
        .frame(maxWidth: .infinity, alignment: outgoing ? .trailing : .leading)
    }
}

private struct ThreadViewport: Equatable {
    let top: CGFloat
    let height: CGFloat
    let content: CGFloat
    var remaining: CGFloat { content - top - height }
}

struct Conversation: View {
    @ObservedObject var model: Model
    @FocusState private var replyFocused: Bool
    @State private var following = true
    @State private var userScrolling = false
    @State private var issueDetails: UUID?
    @State private var scrollStart: CGFloat?
    @State private var firstHeight: CGFloat = 0
    @State private var lastHeight: CGFloat = 0
    @State private var topFade = false
    @State private var bottomFade = false
    @State private var position: ScrollPosition
    @Environment(\.accessibilityReduceMotion) private var reduced

    init(model:Model) {
        self.model = model
        if let target = model.resumeAt ?? model.scrollToTurn {
            _position = State(initialValue:ScrollPosition(id:target,anchor:model.resumeAt == nil ? .top : model.resumeAnchor))
            _following = State(initialValue:false)
        } else {
            _position = State(initialValue:ScrollPosition(edge:.bottom))
        }
    }

    private func focus() { NotificationCenter.default.post(name: .focusSearch, object: nil) }

    private func goToEnd() {
        following = true
        model.scrollToTurn = nil
        model.resumeAt = nil
        model.answerOffset = nil
        position.scrollTo(edge: .bottom)
    }

    private func replyView(_ thread:Model.ReplyThread) -> some View {
        VStack(spacing:8) {
            HStack {
                Button { model.closeReplies() } label: { Label("Conversation",systemImage:"chevron.left") }
                Spacer()
                Text("Replies").fontWeight(.medium)
                Spacer()
                if model.hasNewMessages {
                    Button("New messages") { model.showNewMessages() }
                } else {
                    Button("Open Messages") { model.openMessages() }
                }
            }.foregroundStyle(.secondary).buttonStyle(.plain).padding(.horizontal,20).padding(.top,16)
            Divider().padding(.horizontal,18)
            ScrollView {
                LazyVStack(spacing:10) {
                    ForEach(thread.items) { item in exchange(item,current:false) }
                }.padding(.horizontal,20).padding(.vertical,10)
            }
            HStack(spacing:10) {
                TextField("Reply",text:$model.replyDraft,axis:.vertical)
                    .textFieldStyle(.plain).lineLimit(1...5)
                    .font(.system(size:CGFloat(model.preferences.textSize)))
                    .disabled(model.performingNativeAction)
                    .focused($replyFocused)
                    .onAppear { replyFocused = true }
                    .onChange(of:model.performingNativeAction) { _, busy in
                        if !busy && model.replies?.anchor == thread.anchor { replyFocused = true }
                    }
                    .accessibilityLabel("Draft reply to the selected message")
                    .onSubmit { model.continueReply(submit:true) }
                if let attempt = model.pendingReplyAttempt {
                    if attempt.uncertain {
                        Button("Check Messages") { model.openMessages() }
                            .buttonStyle(.link).help("Couldn’t confirm this reply. Check Messages before trying again.")
                    } else {
                        DelayedSpinner().accessibilityLabel("Checking reply")
                    }
                } else if !model.replyDraft.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty {
                    Button { model.continueReply(submit:true) } label: {
                        Image(systemName:"arrow.up.circle.fill").font(.system(size:23))
                            .symbolRenderingMode(.palette).foregroundStyle(.white,.blue)
                    }.buttonStyle(.plain).accessibilityLabel("Send reply")
                        .disabled(model.performingNativeAction)
                        .help("Send reply. If Messages requires confirmation, review it there.")
                }
            }
            .contextMenu {
                Button("Copy Reply") { _ = model.copy(model.replyDraft) }.disabled(model.replyDraft.isEmpty)
                Button("Continue in Messages…") { model.continueReply() }
                    .disabled(model.replyDraft.isEmpty || model.performingNativeAction || model.pendingReplyAttempt != nil)
            }
            .padding(.horizontal,14).padding(.vertical,10)
            .background(.primary.opacity(0.065),in:RoundedRectangle(cornerRadius:16,style:.continuous))
            .padding(.horizontal,12).padding(.bottom,12).layoutPriority(3)
        }
    }

    var body: some View {
        if let thread = model.replies { replyView(thread) }
        else {
            ScrollViewReader { reader in
                conversationBody(reader).onAppear {
                    guard let target = model.resumeAt ?? model.scrollToTurn else { return }
                    let edge: UnitPoint = model.resumeAt == nil ? .top : model.resumeAnchor
                    DispatchQueue.main.async {
                        guard !userScrolling, (model.resumeAt ?? model.scrollToTurn) == target else { return }
                        reader.scrollTo(target,anchor:edge)
                    }
                }
            }
        }
    }

    private func conversationBody(_ reader:ScrollViewProxy) -> some View {
        ScrollView {
            // The live exchange changes height while streaming. Keep it out of
            // lazy layout estimation and virtualize only completed history.
            VStack(spacing: model.viaMessages ? 5 : 16) {
                if model.moreHistory {
                    Button("Earlier messages") { model.olderMessages() }
                        .buttonStyle(.plain).font(.callout).foregroundStyle(.secondary).frame(height:20)
                }
                if !model.transcript.isEmpty {
                    LazyVStack(spacing: model.viaMessages ? 5 : 16) {
                        ForEach(model.transcript) { turn in
                            exchange(turn, current: false)
                                .onAppear {
                                    if model.resumeAt == turn.id {
                                        DispatchQueue.main.async {
                                            guard !userScrolling, model.resumeAt == turn.id else { return }
                                            reader.scrollTo(turn.id,anchor:model.resumeAnchor)
                                        }
                                    }
                                }
                                .padding(.bottom, model.viaMessages && !turn.grouped ? 7 : 0)
                                .onGeometryChange(for:CGFloat.self) { $0.size.height } action: { height in
                                    if turn.id == model.transcript.first?.id { firstHeight = height }
                                }.id(turn.id)
                        }
                    }.scrollTargetLayout()
                }
                if model.latestNative != nil || !model.question.isEmpty || !model.answer.isEmpty || model.card != nil {
                    exchange(model.currentExchange, current: true)
                        .onGeometryChange(for:CGFloat.self) { $0.size.height } action: { lastHeight = $0 }
                        .id(model.answerID)
                }
                if model.pageBoundary != 0 {
                    HStack(spacing:16) {
                        Button("Newer messages") { model.newerMessages() }
                        Button("Latest") { model.newerMessages(latest:true) }
                    }.buttonStyle(.plain).font(.callout).foregroundStyle(.secondary).frame(height:20)
                }
                ForEach(model.outbox) { message in
                    VStack(alignment:.trailing,spacing:4) {
                        exchange(message.bubble, current:false)
                        if let issue = message.issue {
                            HStack(spacing:10) {
                                if message.canRetry {
                                    Button("Not sent") { issueDetails = message.id }
                                        .buttonStyle(.plain).foregroundStyle(.red).help(issue.reason)
                                        .accessibilityHint(issue.reason)
                                        .popover(isPresented:Binding(get:{ issueDetails == message.id },
                                            set:{ if !$0 { issueDetails = nil } })) {
                                            Text(verbatim:issue.reason).frame(maxWidth:260).padding(12)
                                        }
                                    if model.query.isEmpty && !model.hasAttachment {
                                        Button("Edit") { model.editUnsentMessage(message.id) }
                                    }
                                    Button("Try Again") { model.retryMessage(message.id) }
                                } else {
                                    Button { model.openMessages() } label: {
                                        Label("Check Messages",systemImage:"exclamationmark.circle")
                                    }.help(issue.reason).accessibilityHint(issue.reason)
                                }
                            }.font(.caption).buttonStyle(.link)
                        }
                    }
                }
                if model.viaMessages && model.waitingBelowMessages {
                    HStack(spacing:10) {
                        FinnAvatar(image:model.local.chatAvatar)
                        TypingBubble(active:!model.hidden)
                        Spacer()
                    }
                }
            }
            .padding(.horizontal, 20).padding(.top, 14).padding(.bottom, 10)
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollPosition($position)
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .defaultScrollAnchor(following && !userScrolling ? .bottom : nil, for: .sizeChanges)
        .onAppear {
            if model.scrollToTurn != nil || model.resumeAt != nil {
                following = false
            } else if let offset = model.answerOffset {
                following = false
                position.scrollTo(y: offset)
            }
        }
        .onChange(of: model.scrollToTurn) { _, id in
            if let id {
                following = false
                position.scrollTo(id: id, anchor: .top)
            }
        }
        .onChange(of: model.outbox.last?.id) { _, id in if id != nil { goToEnd() } }
        .onChange(of: model.answerID) { _, _ in
            if following || !model.viaMessages { goToEnd() }
        }
        .onChange(of: model.linkIndex) { _, i in
            guard !model.replying, model.links.indices.contains(i) else { return }
            following = false
            position.scrollTo(id: i)
        }
        .onScrollPhaseChange { _, phase, context in
            let visible = context.geometry.visibleRect
            if phase == .tracking || phase == .interacting {
                model.cancelScrollHistory()
                if scrollStart == nil { scrollStart = max(0,visible.minY) }
            } else if phase == .idle, let start = scrollStart {
                scrollStart = nil
                model.scrollHistory(from:start,to:visible.minY,remaining:context.geometry.contentSize.height-visible.maxY,
                                    viewport:visible.height,firstHeight:firstHeight,lastHeight:lastHeight)
            } else if phase == .animating {
                scrollStart = nil
            }
            userScrolling = phase == .tracking || phase == .interacting || phase == .decelerating
            if userScrolling {
                if model.scrollToTurn != nil { model.scrollToTurn = nil }
                if model.resumeAt != nil { model.resumeAt = nil }
                following = context.geometry.contentSize.height - context.geometry.visibleRect.maxY < 3
                model.answerOffset = following ? nil : max(0,context.geometry.visibleRect.minY)
            }
        }
        .onScrollGeometryChange(for: ThreadViewport.self) { geo in
            ThreadViewport(
                top: geo.visibleRect.minY, height: geo.visibleRect.height, content: geo.contentSize.height)
        } action: { _, geo in
            // Observing layout must never issue a new scroll command.
            let gap = geo.remaining
            if topFade != (geo.top > 1) { topFade = geo.top > 1 }
            if bottomFade != (gap > 1) { bottomFade = gap > 1 }
            if userScrolling && following != (gap < 3) { following = gap < 3 }
            // Layout changes during a panel swap are not user scrolls. Keep
            // the saved offset until the reader moves or jumps to the end.
            if userScrolling && model.messageFind == nil {
                model.answerOffset = following ? nil : max(0, geo.top)
            }
        }
        .mask {
            VStack(spacing: 0) {
                LinearGradient(
                    colors: [topFade ? .clear : .black, .black], startPoint: .top, endPoint: .bottom
                ).frame(height: 12)
                Color.black
                LinearGradient(
                    colors: [.black, bottomFade ? .clear : .black], startPoint: .top, endPoint: .bottom
                ).frame(height: 10)
            }
        }
        .overlay { if let effect = model.screenEffect { EffectOverlay(effect:effect).id(effect.id) } }
        .overlay(alignment: .bottom) {
            if !model.hasNewMessages && !following && bottomFade && model.scrollToTurn == nil && model.resumeAt == nil {
                Button {
                    if model.pageBoundary != 0 { model.newerMessages(latest:true) }
                    else { withAnimation(reduced ? nil : .easeOut(duration: 0.18)) { goToEnd() } }
                } label: {
                    Image(systemName: "arrow.down").frame(width: 30, height: 30).background(
                        .regularMaterial, in: Circle())
                }.buttonStyle(.plain).accessibilityLabel("Jump to latest message").padding(.bottom, 6)
            }
        }
    }

    @ViewBuilder private func exchange(_ turn: ConversationTurn, current: Bool) -> some View {
        if let item = turn.native, item.retracted == true {
            Label(item.outgoing ? "You unsent a message" : "Finn unsent a message",systemImage:"arrow.uturn.backward")
                .font(.caption).foregroundStyle(.secondary).frame(maxWidth:.infinity)
        } else {
            if model.replies == nil, let header = turn.header { TimeHeader(stamp:header) }
            messageContent(turn,current:current)
                .background {
                    if model.scrollToTurn == turn.id {
                        RoundedRectangle(cornerRadius:15).fill(Color.blue.opacity(0.09)).padding(-3)
                    }
                }
        }
    }

    @ViewBuilder private func mediaRows(_ turn: ConversationTurn, incoming: Bool) -> some View {
        let parts = turn.mediaParts
        ForEach(parts.indices,id: \.self) { i in
            mediaRow(turn,part:parts[i],incoming:incoming,
                     avatar:i == parts.count-1 && turn.answer.isEmpty && !turn.grouped)
        }
    }

    private func mediaRow(_ turn: ConversationTurn, part: NativeMessage.Part, incoming: Bool, avatar: Bool) -> some View {
        let side: Alignment = incoming ? .leading : .trailing
        let framed = part.photo != nil || (part.isVideo(in:turn) && turn.attachmentURL(part) != nil)
        return HStack(alignment:.bottom,spacing:10) {
            if incoming {
                FinnAvatar(image:model.local.chatAvatar).opacity(avatar ? 1 : 0)
                    .accessibilityHidden(!avatar)
            }
            MessageAttachment(model:model,turn:turn,part:part)
                .id(turn.attachmentURL(part))
                .frame(width:framed ? min(310,model.bubbleWidth) : nil,
                       height:framed ? 180 : nil,alignment:side)
                .padding(.top,part.badges.isEmpty ? 0 : 12)
        }
        .frame(maxWidth:.infinity,alignment:side)
    }

    // Messages keeps text and attachments in the order they were written.
    @ViewBuilder private func orderedRows(_ turn: ConversationTurn, _ layout: [NativeMessage.Segment], incoming: Bool) -> some View {
        let parts = turn.mediaParts
        ForEach(layout.indices,id: \.self) { i in
            let avatar = i == layout.count-1 && !turn.grouped
            if let index = layout[i].part, parts.indices.contains(index) {
                mediaRow(turn,part:parts[index],incoming:incoming,avatar:avatar)
            } else if let piece = turn.piece(layout[i],last:i == layout.count-1) {
                HStack(alignment:.bottom,spacing:10) {
                    if incoming {
                        FinnAvatar(image:model.local.chatAvatar).opacity(avatar ? 1 : 0).accessibilityHidden(!avatar)
                    }
                    BubbleText(turn:piece,outgoing:!incoming,model:model)
                }
            }
        }
    }

    private func messageContent(_ turn: ConversationTurn, current: Bool) -> some View {
        let incoming = turn.native?.outgoing == false
        let side: Alignment = incoming ? .leading : .trailing
        return VStack(alignment: .leading, spacing: turn.native == nil ? 10 : 4) {
            if model.replies == nil, let reply = turn.native?.reply {
                Button {
                    if turn.native?.replyRow != nil { model.showReplies(turn) }
                    else { model.openMessages() }
                } label: {
                    Text(verbatim:reply).font(.callout).lineLimit(2)
                    .foregroundStyle(.secondary).padding(.horizontal,12).padding(.vertical,7)
                    .background(.primary.opacity(0.06),in:RoundedRectangle(cornerRadius:14))
                }.buttonStyle(.plain)
                    .frame(maxWidth:model.bubbleWidth*0.8,alignment:side)
                    .frame(maxWidth:.infinity,alignment:side).padding(.leading,incoming ? 40 : 0)
                    .accessibilityLabel("Reply to " + reply)
            }
            if let badges = turn.native?.groupBadges, !badges.isEmpty {
                TapbackBadge(glyphs:badges)
                    .frame(maxWidth:.infinity,alignment:side).padding(.leading,incoming ? 40 : 0)
            }
            let layout = turn.native?.layout
            if let layout { orderedRows(turn,layout,incoming:incoming) }
            else { mediaRows(turn,incoming:incoming) }
            if layout == nil && !turn.question.isEmpty && (turn.images.isEmpty || turn.question != "(attachment)") {
                BubbleText(turn: turn, outgoing: true, model: model)
            }
            if (layout == nil && !turn.answer.isEmpty) || turn.card != nil || !turn.links.isEmpty
                || (current && (model.composingDuringReply || (!model.viaMessages && !model.awaitingAnswer)))
            {
                HStack(alignment: .bottom, spacing: 10) {
                    FinnAvatar(image: model.local.chatAvatar).opacity(turn.grouped ? 0 : 1)
                        .accessibilityHidden(turn.grouped)
                    VStack(alignment: .leading, spacing: 6) {
                        if current && model.awaitingAnswer {
                            TypingBubble(active: !model.hidden).help(model.status)
                        } else if current && !model.running && model.status != "Finn" && !model.status.isEmpty
                        {
                            Text(model.status).font(.callout.weight(.medium)).foregroundStyle(.secondary)
                        }
                        if !turn.displayText.isEmpty || !turn.webLinks.isEmpty {
                            BubbleText(turn: turn, outgoing: false, model: model)
                        }
                        if current, let control = model.control, !control.choices.isEmpty {
                            Text(verbatim: "Type " + control.choices.joined(separator: " or "))
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        if let card = turn.card {
                            if current {
                                CardView(card: card, checked: $model.checked) { text in
                                    model.replying = true
                                    model.search(text)
                                    focus()
                                }
                            } else if card.kind == .checklist {
                                ForEach(card.rows.indices, id: \.self) { i in
                                    Label(
                                        card.rows[i].joined(separator: " · "),
                                        systemImage: turn.checked.contains(i)
                                            ? "checkmark.circle.fill" : "circle"
                                    )
                                    .strikethrough(turn.checked.contains(i))
                                }
                            } else {
                                Text(verbatim: card.plain).font(.callout).textSelection(.enabled)
                            }
                        }
                        ForEach(turn.remainingLinks, id: \.offset) { i, hit in
                            let selected = current && !model.replying && model.linkIndex == i
                            Button {
                                model.choose(hit)
                            } label: {
                                HStack {
                                    Image(systemName: hit.kind == .link ? "link" : "doc")
                                    Text(verbatim: hit.name).lineLimit(1).truncationMode(.middle)
                                    Spacer()
                                    if selected { Image(systemName: "return") }
                                }.padding(.horizontal, 10).frame(height: 34).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .launcherSelection(selected, tint: model.preferences.selectionTint)
                            .id(current ? AnyHashable(i) : AnyHashable(hit.id + turn.id.uuidString))
                        }
                        if current && model.showsProgressDots {
                            TypingBubble(active: !model.hidden).padding(.top, 4).help(model.status)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            if let native = turn.native {
                HStack(spacing:5) {
                    if model.replies == nil, let count = native.replies, count > 0 {
                        Button(count == 1 ? "1 Reply" : "\(count) Replies") { model.showReplies(turn) }
                            .buttonStyle(.link)
                    }
                    if native.edited {
                        Button(model.versions?.id == native.id ? "Hide Edits" : "Edited") { model.toggleVersions(turn) }
                            .buttonStyle(.link)
                        if model.versionRequest == native.id { DelayedSpinner() }
                    }
                    if native.delivery == "Scheduled", let date = native.date {
                        Label("Scheduled " + Date(timeIntervalSince1970:date).formatted(date:.abbreviated,time:.shortened),
                              systemImage:"clock")
                    } else if native.delivery == "Not delivered" {
                        Text("Not delivered").foregroundStyle(.red)
                        Button("Check Messages") { model.openMessages() }.buttonStyle(.link)
                    } else if (native.id == model.latestOutgoing && model.outbox.isEmpty) || native.id == model.latestRead,
                              let label = native.delivery {
                        Text(label)
                        if let time = native.read { Text(verbatim:MessageTime.receipt(time)) }
                    }
                    if let service = native.service { Text(service == "SMS" ? "Text Message · SMS" : "Text Message · RCS") }
                    if let effect = native.effect, effect != "Invisible Ink" { Text("Sent with " + effect) }
                }.font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth:.infinity,alignment:side).padding(.leading,incoming ? 40 : 0)
                if let history = model.versions, history.id == native.id {
                    ForEach(history.versions.indices.dropLast(),id:\.self) { index in
                        let older = history.versions[index]
                        VStack(alignment:incoming ? .leading : .trailing, spacing:2) {
                            Text(verbatim:older.body).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
                                .font(.system(size:CGFloat(model.preferences.textSize))).foregroundStyle(.secondary)
                                .padding(.horizontal,14).padding(.vertical,8)
                                .background(.primary.opacity(0.055),in:RoundedRectangle(cornerRadius:16))
                            Text(Date(timeIntervalSince1970:older.date),style:.time).font(.caption2).foregroundStyle(.secondary)
                        }.frame(maxWidth:model.bubbleWidth,alignment:side)
                            .frame(maxWidth:.infinity,alignment:side).padding(.leading,incoming ? 40 : 0)
                    }
                }
            }
        }
    }
}
// Only constructed after an explicit Activity selection. This is a preview,
// not an attached messaging session, and never exposes a reply destination.
struct MessagesPreview: View {
    let exchange: MessagesExchange
    let id: UUID
    @ObservedObject var model: Model

    var body: some View {
        let turn = ConversationTurn(
            id: id, question: exchange.question, answer: exchange.answer,
            displayText: exchange.answer, card: nil, checked: [], links: [], height: 0)
        VStack(spacing: 10) {
            HStack(spacing: 5) {
                Image(systemName: "message")
                Text("From Messages")
                Text("·")
                Text(
                    Date(timeIntervalSince1970: exchange.timestamp).formatted(
                        .relative(presentation: .numeric)))
                Spacer()
                Text("Esc to close")
            }.font(.callout).foregroundStyle(.secondary)
            ReadingPane {
                VStack(spacing: 10) {
                    BubbleText(turn: turn, outgoing: true, model: model)
                    HStack(alignment: .bottom, spacing: 10) {
                        FinnAvatar(image: model.local.chatAvatar)
                        BubbleText(turn: turn, outgoing: false, model: model)
                    }
                }.padding(.horizontal, 6).padding(.vertical, 4)
            }
            Text("Tab shares these two messages with Finn in a new Flightdeck chat.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 10)
    }
}

// Network previews are requested only from the message's context menu.
private struct MessageLinkPreview: NSViewRepresentable {
    let url: URL
    func makeCoordinator() -> LPMetadataProvider { LPMetadataProvider() }
    func makeNSView(context: Context) -> LPLinkView {
        let view = LPLinkView(url:url)
        context.coordinator.timeout = 8
        context.coordinator.startFetchingMetadata(for:url) { [weak view] metadata,_ in
            guard let metadata else { return }
            DispatchQueue.main.async { view?.metadata = metadata }
        }
        return view
    }
    func updateNSView(_ nsView: LPLinkView, context: Context) {}
    static func dismantleNSView(_ view: LPLinkView, coordinator: LPMetadataProvider) {
        coordinator.cancel()
    }
}
