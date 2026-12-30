import Carbon.HIToolbox
import SwiftUI

// Stable random stream, so any failed (seed, suite, iteration) can be replayed.
struct Soak {
    var seed: UInt64
    var state: UInt64
    var scale: Int
    var totals = [String: Int]()
    var failed = [String: Int]()
    var log = [String]()
    init(seed: UInt64, scale: Int) {
        self.seed = seed
        state = seed
        self.scale = scale
    }
    mutating func pick(_ n: Int) -> Int {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Int(state >> 24) % n
    }
    mutating func verify(_ suite: String, _ ok: Bool, _ detail: String = "") {
        totals[suite, default: 0] += 1
        guard !ok else { return }
        failed[suite, default: 0] += 1
        if failed[suite]! <= 3 { log.append("FAIL \(suite) #\(totals[suite]!) \(detail)") }
    }
    mutating func run() throws {
        let start = Date()
        autoreleasepool { arithmetic() }
        autoreleasepool { ranking() }
        autoreleasepool { races() }
        autoreleasepool { tasks() }
        autoreleasepool { fields() }
        autoreleasepool { mixedSources() }
        autoreleasepool { panel() }
        autoreleasepool { events() }
        let summary = totals.keys.sorted().map { "\($0): \(totals[$0]!) checked, \(failed[$0,default:0]) failed" }
        let lines =
            ["Seed \(seed), scale \(scale)"] + summary + log + [
                "\(totals.values.reduce(0,+)) checks, \(failed.values.reduce(0,+)) failures, \(String(format:"%.2f",-start.timeIntervalSinceNow)) s"
            ]
        let report = lines.joined(separator: "\n")
        print(report)
        try report.write(toFile: "dist/proof/soak-\(seed).txt", atomically: true, encoding: .utf8)
        Tests.check(failed.values.allSatisfy { $0 == 0 }, "seed \(seed)")
    }

    mutating func arithmetic() {
        for _ in 0..<(scale * 120) {
            let a = pick(1000) - 500
            let b = pick(100) - 50
            let c = pick(100) + 1
            let q = "(\(a) + \(b)) × \(c) - \(b) / \(c)"
            let expected = Double((a + b) * c) - Double(b) / Double(c)
            verify("arithmetic", abs((Double(MathParser.solve(q) ?? "") ?? .infinity) - expected) < 0.000001, q)
            verify(
                "malformed calculation", MathParser.solve(q + ["*", "/0", " + ()", ";", "(", " 5"][pick(6)]) == nil)
        }
    }

    mutating func ranking() {
        let names = [
            "Vector Studio", "Visual Studio Code", "Activity Monitor", "Music", "Assistant", "Preview", "Chrome",
            "Calendar", "Numbers", "Terminal", "Shortcuts", "Live Captions", "Microsoft Excel", "System Settings",
            "Notes", "Pages", "Maps", "Messages", "Keynote", "Résumé", "Web Inspector", "Camera", "Safari",
            "Voice Memos", "Freeform", "FaceTime",
        ]
        let entries = names.map { Search.Entry(Hit(name: $0, kind: .app)) }
        for i in 0..<(120 * scale) {
            let name = names[pick(names.count)]
            let query = i % 2 == 0 ? name.lowercased() : name.uppercased()
            let hits = Search.ranked(query, in: entries, picks: [names[pick(names.count)]: 100])
            verify("exact outranks history", hits.first?.name == name, query)
            let token = String(name.split(separator: " ").last!)
            var letters = Array(token)
            let pos = pick(letters.count)
            switch pick(4) {
            case 0: letters.insert("z", at: pos)
            case 1: letters[pos] = "z"
            case 2: letters.swapAt(pos, min(pos + 1, letters.count - 1))
            default: letters.remove(at: pos)
            }
            let typo = String(letters)
            if typo.count >= 4 {
                let found = Search.ranked(typo, in: entries, picks: [:])
                verify("typo recall top 3", found.prefix(3).contains { $0.name == name }, "\(typo) → \(name)")
            }
            let file = Hit(name: "Report \(i) Week \(pick(99)).pdf", kind: .file)
            let phrase = "rep \(i) pdf"
            verify("multiword filename", Search.strong(file, phrase), phrase)
        }
    }

