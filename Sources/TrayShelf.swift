import ImageIO
import SwiftUI

struct TrayShelf {
    enum Source: String, CaseIterable {
        case all = "All"
        case mac = "Mac"
        case incoming = "AirDrop"
    }
    struct Capture: Identifiable {
        let asset: TrayAsset
        let incoming: Bool
        var id: TrayAsset { asset }
    }
    let id = UUID()
    var captures: [Capture] = []
    var source: Source = .all
    var cursor = 0
    var multiple = false
    var offersSelection = false
    var marked = Set<TrayAsset>()
    var message = "Loading Tray…"

    var visible: [Capture] {
        captures.filter { source == .all || $0.incoming == (source == .incoming) }
    }
    var selection: [TrayAsset] {
        if multiple { return visible.map(\.asset).filter(marked.contains) }
        let items = visible
        return items.indices.contains(cursor) ? [items[cursor].asset] : []
    }
    mutating func filter(_ next: Source) {
        guard source != next else { return }
        source = next
        marked = []
        cursor = 0
    }
    mutating func move(_ distance: Int) {
        let count = visible.count
        guard count > 0 else { return }
        cursor = (cursor + distance % count + count) % count
    }
    mutating func toggle(_ index: Int) {
        let items = visible
        guard items.indices.contains(index) else { return }
        cursor = index
        multiple = true
        let asset = items[index].asset
        if !marked.insert(asset).inserted { marked.remove(asset) }
    }

    mutating func populate(_ data: Data?) {
        guard let data else {
            message = "No Tray history yet. Open Tray and take a screenshot."
            return
        }
        do {
            let groups = try TrayBridge.decode(data)
            var seen = Set<TrayAsset>()
            captures = []
            outer: for group in groups {
                for asset in group.files where asset.current && seen.insert(asset).inserted {
                    captures.append(Capture(asset: asset, incoming: group.phone))
                    if captures.count == 200 { break outer }
                }
            }
            message = captures.isEmpty ? "No captures available. Check access to the original files." : ""
        } catch { message = "Couldn’t read Tray history. Refresh with ⌘R." }
    }
}

extension Model {
    func toggleShelf() {
        guard canAttach else { return }
        if shelf != nil {
            closeShelf()
            return
        }
        reloadShelf()
    }
    func reloadShelf() {
        let state = TrayShelf()
        cancelShelfSearch()
        shelf = state
        resize()
        let read = local.trayReader
        let pid = desk?.front?.processIdentifier
        let checkSelection = selectionProbe
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard checkSelection(pid) else { return }
            DispatchQueue.main.async {
                guard let self, self.shelf?.id == state.id else { return }
                self.shelf?.offersSelection = true
            }
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var result = state
            result.populate(read())
            let loaded = result
            DispatchQueue.main.async {
                guard let self, self.shelf?.id == loaded.id else { return }
                self.shelf?.captures = loaded.captures
                self.shelf?.message = loaded.message
                self.resize()
            }
        }
    }
    func closeShelf() {
        shelf = nil
        warning = settingsWarning
        search(query)
        NotificationCenter.default.post(name: .focusSearch, object: nil)
    }
    func chooseCapture(_ index: Int) {
        guard let shelf, shelf.visible.indices.contains(index) else { return }
        if shelf.multiple { self.shelf?.toggle(index) } else { attachCaptures([shelf.visible[index].asset]) }
    }
    func attachCaptures(_ files: [TrayAsset]) {
        guard canAttach, !files.isEmpty else { return }
        guard files.allSatisfy(\.current) else {
            attachmentError("A capture changed. Refresh Tray with ⌘R.")
            return
        }
        let previous = attachment?.captures ?? []
        var combined = previous
        for file in files where !combined.contains(file) { combined.append(file) }
        guard combined.count <= 12 else {
            attachmentError("Attach up to 12 captures at once.")
            return
        }
        shelf = nil
        let label = combined.count == 1 ? combined[0].url.lastPathComponent : "\(combined.count) captures"
        attach(
            Attachment(
                label: label, content: combined.map { $0.url.path }.joined(separator: "\n"), symbol: "photo.stack",
                captures: combined))
    }
}

