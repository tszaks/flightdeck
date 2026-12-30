import AppKit
import Carbon.HIToolbox

extension Tests {
    static func everyday() {
        check(TabRecord.browsers.first?.1 == "at.studio.AsideBrowser","Aside is primary")
        check(TabRecord.sources(includeOthers:Preferences().includeOtherBrowsers).map{$0.0} == ["Aside"],"only Aside by default")
        check(TabRecord.sources(includeOthers:true).map{$0.0} == ["Aside","Safari","Google Chrome","Brave Browser","Microsoft Edge"],"restore optional browsers")
        let tab = NSAppleEventDescriptor.list()
        for (index,text) in ["Work","window-abc","tab-123"].enumerated() {
            tab.insert(NSAppleEventDescriptor(string:text),at:index+1)
        }
        var record = TabRecord.asideRecord(tab)
        check(record?.asideSwitch?.contains("tab-123") == true && record?.item().detail == "Aside","Aside stable tab IDs")
        record?.asideTab = "bad\"id"
        check(record?.asideSwitch == nil,"reject unsafe tab identifier")
        check(Command.city("weather").isEmpty && Command.find("weather")?.key == "weather", "no personal weather default")
        check(Command.city("weather new york") == "New York", "explicit city")
        let metadata = MetadataFiles()
        metadata.preferences.include = [FileManager.default.currentDirectoryPath+"/.build/tmp"]
        for query in ["example","example two","   ","x","two words with punctuation %"] {
            var finished = false
            metadata.find(query) { _ in finished = true }
            let deadline = Date().addingTimeInterval(3)
            while !finished && Date() < deadline { RunLoop.main.run(until:Date().addingTimeInterval(0.02)) }
            check(finished,"native metadata callback for "+query)
        }
        let apps = [
            "Visual Studio Code", "System Settings", "Microsoft Excel", "Excalidraw", "Activity Monitor",
            "Google Chrome", "Music", "Calendar", "Xcode", "Safari", "1Password for Safari", "Calendar Utility", "Résumé Maker",
            "File Exchange", "SourceTree", "Keynote", "Preview", "Numbers", "Pages", "微信",
        ]
        let hits = apps.map { Hit(name: $0, kind: .app) }
        let queries = [
            "safri": "Safari", "vsc": "Visual Studio Code", "vs code": "Visual Studio Code", "vis co": "Visual Studio Code",
            "sys set": "System Settings", "sys  set": "System Settings", "act mon": "Activity Monitor",
            "gc": "Google Chrome", "chrmoe": "Google Chrome", "excle": "Microsoft Excel",
            "resume": "Résumé Maker", "source tree": "SourceTree", "key note": "Keynote", "微信": "微信",
            "calend": "Calendar", "previw": "Preview", "excal": "Excalidraw", "xco": "Xcode",
        ]
        let fake = FakeFinn()
        let files = FakeFiles()
        let model = Model(index: hits, backend: fake, files: files)
        for (q, expected) in queries {
            model.search(q)
            check(
                model.selected?.name == expected,
                "\(q) should select \(expected), got \(model.selected?.name ?? "-")")
        }
        model.search("private-invoice.pdf")
        model.enter()
        check(fake.questions.isEmpty, "Return on unresolved file must stay local")
        model.stop()
        let sample = Hit(name: "Budget 2026 - Q1.pdf", kind: .file)
        model.search("budget q1")
        files.callbacks.last?([sample])
        check(model.selected == sample, "file words may be separated")
        model.search("1/0")
        let sent = fake.questions.count
        model.enter()
        check(fake.questions.count == sent, "invalid calculation stays local")
        model.stop()
        model.search("How can I organize my week?")
        model.enter()
        check(fake.questions.last == "How can I organize my week?", "ordinary question still goes to Finn")
        model.search("next search")
        fake.events.last?(.result("Done", "s", 0))
        check(model.query == "next search", "finish does not reset a new search")
        model.search("first draft")
        model.contextMenu()
        model.back()
        check(model.query == "first draft", "cancel context picker restores draft")
        model.openTool("tasks")
        model.back()
        check(model.query == "first draft", "leaving activity restores draft")
        let second = Model(index: hits, backend: FakeFinn(), files: FakeFiles())
        let desk = Desk(second)
        second.search("work in progress")
        desk.newTask()
        check(desk.active !== second && desk.active.query.isEmpty, "new task keeps original draft")
        desk.select(second)
        check(second.query == "work in progress", "switching back restores draft")
        let timer = Model(index: hits, backend: FakeFinn(), files: FakeFiles())
        timer.search("tim")
        check(timer.rows.contains { $0.command?.key == "timer" }, "tool discovery by prefix")
        let clipped = Model(index: hits, backend: FakeFinn(), files: FakeFiles())
        clipped.openTool("clipboard")
        clipped.search("clear history")
        clipped.enter()
        check(clipped.tool?.key == "clipboard", "filter can never trigger an unrelated action")
    }
}
