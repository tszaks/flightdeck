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

    static func snapshot(_ url: URL) -> TrayAsset? {
        guard url.isFileURL, (url.host ?? "").isEmpty, !url.path.contains(where: \.isNewline) else {
            return nil
        }
        var info = stat()
        guard lstat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_size > 0 else {
            return nil
        }
        return TrayAsset(
            url: url, inode: info.st_ino, size: info.st_size, seconds: info.st_mtimespec.tv_sec,
            nanos: info.st_mtimespec.tv_nsec)
    }

    var current: Bool {
        Self.snapshot(url) == self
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
    // Read originals only when the user explicitly opens On Disk. No archive or recursive scan.
    static func screenshotFolder() -> URL {
        let path =
            UserDefaults.standard.persistentDomain(forName: "com.apple.screencapture")?["location"] as? String
        if let path, Preferences.absolute(path) { return Preferences.folder(path) }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop")
    }

    static func screenshots(in folder: URL, preferences: Preferences) throws -> [TrayAsset] {
        let root = folder.resolvingSymlinksInPath()
        guard preferences.allows(folder), preferences.allows(root), preferences.results.contains("files")
        else { throw CocoaError(.fileReadNoPermission) }
        let urls = try FileManager.default.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [
                .isRegularFileKey, .isSymbolicLinkKey, .isHiddenKey, .ubiquitousItemDownloadingStatusKey,
            ],
            options: .skipsHiddenFiles)
        var result = [TrayAsset]()
        for url in urls {
            guard ["png", "jpg", "jpeg", "heic", "tiff"].contains(url.pathExtension.lowercased()),
                preferences.allows(url),
                let values = try? url.resourceValues(forKeys: [
                    .isRegularFileKey, .isSymbolicLinkKey, .isHiddenKey, .ubiquitousItemDownloadingStatusKey,
                ]),
                values.isRegularFile == true, values.isHidden != true, values.isSymbolicLink != true,
                values.ubiquitousItemDownloadingStatus != .notDownloaded
            else { continue }
            let tagged =
                getxattr(url.path, "com.apple.metadata:kMDItemIsScreenCapture", nil, 0, 0, XATTR_NOFOLLOW) > 0
            let named =
                url.lastPathComponent.range(
                    of: #"(?i)^screen ?shot \d{4}-\d{2}-\d{2}\b"#, options: .regularExpression) != nil
            guard tagged || named, let asset = TrayAsset.snapshot(url) else { continue }
            result.append(asset)
        }
        return result.sorted { ($0.seconds, $0.nanos, $0.url.path) > ($1.seconds, $1.nanos, $1.url.path) }
    }

    static func contains(_ assets: Set<TrayAsset>, in data: Data?) -> Bool {
        guard !assets.isEmpty else { return true }
        guard let data, let batches = try? decode(data) else { return false }
        return assets.isSubset(of: Set(batches.lazy.flatMap(\.files).prefix(200)))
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
        let read = local.trayReader
        let onDisk = shelf?.source == .disk
        let generation = tool?.id
        let count = NSPasteboard.general.changeCount
        tool?.message = "Preparing \(files.count)…"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let allowed = onDisk || TrayBridge.contains(Set(selected), in: read())
            let items = allowed ? try? TrayBridge.prepare(selected) : nil
            DispatchQueue.main.async { [weak self] in
                guard let self, self.tool?.id == generation, self.shelf?.id == shelfID else { return }
                if let shelf = self.shelf, shelf.selection != selected { return }
                let board = NSPasteboard.general
                guard let items, selected.allSatisfy(\.current), board.changeCount == count else {
                    if shelfID != nil {
                        self.attachmentError("Couldn’t copy. Refresh Tray or try a smaller selection.")
                    } else {
                        self.tool?.message = "Couldn’t copy. Check the originals or try a smaller selection."
                    }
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
