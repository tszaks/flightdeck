import AppKit

// Run only on request, in a logged-in macOS session. No hotkey or activation.
enum LiveProof {
    static func run() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        app.finishLaunching()
        let fake = FakeFinn()
        let model = Model(index:Search.applications(),backend:fake,files:FakeFiles())
        let panel = LauncherPanel(model)
        panel.level = NSWindow.Level(rawValue:Int(CGWindowLevelForKey(.desktopWindow))-1)
        panel.ignoresMouseEvents = true
        panel.animationBehavior = .none
        panel.orderBack(nil)
        defer { panel.orderOut(nil) }

        func capture(_ label: String) throws {
            RunLoop.main.run(until:Date().addingTimeInterval(0.45))
            let id = panel.windowNumber
            guard id > 0, panel.isVisible, !panel.isKeyWindow, !app.isActive,
                  app.window(withWindowNumber:id) === panel else { throw CocoaError(.userCancelled) }
            let process = Process()
            process.executableURL = URL(fileURLWithPath:"/usr/sbin/screencapture")
            process.arguments = ["-x","-a","-l\(id)","dist/proof/live-\(label).png"]
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown) }
            try inspect("dist/proof/live-\(label).png",scale:panel.backingScaleFactor)
            print("Window \(id) \(label) \(panel.frame.size)")
        }

        for theme in ["dark","light"] {
            var settings = Preferences()
            settings.appearance = theme
            model.apply(settings,warning:"")
            model.hide(at:Date(timeIntervalSince1970:0))
            model.reopen()
            try capture("empty-"+theme)
            model.search("exc")
            try capture("results-"+theme)
            model.search("How do I copy a screenshot?")
            model.ask()
            try capture("working-"+theme)
            fake.events.last?(.result("Hold Control while capturing the screenshot to copy it to the clipboard.\nhttps://support.apple.com/en-us/102646","proof",0))
            try capture("answer-"+theme)
            settings.width = 760
            settings.textSize = 20
            model.apply(settings,warning:"")
            model.search("exc")
            try capture("customized-"+theme)
            model.search("List our weekly totals")
            model.ask()
            fake.events.last?(.result(Tests.sampleCard,"sample",0))
            try capture("chart-"+theme)
            model.search("Give me the outline")
            model.ask()
            let reply = (1...16).map { "Section "+String($0)+" — Here is a longer answer to demonstrate scrolling inside the panel." }.joined(separator:"\n\n")
            fake.events.last?(.result(reply,"sample",0))
            try capture("fade-"+theme)
            model.openTool("tools")
            try capture("tools-"+theme)
            model.tool = Tool(key:"tray",title:"Tray captures",items:["empty","results","answer"].enumerated().map { i,label in
                let url = URL(fileURLWithPath:FileManager.default.currentDirectoryPath).appendingPathComponent("dist/proof/live-"+label+"-"+theme+".png")
                var info = stat()
                _ = lstat(url.path,&info)
                let asset = TrayAsset(url:url,inode:info.st_ino,size:info.st_size,seconds:info.st_mtimespec.tv_sec,nanos:info.st_mtimespec.tv_nsec)
                return ToolItem(title:"Example "+label+".png",detail:"Incoming · 3",url:url,asset:asset,batch:0)
            })
            model.markTray(0)
            model.markTray(1)
            try capture("tray-"+theme)
            model.beginFind("Atlas",tabs:[ToolItem(title:"Atlas · Launch notes",detail:"Safari",symbol:"rectangle.stack"),ToolItem(title:"Atlas · Design review",detail:"Chrome",symbol:"rectangle.stack")])
            try capture("discovery-"+theme)
            model.closeTool()
            model.search("Make a checklist for launch")
            model.ask()
            fake.events.last?(.result(Tests.checklist,"sample",0))
            model.checked = [0]
            try capture("checklist-"+theme)
        }
    }

    // Check diagonal samples in every corner for a soft falloff and a single
    // transition into glass. A detached frame would rise and fall again.
    static func inspect(_ path: String, scale: CGFloat) throws {
        let data = try Data(contentsOf:URL(fileURLWithPath:path))
        guard let pixels = NSBitmapImageRep(data:data), pixels.hasAlpha else { throw CocoaError(.fileReadCorruptFile) }
        for right in [false,true] {
            for bottom in [false,true] {
                var previous: CGFloat = 0
                var soft = false
                for i in 0..<Int(48*scale) {
                    let x = right ? pixels.pixelsWide-1-i : i
                    let y = bottom ? pixels.pixelsHigh-1-i : i
                    guard let alpha = pixels.colorAt(x:x,y:y)?.alphaComponent,
                          alpha >= previous-0.02, i > 0 || alpha < 0.02 else {
                        throw CocoaError(.fileReadCorruptFile)
                    }
                    if alpha > 0.03 && alpha < 0.3 { soft = true }
                    previous = alpha
                }
                guard soft, previous > 0.9 else { throw CocoaError(.fileReadCorruptFile) }
            }
        }
    }
}
