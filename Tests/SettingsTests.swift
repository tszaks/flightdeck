import SwiftUI

extension Tests {
    static func settingsTests() throws {
        let root = URL(fileURLWithPath:FileManager.default.currentDirectoryPath).resolvingSymlinksInPath()
            .appendingPathComponent(".build/test-"+UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let path = root.appendingPathComponent("settings.json")
        let store = SettingsStore(url:path)
        let fake = FakeFinn(), files = FakeFiles()
        let app = Hit(name:"Notes",kind:.app,url:root.appendingPathComponent("Notes.app"))
        let model = Model(index:[app, Hit(name:"Notes",kind:.setting)],backend:fake,files:files)
        model.settingsStore = store
        store.changed = { [weak model] prefs, message in model?.apply(prefs,warning:message) }
        store.start()
        check(store.createdDefaults, "first run identified when defaults are created")
        let repeatLaunch = SettingsStore(url:path)
        repeatLaunch.start()
        check(!repeatLaunch.createdDefaults, "existing installations skip the introduction")
        check(store.value == Preferences() && FileManager.default.fileExists(atPath:path.path),"create defaults")
        func waitFor(_ label: String, _ condition: () -> Bool) {
            let deadline = Date().addingTimeInterval(2)
            while !condition() && Date() < deadline { RunLoop.main.run(until:Date().addingTimeInterval(0.03)) }
            check(condition(),label)
        }

        let command = try? Preferences.decode(Data(#"{"version":1,"hotkey":"command+space"}"#.utf8))
        check(command?.hotkey == "command+space" && Preferences().hotkey == "option+space","opt-in Command Space")
        model.search("notes")
        let json = ##"{"version":1,"width":800,"results":["settings","apps"],"accent":"#E0E0E0","appearance":"dark","position":"center","textSize":18,"hotkey":"control+option+space"}"##
        try Data(json.utf8).write(to:path,options:.atomic)
        waitFor("watch atomic replacement") { model.preferences.width == 800 }
        check(model.rows.first?.kind == .setting && files.callbacks.count == 1,"live category order and filter")
        let last = store.value
        try Data("{".utf8).write(to:path)
        waitFor("watch in-place invalid edit") { !model.warning.isEmpty }
        check(model.preferences == last && store.value == last,"last good settings")
        for invalid in [#"{"version":2}"#,#"{"version":1,"hotkey":"shift+space"}"#,
                        #"{"version":1,"results":["files","files"]}"#,#"{"version":1,"width":5000}"#,
                        #"{"version":1,"accent":"purple"}"#,#"{"version":1,"unknown":1}"#,
                        #"{"version":1,"shortcuts":{"bad":{"kind":"shell","value":"anything"}}}"#,
                        #"{"version":1,"shortcuts":{"bad":{"kind":"url","value":"file:///bin/sh"}}}"#,
                        #"{"version":1,"shortcuts":{"bad":{"kind":"file","value":"/tmp/test.command"}}}"#,
                        #"{"version":1,"shortcuts":{"bad":{"kind":"finn","value":"/approve abc once"}}}"#,
                        #"{"version":1,"shortcuts":{"bad":{"kind":"finn","value":"hello","yolo":"true"}}}"#] {
            check((try? Preferences.decode(Data(invalid.utf8))) == nil,"reject unsupported setting")
        }
        try Data(#"{"version":1,"results":["apps"]}"#.utf8).write(to:path)
        waitFor("recover after invalid edit") { model.warning.isEmpty && model.preferences.results == ["apps"] }
        check(model.rows == [app],"live hide category")
        var prefs = Preferences()
        let file = root.appendingPathComponent("Miles log.csv")
        try Data("private".utf8).write(to:file)
        prefs.include = [root.path]
        prefs.skip = [root.appendingPathComponent("archive").path]
        check(prefs.allows(file) && !prefs.allows(root.appendingPathComponent("archive/item")) &&
              prefs.allows(root.appendingPathComponent("archived/item")) && !prefs.allows(root.deletingLastPathComponent()),"folder boundaries")
        prefs.shortcuts = ["gym":Shortcut(kind:.file,value:file.path),
                           "docs":Shortcut(kind:.folder,value:root.path),
                           "note":Shortcut(kind:.app,value:"Notes"),
                           "web":Shortcut(kind:.url,value:"https://example.org"),
                           "plan":Shortcut(kind:.finn,value:"What's next?")]
        store.save(prefs)
        for (word,destination) in ["gym":file.path, "docs":root.path, "note":app.url!.path, "web":"https://example.org"] {
            model.search(word.uppercased())
            let url = model.selected?.shortcut?.destination(model.index)
            if url?.isFileURL == true {
                check(url?.resolvingSymlinksInPath().path == URL(fileURLWithPath:destination).resolvingSymlinksInPath().path,"shortcut "+word)
            } else { check(url?.absoluteString == destination, "shortcut "+word) }
        }
        try FileManager.default.setAttributes([.posixPermissions:0o700],ofItemAtPath:file.path)
        check(prefs.shortcuts["gym"]?.destination(model.index) == nil,"executable document blocked")
        model.search("plan")
        check(fake.questions.isEmpty && model.selected?.kind == .shortcut,"shortcut waits for Return")
        model.enter()
        check(fake.questions == ["What's next?"],"saved request via normal backend")
        fake.events.last?(.result("done","s",0))
        for request in ["make it bigger","when I type gym, open my miles log","change Flightdeck to dark mode"] {
            model.search(request)
            model.ask()
            check(fake.questions.last?.contains(path.path) == true && fake.questions.last?.contains("Launcher settings v1") == true,"settings context")
            fake.events.last?(.result("ok","s",0))
        }
        for request in ["open my miles log","make a bigger cake","tell me about Flightdeck","change the font in my document","change the font size in Word","set the theme for my site","when I type gym, open my log in Raycast"] {
            model.search(request)
            model.ask()
            check(fake.questions.last == request,"no unrelated settings context")
            fake.events.last?(.result("ok","s",0))
        }
        prefs.results = ["files","folders"]
        store.save(prefs)
        model.search("log")
        files.callbacks.last?([
            Hit(name:"Log",kind:.file,url:root.appendingPathComponent("Log",isDirectory:true)),
            Hit(name:"Log.csv",kind:.file,url:file),
            Hit(name:"Log.txt",kind:.file,url:root.appendingPathComponent("archive/Log.txt"))
        ])
        check(model.rows.compactMap(\.url) == [file,root.appendingPathComponent("Log",isDirectory:true)],"configured scopes and ordering")
        model.openTool("timer")
        model.search("remember this as my daily timer")
        model.enter()
        check(store.value.shortcuts["daily-timer"] == Shortcut(kind:.tool,value:"timer"),"save local tool")
        model.search("daily-timer")
        model.enter()
        check(model.tool?.key == "timer","native shortcut replay")
        model.back()
        var optedIn = store.value
        optedIn.clipboardHistory = true
        store.save(optedIn)
        let enabled = try Preferences.decode(Data(contentsOf:path))
        check(enabled.clipboardHistory && enabled.hotkey == optedIn.hotkey,"persist clipboard preference")
        var external = store.value
        external.width = 900
        try JSONEncoder().encode(external).write(to:path,options:.atomic)
        var userEdit = store.value
        userEdit.textSize = 21
        store.save(userEdit)
        check(store.value.width == 900 && store.value.textSize == 21,"do not lose simultaneous edits")
        let migrated = SettingsStore(url:root.appendingPathComponent("upgraded/settings.json"))
        migrated.start(legacy:path)
        check(!migrated.createdDefaults, "migration skips the introduction")
        check(migrated.value == store.value && migrated.value.width == 900,"preserve settings on rename")
        migrated.reset()
        migrated.start(legacy:path)
        check(migrated.value == Preferences() && store.value.width == 900,"do not overwrite new settings or change old settings")
        store.reset()
        let disk = try Preferences.decode(Data(contentsOf:path))
        check(disk == Preferences() && model.preferences == disk && store.warning.isEmpty,"reset disk and model")
    }
}