    mutating func races() {
        let backend = FakeFinn()
        let source = FakeFiles()
        let model = Model(index: [], backend: backend, files: source)
        for i in 0..<(40 * scale) {
            let q = "note\(i)"
            model.search(q)
            let old = source.callbacks.last!
            model.search(q + "x")
            model.search(q)
            let current = source.callbacks.last!
            let fresh = Hit(name: q + " newest", kind: .file)
            let stale = Hit(name: q + " stale", kind: .file)
            let explicit = pick(2) == 1
            if explicit { model.move(1) }
            if pick(2) == 1 { old([stale]) }
            current([fresh])
            old([stale])
            verify("stale ABA results", model.rows == [fresh, .ask] && model.selected == (explicit ? .ask : fresh))
            model.search("~/Desktop/private \(i).pdf")
            model.enter()
            verify("private Return", backend.questions.isEmpty)
            source.callbacks.removeAll()
        }
    }

    mutating func tasks() {
        for i in 0..<(10 * scale) {
            let fake = FakeFinn()
            let a = Model(index: [], backend: fake, files: FakeFiles())
            let desk = Desk(a)
            a.search("question \(i)")
            a.ask()
            desk.newTask()
            let b = desk.active
            b.search("other \(i)")
            b.ask()
            let stop = pick(2) == 1
            if stop { a.stop() }
            let order = pick(2) == 0 ? [0, 1] : [1, 0]
            for j in order {
                fake.events[j](.delta("partial"))
                fake.events[j](.result("done \(j)", "id\(j)", 0))
                fake.events[j](.result("stale", "wrong", 0))
            }
            verify(
                "turn isolation",
                b.answer == "done 1" && b.session == "id1" && !a.running && !b.running
                    && (stop ? a.status == "Stopped" : a.answer == "done 0"))
            for j in 0..<4 {
                let draft = "draft \(i)-\(j)"
                b.search(draft)
                desk.select(a)
                desk.select(b)
                verify("draft roundtrip", b.query == draft)
            }
            let c = Model(index: [], backend: fake, files: FakeFiles())
            c.search("work")
            c.ask()
            let prompt = Control(
                kind: "approval", id: "prompt", generation: i, message: "Allow?", choices: ["once", "deny"])
            fake.pending = prompt
            fake.events.last?(.result("Input required", "s", 3))
            c.search(["yes", "once ", "OK", "sure", "always", "/approve", "no", "ONCE"][pick(8)])
            c.enter()
            verify("ambiguous approval rejected", fake.replies.isEmpty && c.control == prompt)
        }
    }

    mutating func fields() {
        let history = LocalState()
        for i in 0..<(50 * scale) {
            let types = [
                "org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType",
                "org.nspasteboard.AutoGeneratedType",
            ]
            history.record("excluded \(i)", types: [types[pick(types.count)]])
            history.record("sample \(pick(99))", types: [])
            verify(
                "clipboard boundaries",
                history.clips.count <= 30 && Set(history.clips).count == history.clips.count
                    && !history.clips.contains { $0.hasPrefix("excluded") })
            let invalid = ["command", "exec", "shell", "appleScript", "script"][pick(5)]
            let json = """
                {"version":1,"shortcuts":{"x\(i)":{"kind":"\(invalid)","value":"no"}}}
                """
            verify("shortcut refusal", (try? Preferences.decode(Data(json.utf8))) == nil)
            let text = Tests.sampleCard
            let broken = String(text.prefix(pick(text.count)))
            verify("truncated response", Card.parse(broken).1 == nil && Card.parse(broken).0 == broken)
        }
    }

