import AppKit

extension Tests {
    static let checklist = """
        Launch checklist
        ```finnlight
        {"kind":"checklist","title":"Launch","columns":["Area","Action"],"rows":[["Design","Review both appearances"],["Test","Check keyboard navigation"],["Release","Verify the installed build"]]}
        ```
        """
    static func discovery() throws {
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(
            ".build/" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let settings = SettingsStore(url: root.appendingPathComponent("settings.json"))
        let files = FakeFiles()
        let finn = FakeFinn()
        let m = Model(index: [], backend: finn, files: files)
        let desk = Desk(m)
        m.settingsStore = settings
        settings.changed = { [weak m] in m?.apply($0, warning: $1) }
        settings.start()
        settings.save(Preferences(include:[root.path]))
        m.search("remember Atlas means the design project")
        m.enter()
        check(
            settings.value.terms["atlas"] == "the design project" && finn.questions.isEmpty,
            "remember explicitly on device")
        m.back()
        m.search("Atlasian")
        check(m.definitions.isEmpty, "word boundary")
        m.search("Where is Atlas?")
        check(m.definitions.count == 1, "matching note")
        if let note = m.definitions.first { m.omit(note) }
        m.search("Where is Atlas?")
        m.ask()
        check(finn.questions.first == "Where is Atlas?", "remove note before sending")
        finn.events.last?(.result("Sample", "test", 0))
        m.search("Where is Atlas?")
        m.ask()
        check(finn.questions.last?.contains("the design project") == true, "visible context")
        finn.events.last?(.result("Sample", "test", 0))
        check(m.suggestSave, "repeated request")
        let events = finn.questions.count
        m.beginFind("project", tabs: [ToolItem(title: "Atlas research", detail: "Safari")])
        let delayed = files.callbacks.last
        m.search("Atlas")
        let url = root.appendingPathComponent("Atlas.txt")
        let file = Hit(name: "Atlas.txt", kind: .file, url: url)
        files.callbacks.last?([file])
        delayed?([file])
        check(
            m.visibleItems.filter { $0.detail == "Finn" }.count == 2
                && m.visibleItems.filter { $0.detail == "Vocabulary" }.count == 1
                && m.visibleItems.suffix(2).map(\.title) == ["Atlas research", "Atlas.txt"]
                && finn.questions.count == events, "combined local search with stale callback")
        m.search("slack: release")
        m.ask()
        check(
            finn.questions.last?.contains("Read-only search of Slack using") == true && finn.sessions.last! == nil,
            "explicit scoped search")
        let response = """
            Two results
            ```finnlight
            {"kind":"table","title":"Links","columns":["Match","URL"],"rows":[["Release","https://example.org/message"],["Unsafe","javascript:alert(1)"]]}
            ```
            """
        finn.events.last?(.result(response, "next", 0))
        check(m.links.count == 1 && m.links[0].name.contains("Release"), "safe linked result")
        let habits = desk.local.habits
        let a = Hit(name: "Mail", kind: .app)
        let b = Hit(name: "Maps", kind: .app)
        habits.record(b, query: "ma", context: "app", defaults: nil)
        check(habits.order([a, b], query: "ma", context: "app").first == b, "learn selection")
        habits.record(a, query: "ma", context: "app", defaults: nil)
        check(habits.order([a, b], query: "ma", context: "app").first == a, "learn correction")
        for kind in ["report", "comparison", "checklist", "dashboard"] {
            let card = Card.parse(sampleCard.replacingOccurrences(of: "chart", with: kind)).1
            check(card?.kind.rawValue == kind, "render " + kind)
        }
        m.search("Make a checklist")
        m.ask()
        finn.events.last?(.result(checklist, "next", 0))
        m.checked = [1]
        m.search("Next task")
        m.ask()
        check(
            desk.models.contains(where: { $0.card?.kind == .checklist && $0.checked == [1] }),
            "preserve checklist progress")
        m.stop()
        m.openTool("memory")
        m.enter()
        check(settings.value.terms.isEmpty, "forget definition")
    }
}
