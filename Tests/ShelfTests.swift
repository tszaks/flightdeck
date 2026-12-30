import SwiftUI

extension Tests {
    static func shelfTests() throws {
        check(
            NSImage(systemSymbolName: "rectangle.stack.badge.plus", accessibilityDescription: nil) != nil,
            "stack symbol available")
        let fake = FakeFinn()
        let m = Model(index: [], backend: fake, files: FakeFiles())
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(
            ".build/" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(
            "Assets/AppIcon.png")
        try captureCorners(root)
        let shots = try (0..<5).map { i in
            let dest = root.appendingPathComponent("Screenshot \(i).png")
            try FileManager.default.copyItem(at: url, to: dest)
            return try asset(dest)
        }
        let history = try JSONEncoder().encode([
            TrayBatch(phone: false, files: Array(shots.prefix(3)), receivedAt: nil),
            TrayBatch(phone: true, files: Array(shots.suffix(2)), receivedAt: nil),
        ])
        m.local.trayReader = { history }
        m.selectionProbe = { _ in true }
        m.search("Question")
        m.ask()
        fake.events[0](.result("Previous reply", "same-session", 0))
        m.replying = true
        m.search("Compare these")
        m.contextMenu()
        let end = Date().addingTimeInterval(2)
        while (m.shelf?.captures.isEmpty == true || m.shelf?.offersSelection != true) && Date() < end {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        check(
            m.shelf?.visible.count == 5 && m.query == "Compare these",
            "inline Tray loads without erasing the question")
        check(m.shelf?.offersSelection == true && m.attachment == nil, "selection offered without attaching")
        m.shelf?.filter(.mac)
        check(m.shelf?.visible.count == 3, "Mac filter")
        m.shelf?.filter(.incoming)
        check(m.shelf?.visible.count == 2, "AirDrop filter")
        m.shelf?.toggle(0)
        m.shelf?.toggle(1)
        m.ask()
        check(fake.questions.count == 1, "picker never submits on Tab")
        m.enter()
        check(
            m.attachment?.captures == Array(shots.suffix(2)) && m.shelf == nil && m.query == "Compare these"
                && fake.questions.count == 1, "multi-attach with no send")
        m.enter()
        check(
            fake.sessions.last == "same-session" && fake.questions.last?.contains(shots[3].url.path) == true
                && fake.questions.last?.contains(shots[4].url.path) == true
                && fake.questions.last?.contains(shots[0].url.path) == false, "only selected paths in same session")
        fake.events.last?(.result("Reply", "same-session", 0))
        m.selectionProbe = { _ in false }
        m.contextMenu()
        let limit = Date().addingTimeInterval(2)
        while m.shelf?.captures.isEmpty == true && Date() < limit {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        check(m.shelf?.offersSelection == false && m.shelf?.captures.count == 5,"hide unavailable selection")
        m.back()
        m.search("Question two")
        m.contextMenu()
        m.back()
        RunLoop.main.run(until: Date().addingTimeInterval(0.04))
        check(m.shelf == nil && m.query == "Question two", "late load cannot reopen dismissed gallery")
        m.attachCaptures([shots[0]])
        try FileManager.default.removeItem(at: shots[0].url)
        m.enter()
        check(fake.questions.count == 2 && !m.notice.isEmpty, "recheck original before sending")
        m.back()
        check(!m.hasAttachment && m.query == "Question two", "remove capture without losing text")
    }

    static func captureCorners(_ root: URL) throws {
        for (width, height) in [(200, 80), (80, 200)] {
            let url = root.appendingPathComponent("sample-\(width).png")
            let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            memset(bitmap.bitmapData!, 255, bitmap.bytesPerRow * height)
            try bitmap.representation(using: .png, properties: [:])!.write(to: url)
            for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                let tile = CaptureTile(url: url, accent: .red, highlighted: true, multiple: false, selected: false)
                    .frame(width: 215, height: 125).background(Color.black)
                let host = NSHostingView(rootView: tile)
                host.frame = NSRect(x: 0, y: 0, width: 215, height: 125)
                let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
                window.appearance = NSAppearance(named: appearance)
                window.contentView = host
                host.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.25))
                let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
                host.cacheDisplay(in: host.bounds, to: rep)
                let w = rep.pixelsWide, h = rep.pixelsHigh
                func pixel(_ x: Int, _ y: Int) -> NSColor {
                    rep.colorAt(x: x, y: y)!.usingColorSpace(.deviceRGB)!
                }
                guard let left = (0..<w).first(where: { pixel($0, h/2).greenComponent > 0.8 }),
                      let top = (0..<h).first(where: { pixel(w/2, $0).greenComponent > 0.8 }) else {
                    check(false, "capture loaded offscreen")
                    continue
                }
                check(pixel(left, top).greenComponent < 0.5, "rounded image corner at fitted bounds \(width) \(appearance.rawValue)")
                let offset = max(1, w/215)
                check(pixel(left-offset, h/2).redComponent > 0.7 && pixel(w/2, top-offset).redComponent > 0.7,
                      "selection follows fitted image \(width) \(appearance.rawValue)")
            }
        }
    }

    static func asset(_ url: URL) throws -> TrayAsset {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { throw CocoaError(.fileReadUnknown) }
        return TrayAsset(
            url: url, inode: info.st_ino, size: info.st_size, seconds: info.st_mtimespec.tv_sec,
            nanos: info.st_mtimespec.tv_nsec)
    }

    static func shelfProof() throws {
        let m = Model(index: [], backend: FakeFinn(), files: FakeFiles())
        let folder = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(
            "dist/proof")
        m.search("What changed between these?")
        var shelf = TrayShelf()
        let names = [
            "checklist-dark", "answer-light", "results-dark", "timer-light", "discovery-dark", "okay-needed-light",
        ]
        shelf.captures = try names.enumerated().map { i, name in
            TrayShelf.Capture(asset: try asset(folder.appendingPathComponent(name + ".png")), incoming: i > 2)
        }
        shelf.message = ""
        shelf.offersSelection = true
        shelf.toggle(0)
        shelf.toggle(2)
        m.shelf = shelf
        try Proof.render(m, "tray-picker")
        m.enter()
        try Proof.render(m, "tray-attached")
    }
}
