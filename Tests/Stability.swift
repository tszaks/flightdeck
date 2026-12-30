import AppKit

extension Tests {
    static func stability() {
        let files = FakeFiles()
        let model = Model(index:(1...12).map { Hit(name:"Project \($0)",kind:.app) }, backend:FakeFinn(),files:files)
        let panel = LauncherPanel(model)
        for position in Preferences.positions {
            var prefs = Preferences()
            prefs.position = position
            prefs.maxResults = 10
            prefs.textSize = 22
            model.apply(prefs,warning:"")
            for screenHeight in [640,768,900,1080] {
                let area = NSRect(x:-1440,y:100,width:1440,height:screenHeight)
                model.search("")
                let top = panel.layoutFrame(in:area).maxY
                for q in ["p","pro","project 10","project","zzzz","","project 1"] {
                    model.search(q)
                    let frame = panel.layoutFrame(in:area)
                    check(frame.maxY == top,"fixed search field \(position) \(screenHeight) \(q)")
                    let visibleHeight = frame.height-2*PanelSurface.padding
                    if !model.rows.isEmpty {
                        check((visibleHeight-81).truncatingRemainder(dividingBy:model.rowHeight) == 0,"whole result rows")
                    }
                    check(frame.minY + PanelSurface.padding >= area.minY,"results stay above dock")
                }
            }
        }
        let fixture = URL(fileURLWithPath:FileManager.default.currentDirectoryPath).appendingPathComponent("README.md")
        model.local.suggestions.remember([Hit(name:"README.md",kind:.file,url:fixture)])
        var changes:[CGFloat] = []
        model.resize = { [weak model] in if let model { changes.append(model.height) } }
        model.search("readme")
        check(changes.count == 1,"single layout for synchronous matches, got \(changes)")
        files.callbacks.last?([Hit(name:"README.md",kind:.file,url:fixture)])
        check(changes.count == 1,"identical Spotlight update skips resize")
    }
}