    mutating func mixedSources() {
        for i in 0..<(scale * 10) {
            let files = FakeFiles()
            let fake = FakeFinn()
            let m = Model(index: [], backend: fake, files: files)
            var callbacks = [([ToolItem]) -> Void]()
            m.tabReader = { _,done in callbacks.append(done) }
            let query = "result\(i)"
            m.beginFind(query)
            let first = callbacks[0]
            m.beginFind(query)
            let second = callbacks[1]
            let active = files.callbacks.last!
            first([ToolItem(title: query + " stale")])
            let file = Hit(
                name: query + ".txt", kind: .file,
                url: URL(fileURLWithPath: NSHomeDirectory() + "/" + query + ".txt", isDirectory: false))
            let row = ToolItem(title: query + " tab")
            if pick(2) == 0 {
                second([row, ToolItem(title: "unrelated")])
                active([file])
            } else {
                active([file])
                second([row, ToolItem(title: "unrelated")])
            }
            verify(
                "mixed search arrivals",
                Set(m.visibleItems.map(\.title)) == [file.name, row.title] && fake.questions.isEmpty)
            m.back()
            first([ToolItem(title: "late")])
            verify("closed search stays closed", m.tool == nil && m.tabSnapshot.isEmpty)
            let desk = Desk(m)
            if pick(2) == 1 { m.attach(Attachment(label:"Document",content:"sample \(i)")) }
            m.search("a task")
            m.ask()
            let choice = pick(2) == 0 ? "once" : "deny"
            m.search(choice)
            let switchTasks = pick(2) == 0
            if switchTasks { desk.newTask() }
            fake.pending = Control(
                kind: "approval", id: "p", generation: i, message: "Request", choices: ["once", "deny"])
            fake.events[0](.result("Input required", "s", 3))
            desk.select(m)
            m.enter()
            verify("late approval isolation", fake.replies.isEmpty && m.query.isEmpty && m.control != nil)
            m.search(choice)
            m.enter()
            verify("fresh explicit response", fake.replies == [choice] && m.running)
            m.stop()
        }
    }

    mutating func events() {
        for i in 0..<(scale * 20) {
            let result = "Café 👋🏼 \(pick(999999))\n\t — \"quoted\""
            let sid = "test-\(i)"
            let code = [0, 1, 3, 130][pick(4)]
            let message = "Input required \(i)"
            let event: [String: Any] = [
                "type": "result", "session_id": sid, "text": result, "exit_code": code, "error": message,
            ]
            let data = try! JSONSerialization.data(withJSONObject: event)
            verify("terminal event decoding", Event.parse(data) == .result(code == 3 ? message : result, sid, code))
            verify("broken JSON ignored", Event.parse(data.prefix(pick(data.count))) == nil)
            let app = Hit(name: "Photo Editor \(i)", kind: .app)
            let prefs = Preferences()
            let context = "app-\(pick(8))"
            let habits = Habits()
            habits.record(app, query: "pho", context: context, defaults: nil)
            let other = Hit(name: "Photos", kind: .app)
            let results = Search.ranked(
                "pho", in: [Search.Entry(app), Search.Entry(other)], picks: [:], preferences: prefs)
            habits.record(other, query: "pho", context: context, defaults: nil)
            verify("latest correction wins", habits.order(results, query: "pho", context: context).first == other)
        }
    }

    mutating func panel() {
        let backend = FakeFinn()
        let source = FakeFiles()
        let model = Model(
            index: ["Notes", "Notebooks", "Notices"].map { Hit(name: $0, kind: .app) }, backend: backend,
            files: source)
        let panel = LauncherPanel(model)
        func press(_ key: Int) {
            let event = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: panel.windowNumber,
                context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false,
                keyCode: UInt16(key))!
            panel.sendEvent(event)
        }
        for i in 0..<(scale * 2) {
            var prefs = Preferences()
            prefs.width = 520 + pick(441)
            prefs.textSize = 13 + pick(10)
            prefs.position = Preferences.positions[pick(3)]
            prefs.appearance = Preferences.themes[pick(3)]
            model.apply(prefs, warning: "")
            model.search("not")
            var expected = model.selection
            for _ in 0..<12 {
                let down = pick(2) == 0
                press(down ? kVK_DownArrow : kVK_UpArrow)
                expected = (expected + (down ? 1 : -1) + model.rows.count) % model.rows.count
                verify("keyboard navigation", model.selection == expected && model.selected == model.rows[expected])
            }
            panel.contentView?.layoutSubtreeIfNeeded()
            let surface = panel.contentView as! PanelSurface
            verify(
                "panel size and shadow",
                surface.glass.frame == surface.shade.shadowPath?.boundingBoxOfPath && !panel.isVisible
                    && surface.glass.frame.height == model.height, "\(surface.glass.frame) vs \(model.height)")
            model.search("Draft \(i)")
            press(kVK_Tab)
            verify("Tab dispatch", backend.questions.last == "Draft \(i)" && model.running)
            backend.events.last?(.result("Response", "s", 0))
            source.callbacks.removeAll()
        }
    }
}
