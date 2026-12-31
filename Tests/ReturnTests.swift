import AVFoundation
import SQLite3
import Carbon.HIToolbox
import SwiftUI

final class Keyboard {
    let model: Model
    let panel: LauncherPanel
    let files = FakeFiles()
    let finn = FakeFinn()
    init(_ apps: [Hit] = [], source: Files? = nil, backend: FinnBackend? = nil) {
        model = Model(index: apps, backend: backend ?? finn, files: source ?? files)
        model.openDestination = { _ in false }
        model.lockScreen = { false }
        panel = LauncherPanel(model)
        model.dismiss = { [weak model] in model?.hide() }
        panel.makeFirstResponder(panel.queryField)
    }
    func key(_ text: String, _ code: Int) {
        panel.queryField?.sync(model)
        keyWithoutSyncForChat(text, code)
    }
    func keyWithoutSyncForChat(_ text: String, _ code: Int) {
        panel.sendEvent(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: panel.windowNumber, context: nil, characters: text,
                charactersIgnoringModifiers: text, isARepeat: false, keyCode: UInt16(code))!)
    }
    func type(_ text: String) {
        for c in text { key(String(c), c == " " ? kVK_Space : kVK_ANSI_A) }
        Tests.check(model.query == text && !panel.isVisible, "offscreen field received input")
        files.callbacks.last?([])
    }
    func submit() { key("\r", kVK_Return) }
}

extension Tests {
    static func watchLatency() throws {
        let path = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(".build/\(UUID()).sqlite")
        defer { try? FileManager.default.removeItem(at:path) }
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open(path.path,&db) == SQLITE_OK else { throw CocoaError(.fileWriteUnknown) }
        let setup = """
            CREATE TABLE messages (id INTEGER PRIMARY KEY, session_id, active, role, display_kind, tool_calls);
            INSERT INTO messages VALUES(1,'dm',1,'user',NULL,NULL),(2,'other',1,'assistant',NULL,NULL),
            (3,'dm',0,'assistant',NULL,NULL),(4,'dm',1,'tool',NULL,NULL);
            """
        check(sqlite3_exec(db,setup,nil,nil,nil) == SQLITE_OK,"create observer fixture")
        var received: Int?
        let task = Task { @MainActor in
            received = await Hermes.nextReply(in:path,session:"dm",after:1)
        }
        defer { task.cancel() }
        RunLoop.main.run(until:Date().addingTimeInterval(0.06))
        check(received == nil,"ignore unrelated, hidden and tool rows")
        let start = Date()
        check(sqlite3_exec(db,"INSERT INTO messages VALUES(5,'dm',1,'assistant',NULL,NULL)",nil,nil,nil) == SQLITE_OK,
              "reader releases database between checks")
        while received == nil && Date().timeIntervalSince(start) < 1 {
            RunLoop.main.run(until:Date().addingTimeInterval(0.005))
        }
        let ms = Date().timeIntervalSince(start)*1000
        check(received == 5 && ms < 1000,"message watcher detects new reply within one second")
        print("Committed reply to observer: \(Int(ms)) ms")
    }

    static func versionChecks() throws {
        try ParityTests.run()
        let k = Keyboard()
        let desk = Desk(k.model)
        desk.local.messagesReader = { _ in }
        let edited = NativeMessage(id:7,outgoing:false,date:1,read:nil,delivery:nil,
                                   edited:true,reply:nil,badges:"",files:[])
        let unsent = NativeMessage(id:6,outgoing:true,date:1,read:nil,delivery:nil,
                                   edited:false,reply:nil,badges:"",files:[],retracted:true)
        k.finn.readHistory = { _,done in
            done(ThreadHistory(session:"dm",source:"photon",turns:[
                .init(question:"Message unsent", answer:"",pair:nil,native:unsent),
                .init(question:"",answer:"Let’s meet at seven.",pair:nil,native:edited)
            ],imessage:true,nativeChat:1))
        }
        var complete: ((MessageVersions?) -> Void)?
        k.finn.versionLookup = { row,chat,callback in
            guard row == 7, chat == 1 else { callback(nil); return }
            complete = callback
        }
        desk.messageFinn()
        let model = desk.active
        let answer = model.currentExchange
        let list = [MessageVersions.Version(body:"Let’s meet at six.",date:1),
                    MessageVersions.Version(body:answer.answer,date:2)]
        let edits = MessageVersions(id:7,chat:1,outgoing:false,versions:list)
        check(complete == nil && model.versions == nil,"revisions fetched only on explicit tap")
        model.toggleVersions(model.transcript[0])
        check(complete == nil && BubbleIdentity(model.transcript[0]) == nil,"unsent text has no actions or history")
        model.toggleVersions(answer)
        complete?(MessageVersions(id:7,chat:2,outgoing:false,versions:list))
        check(model.versions == nil,"reject edits from another chat")
        model.warning = ""
        model.toggleVersions(answer)
        complete?(edits)
        check(model.versions == edits && model.answer == list.last?.body,"display original without replacing current text")
        try Proof.render(model,"edited-message")
        model.back()
        check(model.versions == nil,"escape clears history")
        model.toggleVersions(answer)
        model.hide()
        complete?(edits)
        check(model.versions == nil && k.finn.questions.isEmpty && k.finn.homeSends.isEmpty,"late edits stay private")
    }

