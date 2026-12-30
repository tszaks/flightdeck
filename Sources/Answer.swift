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
