import Charts
import SwiftUI

struct ReadingPane<Content: View>: View {
    @Binding var offset: CGFloat
    @State private var position = ScrollPosition(edge:.top)
    @ViewBuilder var content: () -> Content
    init(offset:Binding<CGFloat> = .constant(0), @ViewBuilder content:@escaping ()->Content) {
        _offset = offset
        self.content = content
    }
    @State private var edges = [false, false]
    var body: some View {
        ScrollView {
            content().padding(.vertical, 4)
        }
        .scrollPosition($position)
        .onAppear { if offset > 0 { position.scrollTo(y:offset) } }
        .onScrollGeometryChange(for:CGFloat.self) { geometry in max(0,geometry.visibleRect.minY) } action: { _,y in offset = y }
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
    enum Kind: String, Decodable { case list, table, chart, calendar, form, progress, preview, checklist, comparison, dashboard, report }
    let kind: Kind
    let title: String
    let columns: [String]
    let rows: [[String]]
    static let fences = ["```"+product.lowercased(),"```finnlight"]
    static let instruction = """
        When the user needs structured data, optionally finish with one fenced \(product.lowercased()) block containing only JSON:
        {"kind":"table","title":"Title","columns":["Name","Count"],"rows":[["Label","2"]]}.
        Use only actual data. All cells are strings. Choose list, checklist, comparison, report, dashboard (metric, numeric value), sortable table, chart (label and numeric value), calendar (time and item), form (field name and default value), progress (label and percent), or preview. At most 6 columns and 80 rows. Never represent approvals as cards. Plain answers need no block.
        """
    static func parse(_ message: String) -> (String, Card?) {
        guard let marker = fences.compactMap({ message.range(of:$0+"\n",options:.backwards) }).max(by: { $0.lowerBound < $1.lowerBound }),
            let end = message[marker.upperBound...].range(of: "```"),
            message[end.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return (message, nil) }
        let data = Data(message[marker.upperBound..<end.lowerBound].utf8)
        guard data.count < 65536, let card = try? JSONDecoder().decode(Card.self, from: data),
            (1...6).contains(card.columns.count), (1...80).contains(card.rows.count),
            card.rows.allSatisfy({ $0.count == card.columns.count }),
            ![.form, .progress, .chart, .dashboard].contains(card.kind) || card.columns.count == 2,
            ![.progress,.chart,.dashboard].contains(card.kind) || card.rows.allSatisfy({ Double($0[1])?.isFinite == true })
        else { return (message, nil) }
        let caption = message[..<marker.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        return (caption.isEmpty ? card.title : caption, card)
    }
    var links:[Hit] {
        rows.compactMap { row in
            guard let url = row.compactMap({URL(string:$0)}).first(where:{
                ["https","http"].contains($0.scheme) && $0.host != nil && $0.user == nil && $0.password == nil
            }) else { return nil }
            return Hit(name:row.filter{$0 != url.absoluteString}.prefix(2).joined(separator:" · ")+" — "+(url.host ?? ""),kind:.link,url:url)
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
    init(card:Card,checked:Binding<Set<Int>> = .constant([]), draft:@escaping (String)->Void) {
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
                ProgressView(value:Double(checked.count),total:Double(card.rows.count))
                Text("\(checked.count) of \(card.rows.count) complete").foregroundStyle(.secondary)
                ForEach(card.rows.indices,id:\.self) { i in
                    Toggle(isOn: Binding(get:{ checked.contains(i) },set:{ on in
                        if on { checked.insert(i) } else { checked.remove(i) }
                    })) { Text(verbatim:card.rows[i].joined(separator:" · ")).strikethrough(checked.contains(i)) }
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
                            "Value", text: Binding(get: { fields[i] ?? card.rows[i][1] }, set: { fields[i] = $0 }))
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

// The working label is the only animated object in the conversation.
struct WorkingLabel: View {
    let text: String
    let active: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var started: Date?

    var body: some View {
        Text(text)
            .font(.callout.weight(.medium))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .overlay {
                if let started, active, !reduceMotion, contrast != .increased {
                    TimelineView(.animation(minimumInterval: 1 / 24)) { context in
                        let elapsed = context.date.timeIntervalSince(started)
                        let phase = elapsed.truncatingRemainder(dividingBy: 2.4) / 1.8
                        GeometryReader { area in
                            LinearGradient(
                                colors: [.clear, .primary, .clear], startPoint: .leading, endPoint: .trailing
                            )
                            .frame(width: area.size.width * 0.7)
                            .offset(x: area.size.width * (phase * 1.7 - 0.7))
                        }
                    }
                    .mask(Text(text).font(.callout.weight(.medium)).lineLimit(1))
                    .accessibilityHidden(true)
                }
            }
            .task {
                try? await Task.sleep(for: .milliseconds(800))
                if !Task.isCancelled { started = Date() }
            }
            .help(text)
    }
}

private struct CopyAnswer: View {
    @ObservedObject var model: Model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var copied: UUID?

    var body: some View {
        Button {
            if model.copyAnswer() { copied = UUID() }
        } label: {
            Image(systemName: copied == nil ? "doc.on.doc" : "checkmark")
                .contentTransition(.symbolEffect(.replace))
                .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: copied != nil)
                .frame(width: 26, height: 26).contentShape(Rectangle())
        }
        .accessibilityLabel(copied == nil ? "Copy answer" : "Copied")
        .help(copied == nil ? "Copy answer" : "Copied")
        .task(id: copied) {
            guard copied != nil else { return }
            try? await Task.sleep(for: .seconds(1.6))
            if !Task.isCancelled { copied = nil }
        }
    }
}

struct Conversation: View {
    @ObservedObject var model: Model

    private var heading: some View {
        HStack(spacing: 10) {
            Text(verbatim: model.question)
                .font(.system(size: CGFloat(model.preferences.textSize + 1), weight: .medium))
                .lineLimit(2).truncationMode(.middle)
                .help(model.question).accessibilityAddTraits(.isHeader)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 8) {
                if model.running {
                    Button(action: model.stop) {
                        Label("Stop", systemImage: "stop.circle").font(.callout.weight(.medium))
                    }
                } else {
                    if model.suggestSave && !model.replying {
                        Button("Save shortcut") {
                            model.search("save this as ")
                            focus()
                        }
                    }
                    if !model.answer.isEmpty || model.card != nil {
                        CopyAnswer(model: model).id(model.answerID)
                    }
                    if model.desk != nil && model.control == nil {
                        Button {
                            model.desk?.newTask()
                            focus()
                        } label: {
                            Image(systemName: "square.and.pencil").frame(width: 26, height: 26)
                                .contentShape(Rectangle())
                        }.accessibilityLabel("New search").help("New search (⌘N)")
                    }
                }
            }
            .font(.system(size: 15))
            .buttonStyle(.plain).foregroundStyle(.secondary).fixedSize()
        }.frame(height: model.questionHeight)
    }

    private func focus() { NotificationCenter.default.post(name: .focusSearch, object: nil) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            heading
            if !model.awaitingAnswer { response }
        }
        .padding(.horizontal, 22).padding(.top, 14).padding(.bottom, model.awaitingAnswer ? 4 : 10)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var response: some View {
        HStack(alignment: .top, spacing: 11) {
            Image(nsImage: Brand.mark).foregroundStyle(.secondary)
                .frame(width: 19, height: 27).accessibilityLabel("Finn")
            VStack(alignment: .leading, spacing: 6) {
                if model.running && (model.answer.isEmpty || model.status != "Writing…") {
                    WorkingLabel(text: model.status, active: !model.hidden).frame(height: 27)
                } else if !model.running && model.status != "Finn" && !model.status.isEmpty {
                    Text(model.status).font(.callout.weight(.medium)).foregroundStyle(.secondary)
                        .frame(height: 23)
                }
                let text = model.readingText
                if !text.isEmpty || model.card != nil {
                    ReadingPane(offset: $model.answerOffset) {
                        VStack(alignment: .leading, spacing: 8) {
                            if !text.isEmpty {
                                Text(verbatim: text).fixedSize(horizontal: false, vertical: true)
                                    .font(.system(size: CGFloat(model.preferences.textSize))).lineSpacing(4)
                                    .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                            }
                            if let control = model.control, !control.choices.isEmpty {
                                Text(verbatim: "Type " + control.choices.joined(separator: " or "))
                                    .font(.callout).foregroundStyle(.secondary).fixedSize(
                                        horizontal: false, vertical: true)
                            }
                            if let card = model.card {
                                CardView(card: card, checked: $model.checked) { text in
                                    model.replying = true
                                    model.search(text)
                                    focus()
                                }.id(card.title)
                            }
                        }
                    }.id(model.answerID).frame(minHeight: 30)
                }
                if !model.links.isEmpty { destinations }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var destinations: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 1) {
                    ForEach(Array(model.links.enumerated()), id: \.offset) { i, hit in
                        let selected = !model.replying && model.linkIndex == i
                        Button {
                            model.choose(hit)
                        } label: {
                            HStack {
                                Image(systemName: hit.kind == .link ? "link" : "doc")
                                Text(verbatim: hit.name).lineLimit(1).truncationMode(.middle)
                                Spacer()
                                if selected { Image(systemName: "return") }
                            }.padding(.horizontal, 10).frame(height: 37).contentShape(Rectangle())
                        }.buttonStyle(.plain).id(i)
                            .launcherSelection(selected, tint: model.preferences.selectionTint)
                    }
                }
            }.frame(height: CGFloat(min(3, model.links.count)) * 38)
                .onChange(of: model.linkIndex) { _, index in proxy.scrollTo(index) }
        }
    }
}
