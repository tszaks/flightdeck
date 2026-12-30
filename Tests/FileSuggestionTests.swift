import Foundation

extension Tests {
    static func fileSuggestions() throws {
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(
            ".build/" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("Project résumé.md")
        try Data().write(to: url)
        let hit = Hit(name: url.lastPathComponent, kind: .file, url: url)
        var prefs = Preferences(include: [root.path])
        let files = FakeFiles()
        let model = Model(index: [], backend: FakeFinn(), files: files)
        model.apply(prefs, warning: "")
        model.search("proj")
        files.callbacks.last?([hit])
        model.search("project res")
        check(model.selected == hit, "refine returned files synchronously")
        files.callbacks.last?([])
        check(model.selected == hit, "an omitted on-disk result stays selected")
        model.local.suggestions.remember([hit])
        model.beginFind("proj", tabs: [])
        check(model.visibleItems.count == 1, "prefill universal search")
        files.callbacks.last?([hit])
        check(model.visibleItems.count == 1, "authoritative results never duplicate cached hits")
        model.back()
        prefs.skip = [root.path]
        model.apply(prefs, warning: "")
        model.search("proj")
        check(!model.rows.contains(hit), "skip settings revoke cached matches")
        prefs.skip = []
        let cache = FileSuggestions()
        let t = Date()
        cache.remember([hit], at: t)
        check(cache.results("res", preferences: prefs, at: t).count == 1, "diacritic match")
        check(
            cache.results("res", preferences: prefs, at: t.addingTimeInterval(181)).isEmpty,
            "expire old suggestions")
        try FileManager.default.removeItem(at: url)
        check(cache.results("res", preferences: prefs).isEmpty, "drop deleted files")
    }
}
