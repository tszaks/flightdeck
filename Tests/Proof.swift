import SwiftUI

enum Proof {
    static func progressOrder() throws {
        let fake = FakeFinn()
        let model = Model(index:[],backend:fake,files:FakeFiles())
        model.search("How many tickets today?")
        model.ask()
        fake.events[0](.delta("Checking today’s tickets now."))
        RunLoop.main.run(until: Date().addingTimeInterval(0.08))
        fake.events[0](.status("Using search…"))
        try render(model, "progress")
        for theme in ["light","dark"] {
            let data = try Data(contentsOf: URL(fileURLWithPath:"dist/proof/progress-\(theme).png"))
            let image = NSBitmapImageRep(data:data)!
            let scale = image.pixelsWide / model.preferences.width
            // The short typing bubble crosses only the first column. The
            // longer progress message spans both. Compare their lower edges.
            func bottom(_ x: Int) -> Int {
                let baseline = image.colorAt(x:x*scale,y:10*scale)!.usingColorSpace(.sRGB)!.greenComponent
                return (0..<image.pixelsHigh).last { y in
                    let pixel = image.colorAt(x:x*scale,y:y)!.usingColorSpace(.sRGB)!
                    return abs(pixel.greenComponent-baseline) > 0.04
                } ?? -1
            }
            let dots = bottom(85), message = bottom(185)
            let avatar = (26...44).map(bottom).max() ?? -1
            let lowerLeft = (54...66).map(bottom).max() ?? -1
            Tests.check(bottom(59) >= dots - 2*scale, "typing bubble has an incoming tail in " + theme)
            Tests.check(lowerLeft <= dots + scale, "no dots below typing bubble in " + theme)
            Tests.check(abs(avatar - dots) < 12*scale, "avatar follows typing dots in " + theme)
            Tests.check(message > 0 && dots > message + 20*scale, "typing dots below the latest progress message in " + theme)
        }
        let report = "Here’s the breakdown.\n\n  12 scheduled check-ins\n  3 follow-ups with people who asked for another time to talk later this week\n  1 change of plan\n\nThat makes 16."
        fake.events[0](.result(report, "s", 0))
        let expected = report.replacingOccurrences(of:"\n  ",with:"\n")
        Tests.check(String(model.currentExchange.richAnswer.characters) == expected, "prose aligns with its wrapped lines")
        Tests.check(model.answer == report, "original answer unchanged")
        try render(model, "breakdown")
        model.control = Control(kind:"approval",id:"p",generation:1,message:report,choices:["once","deny"])
        Tests.check(String(model.currentExchange.richAnswer.characters) == report, "approval whitespace is verbatim")
        model.control = nil
        model.answer = "  - First\n    - Nested\n  - Second"
        Tests.check(String(model.currentExchange.richAnswer.characters) == "- First\n  - Nested\n- Second", "preserve nested list depth")
        model.answer = "Example\n\n```swift\n  print(1)\n  print(2)\n```\n\n    indented code\n    remains unchanged"
        Tests.check(String(model.currentExchange.richAnswer.characters) == model.answer,"keep code indentation")
        Tests.check(!model.running && !model.showsProgressDots, "progress ends with the final answer")
    }

