import SwiftUI

final class FakeFiles: Files {
    var callbacks = [([Hit])->Void]()
    var cancellations = 0
    func cancel() { cancellations += 1 }
    func find(_ query: String, receive: @escaping ([Hit]) -> Void) { callbacks.append(receive) }
}

final class FakeFinn: FinnBackend, ReactionBackend {
    var reactionRows = [String:[String:MessagePair]]()
    var rejectReaction = false
    private var nextRow = 1
    func update(_ request:ReactionRequest, completion:@escaping (MessagePair?)->Void) {
        guard !rejectReaction, !request.session.isEmpty, !request.answer.isEmpty else { completion(nil);return }
        let key = request.question + "\n" + request.answer
        var pair = reactionRows[request.session]?[key]
        if let row = request.row {
            guard let old = pair, row == old.incoming.id || row == old.outgoing.id,
                  request.emoji.map(Model.tapbacks.contains) ?? true else { completion(nil);return }
            var from = old.outgoing, to = old.incoming
            if row == from.id { from.user = request.emoji } else { to.user = request.emoji }
            pair = MessagePair(outgoing:from,incoming:to)
        } else if pair == nil {
            pair = MessagePair(outgoing:MessageReceipt(id:nextRow),incoming:MessageReceipt(id:nextRow+1))
            nextRow += 2
        }
        reactionRows[request.session,default:[:]][key] = pair
        completion(pair)
    }

    var sessions = [String?]()
    var events = [(Event)->Void]()
    var stops = 0
    var unavailable = false
    var questions = [String]()
    var homeSends = [String]()
    var sentAsMessage = false
    var sentPhotos = [TrayAsset]()
    var versionLookup: ((Int,Int,@escaping (MessageVersions?)->Void)->Void)?
    var foundScopes = [MessageMatches.Scope]()
    var onFind: ((String,@escaping (MessageMatches?) -> Void) -> Void)?
    var readReplies: ((Int, @escaping (ThreadHistory?) -> Void) -> Void)?
    var readHeld: ((Int) -> ThreadHistory?)?
    var deferredPage: ((Int, Int, @escaping (ThreadHistory?) -> Void) -> Void)?
    var readNewer: ((Int) -> ThreadHistory?)?
    var readPage: ((Int) -> ThreadHistory?)?
    var readHistory: ((String, @escaping (ThreadHistory?) -> Void) -> Void)?
    var pending: Control?
    var replies = [String]()
    func respond(session: String, control: Control?, reply: String?, receive: @escaping (Event) -> Void) throws -> () -> Void {
        guard let pending, session == "s" else { throw CocoaError(.fileNoSuchFile) }
        if let reply {
            guard control == pending, pending.kind != "approval" || pending.choices.contains(reply) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            replies.append(reply)
            self.pending = nil
            events.append(receive)
        } else { receive(.control(pending)) }
        return { self.stops += 1 }
    }
    func run(_ question: String, session: String?, receive: @escaping (Event) -> Void) throws -> () -> Void {
        if unavailable { throw CocoaError(.fileNoSuchFile) }
        questions.append(question)
        sessions.append(session)
        events.append(receive)
        return { self.stops += 1 }
    }
}

@main
struct Tests {
    static var failures = 0
    static func check(_ ok: @autoclosure () -> Bool, _ label: String) {
        if !ok() { print("FAIL",label); failures += 1 }
    }

