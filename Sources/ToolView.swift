import SwiftUI

struct ToolView: View {
    @ObservedObject var model: Model
    let tool: Tool
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(verbatim: tool.title).font(.headline)
                Spacer()
                if tool.key == "timer", let end = model.local.until {
                    TimelineView(.periodic(from: .now, by: 1)) { tick in
                        Text(
                            end <= tick.date
                                ? "Time’s up" : Command.clock(Int(ceil(end.timeIntervalSince(tick.date))))
                        )
                        .font(.title.monospacedDigit())
                    }
                }
                if tool.key == "tray" && !model.trayFiles.isEmpty {
                    Button("Copy \(model.trayFiles.count)  ⌘C") { model.copyTray() }
                    if model.visibleItems.indices.contains(model.toolIndex),
                        let group = model.visibleItems[model.toolIndex].batch,
                        tool.items.filter({ $0.batch == group }).count > 1
                    {
                        Button("Copy batch") { model.copyTray(batch: true) }
                    }
                }
                if tool.message.hasSuffix("…") && tool.items.isEmpty { DelayedSpinner() }
                Text("Esc to return").font(.caption).foregroundStyle(.secondary)
            }.padding(.horizontal, 10)
            if model.findMode {
                Button(Discovery.label(model.query)) { model.askEverywhere() }
                    .disabled(!model.canSearchConnected).padding(.horizontal,10)
                if !tool.message.isEmpty { Text(tool.message).font(.caption).foregroundStyle(.secondary).padding(.horizontal,10) }
                if model.visibleItems.isEmpty && tool.message.isEmpty {
                    Text(model.query.isEmpty ? "Type to search local results." : "No local matches").foregroundStyle(.secondary).padding(10)
                }
            } else if let key = Model.saveKey(model.query) {
                Text(key.isEmpty ? "Name your shortcut, then press Return." : "Save as " + key + "  ↩").padding(
                    .horizontal, 10)
            } else if !model.query.isEmpty && !tool.items.isEmpty && model.visibleItems.isEmpty {
                HStack {
                    Text("No matches").foregroundStyle(.secondary)
                    Spacer()
                    Button("Clear filter") { model.search("") }
                }.padding(.horizontal,10)
            } else if !tool.message.isEmpty {
                Text(verbatim: tool.message).lineLimit(2).truncationMode(.middle).foregroundStyle(.secondary).padding(.horizontal, 10)
            }
            if let card = tool.card {
                ReadingPane { CardView(card: card, draft: { _ in }).padding(.horizontal, 12) }
            } else {
                let items = model.visibleItems
                ScrollViewReader { reader in
                    ReadingPane {
                        LazyVStack(spacing: 1) {
                            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                                HStack(spacing: 6) {
                                    if let asset = item.asset {
                                        Button {
                                            model.markTray(index, range: NSEvent.modifierFlags.contains(.shift))
                                        } label: {
                                            Image(
                                                systemName: model.marked.contains(asset)
                                                    ? "checkmark.circle.fill" : "circle")
                                        }.buttonStyle(.plain)
                                        Thumbnail(url: asset.url).frame(width: 90, height: 56).clipShape(
                                            RoundedRectangle(cornerRadius: 6)
                                        )
                                        .overlay(
                                            TrayDrag(
                                                files: { model.marked.contains(asset) ? model.trayFiles : [asset] },
                                                click: { model.markTray(index, range: $0) })
                                        )
                                        .help("Select or drag original files")
                                    }
                                    Button {
                                        model.selectionLost = false
                                        model.toolIndex = index
                                        item.perform(model)
                                    } label: {
                                        HStack(spacing: 12) {
                                            if item.asset != nil {
                                                EmptyView()
                                            } else if let url = item.url {
                                                if tool.key == "screenshots" {
                                                    Thumbnail(url: url).frame(width: 102, height: 60).clipShape(
                                                        RoundedRectangle(cornerRadius: 6))
                                                } else {
                                                    Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                                                        .resizable().frame(width: 28, height: 28)
                                                }
                                            } else {
                                                Image(systemName: item.symbol).frame(width: 26)
                                            }
                                            Text(verbatim: item.title).lineLimit(1).truncationMode(.middle).font(
                                                .system(size: CGFloat(model.preferences.textSize)))
                                            Spacer()
                                            Text(verbatim: item.detail).lineLimit(1).opacity(0.8)
                                            if index == model.toolIndex && !model.selectionLost { Image(systemName: "return") }
                                        }.padding(.horizontal, 12).frame(
                                            height: tool.key == "screenshots" || item.asset != nil
                                                ? 72 : model.rowHeight
                                        )
                                        .contentShape(Rectangle())
                                    }.buttonStyle(.plain).id(index)
                                        .foregroundStyle(
                                            index == model.toolIndex && !model.selectionLost ? model.preferences.selectionText : .primary
                                        )
                                        .background(
                                            index == model.toolIndex && !model.selectionLost ? model.preferences.color : .clear,
                                            in: RoundedRectangle(cornerRadius: 12))
                                }
                            }
                        }
                    }.onChange(of: model.toolIndex) { _, value in reader.scrollTo(value) }
                }
            }
        }.padding(12)
    }
}

struct Thumbnail: View {
    let url: URL
    @State private var image: NSImage?
    var body: some View {
        Group {
            if let image { Image(nsImage: image).resizable().scaledToFill() } else { Image(systemName: "photo") }
        }.task(id: url) {
            image = await Task.detached(priority: .utility) {
                guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                    let cg = CGImageSourceCreateThumbnailAtIndex(
                        source, 0,
                        [
                            kCGImageSourceCreateThumbnailFromImageAlways: true,
                            kCGImageSourceThumbnailMaxPixelSize: 220,
                        ] as CFDictionary)
                else { return nil as NSImage? }
                return NSImage(cgImage: cg, size: .zero)
            }.value
        }
    }
}