    static func run() throws {
        let apps = Search.applications()
        let fake = FakeFinn()
        let model = Model(index:apps+Search.settings,backend:fake,files:FakeFiles())
        let panel = LauncherPanel(model)
        panel.contentView?.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue:info)/4)
        let code = withUnsafeMutablePointer(to:&info) {
            $0.withMemoryRebound(to:integer_t.self,capacity:Int(count)) {
                task_info(mach_task_self_,task_flavor_t(MACH_TASK_BASIC_INFO),$0,&count)
            }
        }
        guard code == KERN_SUCCESS else { throw CocoaError(.fileReadUnknown) }
        var samples = [Double]()
        for _ in 0..<200 {
            for query in ["e","ex","exc"] {
                let start = DispatchTime.now().uptimeNanoseconds
                model.search(query)
                samples.append(Double(DispatchTime.now().uptimeNanoseconds-start)/1e6)
            }
        }
        samples.sort()
        var latencies = [Double]()
        let lookup = Model(index:apps+Search.settings,backend:fake,files:FakeFiles())
        let terms = ["sys set","act mon","vsc","excle","cal","prev","saf","music","calc","chr"]
        for _ in 0..<100 {
            for q in terms {
                let start = DispatchTime.now().uptimeNanoseconds
                lookup.search(q)
                latencies.append(Double(DispatchTime.now().uptimeNanoseconds-start)/1e6)
            }
        }
        latencies.sort()
        let report = """
        \(apps.count) apps, exc: \(model.rows.map(\.name))
        Input handler to synchronous model results (600 samples), ms median \(samples[300]), p95 \(samples[570])
        Mixed app searches (1,000 model-only samples), ms median \(latencies[500]), p95 \(latencies[950])
        Hidden panel test process idle RSS \(Double(info.resident_size)/1048576) MiB
        """
        print(report)
        try report.write(toFile:"dist/proof/measurements.txt",atomically:true,encoding:.utf8)
        model.search("")
        let preview = Model(index: apps+Search.settings, backend: fake, files: FakeFiles())
        let desk = Desk(preview)
        defer { withExtendedLifetime(desk) {} }
        try render(preview,"empty")
        let bridge = Model(index:[],backend:fake,files:FakeFiles())
        let messagesDesk = Desk(bridge)
        messagesDesk.local.messagesReader = { done in
            done(MessagesExchange(question:"Can we still fit in a run before dinner?",
                 answer:"Yes. Take the river path and turn back at the footbridge for a 30-minute loop.",
                 timestamp:Date().addingTimeInterval(-780).timeIntervalSince1970))
        }
        bridge.openTool("tasks")
        bridge.previewMessages()
        bridge.search("What if I only have twenty minutes?")
        try render(bridge,"messages-preview")

        preview.showFirstLaunchHints()
        try render(preview,"first-launch")
        let localOnly = Model(index: [],backend:Hermes(executable:nil),files:FakeFiles())
        localOnly.preferences.width = 520
        localOnly.preferences.textSize = 22
        localOnly.preferences.hotkey = "control+option+space"
        localOnly.showFirstLaunchHints()
        try render(localOnly,"first-local")
        let greeting = Model(index: [], backend: fake, files: FakeFiles())
        let greetingDesk = Desk(greeting)
        defer { withExtendedLifetime(greetingDesk) {} }
        greeting.search("hey how are you")
        greeting.ask()
        try render(greeting,"greeting")
        fake.events.last?(.result("Doing well. How’s your day going?", "hello", 0))
        try render(greeting,"greeting-reply")
        greeting.replying = true
        greeting.search("Pretty good. Want to plan a run?")
        greeting.ask()
        try render(greeting,"thread-working")
        fake.events.last?(.result("Absolutely. How much time do you have?", "hello", 0))
        greeting.replying = true
        greeting.search("Half an hour")
        greeting.ask()
        fake.events.last?(.result("Five minutes easy, twenty at a steady pace, then five to cool down.", "hello", 0))
        greeting.syncMessages(greeting.transcript[1],reactingTo:false,emoji:"❤️")
        try render(greeting,"thread")
        greeting.preferences.width = 520
        greeting.preferences.textSize = 22
        try render(greeting,"thread-compact")
        let short = Model(index:[],backend:fake,files:FakeFiles())
        short.search("What is the capital of Japan?")
        short.ask()
        fake.events.last?(.result("Tokyo.", "sample", 0))
        try render(short,"short-answer")
        preview.search("Summarize the changes")
        preview.attachFiles([URL(fileURLWithPath:FileManager.default.currentDirectoryPath).appendingPathComponent("README.md")])
        try render(preview,"attachment")
        preview.back()
        preview.search("What should I prepare for tomorrow?")
        try render(preview,"fallback")
        preview.search("exc")
        try render(preview,"results")
        preview.toggleActions()
        try render(preview,"actions")
        preview.back()
        preview.search("how do I install node.js")
        preview.enter()
        try render(preview,"guarded")

        preview.search("How do I capture part of the screen?")
        preview.ask()
        try render(preview,"working")
        fake.events.last?(.delta("Press Shift–Command–4, then drag over the area you want to capture."))
        RunLoop.main.run(until: Date().addingTimeInterval(0.07))
        try render(preview,"streaming")
        fake.events.last?(.result("Press Shift–Command–4, then drag over the area you want to capture. Release to save the screenshot to your desktop.\n\nHold Control as you release to copy it instead. [Apple’s screenshot guide](https://support.apple.com/en-us/102646) has the other shortcuts.", "sample",0))
        try render(preview,"answer")
        preview.replying = true
        preview.search("And just a window?")
        try render(preview,"follow-up")
        preview.replying = false
        preview.search("Organize my project notes")
        preview.ask()
        fake.pending = Control(kind:"approval",id:"sample",generation:1,
            message:"Move the three drafts into the Project Notes folder?",choices:["once","deny"])
        fake.events.last?(.result("Input required","s",3))
        try render(preview,"okay-needed")
        let custom = Model(index:apps,backend:fake,files:FakeFiles())
        var config = Preferences()
        config.width = 760
        config.textSize = 20
        config.accent = "#3466BF"
        custom.apply(config,warning:"")
        custom.search("exc")
        try render(custom,"customized")
        config.width = 520
        config.textSize = 22
        custom.apply(config,warning:"")
        custom.search("https://example.org/a/very/long/link?from=a-local-search")
        try render(custom,"link")
        custom.openTool("timer")
        custom.search("not in this list")
        try render(custom,"empty-filter")
        custom.closeTool()
        custom.openTool("weather")
        try render(custom,"weather-prompt")
        custom.closeTool()
        custom.search("timer")
        custom.enter()
        try render(custom,"timer")
        custom.closeTool()
        let discovery = Model(index:[],backend:fake,files:FakeFiles())
        discovery.beginFind("Atlas",tabs:[ToolItem(title:"Atlas · Launch notes",detail:"Safari",symbol:"rectangle.stack"),ToolItem(title:"Atlas · Design review",detail:"Chrome",symbol:"rectangle.stack")])
        try render(discovery,"discovery")
        discovery.closeTool()
        discovery.search("Make a checklist for launch")
        discovery.ask()
        fake.events.last?(.result(Tests.checklist,"sample",0))
        discovery.checked = [0]
        try render(discovery,"checklist")
        let compact = Model(index:(1...14).map{Hit(name:"Project \($0)",kind:.app)},backend:fake,files:FakeFiles())
        config.maxResults = 10
        config.position = "lower"
        compact.apply(config,warning:"")
        let compactPanel = LauncherPanel(compact)
        let small = NSRect(x:0,y:0,width:1024,height:640)
        compact.search("project")
        try render(compact,"compact-results",height:compactPanel.layoutFrame(in:small).height-2*PanelSurface.padding)
        compact.search("What changed?")
        compact.ask()
        fake.events.last?(.result(String(repeating:"Review the configuration and the deployment notes. ",count:10)+"\n"+(1...5).map{"https://example.org/review/\($0)"}.joined(separator:"\n"),"fixture",0))
        try render(compact,"compact-answer",height:compactPanel.layoutFrame(in:small).height-2*PanelSurface.padding)
    }

    static func render(_ model: Model, _ state: String, height:CGFloat? = nil) throws {
        for dark in [false,true] {
            let scheme = dark ? "dark" : "light"
            let root = LauncherView(model:model)
                .environment(\.colorScheme,dark ? .dark : .light)
                .frame(width:CGFloat(model.preferences.width),height:height ?? model.height)
                .background(Color(white:dark ? 0.17 : 0.96))
                .clipShape(RoundedRectangle(cornerRadius:26))
            let host = NSHostingView(rootView:root)
            host.frame = NSRect(x:0,y:0,width:CGFloat(model.preferences.width),height:height ?? model.height)
            let window = NSWindow(contentRect:host.frame,styleMask:.borderless,backing:.buffered,defer:false)
            window.appearance = NSAppearance(named:dark ? .darkAqua : .aqua)
            window.isOpaque = false
            window.backgroundColor = .clear
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until:Date().addingTimeInterval((state.hasPrefix("tray-") || state.hasPrefix("scroll-") || state.hasPrefix("voice-") || state == "photo-message") ? 0.25 : 0.04))
            let rep = host.bitmapImageRepForCachingDisplay(in:host.bounds)!
            host.cacheDisplay(in:host.bounds,to:rep)
            try rep.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:"dist/proof/\(state)-\(scheme).png"))
        }
    }
}