    static func main() throws {
        if CommandLine.arguments.contains("--live-proof") { try LiveProof.run(); return }
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        if CommandLine.arguments.contains("--soak-only") {
            var run = Soak(seed:UInt64(ProcessInfo.processInfo.environment["SOAK_SEED"] ?? "") ?? 12345,scale:100)
            try run.run()
            if failures > 0 { exit(1) }
            return
        }
        try returnTests()
        if CommandLine.arguments.contains("--review") { exit(failures == 0 ? 0 : 1) }
        let apps = ["Microsoft Excel","Excalidraw","Bluetooth File Exchange","T-RexClub"].map { Hit(name:$0,kind:.app) }
        let files = FakeFiles(), finn = FakeFinn()
        let model = Model(index: apps,backend: finn,files: files)
        model.search("exc")
        check(model.rows.prefix(2).map(\.name) == ["Excalidraw","Microsoft Excel"], "word prefix")
        check(model.selection == 0 && model.rows.allSatisfy { $0.kind == .app },"local default")
        model.search("excel")
        files.callbacks[0]([Hit(name:"exc stale",kind:.file)])
        check(files.cancellations >= 2 && !model.rows.contains { $0.kind == .file }, "stale file query")
        files.callbacks[1]([Hit(name:"excel budget",kind:.file)])
        check(model.rows.contains { $0.kind == .file }, "fresh file query")
        model.search("xcl")
        check(model.finnFallback && model.selected == nil && finn.sessions.isEmpty,"weak default stays local")
        files.callbacks.last?([Hit(name:"xcl notes",kind:.file)])
        check(model.rows[model.selection].kind == .file, "strong file beats weak app")
        model.search("xcl")
        let ranked = Search.ranked("cat", in: ["Cats","Cat","Catalog"].map { Search.Entry(Hit(name:$0,kind:.app)) }, picks:["Cats":2])
        check(ranked.map(\.name) == ["Cat","Cats","Catalog"],"exact and learned ranking")
        for path in [".git","node_modules","DerivedData","Library/Caches",".npm"] {
            check(!Search.allowed(URL(fileURLWithPath:"/tmp/"+path+"/file")),"exclude "+path)
        }
        check(MathParser.solve("2 + 3 * (4 - 1)") == "11" && MathParser.solve("-.5 × 6 ÷ 2") == "-1.5","precedence")
        for bad in ["1/0","(2+3","2+2;exit","1 2+1","2+","42"] { check(MathParser.solve(bad) == nil,"reject "+bad) }
        func parse(_ line: String) -> Event? { Event.parse(Data(line.utf8)) }
        check(parse(#"{"type":"system","subtype":"init","session_id":"a"}"#) == .session("a"),"init")
        check(parse(#"{"type":"text","text":" café "}"#) == .delta(" café "),"whitespace")
        check(parse(#"{"type":"tool_use","name":"read","input":{"private":true}}"#) == .status("Using read…"),"tool")
        check(parse("noise") == nil,"malformed")
        let refusal = parse(#"{"type":"result","text":"","error":"Input required; detached without cancelling.","exit_code":3,"session_id":"b"}"#)
        check(refusal == .result("Input required; detached without cancelling.","b",3),"approval")
        let args = Hermes.arguments("$(echo hi)",session:"a")
        check(args == ["-p","finn","chat","-q","$(echo hi)","--oneshot","--format","stream-json","--source","launcher","--resume","a"],"literal arguments")
        check(Hermes.arguments("--yolo",session:nil).contains("--query=--yolo"),"flag isolation")
        model.ask()
        finn.events[0](.session("a"))
        model.hide()
        finn.events[0](.delta("partial"))
        finn.events[0](refusal!)
        model.reopen()
        check(model.answer == "Input required; detached without cancelling." && finn.stops == 0,"hidden refusal")
        model.search("again")
        model.ask()
        check(finn.sessions == [nil,"b"],"resume terminal ID")
        model.stop()
        finn.events[1](.result("late","wrong",0))
        check(!model.running && model.status == "Stopped" && finn.stops == 1 && model.session == "b","stop ignores late result")
        model.hide(at: Date(timeIntervalSince1970:0))
        model.reopen(at: Date(timeIntervalSince1970:181))
        check(model.session == nil && !model.showingAnswer,"expiry")
        model.search("slow")
        model.ask()
        model.hide(at: Date(timeIntervalSince1970: 0))
        finn.events.last?(.result("finished while hidden","c",0))
        model.reopen()
        check(model.answer == "finished while hidden", "long hidden turn survives reopening")
        finn.unavailable = true
        model.search("hello")
        model.ask()
        check(!model.running && model.status.contains("Hermes"),"launch failure")
        inlineTests()
        try settingsTests()
        try features()
        try discovery()
        everyday()
        playbackTests()
        spotTests()
        try fileSuggestions()
        interruptions()
        polish()
        try processTest()
        if failures > 0 { exit(1) }
        check(Brand.mark.isTemplate && Brand.mark.tiffRepresentation != nil,"menu bar template renders")
        let windowModel = Model(index: [], backend: FakeFinn(), files: FakeFiles())
        let window = LauncherPanel(windowModel)
        check(!window.hasShadow, "no rectangular window shadow")
        if failures > 0 { exit(1) }
        guard let surface = window.contentView as? PanelSurface else { exit(1) }
        for (width,height) in [(680,125),(680,433),(960,420),(520,162)] {
            let padding = PanelSurface.padding
            window.setContentSize(NSSize(width:CGFloat(width)+2*padding,height:CGFloat(height)+2*padding))
            surface.layoutSubtreeIfNeeded()
            let rect = surface.glass.frame
            let path = surface.shade.shadowPath
            check(rect.size == NSSize(width:width,height:height) && rect == path?.boundingBoxOfPath, "shadow tracks glass on resize")
            check(surface.shade.shadowRadius > 0 && surface.shade.shadowOpacity > 0 &&
                  path?.contains(CGPoint(x:rect.midX,y:rect.midY)) == true &&
                  path?.contains(CGPoint(x:rect.minX+2,y:rect.minY+2)) == false, "rounded soft shadow")
        }
        if failures > 0 { exit(1) }
        print("PASS ranking, filtering, cancellation, math, JSONL, arguments, session, refusal, Stop, process, inline replies, result rows, file actions, live settings, shortcuts, reset, window corners, tools, cards, background work, clipboard, Tray")
        try Proof.run()
        try shelfTests()
        try filePickerTests()
        try shelfProof()
        try readiness()
        stability()
        try motionTests()
        if failures > 0 { exit(1) }
        var soak = Soak(seed:UInt64(ProcessInfo.processInfo.environment["SOAK_SEED"] ?? "") ?? 12345,scale:100)
        try soak.run()
        if failures > 0 { exit(1) }
    }

    static func inlineTests() {
        let fake = FakeFinn(), files = FakeFiles()
        let model = Model(index:[],backend:fake,files:files)
        let path = FileManager.default.currentDirectoryPath+"/README.md"
        model.apply(Preferences(include:[FileManager.default.currentDirectoryPath]),warning:"")
        model.search("read")
        files.callbacks.last?([Hit(name:"README.md",kind:.file,url:URL(fileURLWithPath:path))])
        model.toggleActions()
        model.move(3)
        model.enter()
        check(model.preview?.path == path && fake.questions.isEmpty,"inline Quick Look")
        model.back()
        model.perform(.ask)
        model.search("Summarize this")
        check(fake.questions.isEmpty && model.target?.path == path,"file stays local until submit")
        model.enter()
        check(fake.questions == [path+"\nSummarize this"],"send path and question only")
        let message = "Read this file?\nKeep the original."
        fake.pending = Control(kind:"approval",id:"p",generation:2,message:message,choices:["once","deny"])
        fake.events.last?(.result("Input required","s",3))
        check(model.replying && model.answer == message && fake.replies.isEmpty,"exact prompt, no autoapproval")
        model.search("yes")
        model.enter()
        check(fake.replies.isEmpty && model.showingAnswer && model.answer == message,"no inferred approval")
        model.search("deny")
        model.enter()
        check(fake.replies == ["deny"] && fake.sessions.count == 1,"bound inline reply")
        fake.pending = Control(kind:"clarify",id:"q",generation:2,message:"Which section?",choices:[])
        fake.events.last?(.control(fake.pending!))
        model.search("First two")
        model.enter()
        check(fake.replies.last == "First two","free text choice")
        fake.events.last?(.result("Okay? [Guide](https://example.org/docs). `\(path)` https://example.org/docs javascript:alert(1)","s",0))
        check(model.control == nil && !model.replying,"plain text never creates approval")
        check(model.links.map(\.kind) == [.link,.file] && model.selected?.url?.absoluteString == "https://example.org/docs","deduplicated result rows")
        model.move(1)
        check(model.selected?.url?.path == path,"keyboard result selection")
        check(Results.rows("file://server/private data:text/plain,hello").isEmpty,"unsafe schemes")
    }

    static func processTest() throws {
        let url = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(".build/fake-hermes")
        let fixture = """
        #!/bin/sh
        printf '%s' '{"type":"te'
        printf '%s\\n' 'xt","text":"hi"}'
        printf '%s' '{"type":"result","session_id":"s","exit_code":3,"error":"Approval needed"}'
        exit 3
        """
        try fixture.write(to:url,atomically:true,encoding:.utf8)
        try FileManager.default.setAttributes([.posixPermissions:0o700],ofItemAtPath:url.path)
        let m = Model(index:[],backend:Hermes(executable:url),files:FakeFiles())
        m.search("test")
        m.ask()
        let end = Date().addingTimeInterval(3)
        while m.running && Date() < end { RunLoop.main.run(until:Date().addingTimeInterval(0.01)) }
        check(m.answer == "Approval needed" && m.session == "s" && !m.running,"JSONL pipe and nonzero exit")

        let sourceFixture = #"""
        #!/bin/sh
        if [ "${10}" = launcher ]; then
            echo "{\"type\":\"result\",\"session_id\":\"\",\"exit_code\":1,\"error\":\"Gateway does not support source 'launcher'\"}"
            exit 1
        fi
        [ "${10}" = cli ] || exit 2
        echo '{"type":"result","session_id":"c","text":"done","exit_code":0}'
        """#
        try sourceFixture.write(to:url,atomically:true,encoding:.utf8)
        try FileManager.default.setAttributes([.posixPermissions:0o700],ofItemAtPath:url.path)
        let routed = Model(index:[], backend:Hermes(executable:url), files:FakeFiles())
        for text in ["first", "next"] {
            routed.search(text)
            routed.ask()
            let limit = Date().addingTimeInterval(2)
            while routed.running && Date() < limit { RunLoop.main.run(until:Date().addingTimeInterval(0.01)) }
            check(routed.answer == "done" && routed.session == "c","source contract refusal and resume")
        }

        let sleeper = """
        #!/bin/sh
        printf '%s\\n' '{"type":"text","text":"ready"}'
        exec /bin/sleep 4
        """
        try sleeper.write(to:url,atomically:true,encoding:.utf8)
        try FileManager.default.setAttributes([.posixPermissions:0o700],ofItemAtPath:url.path)
        var ready = false, exited = false
        let stop = try Hermes(executable:url).run("test",session:nil) { event in
            if event == .delta("ready") { ready = true }
            if case .result = event { exited = true }
        }
        let deadline = Date().addingTimeInterval(2)
        while !ready && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        check(ready && !exited, "live stream before exit")
        stop()
        while !exited && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        check(exited, "Stop terminates the local child")
    }
}

extension FakeFinn: ThreadReader, HomeSender {
    func history(_ session: String, limit: Int, before: Int, thread: Int, newer: Int, hold: Int, completion: @escaping (ThreadHistory?) -> Void) {
        if hold != 0, let readHeld { completion(readHeld(hold)); return }
        if (before != 0 || newer != 0), let deferredPage { deferredPage(before,newer,completion); return }
        if newer != 0, let readNewer { completion(readNewer(newer)); return }
        if thread != 0 { if let readReplies { readReplies(thread,completion) } else { completion(nil) }; return }
        if before != 0 { completion(readPage?(before)); return }
        if let readHistory { readHistory(session,completion); return }
        guard !unavailable, let rows = reactionRows[session] else { completion(nil); return }
        let turns = rows.compactMap { key, pair -> ThreadHistory.Turn? in
            let parts = key.split(separator:"\n",maxSplits:1)
            guard parts.count == 2 else { return nil }
            return .init(question:String(parts[0]),answer:String(parts[1]),pair:pair)
        }.sorted { ($0.pair?.incoming.id ?? 0) < ($1.pair?.incoming.id ?? 0) }
        completion(ThreadHistory(session:session, source:"cli", turns:turns))
    }
    func sendHome(_ text: String, session: String, viaMessages: Bool, recipient: String?, native: Bool, images: [TrayAsset], receive: @escaping (Event) -> Void) throws -> () -> Void {
        guard !unavailable, session == "dm", pending == nil else { throw CocoaError(.fileReadUnknown) }
        guard images.allSatisfy(\.current) else { throw CocoaError(.fileReadUnknown) }
        sentPhotos = images
        sentAsMessage = viaMessages
        homeSends.append(text)
        events.append(receive)
        return { self.stops += 1 }
    }
}

extension FakeFinn: VersionReader {
    func readVersions(_ row:Int,chat:Int,receive:@escaping (MessageVersions?)->Void) {
        guard let versionLookup,!unavailable else { receive(nil);return }
        versionLookup(row,chat,receive)
    }
}

extension FakeFinn: ConversationSearch {
    func findMessages(_ query:String,scope:MessageMatches.Scope,session:String,chat:Int,before:Int,
                      completion:@escaping (MessageMatches?) -> Void) -> () -> Void {
        foundScopes.append(scope)
        if let onFind { onFind(query,completion) } else { completion(nil) }
        return {}
    }
}
