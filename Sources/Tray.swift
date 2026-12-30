import ImageIO
import SwiftUI
import UniformTypeIdentifiers

// Read-only adapter for local.zach.ScreenshotTray history.v1.
// Keep identity checks at the point of use, including drag and copy.
struct TrayAsset: Codable, Hashable {
    let url: URL
    let inode: UInt64
    let size: Int64
    let seconds: Int
    let nanos: Int

    var current: Bool {
        guard url.isFileURL, (url.host ?? "").isEmpty, size > 0 else { return false }
        var info = stat()
        return lstat(url.path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFREG && info.st_ino == inode
            && info.st_size == size && info.st_mtimespec.tv_sec == seconds && info.st_mtimespec.tv_nsec == nanos
    }
}

struct TrayBatch: Codable {
    let phone: Bool
    let files: [TrayAsset]
    let receivedAt: Date?
}

enum TrayBridge {
    static let bundle = "local.zach.ScreenshotTray"
    static func history() -> Data? {
        UserDefaults.standard.persistentDomain(forName: bundle)?["history.v1"] as? Data
    }
    static func decode(_ data: Data) throws -> [TrayBatch] {
        guard data.count < 8_000_000 else { throw CocoaError(.fileReadTooLarge) }
        return try JSONDecoder().decode([TrayBatch].self, from: data)
    }
    static func items(_ data: Data) throws -> [ToolItem] {
        var items = [ToolItem]()
        var seen = Set<TrayAsset>()
        for (index, group) in try decode(data).enumerated() {
            let assets = group.files.filter { $0.current && seen.insert($0).inserted }
            for asset in assets {
                let origin = group.phone ? "Incoming" : "Mac"
                let detail = group.phone && assets.count > 1 ? "\(origin) · \(assets.count)" : origin
                items.append(
                    ToolItem(
                        title: asset.url.lastPathComponent, detail: detail, symbol: "photo", url: asset.url,
                        asset: asset, batch: index
                    ) { model in
                        model.copyTray()
                    })
                if items.count >= 200 { return items }
            }
        }
        return items
    }

    static func prepare(_ files: [TrayAsset]) throws -> [NSPasteboardItem] {
        var budget: Int64 = 128 * 1024 * 1024
        guard !files.isEmpty else { throw CocoaError(.fileReadUnknown) }
        return try files.map { file in
            guard file.current, file.size <= budget else { throw CocoaError(.fileReadUnknown) }
            budget -= file.size
            let data = try Data(contentsOf: file.url)
            guard file.current, let source = CGImageSourceCreateWithData(data as CFData, nil),
                CGImageSourceGetStatus(source) == .statusComplete,
                let raw = CGImageSourceGetType(source) as String?,
                UTType(raw)?.conforms(to: .image) == true
            else { throw CocoaError(.fileReadCorruptFile) }
            let item = NSPasteboardItem()
            guard item.setData(data, forType: NSPasteboard.PasteboardType(raw)),
                item.setString(file.url.absoluteString, forType: .fileURL)
            else { throw CocoaError(.fileWriteUnknown) }
            return item
        }
    }
}

extension Model {
    var trayFiles: [TrayAsset] {
        let items = visibleItems
        if !marked.isEmpty { return items.compactMap(\.asset).filter { marked.contains($0) } }
        guard items.indices.contains(toolIndex), let asset = items[toolIndex].asset else { return [] }
        return [asset]
    }
    func markTray(_ index: Int, range: Bool = false) {
        let items = visibleItems
        guard items.indices.contains(index), let asset = items[index].asset else { return }
        if range, items.indices.contains(toolIndex) {
            marked.formUnion(items[min(toolIndex, index)...max(toolIndex, index)].compactMap(\.asset))
        } else if !marked.insert(asset).inserted {
            marked.remove(asset)
        }
        toolIndex = index
    }

    func copyTray(batch: Bool = false) {
        let shelfID = shelf?.id
        var files = shelf?.selection ?? trayFiles
        if batch, visibleItems.indices.contains(toolIndex), let group = visibleItems[toolIndex].batch {
            files = tool?.items.filter { $0.batch == group }.compactMap(\.asset) ?? []
        }
        guard !files.isEmpty else { return }
        let selected = files
        let generation = tool?.id
        let count = NSPasteboard.general.changeCount
        tool?.message = "Preparing \(files.count)…"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let items = try? TrayBridge.prepare(selected)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.tool?.id == generation, self.shelf?.id == shelfID else { return }
                let board = NSPasteboard.general
                guard let items, selected.allSatisfy(\.current), board.changeCount == count else {
                    if shelfID != nil { self.attachmentError("Couldn’t copy. Refresh Tray or try a smaller selection.") }
                    else { self.tool?.message = "Couldn’t copy. Check the originals or try a smaller selection." }
                    return
                }
                board.clearContents()
                if board.writeObjects(items) {
                    if shelfID != nil { self.closeShelf() } else { self.dismiss() }
                } else if shelfID != nil {
                    self.attachmentError("Copy failed. Try dragging the images.")
                } else {
                    self.tool?.message = "Copy failed. Try dragging the images."
                }
            }
        }
    }
}

struct TrayDrag: NSViewRepresentable {
    let files: () -> [TrayAsset]
    let click: (Bool) -> Void
    func makeNSView(context: Context) -> Handle { Handle() }
    func updateNSView(_ view: Handle, context: Context) {
        view.files = files
        view.click = click
    }

    final class Handle: NSView, NSDraggingSource {
        var files: () -> [TrayAsset] = { [] }
        var click: (Bool) -> Void = { _ in }
        var start: NSPoint?
        override func mouseDown(with event: NSEvent) { start = event.locationInWindow }
        override func mouseUp(with event: NSEvent) {
            if start != nil { click(event.modifierFlags.contains(.shift)) }
            start = nil
        }
        override func mouseDragged(with event: NSEvent) {
            guard let start, hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y) > 4
            else { return }
            self.start = nil
            let assets = files()
            guard !assets.isEmpty, assets.allSatisfy(\.current) else { return }
            let drag = assets.map { asset in
                let item = NSDraggingItem(pasteboardWriter: asset.url as NSURL)
                item.setDraggingFrame(
                    NSRect(x: 0, y: 0, width: 44, height: 44),
                    contents: NSWorkspace.shared.icon(forFile: asset.url.path))
                return item
            }
            beginDraggingSession(with: drag, event: event, source: self)
        }
        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext)
            -> NSDragOperation
        { .copy }
    }
}
