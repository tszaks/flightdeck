import ImageIO
import SwiftUI

struct TrayShelf {
    enum Source: String, CaseIterable {
        case all = "All"
        case mac = "Mac"
        case incoming = "AirDrop"
        case disk = "On Disk"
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
        if source == .disk || source == .all { return captures }
        return captures.filter { $0.incoming == (source == .incoming) }
    }
    var selection: [TrayAsset] {
        if multiple { return captures.map(\.asset).filter(marked.contains) }
        let items = visible
        return items.indices.contains(cursor) ? [items[cursor].asset] : []
    }
    mutating func filter(_ next: Source) {
        guard source != next else { return }
        source = next
        cursor = 0
    }
    mutating func move(_ distance: Int) {
        let count = visible.count
        guard count > 0 else { return }
        // A short last row has no tile below its final column.
        if distance == 3 && cursor / 3 == (count - 1) / 3 { return }
        if distance == -3 && cursor < 3 { return }
        cursor = min(count - 1, max(0, cursor + distance))
    }
    mutating func toggle(_ index: Int) {
        let items = visible
        guard items.indices.contains(index) else { return }
        cursor = index
        multiple = true
        let asset = items[index].asset
        if !marked.insert(asset).inserted { marked.remove(asset) }
    }

    mutating func populate(_ data: Data?) -> Bool {
        guard let data else {
            message = "No Tray history yet. Open Tray and take a screenshot."
            return false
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
            return true
        } catch {
            message = "Couldn’t read Tray history. Refresh with ⌘R."
            return false
        }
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
    func selectSource(_ source: TrayShelf.Source) {
        guard let current = shelf, current.source != source else { return }
        if (current.source == .disk) == (source == .disk) {
            shelf?.filter(source)
            return
        }
        guard current.marked.isEmpty else {
            attachmentError("Attach or clear your picks before switching between Tray and On Disk.")
            return
        }
        var next = TrayShelf()
        next.source = source
        shelf = next
        reloadShelf()
    }

    func reloadShelf() {
        var initial = TrayShelf()
        initial.source = shelf?.source ?? .all
        initial.multiple = shelf?.multiple ?? false
        initial.marked = shelf?.marked ?? []
        initial.cursor = shelf?.cursor ?? 0
        initial.captures = shelf?.captures ?? []
        if initial.source == .disk { initial.message = "Looking for screenshots…" }
        if !initial.captures.isEmpty { initial.message = "" }
        initial.offersSelection = shelf?.offersSelection ?? false
        let state = initial
        warning = settingsWarning
        cancelShelfSearch()
        shelf = state
        resize()
        let read = local.trayReader
        let folder = local.screenshotFolder
        let prefs = preferences
        let pid = desk?.front?.processIdentifier
        let checkSelection = selectionProbe
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let available = checkSelection(pid)
            DispatchQueue.main.async {
                guard let self, self.shelf?.id == state.id else { return }
                self.shelf?.offersSelection = available
            }
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var result = TrayShelf()
            let success: Bool
            if state.source == .disk {
                do {
                    let files = try TrayBridge.screenshots(in: folder(), preferences: prefs)
                    result.captures = files.map { TrayShelf.Capture(asset: $0, incoming: false) }
                    result.message = files.isEmpty ? "No screenshots in your Mac’s screenshot folder." : ""
                    success = true
                } catch {
                    result.message =
                        "Can’t read your screenshot folder. Check folder access and search settings."
                    success = false
                }
            } else {
                success = result.populate(read())
            }
            let loaded = result
            DispatchQueue.main.async {
                guard let self, var current = self.shelf, current.id == state.id else { return }
                if !success && state.source != .disk && !current.captures.isEmpty {
                    self.attachmentError("Couldn’t refresh Tray. Showing previous captures. Retry with ⌘R.")
                    return
                }
                let items = current.visible
                let cursor = items.indices.contains(current.cursor) ? items[current.cursor].asset : nil
                current.captures = loaded.captures
                current.marked.formIntersection(loaded.captures.map(\.asset))
                current.cursor = current.visible.firstIndex { $0.asset == cursor } ?? 0
                current.message = loaded.message
                self.shelf = current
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
        if shelf.multiple { toggleCapture(index) } else { attachCaptures([shelf.visible[index].asset]) }
    }
    func toggleCapture(_ index: Int) {
        shelf?.toggle(index)
        if warning == Self.captureLimit {
            warning = settingsWarning
            resize()
        }
    }
    private static let captureLimit = "Attach up to 12 captures at once."

    func attachCaptures(_ files: [TrayAsset]) {
        guard canAttach, !files.isEmpty else { return }
        guard files.allSatisfy(\.current) else {
            attachmentError("A capture changed. Refresh Tray with ⌘R.")
            return
        }
        if viaMessages {
            let references = shelf?.source == .disk ? Set<TrayAsset>() : Set(files)
            attach(Attachment(label:"Captures",content:"",trayReferences:references,captures:files))
            return
        }
        let previous = attachment?.captures ?? []
        var combined = previous
        for file in files where !combined.contains(file) { combined.append(file) }
        guard combined.count <= 12 else {
            attachmentError(Self.captureLimit)
            return
        }
        var refs = attachment?.trayReferences ?? []
        if shelf?.source != .disk { refs.formUnion(files) }
        shelf = nil
        let label = combined.count == 1 ? combined[0].url.lastPathComponent : "\(combined.count) captures"
        attach(
            Attachment(
                label: label, content: combined.map { $0.url.path }.joined(separator: "\n"),
                trayReferences: refs, symbol: "photo.stack",
                captures: combined))
    }
}

struct ShelfButton: View {
    @ObservedObject var model: Model
    var compact = false
    @State private var hovered = false
    var body: some View {
        Button {
            model.contextMenu()
        } label: {
            Image(systemName: compact ? "plus.circle.fill" : "rectangle.stack.badge.plus")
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
                if model.preferences.width >= 600 {
                    Label("Tray", systemImage: "rectangle.stack").font(.headline)
                }
                Picker("Source", selection: Binding(get: { shelf.source }, set: { model.selectSource($0) })) {
                    ForEach(TrayShelf.Source.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).labelsHidden().frame(width: 268)
                    .help(
                        "On Disk includes older screenshots still in your screenshot folder, even if dismissed from Tray."
                    )
                Spacer()
                if shelf.multiple {
                    Button("Cancel") {
                        model.shelf?.marked = []
                        model.shelf?.multiple = false
                    }
                    Button("Attach \(shelf.selection.count)") { model.attachCaptures(shelf.selection) }
                        .buttonStyle(.borderedProminent).disabled(shelf.selection.isEmpty)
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
                            columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3),
                            spacing: 10
                        ) {
                            ForEach(Array(shelf.visible.enumerated()), id: \.element.id) { i, capture in
                                let selected = shelf.marked.contains(capture.asset)
                                Button {
                                    model.chooseCapture(i)
                                } label: {
                                    CaptureTile(
                                        url: capture.asset.url, accent: model.preferences.color,
                                        highlighted: selected || i == shelf.cursor,
                                        multiple: shelf.multiple, selected: selected)
                                }.buttonStyle(.plain).id(i)
                                    .overlay(
                                        TrayDrag(
                                            files: {
                                                selected ? shelf.selection : [capture.asset]
                                            },
                                            click: { shift in
                                                if shift {
                                                    model.toggleCapture(i)
                                                } else {
                                                    model.chooseCapture(i)
                                                }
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
                if model.viaMessages && !model.hasAttachment {
                    Button { model.beginVoice() } label: { Label("Audio",systemImage:"mic") }
                }
                if model.canOpenMessages {
                    Menu {
                        Button("Open Conversation") { model.openMessages() }
                        if model.nativeChat != nil {
                            Button("Send Later in Messages…") { model.scheduleInMessages() }
                                .disabled(!model.canScheduleText)
                        }
                    } label: {
                        Label("Messages",systemImage:"message")
                    }.fixedSize()
                }
                if shelf.offersSelection && !model.viaMessages {
                    Button {
                        model.attachSelection()
                    } label: {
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

struct CaptureTile: View {
    let url: URL
    let accent: Color
    let highlighted: Bool
    let multiple: Bool
    let selected: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        Color.clear.aspectRatio(1.72, contentMode: .fit)
            .overlay {
                Thumbnail(url: url, fit: true)
                    .clipShape(shape)
                    .shadow(color: .black.opacity(0.15), radius: 2, y: 1)
                    .overlay {
                        shape.strokeBorder(
                            highlighted ? accent : .primary.opacity(0.13),
                            lineWidth: highlighted ? 2 : 1)
                    }
                    .overlay(alignment: .topTrailing) {
                        if multiple {
                            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                .symbolRenderingMode(.palette).foregroundStyle(.white, accent)
                                .font(.system(size: 19))
                                .background(.black.opacity(0.5), in: Circle())
                                .padding(7)
                        }
                    }
                    .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
    }
}
