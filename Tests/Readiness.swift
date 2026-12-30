import AppKit
import Carbon.HIToolbox

extension Tests {
    static func readiness() throws {
        let habits = Habits()
        let mail = Hit(name: "Mail", kind: .app)
        let maps = Hit(name: "Maps", kind: .app)
        habits.record(mail, query: "ma", context: "work", defaults: nil)
        habits.record(maps, query: "ma", context: "travel", defaults: nil)
        check(
            habits.order([maps, mail], query: "ma", context: "work").first == mail,
            "corrections scoped to the front app")
        check(
            habits.order([mail, maps], query: "ma", context: "travel").first == maps,
            "independent context preferences")
        let fake = FakeFinn()
        let model = Model(index: [], backend: fake, files: FakeFiles())
        let appModel = Model(index: [mail, maps], backend: fake, files: FakeFiles())
        appModel.picks = [mail.id: 3, maps.id: 1]
        appModel.search("")
        check(appModel.rows.isEmpty, "no idle activity disclosure")
        appModel.move(1)
        check(appModel.selected == mail, "Down recalls preferred targets")
        appModel.back()
        check(appModel.rows.isEmpty, "Escape collapses suggestions")
        let panel = LauncherPanel(model)
        guard let field = panel.queryField else {
            check(false, "field attached before first show")
            return
        }
        check(panel.initialFirstResponder === field, "initial responder is the search field")
        let scoped = Model(index: [], backend: fake, files: FakeFiles())
        scoped.search("slack: ")
        scoped.ask()
        check(fake.questions.isEmpty, "empty source never broadens into all sources")
        scoped.search(" Slack : sprint:2 ")
        check(scoped.selected?.command?.key == "scoped" && fake.questions.isEmpty, "source preview stays local")
        scoped.ask()
        check(
            fake.questions.last?.contains("Read-only search of Slack using") == true
                && fake.questions.last?.contains("sprint:2") == true, "explicit scoped request")
        scoped.stop()
        let before = fake.questions.count
        var accepted = 0
        for i in 0..<100 {
            model.search("")
            field.sync(model)
            _ = panel.makeFirstResponder(panel)
            let text = i.isMultiple(of: 2) ? "e" : "x"
            let event = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: panel.windowNumber,
                context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false,
                keyCode: UInt16(i.isMultiple(of: 2) ? kVK_ANSI_E : kVK_ANSI_X))!
            panel.sendEvent(event)
            if model.query == text { accepted += 1 }
        }
        print("Offscreen input dispatch: \(accepted)/100")
        check(
            !panel.isVisible && fake.questions.count == before && accepted == 100,
            "initial character delivered exactly once")
        let temp = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(
            ".build/" + UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        var index = NameIndex()
        for n in 0..<20000 {
            let path = temp.appendingPathComponent("Project résumé \(n).pdf")
            index.insert(path: path.path, directory: false)
            if n >= 19000 { try Data().write(to: path) }
        }
        let settings = Preferences(include: [temp.path])
        let catalog = FileSuggestions()
        let warmup = FileWarmup(catalog)
        warmup.configure(settings)
        let deadline = Date().addingTimeInterval(6)
        while !warmup.finished && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        check(warmup.finished, "native metadata warmup completes for fixture scope")
        warmup.stop()
        model.apply(settings, warning: "")
        model.local.suggestions.index = index
        var times = [Double]()
        var matches = 0
        for i in 19000..<20000 {
            let start = DispatchTime.now().uptimeNanoseconds
            model.search("resume \(i)")
            times.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
            if model.selected?.name == "Project résumé \(i).pdf" { matches += 1 }
        }
        times.sort()
        let summary = """
            Hidden panel, synthetic first key dispatch: \(accepted) of 100.
            Prebuilt index, 20,000 synthetic names, 1,000 distinct searches, \(matches) first-choice matches.
            Input handler through first candidate, milliseconds, median \(times[500]), p95 \(times[950]).
            Excludes startup, rendering, OS event routing, and final Spotlight refresh.
            """
        print(summary)
        try summary.write(toFile: "dist/proof/readiness.txt", atomically: true, encoding: .utf8)
        check(matches == 1000, "indexed first-choice accuracy")
        model.beginFind("resume 19001", tabs: [])
        check(model.selected?.name == "Project résumé 19001.pdf", "immediate file result in universal search")
        try FileManager.default.removeItem(at: temp.appendingPathComponent("Project résumé 19001.pdf"))
        (model.files as? FakeFiles)?.callbacks.last?([])
        check(model.selectionLost && model.selected == nil, "removed file must not redirect Return")
        model.back()
        var disabled = settings
        disabled.skip = [temp.path]
        model.apply(disabled, warning: "")
        check(model.local.suggestions.index.count == 0 && model.rows.isEmpty, "revoke index on scope changes")
        check(FileWarmup.roots(disabled).isEmpty, "skip excluded roots")
    }
}
