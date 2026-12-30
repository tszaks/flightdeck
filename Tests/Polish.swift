import AppKit
import UniformTypeIdentifiers

extension Tests {
    static func polish() {
        let draft = Model(index: [], backend: FakeFinn(), files: FakeFiles())
        draft.search("Read this")
        draft.contextMenu()
        check(
            draft.shelf != nil && draft.tool == nil && draft.query == "Read this",
            "Tray opens directly in the bar and preserves the draft")
        let fixture = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(
            "README.md")
        draft.attachFiles([fixture])
        check(
            draft.target == fixture && draft.height == 110 && draft.query == "Read this",
            "compact file chip keeps draft")
        draft.back()
        check(!draft.hasAttachment && draft.query == "Read this", "detach preserves draft")
        draft.attachFiles([fixture, fixture])
        check(!draft.hasAttachment && !draft.notice.isEmpty, "never silently discard extra files")
        draft.search("New question")
        check(draft.notice.isEmpty, "editing clears a transient failure")
        for url in [fixture, fixture.deletingLastPathComponent()] {
            let item = NSItemProvider(item: url as NSURL, typeIdentifier: UTType.fileURL.identifier)
            check(draft.dropFiles([item]), "accept file URL provider")
            let end = Date().addingTimeInterval(1)
            while draft.target == nil && Date() < end { RunLoop.main.run(until:Date().addingTimeInterval(0.005)) }
            check(draft.target?.path == url.path && draft.query == "New question", "drop preserves draft")
            draft.back()
        }
        let late = NSItemProvider(item: fixture as NSURL, typeIdentifier: UTType.fileURL.identifier)
        check(draft.dropFiles([late]),"begin delayed drop")
        draft.search("Another task")
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        check(!draft.hasAttachment && draft.query == "Another task","never attach a stale drop to another task")
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("ordinary", forType: .string)
        check(!draft.pasteAttachment(board) && !draft.hasAttachment, "ordinary text stays in the field editor")
        board.clearContents()
        board.writeObjects([fixture as NSURL])
        check(draft.pasteAttachment(board) && draft.target == fixture, "pasted file is attached")
        draft.back()
        board.clearContents()
        let png = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 3, pixelsHigh: 2, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        board.setData(png.representation(using: .png, properties: [:])!, forType: .png)
        check(draft.pasteAttachment(board) && draft.attachment?.temporary != nil, "pasted image is attached")
        if let url = draft.attachment?.temporary {
            draft.back()
            check(!FileManager.default.fileExists(atPath: url.path), "temporary clipboard image removed")
        }
        let send = FakeFinn()
        let attached = Model(index: [], backend: send, files: FakeFiles())
        attached.search("Summarize")
        attached.attachFiles([fixture])
        attached.enter()
        check(send.questions == [fixture.path + "\nSummarize"], "attachment includes only chosen path and draft")
        send.events[0](.result("Done", "s", 0))
        check(!attached.hasAttachment && attached.showingAnswer, "attachment consumed only once")
        let files = FakeFiles()
        let backend = FakeFinn()
        let app = Hit(name: "Notes", kind: .app)
        let model = Model(index: [app], backend: backend, files: files)
        check(
            model.fieldOnly && model.height == 68 && model.rows.isEmpty && !model.finnFallback, "single empty field"
        )
        model.enter()
        model.move(1)
        model.move(-1)
        check(backend.questions.isEmpty, "blank Return never submits")
        model.search("write a brief memo")
        check(
            model.rows.isEmpty && model.waitingForFiles && backend.questions.isEmpty, "no artificial fallback row")
        files.callbacks.last?([])
        check(model.finnFallback && !model.requiresExplicitAsk, "no match defaults to Finn")
        model.enter()
        check(backend.questions == ["write a brief memo"], "one Return dispatches once")
        backend.events.last?(.result("Done", "s", 0))
        model.search("notes")
        model.move(1)
        files.callbacks.last?([Hit(name: "Notes.txt", kind: .file)])
        check(model.selected == app && model.selection == 0, "arrows wrap over visible matches only")
        model.search("note")
        model.move(1)
        model.move(-1)
        var prefs = Preferences()
        prefs.include = [fixture.deletingLastPathComponent().path]
        prefs.maxResults = 3
        prefs.results = ["files", "apps"]
        model.apply(prefs, warning: "")
        model.search("note")
        model.move(1)
        model.move(-1)
        files.callbacks.last?((0..<6).map { Hit(name: "note \($0)", kind: .file) })
        check(
            model.selected == app && model.selection == 0 && model.rows.count == 3,
            "late matches keep selection and respect row cap")
        model.search("note")
        files.callbacks.last?([Hit(name: "note one", kind: .file)])
        check(model.selected == app, "late file cannot replace visible strong selection")
        let removed = fixture.deletingLastPathComponent().appendingPathComponent(".build/" + UUID().uuidString)
        try? Data().write(to: removed)
        model.local.suggestions.remember([Hit(name: "README.md", kind: .file, url: removed)])
        model.search("readme")
        check(model.selected?.url == removed, "select cached file")
        try? FileManager.default.removeItem(at: removed)
        files.callbacks.last?([])
        let before = backend.questions.count
        model.enter()
        check(
            model.selectionLost && backend.questions.count == before,
            "disappearing file never silently reroutes Return to Finn")
        model.search("https://example.org/a?query=hello&n=1")
        check(
            model.selected?.kind == .link && model.selected?.url?.host == "example.org", "direct URL opens locally")
        model.search("https://username:pass@example.org/")
        check(model.requiresExplicitAsk && model.selected?.kind != .link, "embedded credentials never auto-open")
        model.search("my report")
        model.beginFind(model.query, tabs: [])
        model.back()
        check(model.query == "my report", "Escape restores search before Find")
        model.openTool("timer")
        model.search("not present")
        check(model.height < 260, "empty results fit content")
        model.back()
        model.openTool("weather")
        check(model.height < 225, "weather prompt fits content")
        model.back()
        model.search("explain")
        model.ask()
        backend.events.last?(.result("response", "s", 0))
        model.replying = true
        model.search("draft follow-up")
        model.hide()
        model.reopen()
        check(model.query == "draft follow-up" && model.replying, "keep explicit follow-up draft across hide")
        model.search("follow up")
        model.ask()
        backend.pending = Control(
            kind: "approval", id: "p", generation: 3, message: "Proceed?", choices: ["once", "deny"])
        backend.events.last?(.result("Input required", "s", 3))
        model.search("once")
        model.hide()
        model.reopen()
        check(model.query.isEmpty && backend.replies.isEmpty, "approval draft never restored")
        let secret = Model(index: [], backend: FakeFinn(), files: FakeFiles())
        secret.search("person@example.org ")
        secret.hide()
        secret.reopen()
        check(secret.query.isEmpty, "ordinary searches clear when hidden")
        let t = Model(index: [], backend: FakeFinn(), files: FakeFiles())
        t.search("timer 10m")
        t.enter()
        t.search("15")
        t.back()
        check(t.query.isEmpty, "Escape after timer does not restore timer command")
        t.local.countdown(nil)
        let u = Model(index: [], backend: FakeFinn(), files: FakeFiles())
        u.openTool("tools")
        u.search("calendar")
        u.openTool("timer")
        u.back()
        check(u.tool?.key == "tools" && u.query == "calendar", "Escape returns to filtered parent tool")
    }
}
