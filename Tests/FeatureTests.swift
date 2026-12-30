import AppKit

extension Tests {
    static func features() throws {
        check(Command.find("permissions")?.key == "permissions","permissions search")
        check(Grant.automation(noErr) == .allowed && Grant.automation(-1744) == .request &&
              Grant.automation(-1743) == .settings && Grant.automation(-600) == .closed &&
              Grant.automation(-1) == .check,"automation consent states")
        check(Grant.paste(.alwaysAllow) == .allowed && Grant.paste(.default) == .request &&
              Grant.paste(.alwaysDeny) == .settings && Grant.paste(.ask) == .settings,"pasteboard access states")
        let fake = FakeFinn()
        let first = Model(
            index: [Hit(name: "Calculator", kind: .app), Hit(name: "Microsoft Excel", kind: .app)], backend: fake,
            files: FakeFiles())
        let desk = Desk(first)
        for q in ["calclator", "calcualtor", "calcullator", "calcilator", "excle"] {
            first.search(q)
            check(first.selected?.kind == .app, "fuzzy \(q)")
        }
        first.search("15 km to mi")
        check(first.selected?.kind == .math && first.selected?.name.contains("9.32") == true, "unit conversion")
        check(
            Command.convert("100 c to f")?.contains("212") == true && Command.convert("50 lb to km") == nil,
            "unit dimensions")
        check(
            Command.duration("timer 15m") == 900 && Command.duration("timer 2000000000000h") == nil, "bounded timer"
        )
        for key in [
            "tray", "downloads", "screenshots", "recent", "calendar", "wifi", "tabs", "windows", "music", "airpods",
            "weather London", "100 usd to eur", "timer 15m",
        ] {
            first.search(key)
            check(
                first.selected?.kind == .tool && first.tool == nil && fake.questions.isEmpty,
                "no action while typing " + key)
        }
        first.enter()
        check(desk.local.until != nil && first.tool?.key == "timer", "timer runs")
        first.hide()
        check(desk.local.until != nil, "timer survives hide")
        desk.local.countdown(nil)
        first.reopen()
        first.search("tools")
        first.enter()
        first.search("bluetooth")
        check(first.visibleItems.count == 1, "inline filter")
        first.back()
        first.savedDraft = "Explain"
        first.attach(Attachment(label: "Selection", content: "context only"))
        check(fake.questions.isEmpty, "attachment waits for submit")
        first.back()
        first.ask()
        check(fake.questions == ["Explain"], "removed attachment excluded")
        desk.newTask()
        let second = desk.active
        second.savedDraft = "Summarize"
        second.attach(Attachment(label: "Window", content: "Example"))
        second.enter()
        check(fake.questions.last?.hasSuffix("Example") == true && second.attachment == nil, "explicit context")
        check(first !== second && second.running && first.running, "parallel tasks")
        fake.events[0](.result("older answer", "s", 0))
        check(first.unread && second.running && second.answer.isEmpty, "background result isolation")
        fake.events[1](.result("second", "t", 0))
        desk.select(first)
        check(first.answer == "older answer" && second.answer == "second" && !first.unread, "restore result")
        first.search("chart the last three weeks")
        first.ask()
        check(
            fake.sessions.last == "s" && fake.questions.last?.contains("flightdeck") == true,
            "session and card request")
        fake.events.last?(.result(sampleCard, "s", 0))
        check(
            first.card?.sorted(1, ascending: true).first?.last == "3" && first.answer == "Weekly totals",
            "native numeric sort")
        let invalid = sampleCard.replacingOccurrences(of: "chart", with: "execute")
        check(Card.parse(invalid).1 == nil && Card.parse(invalid).0 == invalid, "unsupported card stays text")
        let hours = Forecast.Hourly(
            temperature_2m: [66, 67], precipitation_probability: [nil, 5], time: ["10:00", "11:00"])
        let card = try Forecast.card(hours)
        check(card.rows.last == ["11:00", "67", "5%"], "hourly card")
        let clips = LocalState()
        var counter = 2
        var reads = 0
        clips.history(
            true, count: { counter },
            read: {
                reads += 1
                return ("ordinary clip", [])
            })
        clips.monitor?.fire()
        check(reads == 0, "no retrospective clipboard access")
        counter += 1
        clips.monitor?.fire()
        check(reads == 1 && clips.clips == ["ordinary clip"], "future clipboard change")
        clips.record("excluded", types: ["org.nspasteboard.ConcealedType"])
        clips.record("123456", types: [])
        check(clips.clips.count == 1, "private clipboard exclusions")
        for i in 0...35 { clips.record("item \(i)", types: []) }
        clips.record("item 9", types: [])
        check(
            clips.clips.count == 30 && clips.clips.first == "item 9" && Set(clips.clips).count == 30,
            "bounded deduplicated clips")
        clips.history(false)
        check(clips.clips.isEmpty && clips.monitor == nil, "stop and erase")
        try trayTests()
    }

    static let sampleCard = """
        Weekly totals
        ```flightdeck
        {"kind":"chart","title":"Totals","columns":["Week","Count"],"rows":[["Week 1","12"],["Week 2","3"],["Week 3","18"]]}
        ```
        """

    static func trayTests() throws {
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(
            ".build/" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let png = bitmap.representation(using: .png, properties: [:])!
        let files = try ["one", "two"].map { name -> TrayAsset in
            let url = root.appendingPathComponent(name + ".png")
            try png.write(to: url)
            var info = stat()
            guard lstat(url.path, &info) == 0 else { throw CocoaError(.fileReadUnknown) }
            return TrayAsset(
                url: url, inode: info.st_ino, size: info.st_size, seconds: info.st_mtimespec.tv_sec,
                nanos: info.st_mtimespec.tv_nsec)
        }
        let data = try JSONEncoder().encode([TrayBatch(phone: true, files: files, receivedAt: Date())])
        let model = Model(index: [], backend: FakeFinn(), files: FakeFiles())
        model.tool = Tool(key: "tray", title: "Tray", items: try TrayBridge.items(data))
        model.markTray(0)
        model.markTray(1, range: true)
        check(
            model.trayFiles == files && model.visibleItems.first?.detail == "Incoming · 2", "tray batch selection")
        let items = try TrayBridge.prepare(model.trayFiles)
        check(
            items.count == 2 && items[0].data(forType: .png) == png
                && items[1].string(forType: .fileURL) == files[1].url.absoluteString, "originals and file URLs")
        try png.write(to: files[0].url, options: .atomic)
        check((try? TrayBridge.prepare(files)) == nil, "replaced image rejects entire copy")
        check((try? TrayBridge.items(data))?.count == 1, "ignore stale tray record")
    }
}