    static func nativeChecks(_ root: URL) throws {
        let file = root.appendingPathComponent("messages.sqlite")
        var db: OpaquePointer?
        guard sqlite3_open(file.path,&db) == SQLITE_OK else { throw CocoaError(.fileWriteUnknown) }
        defer { sqlite3_close(db) }
        // Both databases use WAL. A concurrent reader must not reject a fixture write.
        sqlite3_busy_timeout(db,500)
        func exec(_ sql:String, line:Int = #line) {
            let result = sqlite3_exec(db,sql,nil,nil,nil)
            check(result == SQLITE_OK,"native watcher fixture write at \(line), SQLite code \(result)")
        }
        exec("""
        PRAGMA journal_mode=WAL;
        CREATE TABLE message(date_read,is_delivered,error,date_edited,date_retracted,is_sent,is_system_message,item_type);
        CREATE TABLE chat_message_join(chat_id,message_id,message_date);
        INSERT INTO message VALUES(0,1,0,0,0,1,0,0),(0,1,0,0,0,1,0,0);
        INSERT INTO chat_message_join VALUES(1,1,10),(2,2,20);
        ALTER TABLE message ADD COLUMN date INTEGER DEFAULT 0;
        ALTER TABLE message ADD COLUMN schedule_state INTEGER DEFAULT 0;
        ALTER TABLE message ADD COLUMN associated_message_type INTEGER DEFAULT 0;
        CREATE TABLE sessions(id,source,profile_name,chat_type,hidden,archived,end_reason,turn_started_at,last_activity_at,ended_at);
        INSERT INTO sessions VALUES('dm','photon','finn','dm',0,0,NULL,NULL,unixepoch(),NULL);
        """)
        exec("ALTER TABLE message ADD COLUMN cache_has_attachments INTEGER DEFAULT 0")
        var raced = false
        let snapshot = Task { @MainActor in
            raced = await Hermes.nativeChange(in:file,chat:1,after:1,snapshot:[1,0,0,0,0,0,1,0,0,0,0,0])
        }
        RunLoop.main.run(until:Date().addingTimeInterval(0.3))
        snapshot.cancel()
        check(raced,"delivery committed between history and first watch tick is visible")
        var changed = false
        var activity = [Bool]()
        let watcher = Task { @MainActor in
            changed = await Hermes.nativeChange(in:file,chat:1,after:1,snapshot:[1,0,1,0,0,0,1,0,0,0,0,0])
        }
        let progress = Task { @MainActor in
            await Hermes.observingWork(in:file,session:"dm") { activity.append($0) }
        }
        defer { watcher.cancel(); progress.cancel() }
        RunLoop.main.run(until:Date().addingTimeInterval(0.10))
        exec("UPDATE message SET date_read=100 WHERE ROWID=2")
        RunLoop.main.run(until:Date().addingTimeInterval(0.22))
        check(!changed && activity == [false], "other conversations never trigger updates")
        exec("UPDATE message SET date_read=200 WHERE ROWID=1; UPDATE sessions SET turn_started_at=42")
        RunLoop.main.run(until:Date().addingTimeInterval(0.42))
        check(changed && activity.last == true, "read receipt without a new message and active work detected")
        exec("UPDATE sessions SET turn_started_at=NULL")
        RunLoop.main.run(until:Date().addingTimeInterval(0.4))
        check(activity == [false,true,false], "work indicator clears when Finn finishes")
        exec("UPDATE sessions SET turn_started_at=45,last_activity_at=unixepoch()-301")
        RunLoop.main.run(until:Date().addingTimeInterval(0.3))
        check(activity.last == false,"a stale work flag after a crash never leaves dots running")
        exec("UPDATE sessions SET last_activity_at=unixepoch()")
        RunLoop.main.run(until:Date().addingTimeInterval(0.3))
        check(activity.last == true,"a new heartbeat restores the active work fallback")
        exec("UPDATE sessions SET ended_at=unixepoch()")
        RunLoop.main.run(until:Date().addingTimeInterval(0.3))
        check(activity.last == false,"an ended session clears the activity indicator")
        exec("UPDATE sessions SET ended_at=NULL, turn_started_at=NULL")
        let marker = root.appendingPathComponent("runtime/flightdeck-typing.json")
        try FileManager.default.createDirectory(at:marker.deletingLastPathComponent(),withIntermediateDirectories:true)
        func signal(_ active:Bool,row:Int = 1,age:Double = 0) throws {
            let values:[String:Any] = ["row":row,"active":active,"at":Date().timeIntervalSince1970-age]
            try JSONSerialization.data(withJSONObject:values).write(to:marker,options:.atomic)
            try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:marker.path)
        }
        try signal(true,row:2)
        RunLoop.main.run(until:Date().addingTimeInterval(0.26))
        check(activity.last == false,"another Photon session cannot show typing")
        try signal(true)
        RunLoop.main.run(until:Date().addingTimeInterval(0.26))
        check(activity.last == true,"accepted typing start appears before a work flag")
        exec("UPDATE sessions SET turn_started_at=45")
        try signal(false)
        RunLoop.main.run(until:Date().addingTimeInterval(0.26))
        check(activity.last == false,"explicit stop overrides ongoing background work")
        try signal(true,age:12)
        RunLoop.main.run(until:Date().addingTimeInterval(0.26))
        check(activity.last == false,"missing stop cannot leave stale dots")
        try signal(true)
        exec("UPDATE sessions SET archived=1")
        RunLoop.main.run(until:Date().addingTimeInterval(0.26))
        check(activity.last == false,"archived conversation cannot show typing")
        try FileManager.default.setAttributes([.posixPermissions:0o644],ofItemAtPath:marker.path)
        check(Hermes.TypingSignal.read(marker,row:1,now:Date().timeIntervalSince1970) == nil,
              "shared or untrusted marker ignored")
        try FileManager.default.removeItem(at:marker)
        exec("UPDATE sessions SET turn_started_at=NULL,archived=0")
        var rescheduled = false
        let scheduled = Task { @MainActor in
            rescheduled = await Hermes.nativeChange(in:file,chat:1,after:1)
        }
        defer { scheduled.cancel() }
        RunLoop.main.run(until:Date().addingTimeInterval(0.15))
        exec("UPDATE message SET date=500, schedule_state=1 WHERE ROWID=1")
        RunLoop.main.run(until:Date().addingTimeInterval(0.4))
        check(rescheduled,"rescheduling refreshes the bubble without a new row")
        exec("ALTER TABLE message ADD COLUMN is_from_me INTEGER DEFAULT 0")
        var received: Int?
        let reader = Task { @MainActor in
            await Hermes.observeArrivals(in:file,chat:1,after:1) { received = $0 }
        }
        defer { reader.cancel() }
        exec("INSERT INTO message VALUES(0,1,0,0,0,1,0,0,0,0,2006,0,0); INSERT INTO chat_message_join VALUES(1,3,30)")
        RunLoop.main.run(until: Date().addingTimeInterval(0.25))
        check(received == nil,"history indicator ignores reactions and another chat")
        exec("INSERT INTO message VALUES(0,1,0,0,0,1,0,0,0,0,0,0,1); INSERT INTO chat_message_join VALUES(1,4,40)")
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        check(received == nil,"outgoing message is not a new incoming text")
        exec("UPDATE message SET is_from_me=0 WHERE rowid=4")
        RunLoop.main.run(until:Date().addingTimeInterval(0.35))
        check(received == 4,"a new message is detected without changing pages")
        // A scheduled bubble sorts ahead of an incoming text committed during panel loading.
        exec("UPDATE chat_message_join SET message_date=99999 WHERE message_id=1")
        var caughtUp = false
        let behindSchedule = Task { @MainActor in
            caughtUp = await Hermes.nativeChange(in:file,chat:1,after:3)
        }
        RunLoop.main.run(until:Date().addingTimeInterval(0.35))
        behindSchedule.cancel()
        check(caughtUp,"new text behind a future scheduled message refreshes on first observation")
        exec("""
            WITH RECURSIVE numbers(n) AS (VALUES(5) UNION ALL SELECT n+1 FROM numbers WHERE n<50)
            INSERT INTO message SELECT 0,1,0,0,0,1,0,0,n,0,0,0,0 FROM numbers;
            INSERT INTO chat_message_join SELECT 1,rowid,rowid+100 FROM message WHERE rowid>=5;
            """)
        RunLoop.main.run(until:Date().addingTimeInterval(0.35))
        check(received == 4,"new arrivals keep the first incoming anchor")
        exec("UPDATE message SET date_retracted=200 WHERE rowid=4")
        RunLoop.main.run(until:Date().addingTimeInterval(0.35))
        check(received == 5,"retraction moves the marker to the next incoming message")
        reader.cancel()
        exec("UPDATE message SET date_retracted=0 WHERE rowid=4")
        var olderEdited = false
        let pageWatcher = Task { @MainActor in
            olderEdited = await Hermes.nativeChange(in:file,chat:1,after:50)
        }
        RunLoop.main.run(until:Date().addingTimeInterval(0.25))
        exec("UPDATE message SET date_edited=900 WHERE rowid=4")
        RunLoop.main.run(until:Date().addingTimeInterval(0.4))
        pageWatcher.cancel()
        check(olderEdited,"edits to visible bubbles beyond the newest 32 arrive live")
        exec("""
            CREATE TABLE message_attachment_join(message_id,attachment_id);
            CREATE TABLE attachment(transfer_state,total_bytes,filename,mime_type,hide_attachment);
            INSERT INTO attachment VALUES(1,3,'a.jpg','image/jpeg',0);
            """)
        var mediaChanged = false
        let joining = Task { @MainActor in
            mediaChanged = await MediaWatch.changed(in:file,chat:1,watches:[.init(message:4,records:[],pending:[:])])
        }
        RunLoop.main.run(until:Date().addingTimeInterval(0.15))
        exec("INSERT INTO message_attachment_join VALUES(2,1)")
        RunLoop.main.run(until:Date().addingTimeInterval(0.4))
        check(!mediaChanged,"ignore attachment activity in another chat")
        exec("INSERT INTO message_attachment_join VALUES(4,1)")
        RunLoop.main.run(until:Date().addingTimeInterval(0.55))
        joining.cancel()
        check(mediaChanged,"attachment joined after the text arrives")
        let folder = root.appendingPathComponent("Attachments")
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        let photo = folder.appendingPathComponent("a.jpg")
        try Data().write(to:photo)
        let other = root.appendingPathComponent("other.jpg")
        try Data([1]).write(to:other)
        mediaChanged = false
        let download = Task { @MainActor in
            mediaChanged = await MediaWatch.changed(in:file,chat:1,watches:[
                .init(message:4,records:[1,1,3,5,10],pending:[photo.path:3,other.path:1])
            ])
        }
        RunLoop.main.run(until:Date().addingTimeInterval(0.42))
        check(!mediaChanged,"ignore empty placeholders and files outside the attachment root")
        try Data([1]).write(to:photo)
        RunLoop.main.run(until:Date().addingTimeInterval(0.42))
        check(!mediaChanged,"a partial photo must not replace its placeholder")
        try Data([1,2,3]).write(to:photo)
        RunLoop.main.run(until:Date().addingTimeInterval(0.55))
        download.cancel()
        check(mediaChanged,"photo available without another database commit")
        exec("""
            ALTER TABLE message ADD COLUMN guid TEXT;
            ALTER TABLE message ADD COLUMN thread_originator_guid TEXT;
            ALTER TABLE message ADD COLUMN associated_message_guid TEXT;
            UPDATE message SET guid='original' WHERE rowid=4;
            INSERT INTO message(item_type,is_system_message,associated_message_type,associated_message_guid)
                VALUES(0,0,2000,'p:0/original'),(0,0,2000,'p:0/other');
            INSERT INTO chat_message_join VALUES(2,51,501),(1,52,502);
            """)
        exec("UPDATE message SET is_from_me=1 WHERE rowid=51")
        func currentReaction(_ revision:Int64) -> Bool {
            MessagesAccessibility.reactionIsCurrent(in:file,chat:1,row:4,revision:revision)
        }
        check(currentReaction(0),"cross-chat reaction does not count as mine")
        let past = HistoryWatch(through:50,rows:[4,900,0,0,1,0,1,0])
        check(past.changed(db,chat:1) == false,"unrelated and cross-chat Tapbacks leave a thread alone")
        exec("UPDATE message SET associated_message_guid='p:0/original' WHERE rowid=52")
        check(past.changed(db,chat:1) == true,"new Tapback on an older message refreshes the thread")
        check(currentReaction(0),"Finn's reaction is not a change to my selection")
        exec("UPDATE message SET is_from_me=1 WHERE rowid=52")
        check(!currentReaction(0) && currentReaction(52),"reject stale picker after reaction from another device")
        exec("UPDATE message SET associated_message_type=3000 WHERE rowid=52")
        check(past.changed(db,chat:1) == true,"Tapback removal refreshes an older page")
        exec("UPDATE message SET associated_message_type=0,associated_message_guid=NULL,thread_originator_guid='original' WHERE rowid=52")
        check(past.changed(db,chat:1) == true,"new inline reply triggers reload")
        exec("UPDATE message SET thread_originator_guid=NULL WHERE rowid=52")
        check(past.changed(db,chat:1) == false,"ordinary texts do not replace an open thread")
        exec("UPDATE message SET date_edited=901 WHERE rowid=4")
        check(past.changed(db,chat:1) == true,"earlier edit without a new row")
        exec("UPDATE message SET date_edited=900,date_retracted=800 WHERE rowid=4")
        check(past.changed(db,chat:1) == true,"unsent text invalidates a visible quote")
        check(!currentReaction(0),"retracted original can never authorize a reaction")
        exec("DELETE FROM chat_message_join WHERE chat_id=1 AND message_id=4")
        check(past.changed(db,chat:1) == true,"removed row invalidates older page")
        check(Results.messageLinks("Read https://example.org and file:///secret").count == 1, "web-only native links")
        check(Results.messageLinks("Call 800-555-0199").count == 1,"phone number alone is actionable")
        check(Results.messageLinks("Write a+filters@example.org").count == 1,"email address is actionable")
        check(Results.messageLinks("Meet at 1 Apple Park Way, Cupertino, CA 95014").count == 1,
              "street address is actionable")
        let k = Keyboard()
        let desk = Desk(k.model)
        desk.local.messagesReader = { _ in }
        k.finn.readHistory = { _, done in done(ThreadHistory(session:"dm",source:"photon",turns:[],imessage:true)) }
        desk.messageFinn()
        let model = desk.active
        let pdf = root.appendingPathComponent("sample.pdf")
        try Data("%PDF-1.7".utf8).write(to:pdf)
        model.attachFiles([pdf])
        model.enter()
        check(k.finn.sentPhotos.first?.url == pdf && k.finn.homeSends == [""], "send selected PDF without its path in the body")
        k.finn.events.last?(.delivered)
        model.voice = VoiceDraft()
        model.editField("never send while recording")
        model.enter()
        check(k.finn.homeSends.count == 1, "no sends while recording")
        model.voice?.owner = model
        model.hide()
        check(model.voice == nil, "closing panel cancels voice recording")
    }

    static func returnTests() throws {
        try watchLatency()
        messageActions()
        try MainActor.assumeIsolated {
            for dark in [false,true] {
                let view = TapbackPicker(selected:dark ? "👍" : "👋",choose:{ _ in },more:{})
                    .padding(2).background(Color(white:dark ? 0.17 : 0.96),in:Capsule())
                    .environment(\.colorScheme,dark ? .dark : .light)
                let renderer = ImageRenderer(content:view)
                renderer.scale = 2
                guard let image = renderer.cgImage else { throw CocoaError(.fileWriteUnknown) }
                let url = URL(fileURLWithPath:"dist/proof/tapback-" + (dark ? "dark" : "light") + ".png")
                try NSBitmapImageRep(cgImage:image).representation(using:.png,properties:[:])!.write(to:url)
            }
        }
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(".build/" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try versionChecks()
        try nativeChecks(root)
        try visibilityChecks(root)
        try contactActions()
        linkAndReplyChecks()
        for i in 0..<3 {
            let t = 0.36 + Double(i) * 0.17
            check(TypingBubble.intensity(i, elapsed: t) > 0.99, "typing indicator sequential peak")
            check(TypingBubble.intensity(i, elapsed: 1.3) == 0, "typing indicator rests between pulses")
        }
        try Proof.progressOrder()
        bridgeChecks()
        try interruptionChecks(root)
        draftTransitions()
        try capturePrivacy(root)
        try photoMessages(root)
        try exportChecks(root)
        try audioChecks(root)
        try sentEditChecks()
        try nativeConversation()
        messageEditor()
        try messageFindChecks()
        try scrollHistoryChecks()
        try arrivalChecks()
        try rapidMessages()
        try deliveryRecovery(root)
        try partialEchoes(root)
        try attachmentDraft(root)
        sharedMessages()
        relaunchChat()
        try continuousChat()
        threadChecks()
        conversationLayout()
        visualChecks()
        try fieldReview(root)
        try dailyUse(root)
        privateInput(root)
        try localDestinations(root)
        approvals()
        try conversations(root)
        try catalog(root)
        everydayKeys()
        expiryAndClipboard()
    }

    private static func linkAndReplyChecks() {
        let k = Keyboard()
        let desk = Desk(k.model)
        k.type("help with screenshots")
        k.submit()
        k.type("what about a window")
        check(
            k.model.replying && k.model.inConversation && k.model.query == "what about a window",
            "typing during dots stays in conversation")
        k.submit()
        check(
            k.finn.questions.count == 1 && !k.model.notice.isEmpty,
            "unfinished follow-up stays visible until reply")
        let answer = "See [the guide](https://example.org/guide) or https://example.org/help for details."
        k.finn.events[0](.result(answer, "s", 0))
        let rich = k.model.currentExchange.richAnswer
        check(
            String(rich.characters) == "See the guide or https://example.org/help for details.",
            "preserve link placement inside a sentence")
        check(rich.runs.compactMap(\.link).count == 2, "both links clickable")
        let sibling = "https://example.org/a and https://example.org/ab."
        let sample = ConversationTurn(
            id: UUID(), question: "links", answer: sibling, displayText: sibling, card: nil,
            checked: [], links: Results.rows(sibling), height: 0)
        check(
            sample.richAnswer.runs.compactMap(\.link).map(\.absoluteString) == [
                "https://example.org/a", "https://example.org/ab",
            ], "link destinations never match by prefix")
        check(
            k.model.query == "what about a window" && k.model.notice.isEmpty,
            "keep follow-up when answer arrives")
        k.submit()
        check(
            desk.active === k.model && k.finn.sessions.last == "s",
            "send drafted follow-up in the same conversation")
        let preview = Keyboard()
        let tasks = Desk(preview.model)
        var count = 0
        tasks.local.messagesReader = { cb in
            count += 1
            cb(count == 1 ? nil : MessagesExchange(question: "hello", answer: "hi", timestamp: 10))
        }
        preview.model.openTool("tasks")
        preview.type("messages")
        preview.submit()
        preview.type("next")
        _ = preview.panel.performKeyEquivalent(
            with: NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: .command,
                timestamp: 0, windowNumber: preview.panel.windowNumber, context: nil, characters: "r",
                charactersIgnoringModifiers: "r", isARepeat: false, keyCode: UInt16(kVK_ANSI_R))!)
        check(count == 2 && preview.model.tool?.exchange?.answer == "hi", "retry the preview on Command R")
        preview.model.hide()
        preview.model.reopen()
        check(
            preview.model.tool?.exchange?.answer == "hi" && preview.model.query == "next",
            "keep draft bound to reviewed exchange across hide")
        preview.submit()
        check(preview.finn.questions.isEmpty, "no silent send after preview restoration")
    }

    private static func bridgeChecks() {
        let sample = MessagesExchange(
            question: "Where should I start?", answer: "Meet at the trailhead.", timestamp: 100)
        for mode in ["normal", "cancel", "late", "failure", "note", "missing"] {
            let k = Keyboard()
            let desk = Desk(k.model)
            var loaded = 0
            var resolve: ((MessagesExchange?) -> Void)?
            desk.local.messagesReader = { done in
                loaded += 1
                resolve = done
            }
            _ = k.panel.performKeyEquivalent(
                with: NSEvent.keyEvent(
                    with: .keyDown, location: .zero,
                    modifierFlags: .command, timestamp: 0, windowNumber: k.panel.windowNumber, context: nil,
                    characters: "b", charactersIgnoringModifiers: "b", isARepeat: false,
                    keyCode: UInt16(kVK_ANSI_B))!)
            check(loaded == 0, "Activity does not read message content")
            k.type("messages")
            k.submit()
            check(loaded == 1 && k.model.tool?.key == "messages", "request explicit preview")
            if mode == "late" { k.key("\u{1b}", kVK_Escape) }
            resolve?(mode == "missing" ? nil : sample)
            if mode == "late" {
                check(k.model.tool == nil && k.finn.questions.isEmpty, "late Messages preview discarded")
                continue
            }
            if mode == "missing" {
                check(
                    k.model.tool?.exchange == nil && k.model.tool?.message.isEmpty == false,
                    "missing chat explained")
                continue
            }
            check(
                k.model.tool?.exchange == sample && k.finn.questions.isEmpty,
                "show exact handoff before sending")
            if mode == "cancel" {
                k.key("\u{1b}", kVK_Escape)
                check(
                    k.model.tool == nil && k.model.transcript.isEmpty && k.finn.questions.isEmpty,
                    "cancel clears private preview")
                continue
            }
            k.type(mode == "note" ? "remember office means desk" : "how far is that")
            k.submit()
            check(k.finn.questions.isEmpty, "Return cannot submit preview")
            if mode == "normal" {
                k.key("\u{1b}", kVK_Escape)
                check(
                    k.model.query == "how far is that" && k.model.tool?.exchange == sample,
                    "confirm discard before losing a preview draft")
            }
            k.finn.unavailable = mode == "failure"
            k.key("\t", kVK_Tab)
            if mode == "note" {
                check(k.finn.questions.isEmpty, "never include local notes in a handoff")
                continue
            }
            if mode == "failure" {
                check(
                    k.model.tool?.exchange == sample && k.model.query == "how far is that",
                    "failed start keeps exact preview")
                k.finn.unavailable = false
                k.key("\t", kVK_Tab)
            }
            check(
                k.finn.questions == ["how far is that\n\n" + sample.context] && k.finn.sessions == [nil],
                "Messages context only in a new local turn")
            k.finn.events.last?(.result("Two miles", "s", 0))
            check(
                k.model.transcript.first?.answer == sample.answer && k.model.answer == "Two miles",
                "continuation in order")
            k.type("what else")
            k.submit()
            check(
                k.finn.questions.last == "what else" && k.finn.sessions.last == "s",
                "never repeat handoff context")
        }
    }

    private static func interruptionChecks(_ root: URL) throws {
        let file = root.appendingPathComponent("carry.txt")
        try Data("fixture".utf8).write(to: file)
        for mode in ["file", "excerpt", "hidden"] {
            let k = Keyboard()
            let desk = Desk(k.model)
            k.type("first task")
            k.submit()
            check(LauncherView(model: k.model).placeholder.isEmpty, "no search label while waiting")
            k.model.search("d")
            for c in "escribe this" { k.key(String(c), kVK_ANSI_A) }
            k.files.callbacks.last?([])
            if mode == "hidden" { k.key("\u{1b}", kVK_Escape) }
            k.finn.events[0](.result("first answer", "first", 0))
            switch mode {
            case "file": k.model.attachFiles([file])
            case "excerpt": k.model.attach(Attachment(label: "Snippet", content: "sample excerpt"))
            default:
                k.model.reopen()
                check(
                    k.model.query == "describe this" && k.model.intent.independent,
                    "keep independent draft after Escape")
                k.files.callbacks.last?([])
            }
            k.submit()
            check(
                k.finn.sessions.count == 2 && k.finn.sessions.last! == nil && desk.active !== k.model,
                "independent task owns request " + mode)
            if mode == "file" {
                check(k.finn.questions.last == file.path + "\ndescribe this", "file goes to new task only")
            }
            if mode == "excerpt" {
                check(
                    k.finn.questions.last?.hasSuffix("sample excerpt") == true,
                    "selection goes to new task only")
            }
            check(!k.model.hasAttachment && k.model.answer == "first answer", "original task stays intact")
        }
    }

    private static func draftTransitions() {
        func activity(_ k: Keyboard) {
            _ = k.panel.performKeyEquivalent(
                with: NSEvent.keyEvent(
                    with: .keyDown, location: .zero,
                    modifierFlags: .command, timestamp: 0, windowNumber: k.panel.windowNumber, context: nil,
                    characters: "b", charactersIgnoringModifiers: "b", isARepeat: false,
                    keyCode: UInt16(kVK_ANSI_B))!)
            k.key("\u{1b}", kVK_Escape)
        }
        let guarded = Keyboard()
        let owner = Desk(guarded.model)
        guarded.key("b", kVK_ANSI_B)
        guarded.key("u", kVK_ANSI_U)
        guarded.submit()
        activity(guarded)
        guarded.files.callbacks.last?([])
        guarded.submit()
        check(
            guarded.finn.questions.isEmpty && owner.active.requiresExplicitAsk,
            "Activity preserves blocked Return")
        for mode in ["activity", "escape", "switch", "failure", "inFlight"] {
            let k = Keyboard()
            let desk = Desk(k.model)
            k.model.preferences.terms = ["atlas": "omitted context", "garden": "visible context"]
            if mode == "inFlight" {
                k.type("first request")
                k.submit()
            }
            if mode == "inFlight" {
                k.model.search("atlas garden")
                k.files.callbacks.last?([])
            } else {
                k.type("atlas garden")
            }
            guard let note = k.model.definitions.first(where: { $0.term == "atlas" }) else {
                check(false, "note fixture")
                continue
            }
            k.model.omit(note)
            switch mode {
            case "activity": activity(k)
            case "escape":
                k.key("\u{1b}", kVK_Escape)
                k.model.reopen()
            case "switch":
                desk.newTask()
                desk.select(k.model)
            case "failure":
                k.finn.unavailable = true
                k.submit()
                k.finn.unavailable = false
            default: break
            }
            k.files.callbacks.last?([])
            k.submit()
            let request = k.finn.questions.last ?? ""
            check(
                !request.contains("omitted context") && request.contains("visible context"),
                "omission preserved " + mode)
        }
        for completeFirst in [true, false] {
            let k = Keyboard()
            let desk = Desk(k.model)
            k.type("original task")
            k.submit()
            k.model.search("new question")
            k.files.callbacks.last?([])
            if completeFirst { k.finn.events[0](.result("result", "first", 0)) }
            k.submit()
            check(
                k.finn.sessions.count == 2 && k.finn.sessions[1] == nil && desk.active !== k.model,
                "New search isolates draft regardless of timing")
        }
        let partial = Keyboard()
        partial.type("begin")
        partial.submit()
        partial.finn.events[0](.session("s"))
        partial.finn.events[0](.delta("partial"))
        partial.model.stop()
        partial.type("continue")
        partial.submit()
        check(partial.model.transcript.last?.answer == "partial", "continuing keeps interrupted answer")
        let approval = Keyboard()
        let tasks = Desk(approval.model)
        approval.type("do a task")
        approval.submit()
        approval.finn.pending = Control(
            kind: "approval", id: "p", generation: 1, message: "Proceed?", choices: ["once", "deny"])
        approval.finn.events[0](.result("pending", "s", 3))
        approval.type("once")
        activity(approval)
        approval.submit()
        check(
            tasks.active.control != nil && approval.finn.replies.isEmpty,
            "returning to approval never reuses typed consent")
    }

    private static func capturePrivacy(_ root: URL) throws {
        let folder = root.appendingPathComponent("captures")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("Screenshot 2024-10-12 at 10.30.00 AM.png")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "Assets/AppIcon.png"), to: file)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)], ofItemAtPath: file.path)
        let shot = try asset(file)
        let history = try JSONEncoder().encode([
            TrayBatch(phone: false, files: [shot], receivedAt: .distantPast)
        ])
        for missing in [Data("[]".utf8), Data("invalid".utf8)] {
            let k = Keyboard()
            k.model.local.trayReader = { history }
            k.model.attachCaptures([shot])
            k.type("read this")
            k.model.local.trayReader = { missing }
            k.submit()
            check(
                k.finn.questions.isEmpty && k.model.hasAttachment && !k.model.notice.isEmpty,
                "dismissed or unverifiable Tray capture cannot be sent")
        }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let png = try Data(contentsOf: file)
        board.setData(png, forType: .png)
        board.setData(Data(), forType: .init("org.nspasteboard.ConcealedType"))
        let pasted = Keyboard()
        check(
            !pasted.model.pasteAttachment(board) && !pasted.model.hasAttachment,
            "concealed image never staged")
        check(
            pasted.model.handlePaste(board) && pasted.model.query.isEmpty && !pasted.model.hasAttachment,
            "keyboard paste consumes private content without filling the query")
        pasted.model.removeContext()
        board.clearContents()
        board.setData(png, forType: .png)
        check(pasted.model.pasteAttachment(board), "normal image can be staged")
        guard let temp = pasted.model.attachment?.temporary else {
            check(false, "temporary image created")
            return
        }
        defer { try? FileManager.default.removeItem(at: temp) }
        try Data("different".utf8).write(to: temp, options: .atomic)
        pasted.type("describe")
        pasted.submit()
        check(
            pasted.finn.questions.isEmpty && !pasted.model.notice.isEmpty,
            "replaced temporary image cannot reach Finn")
        pasted.model.removeContext()
        check(FileManager.default.fileExists(atPath: temp.path), "cleanup never deletes a replacement file")
        for type in [
            "com.agilebits.onepassword", "org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType",
        ] {
            check(!LocalState.eligible("example", types: [type]), "ignore private clipboard provider")
        }
        let disk = Keyboard()
        disk.model.local.screenshotFolder = { folder }
        disk.model.local.trayReader = { Data("[]".utf8) }
        disk.model.selectionProbe = { _ in false }
        let other = folder.appendingPathComponent("unrelated.png")
        try png.write(to: other)
        let alias = folder.appendingPathComponent("Screenshot 2020-01-01 at noon.png")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: other)
        let excluded = folder.appendingPathComponent("Screenshot 2020-02-01 at noon.png")
        try png.write(to: excluded)
        let prefs = Preferences(include: [folder.path], skip: [excluded.path])
        disk.model.apply(prefs, warning: "")
        for i in 0..<205 {
            let extra = folder.appendingPathComponent("Screenshot 2025-02-01 at noon-\(i).png")
            try FileManager.default.linkItem(at: other, to: extra)
        }
        let local = try TrayBridge.screenshots(in: folder, preferences: prefs)
        check(
            local.count == 206 && local.last == shot,
            "old captures beyond the 200-item limit, no unrelated, skipped or linked aliases")
        check(
            (try? TrayBridge.screenshots(in: folder, preferences: Preferences(include: []))) == nil,
            "no scan outside included folders")
        disk.model.toggleShelf()
        disk.model.selectSource(.disk)
        let limit = Date().addingTimeInterval(3)
        while disk.model.shelf?.captures.isEmpty == true && Date() < limit {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        check(disk.model.shelf?.visible.count == 206, "disk is an explicit separate source")
        disk.model.chooseCapture(205)
        disk.type("read this")
        disk.submit()
        check(
            disk.finn.questions.count == 1 && disk.finn.questions.first?.contains(file.path) == true,
            "explicit disk choice can be sent")
        disk.finn.events.last?(.result("Done", "s", 0))
        disk.model.toggleShelf()
        check(
            disk.model.shelf?.source == .all && disk.model.shelf?.captures.isEmpty == true,
            "disk history is not added to Tray")

    }

    private static func photoMessages(_ root: URL) throws {
        let k = Keyboard()
        let desk = Desk(k.model)
        desk.display = { k.panel.bind($0) }
        desk.local.messagesReader = { _ in }
        let path = root.appendingPathComponent("Sample.png")
        let fixture = URL(fileURLWithPath:FileManager.default.currentDirectoryPath).appendingPathComponent("Assets/AppIcon.png")
        try FileManager.default.copyItem(at:fixture,to:path)
        let pair = MessagePair(outgoing:.init(id:1),incoming:.init(id:2))
        k.finn.readHistory = { _, done in
            done(ThreadHistory(session:"dm",source:"photon",turns:[
                .init(question:"How does this look?",answer:"I can see it.",pair:pair,images:[path.path])
            ],imessage:true))
        }
        desk.messageFinn()
        let thread = desk.active
        check(thread.currentExchange.images.first == path,"restore verified photo")
        try Proof.render(thread,"photo-message")
        for theme in ["light", "dark"] {
            let file = URL(fileURLWithPath:"dist/proof/photo-message-" + theme + ".png")
            let image = try NSBitmapImageRep(data: Data(contentsOf:file))!
            let scale = image.pixelsWide / thread.preferences.width
            var blue = 0
            for x in stride(from: 45, through: 170, by: 5) {
                for y in stride(from: 40, through: 160, by: 5) {
                    let pixel = image.colorAt(x:image.pixelsWide-x*scale,y:y*scale)!.usingColorSpace(.sRGB)!
                    if pixel.blueComponent > pixel.redComponent + 0.15 { blue += 1 }
                }
            }
            check(blue > 250, "photo renders in " + theme)
        }
        let wide = root.appendingPathComponent("Wide.png")
        let bitmap = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:640,pixelsHigh:340,bitsPerSample:8,
            samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep:bitmap)
        NSColor.systemTeal.setFill()
        NSRect(x:0,y:0,width:640,height:340).fill()
        NSGraphicsContext.restoreGraphicsState()
        try bitmap.representation(using:.png,properties:[:])!.write(to:wide)
        let media = Keyboard()
        let mediaDesk = Desk(media.model)
        mediaDesk.local.messagesReader = { _ in }
        let native = NativeMessage(parts:[.init(file:0,badges:"👍"),.init(photo:0,badges:"❤️")],
            id:11,outgoing:false,date:100,read:nil,delivery:nil,edited:false,reply:nil,badges:"",
            files:[.init(name:"Sample.pdf",mime:"application/pdf",path:nil)])
        media.finn.readHistory = { _,done in
            done(ThreadHistory(session:"dm",source:"photon",turns:[
                .init(question:"",answer:"",pair:nil,images:[wide.path],native:native)
            ],imessage:true,nativeChat:1,recipient:"+10000000001"))
        }
        mediaDesk.messageFinn()
        let exchange = mediaDesk.active.currentExchange
        check(exchange.mediaParts.first?.file == 0 && exchange.mediaParts.last?.photo == 0,
              "mixed attachment order survives history loading")
        check(exchange.mediaHeight == 266 && exchange.mediaParts.last?.badges == "❤️",
              "reserve room for Tapbacks on uncaptioned media")
        try Proof.render(mediaDesk.active,"media-reactions")
        for theme in ["light","dark"] {
            let proof = URL(fileURLWithPath:"dist/proof/media-reactions-"+theme+".png")
            let image = NSBitmapImageRep(data:try Data(contentsOf:proof))!
            let scale = image.pixelsWide / mediaDesk.active.preferences.width
            var red = 0
            for x in stride(from:350*scale,to:390*scale,by:2) {
                for y in stride(from:0,to:image.pixelsHigh,by:2) {
                    let pixel = image.colorAt(x:x,y:y)!.usingColorSpace(.sRGB)!
                    if pixel.redComponent > 0.75 && pixel.greenComponent < 0.4 { red += 1 }
                }
            }
            check(red > 8,"uncaptioned photo heart visible at the upper right in "+theme)
        }
        thread.attachFiles([path])
        check(thread.inConversation && thread.showsSendHint,"image alone enables Send and stays in chat")
        thread.enter()
        check(k.finn.sentPhotos.first?.url == path && k.finn.homeSends == [""] && k.finn.questions.isEmpty,
              "send image alone through Messages")
        k.finn.events.last?(.result("Received","dm",0))
        thread.attachFiles([path])
        thread.editField("caption")
        thread.enter()
        check(k.finn.homeSends.last == "caption" && k.finn.sentPhotos.count == 1, "caption excludes file path")
        k.finn.events.last?(.result("Received","dm",0))
        thread.attachFiles([path])
        try Data([0]).write(to:path,options:.atomic)
        thread.enter()
        check(k.finn.homeSends.count == 2 && !thread.notice.isEmpty, "replaced photo not sent")
    }

    private static func sentEditChecks() throws {
        let k = Keyboard()
        let desk = Desk(k.model)
        desk.local.messagesReader = { _ in }
        let date = Date().timeIntervalSince1970 - 10
        var body = "Meet at the cafe at six."
        let original = body
        k.finn.readHistory = { _, done in
            let row = NativeMessage(id:9,outgoing:true,date:date,read:nil,delivery:"Delivered",edited:body != original,
                                    reply:nil,badges:"",files:[])
            done(ThreadHistory(session:"dm",source:"photon",turns:[
                .init(question:body,answer:"",pair:nil,userRow:9,native:row)
            ],imessage:true,nativeChat:1,recipient:"+10000000001"))
        }
        desk.messageFinn()
        let m = desk.active
        m.messagesApplication = { .current }
        m.editField("separate draft")
        let source = m.currentExchange
        m.beginEdit(source)
        check(m.editText == original && !m.canSubmitEdit,"edit starts with original, no empty or unchanged send")
        m.editText = "Meet at the cafe at seven."
        check(m.canSubmitEdit,"changed edit eligible")
        try Proof.render(m,"edit-composer")
        m.enter()
        m.ask()
        check(k.finn.homeSends.isEmpty && k.finn.questions.isEmpty,"editing cannot send a new message")
        m.back()
        check(m.edit == nil && m.query=="separate draft","cancel leaves the ordinary draft untouched")
        m.beginEdit(source)
        m.editText = "different"
        body = "Updated elsewhere"
        m.restoreThread("dm")
        m.performMessageAction = { _ in .unknown }
        m.submitEdit()
        check(!m.performingNativeAction && m.notice.contains("changed"),"remote change refuses the stale edit")
        m.cancelEdit()
        m.beginEdit(m.currentExchange)
        m.editText = "Now at seven."
        m.performMessageAction = { request in
            request.action == .edit && request.item.id == 9 && request.draft == "Now at seven." ? .invoked : .unknown
        }
        m.submitEdit()
        RunLoop.main.run(until:Date().addingTimeInterval(0.1))
        check(m.edit?.checking == true && !m.canSubmitEdit,"an action receipt does not confirm a saved edit")
        m.editUnconfirmed()
        m.submitEdit()
        check(!m.canSubmitEdit && !m.performingNativeAction && m.edit?.uncertain == true,"uncertain edit never replays")
        body = "Now at seven."
        m.restoreThread("dm")
        check(m.edit == nil && m.query=="separate draft" && m.question == body && k.finn.homeSends.isEmpty,
              "the exact updated row confirms a late edit without posting a duplicate")
    }

    private static func nativeConversation() throws {
        let k = Keyboard()
        let desk = Desk(k.model)
        desk.local.messagesReader = { _ in }
        func item(_ n: Int, _ text: String, outgoing:Bool, reply:String? = nil) -> ThreadHistory.Turn {
            let data = NativeMessage(id:n,outgoing:outgoing,date:Double(n),read:outgoing ? 1800000000 : nil,
                delivery:outgoing ? "Read" : nil,edited:false,reply:reply,badges:n==1 ? "👋" : "",files:[],replyRow:reply == nil ? nil : 1,replies:n==1 ? 2 : nil)
            return .init(question:outgoing ? text : "",answer:outgoing ? "" : text,pair:nil,
                         userRow:outgoing ? n : nil,native:data)
        }
        k.finn.readHistory = { _,done in
            done(ThreadHistory(session:"dm",source:"photon",turns:[
                item(1,"Ready?",outgoing:true),item(2,"Yep",outgoing:false,reply:"Ready?"),
                item(3,"Meet you at the cafe.",outgoing:false),item(4,"See you there!",outgoing:true)
            ],imessage:true,lastRow:4,nativeChat:1,recipient:"+10000000001",more:true,cursor:1))
        }
        desk.messageFinn()
        let m = desk.active
        check(m.transcript.map(\.grouped) == [false,true,false], "group only adjacent bubbles by sender")
        check(m.latestNative?.delivery == "Read" && m.transcript.first?.native?.badges == "👋","native receipt and reaction")
        let id = m.answerID
        m.editField("Sounds good.\nI’ll be there in five.")
        m.restoreThread("dm")
        check(m.answerID == id && m.query.contains("\n"),"refresh keeps bubble identity and multiline draft")
        try Proof.render(m,"native-conversation",height:440)
        var replyCallback: ((ThreadHistory?) -> Void)?
        k.finn.readReplies = { _, callback in replyCallback = callback }
        let source = m.transcript[0]
        let messages = ThreadHistory(session:"dm",source:"photon",
            turns:[item(1,"Ready?",outgoing:true),item(2,"Yep",outgoing:false),
                   item(6,"On my way.",outgoing:true)],imessage:true,nativeChat:1,
                   recipient:"+10000000001",thread:1)
        m.answerOffset = 32
        m.finnWorking = true
        check(m.waitingBelowMessages,"active work appears beneath the live transcript")
        m.showReplies(source)
        replyCallback?(messages)
        check(!m.waitingBelowMessages && m.activitySession == nil,"live activity stays out of reply history")
        check(m.replies?.items.count == 3 && m.watchedSession == nil,"open exact thread")
        check(m.height < 340 && m.watchingPast == 1,"short thread fits contents and watches incoming messages")
        m.replyDraft = "This is just for this thread"
        let firstReplyIDs = m.replies?.items.map(\.id)
        m.showReplies(source)
        replyCallback?(messages)
        check(firstReplyIDs == m.replies?.items.map(\.id),"reply refresh keeps off-page message identity")
        check(m.replyDraft == "This is just for this thread" && m.answerOffset == 32,
              "reply refresh preserves independent draft and conversation position")
        try Proof.render(m,"inline-replies")
        m.messagesApplication = { .current }
        m.performMessageAction = { request in
            guard request.action == .reply && request.draft == "This is just for this thread" &&
                  request.item.id == 1 && request.target == 0 else { return .unknown }
            return .occupied
        }
        m.continueReply()
        RunLoop.main.run(until:Date().addingTimeInterval(0.1))
        check(m.notice.contains("existing draft") && m.replyDraft == "This is just for this thread" &&
              m.query.contains("five") && k.finn.homeSends.isEmpty,"occupied reply target preserves both drafts")
        m.warning = ""
        m.enter()
        m.ask()
        check(k.finn.homeSends.isEmpty && m.query.contains("five"), "reading replies never sends a draft")
        m.back()
        check(m.replies == nil && m.answerOffset == 32 && m.query.contains("five"),"Escape returns to draft and scroll position")
        m.showReplies(source)
        replyCallback?(messages)
        check(m.replyDraft == "This is just for this thread", "Escape preserves thread-specific draft")
        m.showReplies(source)
        replyCallback?(nil)
        check(m.replies == nil,"failed refresh cannot leave stale replies visible")
        m.showReplies(source)
        replyCallback?(messages)
        check(m.replyDraft == "This is just for this thread","failed refresh preserves the reply draft")
        m.acceptReplyDraft("wrong draft",for:1)
        check(!m.replyDraft.isEmpty,"late acknowledgment must not clear a different draft")
        m.performMessageAction = { _ in .unknown }
        m.continueReply()
        RunLoop.main.run(until:Date().addingTimeInterval(0.1))
        m.continueReply()
        check(!m.performingNativeAction && !m.replyDraft.isEmpty,"uncertain reply transfer blocks duplicate Return")
        RunLoop.main.run(until:Date().addingTimeInterval(0.1))
        m.replyDraft = "A different reply"
        m.performMessageAction = { _ in .invoked }
        m.continueReply()
        RunLoop.main.run(until:Date().addingTimeInterval(0.1))
        check(m.replyDraft.isEmpty && m.query.contains("five") && k.finn.homeSends.isEmpty,
              "successful handoff clears only the staged reply")
        m.replyDraft = "Confirmed reply"
        m.performMessageAction = { request in
            guard request.submitReply, request.action == .reply, request.target == 0 else { return .occupied }
            return .replyPressed
        }
        m.continueReply(submit:true)
        RunLoop.main.run(until:Date().addingTimeInterval(0.1))
        check(m.pendingReplyAttempt != nil && m.replyDraft == "Confirmed reply","press alone cannot clear the reply")
        m.continueReply(submit:true)
        check(!m.performingNativeAction,"never press twice while waiting for confirmation")
        func echo(_ n:Int, outgoing:Bool, linked:Bool, body:String = "Confirmed reply") {
            m.showReplies(source)
            replyCallback?(ThreadHistory(session:"dm",source:"photon",turns:[
                item(1,"Ready?",outgoing:true),item(n,body,outgoing:outgoing,reply:linked ? "Ready?" : nil)
            ],imessage:true,nativeChat:1,recipient:"+10000000001",thread:1))
        }
        if let attempt = m.pendingReplyAttempt {
            var wrong = ConversationTurn(id:UUID(),question:attempt.text,answer:"",displayText:"",
                                         card:nil,checked:[],links:[],height:0)
            wrong.native = NativeMessage(id:12,outgoing:true,date:12,read:nil,delivery:"Sent",edited:false,
                                         reply:"Other",badges:"",files:[],replyRow:22)
            check(!attempt.confirmed(in:[wrong]),"same text to another root cannot acknowledge a reply")
        }
        echo(5,outgoing:true,linked:true)
        echo(7,outgoing:false,linked:true)
        echo(8,outgoing:true,linked:false)
        echo(9,outgoing:true,linked:true,body:"Confirmed reply ")
        check(m.pendingReplyAttempt != nil && !m.replyDraft.isEmpty,"stale, incoming, unthreaded or changed texts cannot confirm a reply")
        echo(10,outgoing:true,linked:true)
        check(m.pendingReplyAttempt == nil && m.replyDraft.isEmpty && m.query.contains("five") &&
              k.finn.homeSends.isEmpty,"new threaded outgoing echo confirms only the reply")
        m.back()
        m.showReplies(source)
        let staleReply = replyCallback
        m.showReplies(m.transcript[1])
        staleReply?(messages)
        check(m.replies == nil,"ignore stale reply lookup")
        replyCallback?(messages)
        check(m.replies == nil,"ignore reply from wrong anchor")
        m.warning = ""
        k.finn.readPage = { boundary in
            guard boundary == 1 else { return nil }
            return ThreadHistory(session:"dm",source:"photon",turns:[item(0,"Earlier",outgoing:false)],
                                 imessage:true,nativeChat:1,recipient:"+10000000001",more:false)
        }
        m.finnWorking = true
        m.olderMessages()
        check(!m.waitingBelowMessages && m.activitySession == nil,"no live dots on older messages")
        check(m.pageBoundary == 1 && m.answer == "Earlier" && m.watchedSession == nil, "older page stays put")
        k.finn.readNewer = { boundary in
            guard boundary == 1 else { return nil }
            return ThreadHistory(session:"dm",source:"photon",turns:[
                item(1,"Ready?",outgoing:true),item(4,"See you there!",outgoing:true)
            ],imessage:true,lastRow:4,nativeChat:1,recipient:"+10000000001",pageBoundary:0,resumeRow:1)
        }
        m.newerMessages()
        check(m.resumeAt == m.transcript.first?.id && m.resumeAt != nil,"newer opens at first unread portion of latest page")
        check(!m.waitingBelowMessages && m.activitySession == "dm","returning to latest requires fresh activity")
        check(m.pageBoundary == 0 && m.question == "See you there!" && m.query.contains("five") &&
              m.watchedSession == "dm" && k.finn.homeSends.isEmpty, "return to live messages keeps unsent draft")
    }

    private static func messageEditor() {
        let k = Keyboard()
        let desk = Desk(k.model)
        desk.display = { k.panel.bind($0) }
        desk.local.messagesReader = { _ in }
        k.finn.readHistory = { _, done in
            done(ThreadHistory(session:"dm",source:"photon",turns:[],imessage:true))
        }
        desk.messageFinn()
        let m = desk.active
        RunLoop.main.run(until: Date().addingTimeInterval(0.06))
        let empty = m.height
        m.editField("one")
        k.panel.queryField?.sync(m)
        let newline = NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:.shift,
            timestamp:0,windowNumber:k.panel.windowNumber,context:nil,characters:"\r",
            charactersIgnoringModifiers:"\r",isARepeat:false,keyCode:UInt16(kVK_Return))!
        k.panel.sendEvent(newline)
        check(k.finn.homeSends.isEmpty && m.query == "one\n", "Shift Return adds a line without sending")
        m.editField("one\ntwo\nthree")
        check(m.height > empty + 20,"linked field grows for multiline text")
        m.editField("https://example.org")
        m.enter()
        check(k.finn.homeSends == ["https://example.org"],"linked Return sends a URL")
        k.finn.events.last?(.delivered)
        m.editField("42")
        m.enter()
        check(k.finn.homeSends.last == "42","linked Return sends a numeric answer")
    }

    private static func attachmentDraft(_ root:URL) throws {
        let k = Keyboard()
        let desk = Desk(k.model)
        desk.local.messagesReader = { _ in }
        k.finn.readHistory = { _,done in
            done(ThreadHistory(session:"dm",source:"photon",turns:[],imessage:true,nativeChat:1,recipient:"+10000000001"))
        }
        desk.messageFinn()
        let m = desk.active
        m.editField("Here are the files")
        let pdf = root.appendingPathComponent("Trip itinerary.pdf")
        try Data("%PDF-example".utf8).write(to:pdf)
        let source = URL(fileURLWithPath:FileManager.default.currentDirectoryPath).appendingPathComponent("Assets/AppIcon.png")
        let tray = root.appendingPathComponent("Screenshot.png")
        try FileManager.default.copyItem(at:source,to:tray)
        let capture = TrayAsset.snapshot(tray)!
        m.attachFiles([pdf])
        m.attachCaptures([capture])
        m.attachFiles([source])
        check(m.outgoingImages.map(\.url) == [pdf,tray,source],"choosing, Tray and dropping add in draft order")
        check(m.attachment?.trayReferences == [capture],"appending a file preserves Tray membership checks")
        let paste = root.appendingPathComponent("pasted.png")
        try FileManager.default.copyItem(at:source,to:paste)
        let staged = TrayAsset.snapshot(paste)!
        m.attach(Attachment(label:"Screenshot",content:"",stagedImage:staged))
        m.attachFiles([pdf])
        check(m.outgoingImages.map(\.url) == [pdf,tray,source,paste] && staged.current,
              "duplicate selection preserves order and pasted snapshot")
        check(m.query == "Here are the files" && k.finn.homeSends.isEmpty,"draft stays unsent with caption")
        try Proof.render(m,"attachment-draft")
        m.removeMessageFile(capture)
        check(m.outgoingImages.map(\.url) == [pdf,source,paste] && m.attachment?.trayReferences.isEmpty == true
              && capture.current && staged.current,"remove one Tray item without deleting other files")
        let extra = root.appendingPathComponent("other-paste.png")
        try FileManager.default.copyItem(at:source,to:extra)
        let other = TrayAsset.snapshot(extra)!
        m.attach(Attachment(label:"Screenshot",content:"",stagedImage:other))
        m.removeMessageFile(other)
        check(!other.current && staged.current && m.query == "Here are the files","delete only the removed temporary file")
        let more = try (1...10).map { i -> URL in
            let url = root.appendingPathComponent("sample-\(i).pdf")
            try Data("%PDF-test".utf8).write(to:url)
            return url
        }
        m.attachFiles(more)
        check(m.outgoingImages.count == 3 && m.notice.contains("12"),"reject an oversized combined selection atomically")
        m.attachFiles(Array(more.prefix(9)))
        check(m.outgoingImages.count == 12 && m.outgoingImages.last?.url == more[8],"fill all twelve slots")
        for width in [520,680,960] {
            let visible = MessageFiles.visibleCount(m.outgoingImages,width:CGFloat(width-32))
            let used = m.outgoingImages.suffix(visible).reduce(73) { $0 + (MessageFiles.photo($1) ? 79 : 156) + 7 }
            check(visible > 0 && visible < 12 && used <= width-32,"overflow leaves whole attachment chips at width \(width)")
        }
        try Proof.render(m,"attachment-full")
        m.back()
        check(!staged.current && capture.current && FileManager.default.fileExists(atPath:pdf.path),
              "clearing a batch removes only owned temporary files")
        let provider = NSItemProvider(item:pdf as NSURL,typeIdentifier:"public.file-url")
        check(m.dropFiles([provider]),"start asynchronous iMessage drop")
        m.editField("New caption")
        m.enter()
        check(k.finn.homeSends.isEmpty,"Return cannot send the caption before the file resolves")
        let deadline = Date().addingTimeInterval(1)
        while !m.pendingDrops.isEmpty && Date() < deadline { RunLoop.main.run(until:Date().addingTimeInterval(0.01)) }
        check(m.outgoingImages.map(\.url) == [pdf] && m.query == "New caption","typing during drop preserves the attachment")
        m.attachFiles([source])
        if let first = m.outgoingImages.first { m.removeMessageFile(first) }
        m.enter()
        check(k.finn.homeSends == ["New caption"] && k.finn.sentPhotos.map(\.url) == [source],
              "send only the remaining file with the edited caption")
        k.finn.events.last?(.delivered)
        check(m.dropFiles([provider]),"start cancellable drop")
        m.back()
        RunLoop.main.run(until:Date().addingTimeInterval(0.1))
        check(!m.hasAttachment && m.pendingDrops.isEmpty,"Escape cancels a late drop")
    }

    private static func partialEchoes(_ root:URL) throws {
        let k = Keyboard()
        let desk = Desk(k.model)
        desk.local.messagesReader = { _ in }
        var rows = [ThreadHistory.Turn]()
        func row(_ id:Int, _ text:String = "", image:String? = nil, file:String? = nil,
                 delivery:String = "Sent", reply:Int? = nil) -> ThreadHistory.Turn {
            let files = file.map { [NativeMessage.File(name:$0,mime:"application/pdf",path:nil)] } ?? []
            var native = NativeMessage(id:id,outgoing:true,date:Double(id),read:nil,delivery:delivery,
                edited:false,reply:nil,badges:"",files:files,replyRow:reply)
            if let path = image ?? file {
                let url = URL(fileURLWithPath:path)
                if let n = Int(url.deletingPathExtension().lastPathComponent.dropFirst("Attachment-".count)) {
                    native.staged = [.init(number:n,kind:url.pathExtension,size:file == nil ? 3 : 9)]
                }
            }
            return .init(question:text,answer:"",pair:nil,images:image.map { [$0] },userRow:id,native:native)
        }
        k.finn.readHistory = { _,done in
            done(ThreadHistory(session:"dm",source:"photon",turns:rows,imessage:true,
                lastRow:rows.compactMap(\.userRow).max() ?? 0,nativeChat:1,recipient:"+10000000001"))
        }
        desk.messageFinn()
        let model = desk.active
        let file = root.appendingPathComponent("first.pdf")
        let photo = root.appendingPathComponent("second.png")
        try Data("%PDF-test".utf8).write(to:file)
        try Data([1,2,3]).write(to:photo)
        model.attachFiles([file,photo])
        model.editField("caption")
        model.enter()
        k.finn.events.last?(.delivered)
        check(model.outbox.first?.bubble.mediaParts.first?.file == 0,"queued attachments retain selection order")
        model.editField("caption")
        model.enter()
        k.finn.events.last?(.delivered)
        let finalID = model.outbox.last?.id
        rows = [row(1,"caption",delivery:"Scheduled"),row(2,"caption",reply:1)]
        model.restoreThread("dm")
        check(model.outbox.count == 2,"scheduled and threaded texts cannot consume plain sends")
        rows.append(row(3,file:"Attachment-1.pdf"))
        model.restoreThread("dm")
        check(model.outbox.first?.bubble.native?.files.isEmpty != false &&
              model.outbox.first?.bubble.images.count == 1,"only the confirmed document leaves a mixed send")
        rows.append(row(4,"caption"))
        model.restoreThread("dm")
        check(model.outbox.count == 2 && model.outbox.first?.bubble.question == "",
              "early caption clears only itself while a photo is pending")
        rows.append(row(5,"caption"))
        model.restoreThread("dm")
        check(model.answerID == finalID,"matching text retains its optimistic bubble identity")
        rows.append(row(6,image:"/fixture/Attachment-2.png"))
        model.restoreThread("dm")
        check(model.outbox.isEmpty && k.finn.homeSends.count == 2,"all parts confirmed exactly once")
        model.attachFiles([photo,file])
        model.enter()
        k.finn.events.last?(.delivered)
        rows.append(row(7,image:"/fixture/another-device.png"))
        model.restoreThread("dm")
        check(model.outbox.count == 1,"unrelated image cannot confirm a file batch")
        rows.append(row(8,image:"/fixture/Attachment-1.png"))
        model.restoreThread("dm")
        check(model.outbox.first?.bubble.images.isEmpty == true && model.outbox.first?.bubble.native?.files.count == 1,
              "photo-only echo keeps remaining document on screen")
        rows.append(row(9,file:"Attachment-2.pdf"))
        model.restoreThread("dm")
        check(model.outbox.isEmpty,"uncaptioned batch completes after final file")
        model.attachFiles([photo,file])
        model.enter()
        let late = k.finn.events.last
        rows.append(row(10,image:"/fixture/Attachment-1.png"))
        model.restoreThread("dm")
        late?(.result("Refused",nil,1))
        check(model.outbox.last?.submitted == true && model.outbox.last?.issue != nil && model.outbox.last?.canRetry == false
              && !model.hasAttachment && model.query.isEmpty, "partial delivery cannot restore an entire batch")
        model.editField("next")
        model.enter()
        check(k.finn.homeSends.last == "next" && k.finn.homeSends.count == 5,
              "uncertain batch never blocks or duplicates the next text")
        k.finn.events.last?(.delivered)
        rows.append(row(11,"next"))
        rows.append(row(12,file:"Attachment-2.pdf"))
        model.restoreThread("dm")
        check(model.outbox.isEmpty,"late file reconciles after a newer text")
        model.attachFiles([photo])
        model.enter()
        k.finn.events.last?(.delivered)
        var delayed = row(13,image:"/fixture/Attachment-1.png")
        delayed.native?.staged = [.init(number:1,kind:"png",size:99)]
        rows.append(delayed)
        model.restoreThread("dm")
        check(model.outbox.count == 1,"mismatched byte count cannot confirm an attachment")
        rows[rows.count-1] = row(13,image:"/fixture/Attachment-1.png")
        model.restoreThread("dm")
        check(model.outbox.isEmpty,"late metadata resolves an existing attachment row")
    }

    private static func rapidMessages() throws {
        let k = Keyboard([Hit(name:"Calculator",kind:.app)])
        let desk = Desk(k.model)
        desk.display = { k.panel.bind($0) }
        desk.local.messagesReader = { _ in }
        var history = ThreadHistory(session:"dm",source:"photon",turns:[],imessage:true,
                                    pendingText:"awesome",lastRow:5)
        k.finn.readHistory = { _, done in done(history) }
        desk.messageFinn()
        let model = desk.active
        func type(_ value:String) {
            for char in value { k.keyWithoutSyncForChat(String(char),kVK_ANSI_A) }
        }
        RunLoop.main.run(until:Date().addingTimeInterval(0.05))
        type("ca")
        k.keyWithoutSyncForChat("\r",kVK_Return)
        check(k.finn.homeSends == ["ca"] && model.query.isEmpty && model.notice.isEmpty,
              "Return sends while a phone message awaits a reply")
        guard let first = k.finn.events.first else { return }
        type("ca")
        k.keyWithoutSyncForChat("\r",kVK_Return)
        check(model.query.isEmpty && k.finn.homeSends.count == 1, "second text accepted while Messages handles first")
        first(.delivered)
        check(k.finn.homeSends == ["ca","ca"], "second text goes out before Finn replies")
        type("third")
        first(.result("late response","dm",0))
        first(.result("Helper exited",nil,1))
        check(model.outbox.first?.issue == nil && model.notice.isEmpty,
              "normal process exit after success cannot mark a text uncertain")
        check(model.query == "third" && k.finn.homeSends.count == 2, "late response preserves draft and never retries")
        k.keyWithoutSyncForChat("\r",kVK_Return)
        guard k.finn.events.count > 1 else { check(false,"second handoff missing"); return }
        k.finn.events[1](.delivered)
        check(k.finn.homeSends == ["ca","ca","third"] && k.finn.questions.isEmpty && k.finn.replies.isEmpty,
              "rapid sends retain order and stay on iMessage")
        check(model.outbox.map(\.text) == ["ca","ca","third"], "each committed text appears once")
        try Proof.render(model,"quick-replies")
        k.finn.events.last?(.delivered)
        history = ThreadHistory(session:"dm",source:"photon",turns:[
            .init(question:"ca",answer:"",pair:nil,userRow:6),
            .init(question:"ca",answer:"",pair:nil,userRow:6)
        ],imessage:true,pendingText:"third",pendingRow:8,lastRow:8)
        model.restoreThread("dm")
        check(model.outbox.isEmpty && model.transcript.map(\.question) == ["ca","ca"] && model.question == "third",
              "matching native bubbles replace optimistic entries without duplicates")
        model.editField("retry me")
        model.enter()
        model.editField("new draft")
        k.finn.events.last?(.result("Refused", nil, 1))
        check(model.query == "new draft" && model.outbox.last?.canRetry == true && k.finn.homeSends.count == 4,
              "refusal never overwrites a later draft or retries")
        model.editField("")
        if let failed = model.outbox.last { model.editUnsentMessage(failed.id) }
        check(model.query == "retry me" && model.outbox.isEmpty && k.finn.homeSends.count == 4,
              "edit restores a failed text without sending")
        model.enter()
        k.finn.events.last?(.result("Outcome unknown",nil,4))
        check(model.query.isEmpty && model.outbox.last?.submitted == true && model.outbox.last?.issue != nil,
              "uncertain delivery does not prepare a duplicate")
        let start = k.finn.homeSends.count
        for n in 0..<100 {
            model.editField("message \(n)")
            model.enter()
        }
        check(k.finn.homeSends.count == start+1,"only one native handoff in progress")
        for n in 0..<100 {
            guard k.finn.events.indices.contains(start+n) else { check(false,"stalled native sends"); return }
            k.finn.events[start+n](.delivered)
            k.finn.events[start+n](.result("","dm",0))
        }
        check(Array(k.finn.homeSends.dropFirst(start)) == (0..<100).map { "message \($0)" },
              "one hundred messages sent in order, no reply required")
    }

    private static func sharedMessages() {
        let k = Keyboard([Hit(name:"Calculator",kind:.app)])
        let launcher = Desk(k.model)
        launcher.display = { k.panel.bind($0) }
        func openChat() {
            let event = NSEvent.keyEvent(with:.keyDown, location:.zero, modifierFlags:.command,
                timestamp:0, windowNumber:k.panel.windowNumber, context:nil, characters:"r",
                charactersIgnoringModifiers:"r", isARepeat:false, keyCode:UInt16(kVK_ANSI_R))!
            check(k.panel.performKeyEquivalent(with:event), "launcher handles Command R")
        }
        openChat()
        let direct = launcher.active
        check(direct.composingFirstMessage && k.finn.questions.isEmpty, "Command R opens chat on first launch")
        launcher.newTask()
        launcher.active.editField("ca")
        openChat()
        check(launcher.active === direct && direct.query.isEmpty && k.finn.questions.isEmpty,
              "Command R from results opens the same thread without forwarding local input")
        launcher.newTask()
        launcher.messageFinn()
        check(launcher.active === direct, "both shortcuts share one chat")
        let backend = FakeFinn()
        let desk = Desk(Model(index:[],backend:backend,files:FakeFiles()))
        desk.local.messagesReader = { _ in }
        var resolve: ((ThreadHistory?) -> Void)?
        backend.readHistory = { _, callback in resolve = callback }
        let pair = MessagePair(outgoing:.init(id:1),incoming:.init(id:2))
        func phone(_ answer: String) -> ThreadHistory {
            ThreadHistory(session:"dm",source:"photon",turns:[.init(question:"from phone",answer:answer,pair:pair)], imessage:true)
        }
        desk.messageFinn()
        let thread = desk.active
        thread.editField("and tomorrow?")
        thread.enter()
        check(backend.questions.isEmpty && backend.homeSends.isEmpty, "cannot send before home verification")
        resolve?(phone("today"))
        check(thread.watchedSession == "dm" && thread.canAttach, "watch visible linked text chat")
        thread.definitions = [Definition(term:"tomorrow",meaning:"private value")]
        check(thread.query == "and tomorrow?" && thread.answer == "today", "home sync preserves draft")
        thread.enter()
        check(backend.sentAsMessage && backend.questions.isEmpty && backend.homeSends == ["and tomorrow?"],
              "linked message never includes hidden context or a second submit")
        check(thread.watchedSession == "dm", "watch stays active independently of handoff")
        backend.events.last?(.result("yes", "dm", 0))
        desk.newTask()
        desk.messageFinn()
        resolve?(phone("later from phone"))
        check(thread.answer == "later from phone" && thread.receipts[thread.answerID] == pair, "reopen refreshes from Messages")
        desk.newTask()
        desk.messageFinn()
        resolve?(nil)
        thread.editField("do not send")
        thread.ask()
        check(backend.homeSends.count == 1 && backend.questions.isEmpty && !thread.notice.isEmpty, "no fallback to another channel")
        thread.editField("")
        desk.messageFinn()
        resolve?(phone("available again"))
        thread.beginFind("", tabs: [])
        let emptyHeight = thread.height
        check(!thread.canSearchConnected, "empty connected search has no action")
        thread.search("unmatchedphrase")
        check(thread.canSearchConnected && thread.height > emptyHeight, "only reserve space for an actionable search")
        thread.askEverywhere()
        check(desk.active !== thread && thread.session == "dm" && backend.homeSends.count == 1 &&
              backend.questions.count == 1, "connected search cannot overwrite or post to the shared chat")
    }

    private static func relaunchChat() {
        let domain = "FlightdeckTests." + UUID().uuidString
        let prefs = UserDefaults(suiteName: domain)!
        defer { prefs.removePersistentDomain(forName: domain) }
        let backend = FakeFinn()
        func launch() -> Desk { Desk(Model(index: [], backend: backend, files: FakeFiles(), defaults: prefs)) }
        do {
            let first = launch()
            first.messageFinn()
            first.active.editField("hello")
            first.active.enter()
            backend.events.last?(.result("hi", "s", 0))
            first.active.hide()
        }
        let second = launch()
        check(second.active.session == nil && second.active.question.isEmpty, "restart opens private search")
        second.messageFinn()
        check(second.active.session == "s" && second.active.answer == "hi", "relaunch restores the saved conversation")
        check(backend.questions == ["hello"], "restore never submits a prompt")
        second.active.editField("again")
        second.active.enter()
        check(backend.sessions == [nil,"s"] && second.active.transcript.first?.answer == "hi", "reply continues after relaunch")
        backend.events.last?(.result("yes", "s", 0))
        second.newTask()
        second.clearFinished()
        let third = launch()
        third.messageFinn()
        check(third.active.session == nil, "clearing finished chats removes the saved reference")
    }

    private static func continuousChat() throws {
        var gesture = LauncherGesture()
        check(gesture.event(pressed: true, at: 0) == .toggle, "first Space opens immediately")
        check(gesture.event(pressed: true, at: 0.1) == nil, "held Space cannot enter chat")
        _ = gesture.event(pressed: false, at: 0.11)
        check(gesture.event(pressed: true, at: 0.25) == .message, "second Space opens chat")
        _ = gesture.event(pressed: false, at: 0.3)
        check(gesture.event(pressed: true, at: 0.4) == .toggle, "double press consumed")
        _ = gesture.event(pressed: false, at: 0.5)
        check(gesture.event(pressed: true, at: 1) == .toggle, "slow second press toggles")
        let k = Keyboard([Hit(name: "Notes", kind: .app)])
        let desk = Desk(k.model)
        desk.display = { k.panel.bind($0) }
        desk.messageFinn()
        check(desk.active.replying && k.finn.questions.isEmpty, "empty chat opens without sending")
        let thread = desk.active
        RunLoop.main.run(until: Date().addingTimeInterval(0.06))
        k.panel.contentView?.layoutSubtreeIfNeeded()
        check(k.panel.queryField?.font?.pointSize == CGFloat(thread.preferences.textSize), "chat opens at message text size")
        try Proof.render(thread, "direct-chat")
        for theme in ["light","dark"] {
            let data = try Data(contentsOf: URL(fileURLWithPath:"dist/proof/direct-chat-\(theme).png"))
            let image = NSBitmapImageRep(data:data)!
            let x = image.pixelsWide/2
            func shade(_ y: Int) -> CGFloat { image.colorAt(x:x,y:y)!.usingColorSpace(.sRGB)!.greenComponent }
            check(abs(shade(8)-shade(image.pixelsHigh/2)) < 0.01, "one surface for empty chat in " + theme)
        }
        for i in 0..<32 {
            thread.editField(i == 0 ? "notes" : "follow up")
            k.submit()
            guard thread.running else { check(false, "Return in chat sends even an app name"); return }
            let reply = String(repeating: "A line in a longer reply. ", count: i % 3 == 0 ? 80 : 1)
            k.finn.events.last?(.result(reply, "s", 0))
            k.panel.setContentSize(NSSize(width: i % 2 == 0 ? 540 : 680, height: thread.height))
            k.panel.contentView?.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.014))
            if i % 4 == 0 {
                thread.hide(at: .distantPast)
                thread.reopen()
                check(desk.active !== thread && !desk.active.replying, "single press remains search")
                desk.messageFinn()
                check(desk.active === thread && thread.session == "s", "double press resumes after timeout")
            }
        }
        check(thread.transcript.count == 31 && k.finn.sessions.dropFirst().allSatisfy { $0 == "s" }, "continuous transcript")
        desk.newTask()
        desk.active.editField("private search")
        desk.messageFinn()
        check(desk.active === thread && thread.query.isEmpty && k.finn.questions.count == 32, "search stays separate")
        desk.newTask()
        desk.clearFinished()
        desk.messageFinn()
        check(desk.active.session == nil && desk.active.replying, "clearing history forgets thread")
    }

    private static func threadChecks() {
        let k = Keyboard()
        let desk = Desk(k.model)
        for i in 1...4 {
            k.type("question \(i)")
            k.submit()
            if i > 1 {
                check(k.model.height > 180, "earlier messages stay visible while waiting")
                check(desk.models.count == 1, "one Activity item per conversation")
            }
            k.finn.events.last?(.result("answer \(i)", "s", 0))
        }
        check(k.model.height > 300 && k.model.height <= 460, "conversation expands to fit multiple turns")
        check(k.finn.questions == (1...4).map { "question \($0)" }, "send only each new turn")
        check(k.finn.sessions == [nil, "s", "s", "s"], "one resumed session")
        check(
            k.model.transcript.map(\.answer) == ["answer 1", "answer 2", "answer 3"],
            "preserve every earlier answer in order")
        k.type("another")
        k.submit()
        k.model.stop()
        check(
            k.model.answer == "answer 4" && k.model.transcript.count == 3, "stop restores the prior turn once"
        )
        k.type("retry")
        k.submit()
        k.finn.events.last?(.result("next", "s", 0))
        check(
            k.model.transcript.map(\.question) == (1...4).map { "question \($0)" },
            "retry does not duplicate or drop a turn")
        let target = k.model.transcript[1]
        let turns = k.finn.questions.count
        for glyph in Model.tapbacks {
            k.model.syncMessages(target, reactingTo: false, emoji: glyph)
            check(
                k.model.receipts[target.id]?.incoming.user == glyph
                    && k.model.receipts[k.model.answerID]?.incoming.user == nil,
                "Tapback sticks to the earlier message")
        }
        k.model.syncMessages(target, reactingTo: false, emoji: "❓")
        check(k.model.receipts[target.id]?.incoming.user == nil, "repeat tap removes reaction")
        k.model.syncMessages(target, reactingTo: true, emoji: "❤️")
        k.finn.rejectReaction = true
        k.model.syncMessages(target, reactingTo: true, emoji: "👍")
        check(
            k.model.receipts[target.id]?.outgoing.user == "❤️" && k.model.notice.contains("Tapback"),
            "refused Tapback never replaces confirmed state")
        check(
            k.finn.questions.count == turns && k.finn.replies.isEmpty,
            "reactions never submit chat or approvals")
        let old = k.model
        desk.newTask()
        check(desk.active.transcript.isEmpty && desk.active.answer.isEmpty, "new conversation is isolated")
        desk.select(old)
        check(
            desk.active.transcript.count == 4 && desk.active.answer == "next",
            "activity restores all earlier turns")
        let stress = FakeFinn()
        let long = Model(index: [], backend: stress, files: FakeFiles())
        for i in 0..<250 {
            long.search("prompt \(i)")
            long.ask()
            stress.events.last?(.result("reply \(i)", "s", 0))
            check(long.transcript.count == i && long.height <= 440, "long thread bounded and continuous")
            check(stress.questions.last == "prompt \(i)", "no transcript concatenation")
        }
        long.hide(at: .distantPast)
        long.reopen()
        check(long.transcript.isEmpty && long.session == nil, "expired standalone conversation cleared")
    }

    private static func conversationLayout() {
        let k = Keyboard()
        let field = k.panel.queryField
        k.type("hey how are you")
        k.submit()
        func settle() {
            RunLoop.main.run(until: Date().addingTimeInterval(0.07))
            k.panel.contentView?.layoutSubtreeIfNeeded()
        }
        settle()
        check(k.model.running && field?.placeholderString != "Search", "conversation owns the waiting state")
        let pending = Keyboard([Hit(name: "Calculator", kind: .app)])
        pending.type("plan the day")
        pending.submit()
        settle()
        pending.keyWithoutSyncForChat("c", kVK_ANSI_C)
        pending.keyWithoutSyncForChat("a", kVK_ANSI_A)
        pending.keyWithoutSyncForChat("l", kVK_ANSI_L)
        check(
            pending.model.running && pending.model.replying && pending.model.selected == nil
                && pending.model.query == "cal",
            "typing while waiting stays in the conversation")
        pending.finn.events.last?(.result("Done", "background", 0))
        check(
            pending.model.query == "cal" && pending.finn.questions.count == 1,
            "incoming answer leaves the follow-up intact")
        k.finn.events.last?(.delta("Doing well."))
        settle()
        check(k.model.height < 195, "one streamed line does not open an empty reading pane")
        k.finn.events.last?(.result("Doing well.", "s", 0))
        settle()
        guard let editor = field, let content = k.panel.contentView else {
            check(false, "conversation editor present")
            return
        }
        let frame = editor.convert(editor.bounds, to: content)
        let bottom = content.isFlipped ? content.bounds.height - frame.midY : frame.midY
        check(bottom < PanelSurface.padding + 55, "composer stays at bottom of answer")
        check(
            editor === k.panel.queryField && editor.currentEditor() != nil,
            "focus survives search to reply transition")
        check(
            (editor.font?.pointSize ?? 100) <= CGFloat(k.model.preferences.textSize + 1),
            "composer uses body type")
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        check(
            k.model.copyAnswer(to: board) && board.string(forType: .string) == "Doing well.",
            "copy the answer, excluding the question")
        k.keyWithoutSyncForChat("n", kVK_ANSI_N)
        k.keyWithoutSyncForChat("o", kVK_ANSI_O)
        check(k.model.query == "no" && k.model.replying, "first characters survive transition")
        k.submit()
        check(k.finn.questions.last == "no" && k.finn.sessions.last == "s", "reply stays in session")
        k.model.stop()
        let narrow = Keyboard()
        narrow.model.preferences.width = 520
        narrow.model.preferences.textSize = 22
        narrow.type(
            "Which of these three project notes should I review before the design meeting tomorrow morning?")
        narrow.submit()
        let initial = narrow.model.height
        narrow.finn.events.last?(.delta(String(repeating: "Example response. ", count: 150)))
        settle()
        check(
            initial < narrow.model.height && narrow.model.height <= 440, "long streams stay within the panel")
        narrow.model.stop()
    }

    private static func visualChecks() {
        let app = Hit(name: "Excalidraw", kind: .app)
        let k = Keyboard([app, Hit(name: "Microsoft Excel", kind: .app)])
        k.model.showFirstLaunchHints()
        k.model.reopen()
        check(
            k.model.showsFirstLaunchHints && k.model.height == 111 && k.model.rows.isEmpty,
            "first run has one quiet hint line")
        k.submit()
        check(k.finn.questions.isEmpty, "blank first-run Return is inert")
        k.type("exc")
        check(
            !k.model.showsFirstLaunchHints && k.model.selected == app, "first input goes straight to search")
        let dismiss = Keyboard()
        dismiss.model.showFirstLaunchHints()
        dismiss.key("\u{1b}", kVK_Escape)
        dismiss.model.reopen()
        check(
            !dismiss.model.showsFirstLaunchHints && dismiss.model.height == 68,
            "first-launch hint stays dismissed")
        let shortcuts = ["⌥ Space", "⌃ Space", "⌃⌥ Space", "⌘ Space"]
        check(
            Preferences.hotkeys.map { Preferences(hotkey: $0).hotkeyLabel } == shortcuts,
            "shortcut label matches configuration")
        let view = LauncherView(model: k.model)
        check(view.detail(app).isEmpty, "avoid repeating the same app label in homogeneous results")
        let working = Keyboard()
        working.type("plan a trip")
        working.submit()
        check(working.model.height <= 106, "waiting status fits without a second empty row")
        working.finn.events.last?(.result("Done", "s", 0))
        check(working.model.height <= 162, "short answer uses compact reading height")

        let url = "https://example.org/reference"
        working.model.links = Results.rows(url)
        working.model.answer = "Read this.\n\n" + url
        check(
            working.model.currentExchange.webLinks.first?.url?.host == "example.org",
            "one source uses the verified host")
        let rendered = working.model.currentExchange.richAnswer
        check(
            String(rendered.characters) == "Read this. example.org"
                && rendered.runs.last?.link?.absoluteString == url, "inline label retains full URL")
        working.model.answer = "Visit " + url + " today."
        check(
            String(working.model.currentExchange.richAnswer.characters)
                == "Visit https://example.org/reference today.", "inline URL appears only once")
        working.model.answer = "Read this.\n\n" + url
        check(
            working.model.readingText == "Read this." && working.model.answer.hasSuffix(url),
            "deduplicate standalone URLs only in the reading pane")
        working.model.answer = "Read " + url
        check(working.model.readingText == working.model.answer, "retain inline URLs")
        working.model.answer = url
        working.model.control = Control(
            kind: "approval", id: "test", generation: 1, message: url, choices: ["once", "deny"])
        check(working.model.readingText == url, "never trim an approval")
        for dark in [false, true] {
            let root = view.environment(\.colorScheme, dark ? .dark : .light)
                .frame(width: 680, height: k.model.height).background(Color(white: dark ? 0.17 : 0.96))
            let host = NSHostingView(rootView: root)
            host.frame = NSRect(x: 0, y: 0, width: 680, height: k.model.height)
            let window = NSWindow(
                contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
            host.cacheDisplay(in: host.bounds, to: bitmap)
            func color(_ y: Int) -> NSColor {
                bitmap.colorAt(x: bitmap.pixelsWide / 2, y: y * bitmap.pixelsHigh / Int(k.model.height))!
                    .usingColorSpace(.sRGB)!
            }
            let selected = color(95)
            let plain = color(139)
            let gap = max(
                abs(selected.redComponent - plain.redComponent),
                abs(selected.greenComponent - plain.greenComponent),
                abs(selected.blueComponent - plain.blueComponent))
            check(
                gap > 0.04 && gap < 0.35,
                "selection visible without solid accent fill in \(dark ? "dark" : "light")")
        }
    }

    private static func fieldReview(_ root: URL) throws {
        func command(_ key: String, _ code: Int, _ k: Keyboard) {
            let e = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
                windowNumber: k.panel.windowNumber, context: nil, characters: key,
                charactersIgnoringModifiers: key,
                isARepeat: false, keyCode: UInt16(code))!
            _ = k.panel.performKeyEquivalent(with: e)
        }
        let note = Keyboard()
        let file = root.appendingPathComponent("bad-settings.json")
        try Data("{".utf8).write(to: file)
        let store = SettingsStore(url: file)
        store.start()
        note.model.settingsStore = store
        note.type("plan a walk")
        note.submit()
        note.finn.events.last?(.result("Ready", "s", 0))
        let draft = "remember desk means upstairs"
        note.type(draft)
        note.submit()
        check(!note.model.finnFallback && !note.model.notice.isEmpty, "failed note stays a local action")
        note.submit()
        note.key("\t", kVK_Tab)
        check(
            note.finn.questions.count == 1 && note.model.query == draft,
            "retry and Tab never transmit a local note")
        try Data(#"{"version":1}"#.utf8).write(to: file)
        store.reload()
        note.submit()
        check(
            store.value.terms["desk"] == "upstairs" && note.finn.questions.count == 1,
            "retry saves locally after recovery")

        let url = root.appendingPathComponent("brief.txt")
        try Data("sample".utf8).write(to: url)
        for failure in ["throw", "exit", "delete", "replace", "hide", "save"] {
            let k = Keyboard()
            k.model.attachFiles([url])
            k.type("summarize this")
            if failure == "delete" || failure == "replace" {
                if failure == "delete" {
                    try FileManager.default.removeItem(at: url)
                } else {
                    try Data("replacement".utf8).write(to: url, options: .atomic)
                }
                k.submit()
                check(k.finn.questions.isEmpty && !k.model.notice.isEmpty, "refuse stale file " + failure)
                try Data("sample".utf8).write(to: url)
                continue
            }
            if failure == "hide" {
                k.model.hide()
                k.model.reopen()
            } else if failure == "save" {
                command("s", kVK_ANSI_S, k)
            } else {
                k.finn.unavailable = failure == "throw"
                k.submit()
                if failure == "exit" { k.finn.events.last?(.result("Offline", nil, 1)) }
                k.finn.unavailable = false
            }
            check(
                k.model.target == url && k.model.query == "summarize this",
                "keep file and question " + failure)
            let count = k.finn.questions.count
            k.submit()
            check(
                k.finn.questions.count == count + 1 && k.finn.questions.last == url.path + "\nsummarize this",
                "same request " + failure)
        }
        let clip = Keyboard()
        clip.model.attach(Attachment(label: "Excerpt", content: "example"))
        clip.type("read this")
        clip.finn.unavailable = true
        clip.submit()
        check(clip.model.attachment?.content == "example", "retain context after failed launch")

        let chat = Keyboard([Hit(name: "Notes", kind: .app)])
        let desk = Desk(chat.model)
        desk.display = { [weak chat] in chat?.panel.bind($0) }
        chat.type("plan a trip")
        chat.submit()
        chat.finn.events.last?(.result("Ready", "s", 0))
        chat.key("\u{1b}", kVK_Escape)
        chat.model.reopen()
        check(
            desk.active !== chat.model && desk.active.fieldOnly, "seen answer reopens in search immediately")
        for c in "notes" {
            chat.panel.queryField?.sync(desk.active)
            chat.panel.sendEvent(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                    windowNumber: chat.panel.windowNumber, context: nil, characters: String(c),
                    charactersIgnoringModifiers: String(c), isARepeat: false, keyCode: 0)!)
        }
        check(desk.active.selected?.kind == .app, "Notes after chat chooses local app")
        desk.active.search("")
        command("r", kVK_ANSI_R, chat)
        check(
            desk.active === chat.model && chat.model.session == "s" && chat.model.query.isEmpty,
            "resume previous chat from empty search")
        desk.select(chat.model)
        chat.model.search("")
        chat.type("book a room")
        command("s", kVK_ANSI_S, chat)
        check(chat.model.query == "book a room", "save shortcut does not replace reply")
        chat.finn.unavailable = false
        chat.submit()
        chat.finn.events.last?(.result("Offline", nil, 1))
        check(
            chat.model.answer == "Ready" && chat.model.query == "book a room",
            "failed follow-up keeps prior answer and reply")

        let catalog = Keyboard(
            Search.settings + ["FindMy", "Bluetooth File Exchange", "Tray"].map { Hit(name: $0, kind: .app) })
        for (q, kind) in [("find my", Hit.Kind.app), ("bluetooth", .setting), ("tray", .tool)] {
            catalog.model.search("")
            catalog.type(q)
            check(catalog.model.selected?.kind == kind, "catalog destination " + q)
        }
        catalog.model.local.trayReader = { nil }
        catalog.model.selectionProbe = { _ in false }
        check(catalog.model.rows.dropFirst().first?.kind == .app, "standalone Tray remains available")
        catalog.submit()
        check(catalog.model.shelf != nil && catalog.finn.questions.isEmpty, "Tray opens inside the launcher")
        let timer = Keyboard()
        timer.type("1h 30m timer")
        timer.submit()
        check(
            timer.model.local.until.map { abs($0.timeIntervalSinceNow - 5400) < 2 } == true,
            "compound timer starts locally")
        timer.model.local.countdown(nil)
        for bad in ["timer 1h 2h", "timer 24h1s", "timer 1m2h", "timer 1h junk", "timer 0m"] {
            check(Command.duration(bad) == nil, "bounded timer grammar")
        }
        check(
            MathParser.solve("12 - 10 - 2") == "0" && MathParser.solve("80 + 25%") == "100",
            "unambiguous arithmetic")
        check(Command.convert("2 lb 5 in to kg") == nil, "reject mixed dimensions")
        for date in ["12/30/2026", "12-30-2026", "12/31/26", "2026/12/30", "2026-12-30"] {
            let k = Keyboard()
            k.type(date)
            check(
                !k.model.rows.contains { $0.kind == .math } && k.model.requiresExplicitAsk,
                "date held " + date)
        }
        for (q, result) in [
            ("10 minute timer", "Start 00:10:00"), ("timer 1h 30m", "Start 01:30:00"),
            ("timer 1h30m", "Start 01:30:00"), ("85 - 20%", "68"), ("1 hour to minutes", "60 min"),
            ("5 ft 10 in to cm", "177.8"), ("show downloads", "Downloads"),
        ] {
            let k = Keyboard()
            k.type(q)
            check(k.model.selected?.name.hasPrefix(result) == true, "everyday wording " + q)
        }
    }

    private static func dailyUse(_ root: URL) throws {
        let names = [
            "Calendar", "Notes", "Mail", "Music", "Weather", "Spotify", "Finder", "System Settings",
            "Safari", "Calculator", "Contacts", "Messages", "Preview", "Photos", "Maps", "FaceTime",
            "Reminders", "Clock", "App Store", "Find My",
        ]
        let apps = names.map { Hit(name: $0, kind: .app, url: root.appendingPathComponent($0 + ".app")) }
        let launcher = Keyboard(apps)
        var opened: URL?
        launcher.model.openDestination = {
            opened = $0
            return true
        }
        for app in apps {
            launcher.model.reopen()
            launcher.type(app.name.lowercased())
            opened = nil
            if launcher.model.selected?.kind == .app { launcher.submit() }
            check(opened == app.url && launcher.finn.questions.isEmpty, "keyboard launch " + app.name)
            launcher.model.search("")
        }
        let early = Keyboard()
        early.key("b", kVK_ANSI_B)
        early.key("u", kVK_ANSI_U)
        check(early.model.waitingForFiles, "local lookup is pending")
        early.submit()
        early.files.callbacks.last?([])
        early.submit()
        check(
            early.finn.questions.isEmpty && early.model.requiresExplicitAsk,
            "second Return cannot silently change to send")
        early.key("\t", kVK_Tab)
        check(early.finn.questions == ["bu"], "explicit Tab still works")
        let hidden = Keyboard()
        hidden.key("b", kVK_ANSI_B)
        hidden.key("u", kVK_ANSI_U)
        hidden.submit()
        hidden.key("\u{1b}", kVK_Escape)
        hidden.model.reopen()
        hidden.files.callbacks.last?([])
        hidden.submit()
        check(
            hidden.finn.questions.isEmpty && hidden.model.query == "bu",
            "restored blocked draft cannot auto-send")
        let match = Keyboard()
        match.key("b", kVK_ANSI_B)
        match.key("u", kVK_ANSI_U)
        match.submit()
        match.files.callbacks.last?([Hit(name: "budget", kind: .file)])
        check(
            match.model.selected?.kind == .file && match.model.notice.isEmpty, "no stale Tab hint over a file"
        )
        let answer = Keyboard()
        answer.type("show a link")
        answer.submit()
        answer.finn.events.last?(.result("https://example.org", "s", 0))
        check(answer.model.selected?.kind == .link, "answer link is actionable")
        answer.type("tell me more")
        check(
            answer.model.selected == nil && answer.model.showsSendHint,
            "no highlighted link while Return sends a reply")
        (answer.panel.queryField?.currentEditor() as? NSTextView)?.selectAll(nil)
        answer.key("\u{7f}", kVK_Delete)
        check(
            answer.model.query.isEmpty && answer.model.selected?.kind == .link,
            "clearing a reply restores link navigation")
        let desk = Desk(answer.model)
        answer.model.warning = "Transient notice"
        desk.newTask()
        check(desk.active.notice.isEmpty, "new search does not inherit another task's notice")
        let paused = Keyboard()
        let history = Desk(paused.model)
        paused.type("plan a trip")
        paused.submit()
        paused.finn.events.last?(.result("Travel tomorrow?", "s", 0))
        paused.type("no")
        history.newTask()
        paused.model.reopen(at: Date().addingTimeInterval(181))
        history.select(paused.model)
        paused.submit()
        check(
            paused.finn.questions.last == "no" && paused.finn.sessions == [nil, "s"],
            "returning to a paused draft replies to its original conversation")
        let actions = Keyboard(apps)
        actions.type("calendar")
        actions.model.toggleActions()
        actions.key("\t", kVK_Tab)
        check(actions.model.actions && actions.finn.questions.isEmpty, "Tab inside actions stays local")
        let tray = Keyboard()
        var shelf = TrayShelf()
        for i in 0..<5 {
            let url = root.appendingPathComponent("capture-\(i).png")
            try FileManager.default.copyItem(at: URL(fileURLWithPath: "Assets/AppIcon.png"), to: url)
            shelf.captures.append(.init(asset: try asset(url), incoming: i > 2))
        }
        tray.model.shelf = shelf
        tray.key("\u{f703}", kVK_RightArrow)
        tray.key("\u{f703}", kVK_RightArrow)
        tray.key("\u{f701}", kVK_DownArrow)
        check(tray.model.shelf?.cursor == 4, "Down reaches the short final row")
        tray.key("\u{f701}", kVK_DownArrow)
        check(tray.model.shelf?.cursor == 4, "Down at the bottom stays put")
        tray.key("\u{f700}", kVK_UpArrow)
        check(tray.model.shelf?.cursor == 1, "Up stays in the current column")
        tray.key(" ", kVK_Space)
        tray.model.shelf?.filter(.incoming)
        tray.key(" ", kVK_Space)
        check(tray.model.shelf?.selection.count == 2, "Tray keeps picks across filters")
        let groups = [
            TrayBatch(phone: false, files: shelf.captures.prefix(3).map(\.asset), receivedAt: nil),
            TrayBatch(phone: true, files: shelf.captures.suffix(2).reversed().map(\.asset), receivedAt: nil),
        ]
        let data = try JSONEncoder().encode(groups)
        tray.model.local.trayReader = { data }
        tray.model.selectionProbe = { _ in false }
        tray.model.reloadShelf()
        let until = Date().addingTimeInterval(2)
        while tray.model.shelf?.cursor != 1 && Date() < until {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        check(
            tray.model.shelf?.source == .incoming && tray.model.shelf?.selection.count == 2
                && tray.model.shelf?.cursor == 1,
            "Tray refresh keeps filter and picks")
        tray.model.local.trayReader = { Data([0]) }
        tray.model.reloadShelf()
        check(tray.model.shelf?.selection.count == 2, "refresh keeps visible Tray picks while loading")
        let failureDeadline = Date().addingTimeInterval(2)
        while tray.model.notice.isEmpty && Date() < failureDeadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        check(
            tray.model.shelf?.selection.count == 2 && !tray.model.notice.isEmpty,
            "failed refresh keeps picks with a reason")
        tray.key("x", kVK_ANSI_X)
        check(
            tray.model.shelf?.selection.count == 2 && tray.model.query == "x",
            "editing draft preserves Tray picks")
        let save = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
            windowNumber: tray.panel.windowNumber, context: nil, characters: "s",
            charactersIgnoringModifiers: "s",
            isARepeat: false, keyCode: UInt16(kVK_ANSI_S))!
        _ = tray.panel.performKeyEquivalent(with: save)
        check(
            tray.model.query == "x" && tray.model.shelf?.selection.count == 2,
            "save cannot overwrite Tray draft")
        tray.key("\u{1b}", kVK_Escape)
        check(tray.model.shelf == nil && tray.finn.questions.isEmpty, "Escape exits Tray locally")
    }

    private static func privateInput(_ root: URL) {
        for text in [
            "remember office means ", "remember office means: project", "my security answer is puppy",
            "my PIN is 1 2 3 4", "my PIN is 123", "my pin is 1-2-3-4", "remember garage code means 4821",
            "my card is 4111 1111 1111 1111", "ssn 078-05-1120",
        ] {
            let k = Keyboard()
            k.type(text)
            k.submit()
            check(
                k.finn.questions.isEmpty && !k.model.notice.isEmpty,
                "private Return stays local and explains why")
        }
        let attached = Keyboard()
        attached.model.attach(Attachment(label: "Document", content: "fixture"))
        attached.type("remember office means back entrance")
        attached.submit()
        check(
            attached.finn.questions.isEmpty && attached.model.attachment != nil, "attached note stays local")
        let note = Keyboard()
        let settings = SettingsStore(url: root.appendingPathComponent("settings.json"))
        settings.start()
        note.model.settingsStore = settings
        note.type("plan a trip")
        note.submit()
        note.finn.events.last?(.result("Done", "s", 0))
        note.type("remember office means back entrance")
        note.submit()
        check(
            note.finn.questions.count == 1 && settings.value.terms["office"] == "back entrance",
            "note after answer stays local")
    }

    private static func localDestinations(_ root: URL) throws {
        let crowded = Keyboard((1...10).map { Hit(name: "Music Player \($0)", kind: .app) })
        crowded.type("music")
        check(crowded.model.rows.count == crowded.model.preferences.maxResults, "tool obeys result cap")
        let words =
            "resume report invoice budget notes readme config agenda contract receipt schedule summary proposal checklist template draft letter photo ticket review"
            .split(separator: " ").map(String.init)
        let warm = Keyboard()
        warm.model.apply(Preferences(include: [root.path]), warning: "")
        for word in words {
            let url = root.appendingPathComponent(word + ".pdf")
            try Data().write(to: url)
            warm.model.local.suggestions.index.insert(path: url.path, directory: false)
            warm.model.search("")
            var opened: URL?
            warm.model.openDestination = {
                opened = $0
                return true
            }
            warm.type(word)
            check(warm.model.selected?.url == url && !warm.model.selectionLost, "warm selection " + word)
            warm.submit()
            check(opened == url && warm.finn.questions.isEmpty, "Return opens the warm pick " + word)
        }
        let namedFile = root.appendingPathComponent("readme.ai")
        try Data().write(to: namedFile)
        let namedHit = Hit(name: "readme.ai", kind: .file, url: namedFile)
        let domain = Keyboard()
        domain.model.apply(Preferences(include: [root.path]), warning: "")
        domain.model.local.suggestions.remember([namedHit])
        domain.type("readme.ai")
        check(domain.model.selected == namedHit, "local file before inferred website")
        domain.model.search("")
        domain.type("https://readme.ai")
        check(domain.model.selected?.kind == .link, "explicit URL still wins")
        for name in ["Find My", "Calendar", "Spotify", "Music", "Weather"] {
            let app = Hit(name: name, kind: .app, url: root.appendingPathComponent(name + ".app"))
            let k = Keyboard([app])
            k.model.openDestination = { $0 == app.url }
            k.type(name.lowercased())
            check(
                k.model.selected?.kind == .app && k.model.rows.dropFirst().first?.kind == .tool,
                "exact app before tool " + name)
        }
        let learned = Keyboard([Hit(name: "Calendar", kind: .app, url: root)])
        learned.model.openDestination = { $0 == root }
        for _ in 0..<5 {
            learned.type("calendar")
            if learned.model.selected?.kind == .app { learned.submit() }
        }
        check(learned.model.picks[root.absoluteString] == 5, "successful app opens are learned")
    }

    private static func approvals() {
        let prompt = Control(
            kind: "approval", id: "p", generation: 7, message: "Allow this?", choices: ["once", "deny"])
        for refusal in [true, false] {
            let k = Keyboard()
            k.type("do the task")
            k.submit()
            k.finn.pending = prompt
            k.finn.events.last?(.result("pending", "s", 3))
            if refusal { k.finn.pending = nil }
            k.type("deny")
            k.submit()
            check(
                k.model.answer == prompt.message && k.model.showingAnswer, "pending request remains visible"
            )
            if !refusal {
                check(k.finn.replies == ["deny"], "panel sends deny")
                k.finn.events.last?(.result("Gateway unavailable", nil, 1))
            }
            check(k.model.control == prompt && k.model.query.isEmpty, "failed reply retains blank prompt")
        }
        let delivered = Keyboard()
        delivered.type("do the task")
        delivered.submit()
        delivered.finn.pending = prompt
        delivered.finn.events.last?(.result("pending", "s", 3))
        delivered.type("once")
        delivered.submit()
        delivered.finn.events.last?(.delivered)
        delivered.finn.events.last?(.result("Disconnected", nil, 1))
        check(
            delivered.model.answer.contains("delivered, outcome unknown")
                && delivered.model.control == nil, "confirmed receipt never prompts for a duplicate")
        let refused = Keyboard()
        refused.type("do the task")
        refused.submit()
        refused.finn.pending = prompt
        refused.finn.events.last?(.result("pending", "s", 3))
        refused.type("once")
        refused.submit()
        refused.finn.events.last?(.delivered)
        refused.finn.events.last?(.result("Operation refused", "s", 1))
        check(refused.model.answer == "Operation refused", "known terminal refusal stays visible")
    }

    private static func conversations(_ root: URL) throws {
        let paused = Keyboard([Hit(name: "Notes", kind: .app)])
        let boardDesk = Desk(paused.model)
        paused.type("plan a trip")
        paused.submit()
        paused.finn.events.last?(.result("Book it?", "s", 0))
        paused.type("no")
        boardDesk.newTask()
        boardDesk.select(paused.model)
        paused.submit()
        check(
            paused.finn.questions.last == "no" && paused.finn.sessions.last == "s",
            "reply survives task switch")
        let blocked = Keyboard()
        blocked.type("how do i install node.js")
        blocked.submit()
        check(
            blocked.model.notice == "Press Tab to send this to Finn" && blocked.finn.questions.isEmpty,
            "blocked Return hint")
        for escape in [false, true] {
            let k = Keyboard()
            let text = "compare these two offers"
            k.type(text)
            if escape {
                k.key("\u{1b}", kVK_Escape)
                k.model.reopen()
            } else {
                k.finn.unavailable = true
                k.submit()
            }
            check(k.model.query == text, "keep editable question")
        }
        for stop in [false, true] {
            let k = Keyboard([Hit(name: "Notes", kind: .app)])
            k.type("plan a trip")
            k.submit()
            k.finn.events.last?(.result("Book it?", "s", 0))
            k.type("no")
            k.submit()
            check(k.finn.questions.last == "no" && k.finn.sessions.last == "s", "follow-up uses session")
            if stop { k.model.stop() } else { k.finn.events.last?(.result("Offline", nil, 1)) }
            check(
                k.model.showingAnswer && k.model.answer == "Book it?", "prior answer survives interruption")
        }
        let executable = root.appendingPathComponent("fixture")
        try "#!/bin/sh\necho 'Authentication failed: token=example' >&2\nexit 1\n".write(
            to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let failing = Keyboard(backend: Hermes(executable: executable))
        failing.type("plan a trip")
        failing.submit()
        let deadline = Date().addingTimeInterval(3)
        while failing.model.running && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        check(
            failing.model.answer.contains("Authentication") && !failing.model.answer.contains("example"),
            "safe process failure diagnosis")
        check(failing.model.query == "plan a trip", "process startup failure keeps editable draft")
        let partial = Keyboard()
        partial.type("plan a trip")
        partial.submit()
        partial.finn.events.last?(.delta("Partial text"))
        partial.model.stop()
        check(partial.model.answer == "Partial text", "Stop preserves unflushed output")
    }

    private static func catalog(_ root: URL) throws {
        let fresh = Keyboard()
        let desk = Desk(fresh.model)
        let newApp = root.appendingPathComponent("TravelPlanner.app")
        try FileManager.default.createDirectory(at: newApp, withIntermediateDirectories: true)
        let refresh = desk.watchApplications(roots: [root.path], interval: 0.05)
        defer { refresh.invalidate() }
        let until = Date().addingTimeInterval(2)
        while fresh.model.index.isEmpty && Date() < until {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        fresh.type("travelplanner")
        check(fresh.model.selected?.url?.path == newApp.path, "running desk sees new install")
        let metadata = MetadataFiles()
        let candidates =
            (0..<650).map { "/Documents/report copy \($0).pdf" } + ["/Documents/report.pdf"]
        metadata.fetch = { predicate, _, done in
            done(
                candidates.filter {
                    predicate.evaluate(with: [NSMetadataItemFSNameKey: ($0 as NSString).lastPathComponent])
                })
        }
        let ranked = Keyboard(source: metadata)
        ranked.model.apply(Preferences(include: ["/Documents"]), warning: "")
        ranked.type("report")
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        check(ranked.model.selected?.name == "report.pdf", "exact basename beats newest 650 files")
        for folder in ["Vendor", "Build", "Library", "Target", "Cache", "Pods"] {
            check(
                Search.allowed(URL(fileURLWithPath: "/Users/example/Documents/" + folder + "/guide.pdf")),
                "ordinary folder " + folder)
        }
    }

    private static func everydayKeys() {
        let local = Keyboard()
        for (text, expected) in [
            ("timer 10 minutes", "Start 00:10:00"), ("15km to mi", "9"), ("20% of 85", "17"),
            ("2^10", "1024"), ("github.com", "github.com"), ("lock screen", "Lock Screen"),
        ] {
            local.model.search("")
            local.type(text)
            check(local.model.selected?.name.hasPrefix(expected) == true, "local " + text)
        }
        var locks = 0
        local.model.lockScreen = {
            locks += 1
            return false
        }
        local.submit()
        check(
            locks == 1 && local.model.notice.contains("Accessibility"),
            "lock action handles denied access")
        local.model.search("")
        local.type("2026-12-30")
        check(!local.model.rows.contains { $0.kind == .math }, "date isn't subtraction")
    }

    private static func expiryAndClipboard() {
        let archived = Keyboard()
        let archiveDesk = Desk(archived.model)
        archived.type("plan a trip")
        archived.submit()
        archived.finn.events.last?(.result("Done", "s", 0))
        let hidden = Date()
        archived.model.hide(at: hidden)
        archived.model.reopen(at: hidden.addingTimeInterval(179))
        check(archived.model.canFollowUp, "session available for three minutes")
        archived.model.hide(at: hidden)
        archived.model.reopen(at: hidden.addingTimeInterval(181))
        check(
            archived.model.canFollowUp && archiveDesk.active.fieldOnly
                && archiveDesk.models.contains { $0.answer == "Done" },
            "returning to search keeps the underlying thread resumable")
        let unseen = Keyboard([Hit(name:"Calculator",kind:.app)])
        let unseenDesk = Desk(unseen.model)
        unseen.type("draft an outline")
        unseen.submit()
        unseen.model.hide()
        unseen.finn.events.last?(.result("Ready", "s", 0))
        unseen.model.reopen(at: Date().addingTimeInterval(181))
        check(
            unseenDesk.active === unseen.model && unseen.model.answer == "Ready",
            "unread result survives expiry")
        unseen.type("ca")
        check(unseen.model.inConversation && unseen.model.replying && unseen.model.rows.isEmpty,
              "ca under an unread answer never becomes Calculator after timeout")
        unseen.submit()
        check(unseen.finn.sessions == [nil,"s"] && unseen.finn.questions.last == "ca",
              "Return after timeout continues the original chat")
        let pending = Keyboard()
        let pendingDesk = Desk(pending.model)
        pending.type("organize documents")
        pending.submit()
        pending.finn.pending = Control(
            kind: "approval", id: "p", generation: 7, message: "Proceed?", choices: ["once", "deny"])
        pending.finn.events.last?(.result("pending", "s", 3))
        pending.type("once")
        pending.model.hide()
        pending.model.reopen(at: Date().addingTimeInterval(181))
        check(
            pendingDesk.active === pending.model && pending.model.control != nil
                && pending.model.query.isEmpty && pending.finn.replies.isEmpty,
            "pending decision survives expiry with a blank field")
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("sample", forType: .string)
        check(LocalState.readClip(from: board)?.0 == "sample", "ordinary clipboard read")
        board.setData(Data(), forType: .init("org.nspasteboard.ConcealedType"))
        check(LocalState.readClip(from: board) == nil, "concealed clipboard refused at read")
        let clips = LocalState()
        var count = 0
        clips.history(true, count: { count }, read: { ("sample", ["org.nspasteboard.ConcealedType"]) })
        count += 1
        clips.monitor?.fire()
        check(clips.clips.isEmpty, "private clipboard event never retained")
        clips.history(false)
    }
}

extension Tests {
    private static func messageFindChecks() throws {
        let k = Keyboard()
        let desk = Desk(k.model)
        desk.display = { k.panel.bind($0) }
        desk.local.messagesReader = { _ in }
        func history(_ id:Int,_ text:String) -> ThreadHistory {
            let native = NativeMessage(id:id,outgoing:false,date:123,read:nil,delivery:nil,edited:false,
                                       reply:nil,badges:"",files:[])
            return ThreadHistory(session:"dm",source:"photon",turns:[.init(question:"",answer:text,pair:nil,native:native)],
                                 imessage:true,lastRow:id,nativeChat:7,recipient:"+10000000001")
        }
        k.finn.readHistory = { _,done in done(history(400,"Today")) }
        k.finn.readPage = { boundary in boundary == 112 ? history(102,"Meet at the cafe.") : nil }
        desk.messageFinn()
        let m = desk.active
        m.editField("An unsent thought")
        m.answerOffset = 24
        func find() {
            _ = k.panel.performKeyEquivalent(with:NSEvent.keyEvent(with:.keyDown,location:.zero,
                modifierFlags:.command,timestamp:0,windowNumber:k.panel.windowNumber,context:nil,
                characters:"f",charactersIgnoringModifiers:"f",isARepeat:false,keyCode:UInt16(kVK_ANSI_F))!)
        }
        find()
        check(m.messageFind != nil && !m.findMode,"Command F scopes to the linked conversation")
        var callbacks = [(MessageMatches?) -> Void]()
        k.finn.onFind = { _,callback in callbacks.append(callback) }
        func type(_ text:String) {
            m.findInMessages(text)
            RunLoop.main.run(until:Date().addingTimeInterval(0.24))
        }
        let result = MessageMatches(chat:7,hits:[
            .init(id:123,before:133,outgoing:true,excerpt:"Which cafe?",date:1800000000),
            .init(id:102,before:112,outgoing:false,excerpt:"Meet at the cafe.",date:1799999800)
        ],more:false)
        type("stale")
        type("cafe")
        guard callbacks.count == 2 else { check(false,"search reader called twice"); return }
        callbacks[1](result)
        callbacks[0](nil)
        check(m.messageFind?.results.count == 2 && m.messageFind?.failure == nil,"stale response discarded")
        guard let watched = m.visibleMessages else { check(false,"watch visible hits"); return }
        m.invalidateVisibleMessages(watched,refresh:true)
        check(m.messageFind?.results.isEmpty == true && m.query == "An unsent thought","stale excerpts immediately removed")
        RunLoop.main.run(until:Date().addingTimeInterval(0.24))
        callbacks.last?(result)
        m.invalidateVisibleMessages(watched,refresh:false)
        check(m.messageFind?.results.count == 2,"late observer cannot clear newer results")
        try Proof.render(m,"find-conversation")
        check(m.messageFind?.results.count == 2 && !m.messageFind!.busy,"focus does not reissue a completed search")
        k.keyWithoutSyncForChat("\u{1b}",kVK_Escape)
        check(m.messageFind == nil,"Escape exits message find")
        check(m.query == "An unsent thought","cancel preserves message draft")
        check(m.answerOffset == 24,"cancel preserves conversation position")
        find()
        type("cafe")
        callbacks.last?(result)
        k.keyWithoutSyncForChat("\r",kVK_Return)
        check(m.messageFind?.failure != nil && m.answer == "Today","vanished message doesn't replace conversation")
        type("cafe")
        callbacks.last?(result)
        k.keyWithoutSyncForChat("\u{f701}",kVK_DownArrow)
        k.keyWithoutSyncForChat("\r",kVK_Return)
        check(m.messageFind == nil && m.pageBoundary == 112 && m.scrollToTurn == m.answerID &&
              m.answer == "Meet at the cafe." && m.query == "An unsent thought","Return jumps to verified older message")
        check(k.finn.homeSends.isEmpty && k.finn.questions.isEmpty,"local search never sends the draft or search term")
        k.finn.readPage = { _ in
            let turns = (1...110).map { index in
                history(index,index == 102 ? "Meet at the cafe." : "Example message " + String(index)).turns[0]
            }
            return ThreadHistory(session:"dm",source:"photon",turns:turns,imessage:true,
                                 lastRow:110,nativeChat:7,recipient:"+10000000001")
        }
        find()
        type("cafe")
        callbacks.last?(result)
        m.jumpToMatch(1)
        try Proof.render(m,"find-jump",height:320)
        check(m.scrollToTurn == m.transcript.first(where:{ $0.native?.id == 102 })?.id,"jump targets an older bubble inside a long page")
        k.finn.readNewer = { anchor in
            guard anchor == 112 else { return nil }
            let turns = (112...231).map { history($0,"Next message " + String($0)).turns[0] }
            return ThreadHistory(session:"dm",source:"photon",turns:turns,imessage:true,lastRow:231,nativeChat:7,
                                 recipient:"+10000000001",pageBoundary:232,resumeRow:112)
        }
        m.newerMessages()
        check(m.pageBoundary == 232 && m.resumeAt == m.transcript.first?.id && m.scrollToTurn == nil &&
              m.transcript.first?.answer == "Next message 112","newer after search moves one contiguous page")
        try Proof.render(m,"newer-page",height:320)
        m.newerMessages()
        check(m.pageBoundary == 232 && m.notice.contains("Try Latest") &&
              m.resumeAt == m.transcript.first?.id && m.query == "An unsent thought",
              "missing forward anchor keeps the visible page, position and draft")
        _ = k.panel.performKeyEquivalent(with:NSEvent.keyEvent(with:.keyDown,location:.zero,
            modifierFlags:.command,timestamp:0,windowNumber:k.panel.windowNumber,context:nil,
            characters:"\u{f701}",charactersIgnoringModifiers:"\u{f701}",isARepeat:false,keyCode:UInt16(kVK_DownArrow))!)
        check(m.pageBoundary == 0 && m.answer == "Today" && m.query == "An unsent thought",
              "Command Down returns to latest without sending the draft")
        find()
        type("another")
        m.hide()
        callbacks.last?(result)
        check(m.messageFind == nil,"hiding clears private results even after late response")
    }
}

extension Tests {
    private static func scrollHistoryChecks() throws {
        let k = Keyboard()
        let desk = Desk(k.model)
        desk.display = { k.panel.bind($0) }
        desk.local.messagesReader = { _ in }
        func page(_ start:Int, boundary:Int) -> ThreadHistory {
            let rows = (start..<(start+120)).map { i -> ThreadHistory.Turn in
                let edge = i == 201 || i == 216
                let native = NativeMessage(id:i,outgoing:edge,date:Double(i),read:nil,delivery:nil,
                                           edited:false,reply:nil,badges:"",files:[])
                let text = "Example message \(i)"
                return .init(question:edge ? text : "",answer:edge ? "" : text,pair:nil,native:native)
            }
            return ThreadHistory(session:"dm",source:"photon",turns:rows,imessage:true,lastRow:start+119,
                                 nativeChat:1,recipient:"+10000000001",more:true,cursor:start,
                                 pageBoundary:boundary,resumeRow:start)
        }
        k.finn.readHistory = { _,done in done(page(201,boundary:0)) }
        desk.messageFinn()
        let model = desk.active
        func checkAnchor(_ name:String, top:Bool) throws {
            for theme in ["light","dark"] {
                let url = URL(fileURLWithPath:"dist/proof/\(name)-\(theme).png")
                let image = NSBitmapImageRep(data:try Data(contentsOf:url))!
                let scale = image.pixelsWide / model.preferences.width
                var hits = 0
                for x in stride(from:image.pixelsWide-125*scale,to:image.pixelsWide-30*scale,by:4) {
                    for y in stride(from:(top ? 39 : 194)*scale,to:(top ? 74 : 229)*scale,by:4) {
                        let c = image.colorAt(x:x,y:y)!.usingColorSpace(.sRGB)!
                        if c.blueComponent > c.redComponent+0.4 { hits += 1 }
                    }
                }
                check(hits>160,"rendered shared bubble stays at expected edge: "+name+" "+theme)
            }
        }
        let anchor = model.transcript.first!.id
        model.editField("Keep my draft")
        var requests = [(Int,Int,(ThreadHistory?) -> Void)]()
        k.finn.deferredPage = { requests.append(($0,$1,$2)) }
        model.scrollHistory(from:100,to:75,remaining:900,viewport:264,firstHeight:39,lastHeight:39)
        model.scrollHistory(from:0,to:0,remaining:900,viewport:264,firstHeight:39,lastHeight:39)
        model.scrollHistory(from:0,to:500,remaining:0,viewport:264,firstHeight:39,lastHeight:39)
        check(requests.isEmpty,"layout, middle and newest edge cannot request history")
        model.scrollHistory(from:100,to:0,remaining:900,viewport:264,firstHeight:39,lastHeight:39)
        model.scrollHistory(from:100,to:0,remaining:900,viewport:264,firstHeight:39,lastHeight:39)
        guard let first = requests.first else { check(false,"scrolling up requests older history"); return }
        check(requests.count == 1 && first.0 > 201 && first.0 < 250 && first.1 == 0,"bounded overlapping read, once")
        first.2(page(first.0-120,boundary:first.0))
        check(model.resumeAt == anchor && model.transcript.contains(where:{$0.id == anchor}) &&
              model.query == "Keep my draft","older history retains the leading bubble and draft")
        check(abs(model.resumeAnchor.y * 225 - 39) < 0.01,"top anchor reserves the space occupied by the older button")
        try Proof.render(model,"scroll-older",height:320)
        try checkAnchor("scroll-older",top:true)
        let bottom = model.answerID
        model.scrollHistory(from:300,to:600,remaining:0,viewport:264,firstHeight:39,lastHeight:39)
        guard requests.count == 2 else { check(false,"scrolling down requests newer history"); return }
        let newer = requests[1]
        check(newer.0 == 0 && newer.1 == 201,"forward window overlaps the same rows")
        newer.2(page(201,boundary:0))
        check(model.resumeAt == bottom && model.pageBoundary == 0 && model.watchedSession == "dm",
              "moving forward resumes live observation at the previous trailing bubble")
        check(abs((1-model.resumeAnchor.y) * 225 - 35) < 0.01,"bottom anchor reserves newer controls")
        try Proof.render(model,"scroll-newer",height:320)
        try checkAnchor("scroll-newer",top:false)
        model.scrollHistory(from:200,to:0,remaining:900,viewport:264,firstHeight:39,lastHeight:39)
        model.cancelScrollHistory()
        requests.last?.2(page(first.0-120,boundary:first.0))
        check(model.pageBoundary == 0 && model.query == "Keep my draft","reversed scroll discards a late result")
        model.scrollHistory(from:200,to:0,remaining:900,viewport:264,firstHeight:39,lastHeight:39)
        requests.last?.2(page(1,boundary:first.0))
        check(model.pageBoundary == 0 && model.answer == "Example message 320","missing shared anchor leaves the page unchanged")
        model.scrollHistory(from:200,to:0,remaining:900,viewport:264,firstHeight:39,lastHeight:39)
        model.hide()
        requests.last?.2(page(first.0-120,boundary:first.0))
        check(model.pageBoundary == 0 && k.finn.homeSends.isEmpty,"closing cancels a pending scroll without sending")
    }
}

extension Tests {
    private static func arrivalChecks() throws {
        let k = Keyboard()
        let desk = Desk(k.model)
        desk.local.messagesReader = { _ in }
        func page(_ start:Int,_ end:Int,boundary:Int,resume:Int? = nil) -> ThreadHistory {
            let turns = (start...end).map { i -> ThreadHistory.Turn in
                let item = NativeMessage(id:i,outgoing:false,date:Double(i),read:nil,delivery:nil,
                                         edited:false,reply:nil,badges:"",files:[])
                return .init(question:"",answer:"Example message \(i)",pair:nil,native:item)
            }
            return ThreadHistory(session:"dm",source:"photon",turns:turns,imessage:true,lastRow:end,
                                 nativeChat:1,recipient:"+10000000001",pageBoundary:boundary,resumeRow:resume)
        }
        k.finn.readHistory = { _,done in done(page(1,120,boundary:0)) }
        desk.messageFinn()
        let m = desk.active
        let view = m.historyViewport
        let original = m.transcript.map(\.id)
        m.answerOffset = 320
        m.editField("Keep my draft")
        k.finn.readHeld = { row in
            check(row == 120,"freeze after the last observed row")
            return page(1,120,boundary:121)
        }
        m.restoreThread("dm",refresh:true)
        check(m.historyViewport == view && m.answerOffset == 320 && m.transcript.map(\.id) == original,
              "arrival leaves view, offset and bubble identities intact")
        check(m.firstArrival == 121 && m.watchingPast == 1 && m.watchedSession == nil,"arrival marker watches the held page")
        try Proof.render(m,"new-messages",height:320)
        k.finn.readNewer = { first in
            check(first == 121,"jump begins at first new message")
            return page(121,240,boundary:241,resume:121)
        }
        m.showNewMessages()
        check(m.resumeAt == m.transcript.first?.id && m.transcript.first?.native?.id == 121 && !m.hasNewMessages,
              "jump opens at first new text even for bursts longer than a page")
        check(m.query == "Keep my draft" && k.finn.homeSends.isEmpty,"jump never sends a draft")
        check(m.arrivalWatch?.floor == 240,"next notice starts after the page just opened")
        k.finn.readHistory = { _,done in done(page(131,250,boundary:0)) }
        m.newerMessages(latest:true)
        check(m.answer == "Example message 250" && m.watchedSession == "dm" && m.answerOffset == nil,
              "latest follows live messages again")
        m.answerOffset = 264
        m.hide()
        desk.newTask()
        k.finn.readHeld = { row in
            check(row == 250,"reopen uses the last observed native row")
            return page(131,250,boundary:251)
        }
        k.finn.readHistory = { _,done in done(page(201,320,boundary:0)) }
        desk.messageFinn()
        check(m.answerOffset == 264 && m.firstArrival == 251 && m.pageBoundary == 251 &&
              m.answer == "Example message 250","returning from search preserves reading position with new arrivals")
        let file = URL(fileURLWithPath:FileManager.default.currentDirectoryPath).appendingPathComponent("Assets/AppIcon.png")
        m.attachFiles([file])
        m.editField("Keep this caption")
        m.hide()
        desk.newTask()
        k.finn.readPage = { boundary in boundary == 251 ? page(131,250,boundary:251) : nil }
        desk.messageFinn()
        check(m.query == "Keep this caption" && m.outgoingImages.first?.url == file,
              "reopening a hidden attachment retains caption and file")
        check(m.pageBoundary == 251 && m.answerOffset == 264 && m.firstArrival == 251,
              "second reopen stays on the anchored page")
        m.back()
        var stale: ((ThreadHistory?) -> Void)?
        k.finn.deferredPage = { _,_,done in stale = done }
        m.restoreThread("dm",before:251)
        m.hide()
        desk.newTask()
        k.finn.deferredPage = nil
        desk.messageFinn()
        let retained = m.answerID
        stale?(page(11,130,boundary:251))
        check(m.answerID == retained && m.answer == "Example message 250" && m.query == "Keep this caption",
              "an older read cannot overwrite the reopened conversation")
        check(k.finn.homeSends.isEmpty && k.finn.questions.isEmpty,"no send during any reopen")
        let domain = "FlightdeckTests.reading." + UUID().uuidString
        let prefs = UserDefaults(suiteName:domain)!
        defer { prefs.removePersistentDomain(forName:domain) }
        func launch() -> Desk {
            let next = Desk(Model(index:[],backend:k.finn,files:FakeFiles(),defaults:prefs))
            next.local.messagesReader = { _ in }
            return next
        }
        k.finn.readHistory = { _,done in done(page(1,120,boundary:0)) }
        let initial = launch()
        initial.messageFinn()
        initial.active.answerOffset = 440
        initial.active.editField("Private draft stays off disk")
        initial.active.saveReadingPosition()
        let stored = prefs.data(forKey:Model.positionKey) ?? Data()
        let keys = (try JSONSerialization.jsonObject(with:stored) as? [String:Any]) ?? [:]
        check(Set(keys.keys) == ["chat","boundary","watermark","row","offset","alignment"]
              && keys.values.allSatisfy { $0 is NSNumber },"reading bookmark only stores numeric position metadata")
        k.finn.readHeld = { floor in
            check(floor == 120,"cold open keeps the previous high water mark")
            return page(1,120,boundary:121)
        }
        let relaunched = launch()
        check(relaunched.active.nativeChat == nil && relaunched.active.query.isEmpty,"cold launcher stays private")
        relaunched.messageFinn()
        let restored = relaunched.active
        check(restored.answerOffset == 440 && restored.firstArrival == 121 && restored.pageBoundary == 121 &&
              restored.query.isEmpty && restored.answer == "Example message 120","relaunch resumes before arrivals without storing draft")
        try Proof.render(restored,"resume-reading",height:320)
        restored.saveReadingPosition()
        let earlier = launch()
        k.finn.readPage = { _ in page(1,120,boundary:121) }
        earlier.messageFinn()
        check(earlier.active.pageBoundary == 121 && earlier.active.answerOffset == 440 &&
              earlier.active.arrivalWatch?.floor == 120,"relaunch while reading older messages keeps boundary")
        earlier.active.saveReadingPosition()
        k.finn.readPage = { _ in nil }
        k.finn.readHistory = { _,done in done(page(201,320,boundary:0)) }
        let mismatched = launch()
        k.finn.readPage = { _ in
            var other = page(1,120,boundary:121)
            other.nativeChat = 3
            return other
        }
        mismatched.messageFinn()
        check(mismatched.active.nativeChat == 1 && mismatched.active.answer == "Example message 320"
              && mismatched.active.answerOffset == nil,"a different native chat cannot inherit the bookmark")
        earlier.active.saveReadingPosition()
        k.finn.readPage = { _ in nil }
        let gone = launch()
        gone.messageFinn()
        check(gone.active.pageBoundary == 0 && gone.active.answer == "Example message 320" &&
              gone.active.savedReadingPosition == nil,"deleted reading anchor falls back to verified latest history")
        gone.active.answerOffset = 202
        gone.active.saveReadingPosition()
        gone.newTask()
        gone.clearFinished()
        check(prefs.data(forKey:Model.positionKey) == nil,"clearing Activity forgets the reading bookmark")
        earlier.newTask()
        earlier.messageFinn()
        check(earlier.active.pageBoundary == 0 && earlier.active.answer == "Example message 320",
              "missing page while the app is running returns to verified live history")
        check(k.finn.homeSends.isEmpty && k.finn.questions.isEmpty,"only local reads during relaunch")


    }
}

extension Tests {
    private static func deliveryRecovery(_ root:URL) throws {
        let executable = root.appendingPathComponent("message-adapter")
        func frames(_ body:String) throws -> [Event] {
            try ("#!/bin/sh\ncat >/dev/null\n" + body + "\n").write(to:executable,atomically:true,encoding:.utf8)
            try FileManager.default.setAttributes([.posixPermissions:0o700],ofItemAtPath:executable.path)
            var events = [Event]()
            let stop = try Hermes(executable:nil).postMessage(executable,arguments:[],input:Data("{}".utf8)) { events.append($0) }
            defer { stop() }
            let deadline = Date().addingTimeInterval(2)
            while Date() < deadline && !events.contains(where:{ if case .result = $0 { return true }; return false }) {
                RunLoop.main.run(until:Date().addingTimeInterval(0.01))
            }
            RunLoop.main.run(until:Date().addingTimeInterval(0.08))
            return events
        }
        let success = try frames(#"echo '{"type":"delivered"}'; echo '{"type":"result","exit_code":0,"text":""}'"#)
        check(success == [.delivered,.result("",nil,0)],"successful send produces one terminal result")
        for body in ["exit 1", "printf 'incomplete'", #"echo '{"type":"delivered"}'; exit 1"#] {
            let result = try frames(body)
            guard case .result(_,_,4) = result.last else { check(false,"broken handoff is always uncertain"); continue }
        }
        let k = Keyboard()
        let desk = Desk(k.model)
        desk.local.messagesReader = { _ in }
        k.finn.readHistory = { _,done in
            done(ThreadHistory(session:"dm",source:"photon",turns:[],imessage:true,nativeChat:1,recipient:"+10000000001"))
        }
        desk.messageFinn()
        let m = desk.active
        m.editField("First text")
        m.enter()
        let failed = k.finn.events.last
        m.editField("Still writing")
        failed?(.result("Nothing sent",nil,1))
        guard let old = m.outbox.first else { check(false,"retain rejected text alongside draft"); return }
        check(old.canRetry && old.issue?.reason == "Nothing sent" && m.notice.isEmpty,
              "definite rejection has one local explanation and is retryable")
        try Proof.render(m,"retry-message")
        m.retryMessage(old.id)
        m.retryMessage(old.id)
        failed?(.delivered)
        check(k.finn.homeSends == ["First text","First text"] && m.query == "Still writing" &&
              m.outbox.count == 1 && !m.outbox[0].submitted,"explicit retry is one-shot and keeps new draft")
        k.finn.events.last?(.result("Check Messages",nil,4))
        guard let uncertain = m.outbox.first else { check(false,"retain uncertain message"); return }
        try Proof.render(m,"uncertain-message")
        m.retryMessage(uncertain.id)
        check(!uncertain.canRetry && k.finn.homeSends.count == 2,"uncertain send never retries")
        let file = root.appendingPathComponent("retry.txt")
        try Data("original".utf8).write(to:file)
        m.attachFiles([file])
        m.enter()
        m.editField("New draft")
        k.finn.events.last?(.result("Refused",nil,1))
        try Data("changed".utf8).write(to:file,options:.atomic)
        if let fileID = m.outbox.last?.id { m.retryMessage(fileID) }
        check(k.finn.homeSends.count == 3 && m.query == "New draft" && m.notice.contains("changed"),
              "retry refuses a changed file without replacing a new draft")
    }
}

extension Tests {
    private static func exportChecks(_ root:URL) throws {
        let k = Keyboard()
        let desk = Desk(k.model)
        desk.local.messagesReader = { _ in }
        let photo = root.appendingPathComponent("Shared photo (2) 📸.png")
        let document = root.appendingPathComponent("Shared document.txt")
        let sample = URL(fileURLWithPath:FileManager.default.currentDirectoryPath).appendingPathComponent("Assets/AppIcon.png")
        try FileManager.default.copyItem(at:sample,to:photo)
        try Data("Test file".utf8).write(to:document)
        let snapshot = TrayAsset.snapshot(photo)!
        // Python Path.as_uri escapes parentheses that Foundation can leave literal.
        let encodedURL = URL(string:photo.absoluteString.replacingOccurrences(of:"(",with:"%28")
            .replacingOccurrences(of:")",with:"%29"))!
        let image = NativeMessage.Part(photo:0,asset:TrayAsset(url:encodedURL,inode:snapshot.inode,
            size:snapshot.size,seconds:snapshot.seconds,nanos:snapshot.nanos))
        let file = NativeMessage.Part(file:0,asset:TrayAsset.snapshot(document),attachmentID:21)
        var item = NativeMessage(parts:[image,file],id:17,outgoing:false,date:999,read:nil,delivery:nil,
            edited:false,reply:nil,badges:"",files:[.init(name:"Shared document.txt",mime:"text/plain",path:document.path)])
        item.revision = 0
        k.finn.readHistory = { _,done in
            done(ThreadHistory(session:"dm",source:"photon",turns:[
                .init(question:"",answer:"",pair:nil,images:[photo.path],native:item)
            ],imessage:true,nativeChat:1,recipient:"+10000000001"))
        }
        desk.messageFinn()
        let m = desk.active
        m.editField("Unsent draft")
        let turn = m.currentExchange
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        func pump(_ ready:()->Bool) {
            let deadline = Date().addingTimeInterval(2)
            while !ready() && Date() < deadline { RunLoop.main.run(until:Date().addingTimeInterval(0.01)) }
        }
        var copied:Bool?
        m.copyMessageAsset(turn,part:image,to:board) { copied = $0 }
        pump { copied != nil }
        let bytes = try Data(contentsOf:photo)
        check(copied == true && board.data(forType:.png) == bytes,"copy received photo as original image data")
        copied = nil
        m.copyMessageAsset(turn,part:file,to:board) { copied = $0 }
        pump { copied != nil }
        check(copied == true && board.string(forType:.fileURL) == document.absoluteString,"copy exact document URL")
        copied = nil
        m.copyMessageAsset(turn,part:image,to:board) { copied = $0 }
        board.clearContents()
        board.setString("More recent copy",forType:.string)
        pump { copied != nil }
        check(copied == false && board.string(forType:.string) == "More recent copy","late image preparation never replaces a newer copy")
        let provider = m.dragMessageAsset(turn,part:image)
        var dragged:Bool?
        func requestPhoto() {
            dragged = nil
            provider.loadFileRepresentation(forTypeIdentifier:"public.png") { url,error in
                let valid = error == nil && url.flatMap { try? Data(contentsOf:$0) } == bytes
                DispatchQueue.main.async { dragged = valid }
            }
            pump { dragged != nil }
        }
        requestPhoto()
        check(dragged == true && image.asset?.current == true,"drag exports photo data and keeps original intact")
        try Data("replacement".utf8).write(to:photo,options:.atomic)
        requestPhoto()
        check(dragged == false,"late drag refuses a replacement at the same path")
        copied = nil
        m.copyMessageAsset(turn,part:image,to:board) { copied = $0 }
        check(copied == false && board.string(forType:.string) == "More recent copy","stale copy leaves clipboard intact")
        m.previewMessageAttachment(turn,part:file)
        guard let watch = m.visibleMessages else { check(false,"Quick Look has a message guard"); return }
        check(m.preview == document && watch.attachment?.id == 21,"Quick Look binds to original attachment")
        m.back()
        m.previewMessageAttachment(turn,part:file)
        m.invalidateVisibleMessages(watch,refresh:true)
        check(m.preview == document,"stale observer does not close a newer preview")
        item.retracted = true
        if let latest = m.visibleMessages { m.invalidateVisibleMessages(latest,refresh:true) }
        check(m.preview == nil && m.visibleMessages == nil,"retraction dismisses Quick Look")
        check(m.messageAsset(turn,part:file) == nil,"retraction invalidates an open attachment menu")
        check(m.query == "Unsent draft" && k.finn.homeSends.isEmpty && k.finn.questions.isEmpty,"export leaves composer untouched")
    }
}

extension Tests {
    static func contactActions() throws {
        let k = Keyboard()
        let desk = Desk(k.model)
        desk.local.messagesReader = { _ in }
        let contact = "📞 Call (415) 555-0123 or write a+filters@example.org.\n\nMeet at 1 Apple Park Way, Cupertino, CA 95014."
        var body = contact
        var native = NativeMessage(id:22,outgoing:false,date:100,read:nil,delivery:nil,
                                   edited:false,reply:nil,badges:"",files:[])
        k.finn.readHistory = { _,done in
            done(ThreadHistory(session:"dm",source:"photon",turns:[
                .init(question:"",answer:body,pair:nil,native:native)
            ],imessage:true,nativeChat:7,recipient:"+10000000001"))
        }
        desk.messageFinn()
        let model = desk.active
        var opened = [URL]()
        model.openDestination = { opened.append($0); return true }
        model.editField("Still writing")
        let turn = model.currentExchange
        let links = Results.messageLinks(contact)
        guard links.map(\.kind) == [.phone,.email,.address] else {
            check(false,"recognize phone, email and street in the same bubble"); return
        }
        check(links.allSatisfy { (contact as NSString).substring(with:$0.range) == $0.label },
              "native link ranges retain emoji and punctuation")
        try Proof.render(model,"message-contacts")
        check(opened.isEmpty,"rendering contact actions never opens an app")
        model.openMessageContact(links[0],in:turn)
        model.openMessageContact(links[0],in:turn,message:true)
        model.openMessageContact(links[1],in:turn)
        model.openMessageContact(links[2],in:turn)
        check(opened.prefix(3).map(\.absoluteString) == ["tel:4155550123","sms:4155550123","mailto:a+filters@example.org"],
              "contact actions target only the visible address")
        check(opened.count == 4 && opened.last?.scheme == "maps" &&
              URLComponents(url:opened.last!,resolvingAgainstBaseURL:false)?.queryItems == [URLQueryItem(name:"q",value:links[2].label)],
              "Maps receives only the selected address")
        body = "Updated number: 415-555-0199"
        model.restoreThread("dm")
        model.openMessageContact(links[0],in:turn)
        body = contact
        native.retracted = true
        model.restoreThread("dm")
        model.openMessageContact(links[1],in:turn)
        check(opened.count == 4 && model.query == "Still writing" && k.finn.questions.isEmpty && k.finn.homeSends.isEmpty,
              "edited and unsent actions are rejected, draft and conversation stay local")
        for value in ["123-45-6789","4242 4242 4242 4242","2026-12-30","12345678",
                      "mailto:a@example.org?bcc=other@example.org","tel:1234567890;ext=100",
                      "https://user:pass@example.org","file:///private/secret"] {
            check(Results.messageLinks(value).isEmpty,"reject unsafe or ambiguous contact input")
        }
        let international = Results.messageLinks("☎️ +44 20 7946 0958")
        check(international.first?.messageURL?.absoluteString == "sms:+442079460958","preserve international prefix")
        let web = Results.messageLinks("Read https://example.org/a/800-555-0123 then https://example.org/b")
        check(web.map(\.kind) == [.web,.web],"numbers inside web links are not separate calls")
    }
}

extension Tests {
    private final class SilentPlayer: ClipPlayer {
        var duration = 12.0
        var currentTime = 0.0
        var isPlaying = false
        var starts = 0
        func play() -> Bool { starts += 1; isPlaying = true; return true }
        func pause() { isPlaying = false }
        func stop() { isPlaying = false; currentTime = 0 }
    }

    private final class TestRecorder: VoiceRecorder {
        var currentTime: TimeInterval = 0
        var durations = [TimeInterval]()
        var pauses = 0
        var stops = 0
        var power: Float = -50
        func record(forDuration duration:TimeInterval) -> Bool { durations.append(duration); return true }
        func pause() { pauses += 1 }
        func stop() { stops += 1 }
        func updateMeters() {}
        func averagePower(forChannel channelNumber:Int) -> Float { power }
    }

    private static func audioChecks(_ root:URL) throws {
        let url = root.appendingPathComponent("fixture.wav")
        do {
            let format = AVAudioFormat(standardFormatWithSampleRate:8000,channels:1)!
            let file = try AVAudioFile(forWriting:url,settings:format.settings)
            let buffer = AVAudioPCMBuffer(pcmFormat:format,frameCapacity:96000)!
            buffer.frameLength = 96000
            let data = buffer.floatChannelData![0]
            for i in 0..<96000 { data[i] = 0 }
            for i in 0..<40 { data[i*2400] = Float((i*17)%23)/23 }
            try file.write(from:buffer)
        }
        let asset = TrayAsset.snapshot(url)!
        guard let overview = AudioOverview.read(asset) else { check(false,"read offline waveform"); return }
        check(overview.peaks.count == 40 && overview.peaks.first == 0 && overview.peaks.max() == 1,
              "audio bars reflect actual samples, including silence")
        check(overview.duration == 12 && AudioOverview.time(overview.duration) == "0:12" &&
              AudioOverview.time(61) == "1:01","recording duration and minute rollover")
        let k = Keyboard()
        let desk = Desk(k.model)
        desk.local.messagesReader = { _ in }
        let part = NativeMessage.Part(file:0,asset:asset)
        func recording(_ id:Int, outgoing:Bool) -> ThreadHistory.Turn {
            let info = NativeMessage(parts:[part],id:id,outgoing:outgoing,date:Double(id),read:nil,
                delivery:nil,edited:false,reply:nil,badges:"",
                files:[.init(name:"fixture.wav",mime:"audio/wav",path:url.path)])
            return .init(question:"",answer:"",pair:nil,native:info)
        }
        k.finn.readHistory = { _,done in
            done(ThreadHistory(session:"dm",source:"photon",turns:[recording(1,outgoing:true),
                recording(2,outgoing:false)],imessage:true,nativeChat:1,recipient:"+10000000001"))
        }
        desk.messageFinn()
        let m = desk.active
        m.editField("Still writing")
        let playback = m.messageAudio
        let first = MessageAudio.Clip(turn:m.answerID,asset:asset)
        let second = MessageAudio.Clip(turn:m.transcript[0].id,asset:asset)
        var callbacks = [(ClipPlayer?)->Void]()
        var failures = 0
        playback.prepare = { _,done in callbacks.append(done) }
        func press(_ clip:MessageAudio.Clip,at:Double=0) {
            playback.toggle(clip,start:at,valid:{ !m.hidden },failed:{ failures += 1 })
        }
        try Proof.render(m,"voice-bubbles")
        check(callbacks.isEmpty,"drawing audio never starts playback")
        let a = SilentPlayer(), b = SilentPlayer()
        press(first)
        press(second,at:0.25)
        callbacks[0](a)
        callbacks[1](b)
        check(a.starts == 0 && b.isPlaying && b.currentTime == 3,"only newest clip starts at selected position")
        press(second)
        playback.seek(0.5)
        check(!b.isPlaying && b.currentTime == 6,"seek while paused stays paused")
        press(second)
        check(b.isPlaying && b.currentTime == 6,"resume without restarting")
        press(first)
        check(!b.isPlaying,"switching recordings stops prior playback")
        callbacks[2](a)
        k.finn.readHistory = { _,done in
            done(ThreadHistory(session:"dm",source:"photon",turns:[recording(1,outgoing:true),
                recording(2,outgoing:false),recording(3,outgoing:false)],imessage:true,nativeChat:1,recipient:"+10000000001"))
        }
        m.restoreThread("dm")
        check(a.isPlaying && playback.clip == first && m.query == "Still writing",
              "new arrivals keep playing the same recording without changing the draft")
        a.isPlaying = false
        playback.update()
        check(playback.clip == nil && playback.progress == 0,"natural completion resets playback")
        press(first)
        m.hide()
        callbacks[3](a)
        check(!a.isPlaying && !playback.playing && failures == 0,"late preparation cannot play after close")
        m.reopen(fromLauncher:false)
        press(first)
        callbacks[4](a)
        m.hide()
        check(!a.isPlaying && playback.clip == nil,"closing stops active playback")
        m.reopen(fromLauncher:false)
        press(first)
        callbacks[5](a)
        playback.retainOnlyVisible([m.currentExchange])
        check(!a.isPlaying && playback.clip == nil,"removed recording stops even if the same file appears elsewhere")
        try Data("replaced".utf8).write(to:url,options:.atomic)
        check(AudioOverview.read(asset) == nil,"replaced audio never decodes")
        try voiceReviewChecks(root)

        check(k.finn.homeSends.isEmpty && k.finn.questions.isEmpty,"listening never sends")
    }
}

extension Tests {
    private static func voiceReviewChecks(_ root:URL) throws {
        let k = Keyboard()
        let desk = Desk(k.model)
        desk.display = { k.panel.bind($0) }
        desk.local.messagesReader = { _ in }
        k.finn.readHistory = { _,done in
            done(ThreadHistory(session:"dm",source:"photon",turns:[],imessage:true,nativeChat:7,recipient:"+10000000001"))
        }
        desk.messageFinn()
        let m = desk.active
        m.editField("Here’s the recording")
        let voice = VoiceDraft()
        let device = TestRecorder()
        m.voice = voice
        voice.owner = m
        voice.begin(device)
        for i in 1...48 {
            device.currentTime = Double(i)/4
            device.power = -Float(i*17%50)
            voice.sample()
        }
        check(voice.levels.count == 32 && voice.elapsed == 12,"meter holds a bounded recording history")
        try Proof.render(m,"voice-recording")
        k.keyWithoutSyncForChat(" ", kVK_Space)
        check(device.pauses == 1 && voice.phase == .paused,"Space pauses the recorder")
        try Proof.render(m,"voice-paused")
        k.keyWithoutSyncForChat(" ", kVK_Space)
        check(device.durations == [120,108] && voice.phase == .recording,"resume preserves remaining time")
        k.keyWithoutSyncForChat("\r",kVK_Return)
        k.keyWithoutSyncForChat("\r",kVK_Return)
        check(device.stops == 1 && voice.phase == .finishing && k.finn.homeSends.isEmpty,
              "Return finishes once without sending")
        voice.cancel()
        let limited = VoiceDraft()
        let longTake = TestRecorder()
        limited.owner = m
        m.voice = limited
        limited.begin(longTake)
        longTake.currentTime = 119
        limited.togglePause()
        limited.togglePause()
        longTake.currentTime = 121
        limited.sample()
        check(longTake.durations == [120,1] && limited.phase == .finishing && limited.elapsed == 120 &&
              longTake.stops == 1, "recording cannot extend its two minute limit by pausing")
        limited.cancel()
        func stage(_ name:String) throws -> TrayAsset {
            let fileURL = root.appendingPathComponent(name+".m4a")
            do {
                let format = AVAudioFormat(standardFormatWithSampleRate:44100,channels:1)!
                let file = try AVAudioFile(forWriting:fileURL,settings:[AVFormatIDKey:kAudioFormatMPEG4AAC,
                    AVSampleRateKey:44100,AVNumberOfChannelsKey:1])
                let buffer = AVAudioPCMBuffer(pcmFormat:format,frameCapacity:44100)!
                buffer.frameLength = 44100
                for i in 0..<44100 { buffer.floatChannelData![0][i] = 0 }
                try file.write(from:buffer)
            }
            let asset = TrayAsset.snapshot(fileURL)!
            m.attach(Attachment(label:"Voice message",content:"",stagedImage:asset,symbol:"waveform"))
            return asset
        }
        let asset = try stage("recorded")
        check(m.draftRecording == asset && m.attachmentHeight == 52 && k.finn.homeSends.isEmpty,
              "finished recording is reviewable and unsent")
        try Proof.render(m,"voice-review")
        let player = SilentPlayer()
        m.messageAudio.prepare = { _,done in done(player) }
        func play(_ take:TrayAsset) {
            m.messageAudio.toggle(.init(turn:nil,asset:take),start:0,valid:{ m.draftRecording == take },
                                  failed:{ check(false,"draft player failed") })
        }
        play(asset)
        m.restoreThread("dm")
        check(player.isPlaying && m.query == "Here’s the recording","history updates keep draft playback and caption")
        m.removeMessageFile(asset)
        check(!asset.current && !player.isPlaying && !m.hasAttachment && m.query == "Here’s the recording",
              "discard stops playback and removes only the take")
        let another = try stage("second")
        play(another)
        m.back()
        check(!player.isPlaying && !another.current && k.finn.homeSends.isEmpty,"Escape discards the take without sending")
        let final = try stage("third")
        play(final)
        m.enter()
        check(!player.isPlaying && k.finn.sentPhotos == [final] && k.finn.homeSends == ["Here’s the recording"],
              "explicit send stops draft playback and submits only the final recording")
        m.removeContext()
        check(!final.current,"release staged recording after cleanup")
    }
}

extension Tests {
    private static func visibilityChecks(_ root:URL) throws {
        let file = root.appendingPathComponent("visibility.db")
        let photo = root.appendingPathComponent("sample.jpg")
        try Data([1,2,3]).write(to:photo)
        let asset = TrayAsset.snapshot(photo)!
        var db: OpaquePointer?
        guard sqlite3_open(file.path,&db) == SQLITE_OK else { throw CocoaError(.fileWriteUnknown) }
        defer { sqlite3_close(db) }
        func run(_ sql:String) {
            check(sqlite3_exec(db,sql,nil,nil,nil) == SQLITE_OK,"visibility fixture")
        }
        run("""
            PRAGMA journal_mode=WAL;
            CREATE TABLE chat(guid);
            CREATE TABLE handle(id);
            CREATE TABLE chat_handle_join(chat_id,handle_id);
            CREATE TABLE message(item_type,is_system_message,date_retracted,date_edited);
            CREATE TABLE chat_message_join(chat_id,message_id);
            CREATE TABLE attachment(filename,hide_attachment);
            CREATE TABLE message_attachment_join(message_id,attachment_id);
            INSERT INTO chat VALUES('any;-;+10000000001');
            INSERT INTO handle VALUES('+10000000001'),('+10000000002');
            INSERT INTO chat_handle_join VALUES(1,1);
            INSERT INTO message VALUES(0,0,0,10),(0,0,0,0),(0,0,0,0);
            INSERT INTO chat_message_join VALUES(1,1),(1,2),(2,3);
            INSERT INTO attachment VALUES('\(photo.path.replacingOccurrences(of:"'",with:"''"))',0);
            INSERT INTO message_attachment_join VALUES(1,1);
            """)
        let search = VisibleMessages(chat:1,recipient:"+10000000001",revisions:[1:10,2:0],attachment:nil,token:UUID())
        let preview = VisibleMessages(chat:1,recipient:"+10000000001",revisions:[1:10],
            attachment:.init(id:1,row:1,asset:asset),token:UUID())
        check(search.valid(db) == true && preview.valid(db) == true,"current excerpts and attachment remain visible")
        var changed:Bool?
        let task = Task { @MainActor in changed = await search.waitForChange(in:file) }
        defer { task.cancel() }
        RunLoop.main.run(until:Date().addingTimeInterval(0.22))
        run("UPDATE message SET date_edited=12 WHERE rowid=3")
        RunLoop.main.run(until:Date().addingTimeInterval(0.25))
        check(changed == nil,"unrelated chats do not disturb search")
        run("UPDATE message SET date_retracted=13 WHERE rowid=2")
        RunLoop.main.run(until:Date().addingTimeInterval(0.3))
        check(changed == true && preview.valid(db) == true,"retracting a search result invalidates only affected views")
        run("UPDATE message SET date_retracted=0; UPDATE attachment SET hide_attachment=1")
        check(search.valid(db) == true && preview.valid(db) == false,"hidden attachment closes Quick Look")
        run("UPDATE attachment SET hide_attachment=0; UPDATE message SET date_edited=14 WHERE rowid=1")
        check(search.valid(db) == false && preview.valid(db) == false,"edited message invalidates old views")
        run("UPDATE message SET date_edited=10 WHERE rowid=1; INSERT INTO chat_handle_join VALUES(1,2)")
        check(search.valid(db) == false && preview.valid(db) == false,"group conversion invalidates both views")
        run("DELETE FROM chat_handle_join WHERE handle_id=2; DELETE FROM chat_message_join WHERE message_id=1")
        check(search.valid(db) == false && preview.valid(db) == false,"detached message invalidates old views")
    }
}