struct ShelfButton: View {
    @ObservedObject var model: Model
    @State private var hovered = false
    var body: some View {
        Button {
            model.contextMenu()
        } label: {
            Image(systemName: "rectangle.stack.badge.plus")
                .font(.system(size: 20, weight: .medium))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(
                    model.shelf != nil ? model.preferences.color : Color.primary.opacity(hovered ? 0.9 : 0.58)
                )
                .frame(width: 36, height: 34)
                .background(
                    .primary.opacity(hovered || model.shelf != nil ? 0.08 : 0),
                    in: RoundedRectangle(cornerRadius: 10)
                )
                .contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { hovered = $0 }
            .accessibilityLabel("Tray and attachments").help("Tray and attachments (⌘J)")
    }
}

struct TrayShelfView: View {
    @ObservedObject var model: Model
    let shelf: TrayShelf
    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                Label("Tray", systemImage: "rectangle.stack").font(.headline)
                Picker("Source", selection: Binding(get: { shelf.source }, set: { model.shelf?.filter($0) })) {
                    ForEach(TrayShelf.Source.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).labelsHidden().frame(width: 205)
                Spacer()
                if shelf.multiple {
                    Button("Cancel") {
                        model.shelf?.marked = []
                        model.shelf?.multiple = false
                    }
                    Button("Attach \(shelf.marked.count)") { model.attachCaptures(shelf.selection) }
                        .buttonStyle(.borderedProminent).disabled(shelf.marked.isEmpty)
                } else {
                    Button("Select") { model.shelf?.multiple = true }.disabled(shelf.visible.isEmpty)
                }
            }
            if shelf.visible.isEmpty {
                Text(shelf.message.isEmpty ? "No \(shelf.source.rawValue) captures" : shelf.message)
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVGrid(
                            columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3), spacing: 10
                        ) {
                            ForEach(Array(shelf.visible.enumerated()), id: \.element.id) { i, capture in
                                let selected = shelf.marked.contains(capture.asset)
                                Button {
                                    model.chooseCapture(i)
                                } label: {
                                    Color.primary.opacity(0.07).aspectRatio(1.72, contentMode: .fit)
                                        .overlay {
                                            Thumbnail(url: capture.asset.url, fit: true).padding(3)
                                                .allowsHitTesting(false)
                                        }
                                        .clipShape(RoundedRectangle(cornerRadius: 10))
                                        .overlay {
                                            RoundedRectangle(cornerRadius: 10).strokeBorder(
                                                selected || i == shelf.cursor
                                                    ? model.preferences.color : .primary.opacity(0.13),
                                                lineWidth: selected || i == shelf.cursor ? 2 : 1)
                                        }
                                        .overlay(alignment: .topTrailing) {
                                            if shelf.multiple {
                                                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                                    .symbolRenderingMode(.palette).foregroundStyle(
                                                        .white, model.preferences.color
                                                    )
                                                    .font(.system(size: 19)).background(
                                                        .black.opacity(0.5), in: Circle()
                                                    ).padding(7)
                                            }
                                        }
                                        .contentShape(Rectangle())
                                }.buttonStyle(.plain).id(i)
                                    .overlay(
                                        TrayDrag(
                                            files: {
                                                selected ? shelf.selection : [capture.asset]
                                            },
                                            click: { shift in
                                                if shift { model.shelf?.toggle(i) } else { model.chooseCapture(i) }
                                            })
                                    )
                                    .help(capture.asset.url.lastPathComponent)
                                    .accessibilityLabel(capture.asset.url.lastPathComponent)
                            }
                        }.padding(.vertical, 2)
                    }.scrollBounceBehavior(.basedOnSize)
                        .onChange(of: shelf.cursor) { _, i in proxy.scrollTo(i) }
                        .onChange(of: shelf.source) { _, _ in proxy.scrollTo(0, anchor: .top) }
                }
            }
            Divider()
            HStack(spacing: 18) {
                Button {
                    model.pickFile()
                } label: {
                    Label("File", systemImage: "folder")
                }
                Button {
                    model.pasteFromShelf()
                } label: {
                    Label("Paste", systemImage: "doc.on.clipboard")
                }
                if shelf.offersSelection {
                    Button { model.attachSelection() } label: {
                        Label("Use selection", systemImage: "text.cursor")
                    }.help("Attach selected text (⌘⇧J)")
                }
                Spacer()
                if !shelf.selection.isEmpty {
                    Button {
                        model.copyTray()
                    } label: {
                        Image(systemName: "doc.on.doc")
                    }
                    .help("Copy selection (⌘C)").accessibilityLabel("Copy selection")
                }
                Button("Close") { model.closeShelf() }
            }.buttonStyle(.plain).foregroundStyle(.secondary)
        }.padding(.horizontal, 18).padding(.vertical, 14)
    }
}
